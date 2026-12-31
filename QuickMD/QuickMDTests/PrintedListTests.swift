import XCTest
import SwiftUI
import AppKit
import PDFKit

/// Lists in Print / PDF stand where the window draws them (1.17).
///
/// A printed `.text` block whose paragraphs hang — list items, an item's
/// later paragraphs and the lines after its hard breaks, definition bodies:
/// every paragraph `MarkdownRenderer.applyHangingIndent` styled — prints one
/// paragraph at a time as [marker column][text] (`PrintedText`,
/// `PrintedTextBlock`), both numbers read from that paragraph style. Prose
/// keeps its single `Text`. The list lines of a printed quote or alert are
/// one hanging run (`PrintedText.quoteRuns`): the window's columns, one line
/// height apart. A themed export keeps its colour roles.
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
/// - `PrintedText.pieces` answering nil (the old print: one `Text`) →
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
/// - every paragraph split, prose too → `testProsePrintsAsBefore`,
///   `testAQuoteWithoutAListOrAHardBreakPrintsAsBefore`, the Nord pin;
/// - `PrintRhythm` measuring with every style stripped →
///   `testTheMeasurerReadsTheBlockAsPrintDrawsIt`;
/// - a formula given the column instead of its item's text →
///   `testAFormulaInAnItemFitsTheItemsText`;
/// - the old printed indent (the gutter left out) →
///   `testABlockAnItemOwnsPrintsAtTheItemsText`, the window comparisons
///   (a definition list under an item) and the rewritten pins in
///   `ListContentTests` / `ListBlockColumnTests`;
/// - the renderer marking one character too many →
///   `testTheRendererMarksThePrefixWhereTheHangIs`, the window comparisons;
/// - a quote's list lines not joined (each its own, 4 pt apart) →
///   `testAPrintedQuotesListHasItsTextsLinePitch`,
///   `testAQuoteWithoutAListOrAHardBreakPrintsAsBefore` (its mixed body);
/// - a quote's lines joined across a blank line →
///   `testAQuoteWithoutAListOrAHardBreakPrintsAsBefore`,
///   `testAQuotesHardBreakLinesHaveItsTextsLinePitch`;
/// - the lines a hard break separates left apart (only list lines joined)
///   → `testAQuotesHardBreakLinesHaveItsTextsLinePitch`;
/// - the quote's rhythm reading its lines flush left →
///   `testTheRhythmReadsAPrintedQuotesListAsPrintDrawsIt`;
/// - a hanging prefix drawn without its own colours →
///   `testANordExportPrintsMarkersAndTextInItsColours` (the checked box)
///   and the window comparisons;
/// - the old print (every quote line its own `Text`) → the quote
///   columns, pitch and rhythm tests;
/// - a paragraph with equal indents and no prefix left flush (the
///   predicate without its second shape) →
///   `testAParagraphIndentedWithoutAPrefixPrintsAtItsIndent`, drawing and
///   measurer; the same paragraph drawn without its indent → that test;
/// - a clipped paragraph wrapped like any other (a rule five levels deep on
///   two lines) → `testARuleUnderAnItemPrintsOneLineAtEveryDepth`;
/// - only hanging lines joined in a quote (`|| previousHangs` dropped) →
///   `testTheLineRightAfterAQuotesListJoinsItsRun`;
/// - the non-hanging runs of a hanging block drawn narrower than the column
///   → `testTheLinesBetweenHangingParagraphsKeepTheWholeColumn`;
/// - an alert's body iterated without `quoteRuns` in MarkdownExport.swift →
///   `testThePrintViewsDrawTheirTextThroughPrintedText`;
/// - a footnote's "N. " left unmarked (`FootnoteHang.apply` without its
///   prefix length) → `testPrintedFootnotesHangAsInTheWindow` and
///   `FootnoteHangTests.testOnPaperEveryNoteHangs`;
/// - a note's display formula fitted and centred on the whole column (as
///   release printed it), and the text of a list with formulas drawn
///   without its hang → `testANotesDisplayFormulaPrintsInItsHangingColumn`.
/// - print's measure converted AppKit-only (a task box's tag dropped)
///   → `testATaskLineIsMeasuredAsTallAsItPrints`.
/// - every scalar of the right-to-left blocks taken as strong,
///   and a combining mark taken as a left-to-right letter →
///   `testOnlyAStrongLetterDecidesThatAParagraphRunsRightToLeft`.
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
    /// pixel more than `threshold` (of 255, in some channel) off the
    /// background form a line, its columns the runs. The bitmap is the
    /// context's own (CoreGraphics allocates and frees it). A faint role
    /// (Nord's secondary text is within 48 of its page) needs a lower one.
    static func inkLines(_ image: CGImage, background: NSColor, threshold: Int = 48) -> [InkLine] {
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
            return (0..<3).contains { abs(Int(pixels[offset + $0]) - reference[$0]) > threshold }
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

    /// Where a line's text starts: its first run at or right of `head`
    /// (less 1 pt), the x its paragraph's text stands on in the window —
    /// `headIndent` plus the block's inset, which is where the renderer's
    /// marked prefix ENDS (`firstLineHeadIndent` + the prefix's width). Every
    /// marker's ink ends a space before it; the text's "n" starts a side
    /// bearing after it. Never found by a gap: two digits of a number can
    /// stand as far apart as a marker and its text (SF's "1" and "2": 2.5 pt).
    /// Ink drawn left of where the window starts the text is not the text:
    /// print's text there finds a later run, and the comparison fails.
    static func textStart(_ line: InkLine, head: CGFloat) -> CGFloat? {
        line.first { $0.lowerBound >= head - 1 }?.lowerBound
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
    /// `PrintedLines(printedLines(_:))` (its `Text` in the window's line box).
    @MainActor
    static func printed(_ block: MarkdownBlock, background: Color = .white, ink: Color = .black,
                        text: @escaping (AttributedString, CGFloat) -> PrintedLines = { attributed, _ in
                            PrintedLines(MarkdownRenderer.printedLines(attributed))
                        }) -> some View {
        guard case .text(let attributed) = block.content else { preconditionFailure("a text block") }
        let indent = MarkdownRenderer.printedListIndent(block.listIndent)
        return PrintedTextBlock(attributed: attributed, column: column - indent, text: text)
            .foregroundColor(ink)
            .padding(.leading, indent)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background)
            .frame(width: column)
            .fixedSize(horizontal: false, vertical: true)
    }

    /// What every `Text` of a `PrintedTextBlock` is built from, as it draws:
    /// the string and the width its text closure is handed (SwiftUI may ask
    /// more than once; every call is kept).
    @MainActor
    static func textsBuilt(_ attributed: AttributedString, column: CGFloat) -> [(AttributedString, CGFloat)] {
        var calls: [(AttributedString, CGFloat)] = []
        let block = PrintedTextBlock(attributed: attributed, column: column) { text, width in
            calls.append((text, width))
            return Text(MarkdownRenderer.printedLines(text))
        }
        autoreleasepool { _ = ImageRenderer(content: block.frame(width: column, alignment: .leading)).cgImage }
        return calls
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
    static func printedInk(_ block: MarkdownBlock, background: NSColor = .white,
                           threshold: Int = 48) throws -> [InkLine] {
        try autoreleasepool {
            inkLines(try image(printed(block, background: Color(nsColor: background))), background: background,
                     threshold: threshold)
        }
    }

    /// The same, each piece's lines built by `text` (print's own: `PrintableMath.text`).
    @MainActor
    static func printedInk(_ block: MarkdownBlock,
                           text: @escaping (AttributedString, CGFloat) -> PrintedLines) throws -> [InkLine] {
        try autoreleasepool {
            inkLines(try image(printed(block, background: .white, text: text)), background: .white)
        }
    }

    /// The window's formulas at their size, drawing nothing: print's
    /// placeholders draw nothing in a `Text` (the page draws each formula
    /// over its placeholder, `PrintedFormula.inline`), so with these the two
    /// drawings are the text's ink, every formula's room kept.
    static let ghostMath: MathRendering = {
        func ghost(_ image: NSImage?) -> NSImage? {
            guard let image else { return nil }
            let ghost = NSImage(size: image.size)
            ghost.alignmentRect = image.alignmentRect
            return ghost
        }
        var math = MathRendering(inlineImage: { ghost(MathRendering.swiftMath.inlineImage($0, $1, $2)) },
                                 displayHeight: MathRendering.swiftMath.displayHeight)
        math.inlineImageInColor = { latex, theme, size, color, ground in
            ghost(MathRendering.swiftMath.inlineImageInColor?(latex, theme, size, color, ground))
        }
        return math
    }()

    /// The block as the window lays it out and draws it: its AppKit string,
    /// paragraph styles and all, on the measurer's TextKit 1 stack
    /// (`lineFragmentPadding` 0, `TaskBoxLine.rule`), moved in by the
    /// window's list inset, in the page's column.
    /// `math`: the formulas as the window draws them through that engine
    /// (`BlockTextConverter.makeNSAttributedString`); nil, their source as text.
    static func screenInk(_ block: MarkdownBlock, background: NSColor = .white,
                          threshold: Int = 48, math: MathRendering? = nil) throws -> [InkLine] {
        try autoreleasepool { try drawnInWindow(block, background: background, threshold: threshold, math: math) }
    }

    private static func drawnInWindow(_ block: MarkdownBlock, background: NSColor,
                                      threshold: Int, math: MathRendering?) throws -> [InkLine] {
        let (layoutManager, container, storage, inset) = try windowLayout(block, math: math)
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
        return inkLines(try XCTUnwrap(context.makeImage()), background: background, threshold: threshold)
    }

    /// The window's TextKit 1 stack for `block` (the measurer's recipe:
    /// `lineFragmentPadding` 0, `TaskBoxLine.rule`), in the page's column
    /// less the window's list inset. Converted as the window converts it
    /// (`\.documentText`): a right-to-left text's embedding
    /// (`TextDirectionAttribute`) is not in the AppKit scope.
    static func windowLayout(_ block: MarkdownBlock, math: MathRendering? = nil) throws
        -> (NSLayoutManager, NSTextContainer, NSTextStorage, inset: CGFloat) {
        guard case .text(let attributed) = block.content else { preconditionFailure("a text block") }
        let inset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: column)
        let converted = try math.map {
            BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: true,
                                                      theme: MarkdownTheme.cached(for: .light), fontScale: 1, math: $0)
        } ?? NSAttributedString(attributed, including: \.documentText)
        let storage = NSTextStorage(attributedString: converted)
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
        return lines(layoutManager, container, storage).map { ($0.first == "n", $0.head) }
    }

    /// Where the text of each window line of `block` starts — its
    /// paragraph's `headIndent` plus the block's inset — in ink order: one
    /// per line with a visible character (an ink line). `textStart`'s split.
    static func windowHeads(_ block: MarkdownBlock) throws -> [CGFloat] {
        let (layoutManager, container, storage, inset) = try windowLayout(block)
        return lines(layoutManager, container, storage).map { inset + $0.head }
    }

    /// The first visible character of each window line of `block`, in ink
    /// order (as `windowHeads`).
    static func windowFirsts(_ block: MarkdownBlock) throws -> [String] {
        let (layoutManager, container, storage, _) = try windowLayout(block)
        return lines(layoutManager, container, storage).map(\.first)
    }

    /// The laid-out lines of `storage` with a visible character, top to
    /// bottom: that first visible character and its paragraph's `headIndent`.
    static func lines(_ layoutManager: NSLayoutManager, _ container: NSTextContainer,
                      _ storage: NSTextStorage) -> [(first: String, head: CGFloat)] {
        let string = storage.string as NSString
        var lines: [(String, CGFloat)] = []
        layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, _, _, glyphs, _ in
            let characters = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            var index = characters.location
            while index < NSMaxRange(characters),
                  [" ", "\u{2028}", "\n"].contains(string.substring(with: NSRange(location: index, length: 1))) {
                index += 1
            }
            guard index < NSMaxRange(characters) else { return }
            let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle
            lines.append((string.substring(with: NSRange(location: index, length: 1)), style?.headIndent ?? 0))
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
            _ = try assertBlockPrintsAsTheWindowDraws(block, background: background, file: file, line: line)
        }
        XCTAssertGreaterThan(texts, 0, "the fixture has text blocks", file: file, line: line)
    }

    /// The same for one text block; returns its printed ink lines.
    @MainActor
    func assertBlockPrintsAsTheWindowDraws(_ block: MarkdownBlock, background: NSColor = .white, threshold: Int = 48,
                                           label: String = "", file: StaticString = #filePath,
                                           line: UInt = #line) throws -> [InkLine] {
        let what = label.isEmpty ? block.id : label
        let paper = try Self.printedInk(block, background: background, threshold: threshold)
        let window = try Self.screenInk(block, background: background, threshold: threshold)
        let heads = try Self.windowHeads(block)
        XCTAssertEqual(paper.count, window.count, "lines of \(what)", file: file, line: line)
        XCTAssertEqual(heads.count, window.count, "\(what): one text x per ink line", file: file, line: line)
        for (index, ((printed, drawn), head)) in zip(zip(paper, window), heads).enumerated() {
            XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                           "\(what) line \(index): where it starts", file: file, line: line)
            XCTAssertEqual(Self.textStart(printed, head: head) ?? -1, Self.textStart(drawn, head: head) ?? -2,
                           accuracy: 0.5, "\(what) line \(index): where its text starts", file: file, line: line)
        }
        return paper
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

    /// (3) Ordered 1–12 and 1–100: the numbers are right-aligned under the
    /// widest, and every text starts on one edge, the window's — one, two
    /// and three digits, "11." and "100." among them (digits whose ink
    /// stands apart). 1–100 also line by line against the window.
    @MainActor
    func testOrderedNumbersAreRightAlignedAndTheirTextsShareOneEdge() throws {
        let bearing = try Self.bearing()
        for count in [12, 100] {
            let markdown = (1...count).map { "\($0). nnn" }.joined(separator: "\n")
            // A long list is cut into rows (blocks); one hang for all of them.
            var lines: [InkLine] = []
            var heads: Set<CGFloat> = []
            for block in Self.parse(markdown) {
                guard case .text(let attributed) = block.content else { return XCTFail("text blocks") }
                heads.insert(try XCTUnwrap(Self.paragraphs(attributed).first?.head))
                lines += try Self.printedInk(block)
            }
            XCTAssertEqual(heads.count, 1, "\(count): one text edge for the whole list")
            let head = try XCTUnwrap(heads.first)
            XCTAssertEqual(lines.count, count)
            var dots: [CGFloat] = []
            for (number, line) in zip(1..., lines) {
                let text = try XCTUnwrap(Self.textStart(line, head: head), "\(number).")
                XCTAssertEqual(text - bearing, head, accuracy: 0.5, "\(number).: its text on the list's edge")
                let dot = try XCTUnwrap(line.last { $0.upperBound <= text - 2 }, "\(number).")
                dots.append(dot.upperBound)
            }
            let first = try XCTUnwrap(dots.first)
            for (number, dot) in zip(1..., dots) {
                XCTAssertEqual(dot, first, accuracy: 0.5, "\(number) of \(count): its dot under the others")
            }
            if count == 100 { try assertPrintsAsTheWindowDraws(markdown) }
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

    /// A block with no hanging paragraph prints its one `Text`, as before:
    /// every `Text` its printed block builds is built from the block's own
    /// string in the whole column — `PrintableMath.text` of the same input
    /// as before; one that hangs is split. Every text block of the
    /// README and the CHANGELOG, and of a prose fixture. (Not by pixels: the
    /// same `Text` drawn twice in this process — at another place, or after
    /// the system settled a font — may differ by a pixel or two, old code
    /// and new alike; measured. The pixel proof is the printed PDFs, old
    /// and new, of the documents themselves.)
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
                let built = Self.textsBuilt(attributed, column: Self.column)
                XCTAssertFalse(built.isEmpty, block.id)
                for (text, width) in built {
                    XCTAssertEqual(text, attributed, "\(block.id): its own string, whole")
                    XCTAssertEqual(width, Self.column, "\(block.id): the whole column")
                }
            }
        }
        XCTAssertGreaterThan(prose, 40, "the documents have prose")
        XCTAssertGreaterThan(hanging, 10, "the documents have lists")
    }

    /// Print's paragraphs, read scalar by scalar,
    /// are the paragraphs the search by characters found: the same
    /// ranges for every text block of the README and the CHANGELOG, and
    /// where scalars and characters part — CR LF (one character, never a
    /// newline to that search), a mark right after a newline, emoji
    /// sequences, attributes that change at the newline, empty strings and
    /// paragraphs.
    func testPrintsParagraphsAreTheCharactersParagraphs() throws {
        func byCharacters(_ attributed: AttributedString) -> [Range<AttributedString.Index>] {
            var result: [Range<AttributedString.Index>] = []
            var start = attributed.startIndex
            let characters = attributed.characters
            while true {
                let end = characters[start...].firstIndex(of: "\n") ?? attributed.endIndex
                result.append(start..<end)
                guard end < attributed.endIndex else { break }
                start = characters.index(after: end)
            }
            return result
        }
        func offsets(_ ranges: [Range<AttributedString.Index>], in attributed: AttributedString) -> [Range<Int>] {
            ranges.map {
                attributed.characters.distance(from: attributed.startIndex, to: $0.lowerBound)
                    ..< attributed.characters.distance(from: attributed.startIndex, to: $0.upperBound)
            }
        }
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        var strings: [AttributedString] = []
        for document in [try String(contentsOf: root.deletingLastPathComponent().appendingPathComponent("README.md"),
                                    encoding: .utf8),
                         try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8)] {
            for block in Self.parse(document) {
                if case .text(let attributed) = block.content { strings.append(attributed) }
            }
        }
        XCTAssertGreaterThan(strings.count, 50)
        var bold = AttributedString("one\n")
        bold.inlinePresentationIntent = .stronglyEmphasized
        bold.append(AttributedString("two\nthree"))
        strings += ["", "\n", "\n\n", "a", "a\n", "a\nb", "a\r\nb", "a\r\n", "\r\n\r\n", "a\r\nb\nc", "\r\n\n",
                    "a\n\u{301}b", "\u{301}\n\u{301}", "👍🏽\n👨‍👩‍👧\nz", "e\u{301}\n", "\u{2028}a\nb"].map { AttributedString($0) }
        strings.append(bold)
        var crossings = 0
        for attributed in strings {
            let scalars = PrintedText.paragraphs(of: attributed)
            let characters = byCharacters(attributed)
            XCTAssertEqual(scalars, characters, String(attributed.characters).debugDescription)
            XCTAssertEqual(offsets(scalars, in: attributed), offsets(characters, in: attributed))
            crossings += characters.count - 1
        }
        XCTAssertGreaterThan(crossings, 200, "the documents' text blocks hold many newlines")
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

    /// The rhythm measures a task line as tall as print draws it. Print's
    /// `Text` never lets the box's fallback font into the line; the measure
    /// must not either (`TaskBoxLine` needs the box's tag, which an AppKit-only
    /// copy drops): a one-line task measured 3 pt taller than it printed,
    /// left to right and right to left alike. Checked
    /// and unchecked, one line and wrapped, and a plain item as the control.
    @MainActor
    func testATaskLineIsMeasuredAsTallAsItPrints() throws {
        let arabic = "هذه ملاحظة طويلة باللغة العربية تلتف على عدة أسطر في عمود ضيق لترى أين يبدأ السطر الثاني منها"
        let cases = ["- [ ] nnn", "- [x] nnn", "- [ ] nnn \(Self.words)", "- [ ] عربي",
                     "- [ ] \(arabic) \(arabic)", "- [ ] nnn\n- [x] nnn\n  - [ ] nnn", "- nnn"]
        for markdown in cases {
            let block = try XCTUnwrap(Self.parse(markdown).first)
            guard case .text(let attributed) = block.content else { return XCTFail(markdown) }
            let printed = try autoreleasepool {
                let renderer = ImageRenderer(content: Self.printed(block))
                renderer.scale = Self.scale
                return try XCTUnwrap(renderer.nsImage).size.height
            }
            let measured = BlockHeightMeasurer.textInk(text: PrintedText.measured(attributed), width: Self.column).height
            XCTAssertEqual(measured, printed, accuracy: 0.26, markdown.debugDescription)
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
                    XCTAssertTrue(lines.runs[HangingPrefixLengthAttribute.self].allSatisfy { $0.0 == nil },
                                  String(lines.characters.prefix(12)))
                case .rightToLeft(let paragraph):
                    XCTFail("no right-to-left paragraph here: \(paragraph.characters.prefix(12))")
                case .aligned(let lines, _):
                    XCTFail("no aligned paragraph here (no layout container): \(lines.characters.prefix(12))")
                }
            }
        }
        // Since 1.17 the line after the item's hard break is in the item's
        // paragraph, no hanging paragraph of its own: one fewer than 26.
        XCTAssertGreaterThan(hanging, 24)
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

    /// In a block that hangs, the paragraphs that do not — prose before and
    /// after a list — are drawn as they always were, in the block's WHOLE
    /// column (`PrintedTextBlock`'s `.lines`), and each hanging paragraph's
    /// text in the column less its `headIndent`.
    @MainActor
    func testTheLinesBetweenHangingParagraphsKeepTheWholeColumn() throws {
        let attributed = MarkdownRenderer(colorScheme: .light)
            .render("Nnn prose \(Self.words)\n\n- nnn a\n  - nnn b \(Self.words)\n\nNnn more prose \(Self.words)")
        let pieces = try XCTUnwrap(PrintedText.pieces(of: attributed), "the block hangs")
        let built = Self.textsBuilt(attributed, column: Self.column)
        var lines = 0, hanging = 0
        for piece in pieces {
            switch piece {
            case .lines(let text):
                guard text.characters.contains(where: { $0.isLetter }) else { continue }
                lines += 1
                let widths = built.filter { $0.0 == text }.map(\.1)
                XCTAssertFalse(widths.isEmpty, "drawn: \(text.characters.prefix(12))")
                XCTAssertTrue(widths.allSatisfy { $0 == Self.column }, "the whole column: \(widths)")
            case .hanging(let paragraph):
                hanging += 1
                let widths = built.filter { $0.0 == paragraph.text }.map(\.1)
                XCTAssertFalse(widths.isEmpty, "drawn: \(paragraph.text.characters.prefix(12))")
                XCTAssertTrue(widths.allSatisfy { abs($0 - (Self.column - paragraph.textIndent)) < 0.001 },
                              "the column less its indent: \(widths)")
            case .rightToLeft(let paragraph):
                XCTFail("no right-to-left paragraph here: \(paragraph.characters.prefix(12))")
            case .aligned(let lines, _):
                XCTFail("no aligned paragraph here (no layout container): \(lines.characters.prefix(12))")
            }
        }
        XCTAssertEqual(lines, 2, "the prose before and after")
        XCTAssertEqual(hanging, 2, "the two items")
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

    // MARK: - The two shapes a paragraph style takes

    /// A text block of `paragraphs`, each the renderer's inline text with the
    /// given paragraph style (nil: none) and, when `prefix` is set, those
    /// characters before it counted as the first line's own, the count on the
    /// whole paragraph (`HangingPrefixLengthAttribute`), as the renderer
    /// counts an item's markers.
    static func styledBlock(_ paragraphs: [(text: String, prefix: String?, first: CGFloat, head: CGFloat)?],
                            prose: String = "Nnn prose at the margin.") throws -> MarkdownBlock {
        let renderer = MarkdownRenderer(colorScheme: .light)
        var result = AttributedString()
        for (index, paragraph) in paragraphs.enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            guard let paragraph else {
                result.append(renderer.renderInline(prose))
                continue
            }
            var line = AttributedString()
            var prefixLength = 0
            if let prefix = paragraph.prefix {
                let marked = renderer.renderInline(prefix)
                prefixLength = marked.characters.count
                line.append(marked)
            }
            line.append(renderer.renderInline(paragraph.text))
            if prefixLength > 0 {
                line[line.startIndex..<line.endIndex][HangingPrefixLengthAttribute.self] = prefixLength
            }
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = paragraph.first
            style.headIndent = paragraph.head
            // Through AppKit's dictionary: the typed key warns that
            // NSParagraphStyle is not Sendable.
            line.mergeAttributes(try AttributeContainer([.paragraphStyle: style], including: \.appKit),
                                 mergePolicy: .keepNew)
            result.append(line)
        }
        return MarkdownBlock(id: "styled", content: .text(result), sourceLine: 0)
    }

    /// A paragraph whose style starts every line at one x —
    /// `firstLineHeadIndent` == `headIndent` > 0 — and that carries NO marked
    /// prefix (a later paragraph of an item, a definition or a footnote
    /// written without indent characters) prints at that x, every line: as
    /// the window lays it out, by ink. Prose around it stays at the margin.
    @MainActor
    func testAParagraphIndentedWithoutAPrefixPrintsAtItsIndent() throws {
        let bearing = try Self.bearing()
        for indent: CGFloat in [16, 30.5, 61] {
            let block = try Self.styledBlock([nil, ("nnn \(Self.words)", nil, indent, indent), nil])
            guard case .text(let attributed) = block.content else { return XCTFail("text") }
            XCTAssertNotNil(PrintedText.pieces(of: attributed), "it prints apart from the prose: \(indent)")
            let paper = try Self.printedInk(block)
            let window = try Self.screenInk(block)
            XCTAssertEqual(paper.count, window.count, "\(indent): as many lines as the window")
            XCTAssertGreaterThanOrEqual(paper.count, 4, "the paragraph wraps")
            for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                               "\(indent) line \(index): where the window starts it")
                let expected = index == 0 || index == paper.count - 1 ? bearing : indent + bearing
                XCTAssertEqual(printed.first?.lowerBound ?? -1, expected, accuracy: 0.5,
                               "\(indent) line \(index): prose at the margin, the paragraph at its indent")
            }
            // Measured as drawn: the rhythm keeps that style (one predicate).
            let measured = PrintedText.measured(attributed)
            let location = (String(attributed.characters).components(separatedBy: "\n")[0] as NSString).length + 1
            let style = measured.attribute(.paragraphStyle, at: location, effectiveRange: nil) as? NSParagraphStyle
            XCTAssertEqual(style?.headIndent ?? -1, indent, accuracy: 0.001, "\(indent): the measurer keeps it")
        }
    }

    /// A paragraph that starts with a marked prefix — a footnote's number,
    /// an item's marker — and whose style holds the renderer's invariant
    /// (`firstLineHeadIndent` + the prefix's width == `headIndent`) prints
    /// the prefix where the first line starts and EVERY line of its text at
    /// `headIndent`: as the window lays it out, by ink.
    @MainActor
    func testAParagraphWithAMarkedPrefixPrintsItsTextAtItsIndent() throws {
        let bearing = try Self.bearing()
        for (prefix, first) in [("1.\u{00A0}", CGFloat(0)), ("12.\u{00A0}", 8), ("☐ ", 24)] {
            let width = try NSAttributedString(MarkdownRenderer(colorScheme: .light).renderInline(prefix),
                                               including: \.appKit).size().width
            let block = try Self.styledBlock([("nnn \(Self.words)", prefix, first, first + width)])
            let paper = try Self.printedInk(block)
            let window = try Self.screenInk(block)
            XCTAssertEqual(paper.count, window.count, "\(prefix): as many lines as the window")
            XCTAssertGreaterThanOrEqual(paper.count, 3, "the paragraph wraps")
            for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                               "\(prefix) line \(index): where the window starts it")
                XCTAssertEqual(Self.textStart(printed, head: first + width) ?? -1,
                               Self.textStart(drawn, head: first + width) ?? -2, accuracy: 0.5,
                               "\(prefix) line \(index): where its text starts")
                if index > 0 {
                    XCTAssertEqual(printed.first?.lowerBound ?? -1, first + width + bearing, accuracy: 0.5,
                                   "\(prefix) line \(index): at headIndent")
                }
            }
        }
    }

    // MARK: - A rule under an item

    /// A thematic break under an item `depth` levels deep (`- a⏎⏎  ---`):
    /// `renderItemRule`'s one clipped line at the item's text.
    static func ruleUnderItem(depth: Int) -> String {
        (0..<depth).map { String(repeating: "  ", count: $0) + "- nnn" }.joined(separator: "\n")
            + "\n\n" + String(repeating: "  ", count: depth) + "---"
    }

    /// A rule under an item prints as the window draws it at every depth:
    /// ONE line, at the item's text, cut where the window cuts it — its
    /// paragraph's line break mode (`ruleParagraphStyle`, `.byClipping`)
    /// honoured, never a second short dash line where the item's text
    /// column is narrower than the 32 dashes (from five levels deep).
    @MainActor
    func testARuleUnderAnItemPrintsOneLineAtEveryDepth() throws {
        for depth in 1...6 {
            let markdown = Self.ruleUnderItem(depth: depth)
            var rules = 0
            for block in Self.parse(markdown) {
                guard case .text(let attributed) = block.content else { continue }
                let paragraphs = try Self.paragraphs(attributed)
                guard let rule = paragraphs.firstIndex(where: { $0.text.contains("\u{2500}") }) else { continue }
                rules += 1
                XCTAssertNotNil(paragraphs[rule].head, "depth \(depth): the rule hangs at its item's text")
                let paper = try Self.printedInk(block)
                let window = try Self.screenInk(block)
                XCTAssertEqual(paper.count, window.count, "depth \(depth): as many lines as the window")
                let shown = paragraphs.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
                XCTAssertEqual(paper.count, shown.count, "depth \(depth): every paragraph one line, the rule too")
                for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                    XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                                   "depth \(depth) line \(index): where it starts")
                }
                if let printed = paper.last, let drawn = window.last {
                    XCTAssertEqual(printed.last?.upperBound ?? -1, drawn.last?.upperBound ?? -2, accuracy: 0.5,
                                   "depth \(depth): the rule ends where the window's ends")
                }
            }
            XCTAssertEqual(rules, 1, "depth \(depth): the fixture has its rule")
        }
    }

    // MARK: - A themed export's colours

    /// The strongest ink of each printed line — the pixel farthest from the
    /// background — left of `texts[line]` (the marker; its text x, from the
    /// paragraph style: a check mark may reach into the space after its
    /// box) and from it on.
    static func inkColours(_ image: CGImage, background: NSColor,
                           texts: [CGFloat]) -> [(marker: [CGFloat]?, text: [CGFloat]?)] {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return [] }
        defer { withExtendedLifetime(context) {} }
        let ground = background.usingColorSpace(.sRGB) ?? background
        context.setFillColor(ground.cgColor)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        let reference = [ground.redComponent, ground.greenComponent, ground.blueComponent].map { $0 * 255 }
        func colour(_ x: Int, _ y: Int) -> [CGFloat] { (0..<3).map { CGFloat(pixels[(y * width + x) * 4 + $0]) } }
        func distance(_ c: [CGFloat]) -> CGFloat { (0..<3).map { abs(c[$0] - reference[$0]) }.max() ?? 0 }
        var result: [(marker: [CGFloat]?, text: [CGFloat]?)] = []
        let lines = inkLines(image, background: background)
        var y = 0
        for (number, _) in lines.enumerated() {
            // The rows of this line: the next band of inked rows.
            while y < height, !(0..<width).contains(where: { distance(colour($0, y)) > 48 }) { y += 1 }
            let top = y
            while y < height, (0..<width).contains(where: { distance(colour($0, y)) > 48 }) { y += 1 }
            let split = number < texts.count ? Int(((texts[number] - 1) * scale).rounded(.down)) : 0
            // Any ink of the line's rows counts here, a faint role's too
            // (a checked task's text is close to its theme's page).
            func strongest(_ columns: Range<Int>) -> [CGFloat]? {
                var best: [CGFloat]?, bestDistance: CGFloat = 8
                for row in top..<y {
                    for x in columns {
                        let c = colour(x, row)
                        let d = distance(c)
                        if d > bestDistance { best = c; bestDistance = d }
                    }
                }
                return best.map { $0.map { $0 / 255 } }
            }
            result.append((split > 0 ? strongest(0..<min(split, width)) : nil, strongest(max(0, split)..<width)))
        }
        return result
    }

    /// `color` in sRGB components 0…1.
    static func components(_ color: Color) -> [CGFloat] {
        let ns = NSColor(color).usingColorSpace(.sRGB) ?? .black
        return [ns.redComponent, ns.greenComponent, ns.blueComponent]
    }

    static func close(_ a: [CGFloat]?, _ b: [CGFloat], within tolerance: CGFloat = 0.06) -> Bool {
        guard let a else { return false }
        return zip(a, b).allSatisfy { abs($0 - $1) <= tolerance }
    }

    /// A themed export (Nord, `ExportOptions.documentTheme`) prints a
    /// list's markers and texts in the theme's colour ROLES — markers and
    /// text in its text colour, a checked box in its checkbox colour and
    /// the checked text in its secondary colour — never in the standard
    /// export's ink (constraint 28: the roles read from the themes, no sRGB
    /// value written here). The printed block is drawn as
    /// `MarkdownPrintableBlockView` draws it, in the palette's text colour
    /// on the theme's page.
    @MainActor
    func testANordExportPrintsMarkersAndTextInItsColours() throws {
        let nord = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
        let options = ExportOptions.documentTheme(nord)
        let light = MarkdownTheme.cached(for: .light)
        let standardInk = Self.components(ExportOptions(theme: light, palette: .standard(theme: light)).palette.text)
        let page = NSColor(nord.backgroundColor)
        let text = Self.components(nord.textColor), checkbox = Self.components(nord.checkboxColor)
        let secondary = Self.components(nord.secondaryTextColor)
        XCTAssertFalse(Self.close(text, standardInk, within: 0.2), "a theme whose ink is not the standard one")
        // Per printed line: the marker's role and the text's.
        let expected: [(String, [CGFloat], [CGFloat])] = [
            ("bullet", text, text), ("open task", text, text), ("checked task", checkbox, secondary),
            ("nested bullet", text, text), ("1.", text, text), ("2.", text, text), ("10.", text, text)]
        let markdown = "- nnn\n- [ ] nnn\n- [x] nnn\n  - nnn\n\nNnn\n\n1. nnn\n2. nnn\n\nNnn\n\n10. nnn"
        var lines: [(marker: [CGFloat]?, text: [CGFloat]?)] = []
        for block in Self.parse(markdown, theme: nord) {
            guard case .text(let attributed) = block.content, PrintedText.pieces(of: attributed) != nil else { continue }
            let texts = try Self.paragraphs(attributed).compactMap(\.head)
            lines += try autoreleasepool {
                Self.inkColours(try Self.image(Self.printed(block, background: Color(nsColor: page),
                                                            ink: options.palette.text)), background: page, texts: texts)
            }
        }
        XCTAssertEqual(lines.count, expected.count)
        for ((what, marker, body), line) in zip(expected, lines) {
            XCTAssertTrue(Self.close(line.marker, marker), "\(what): the marker in its role, \(line.marker ?? [])")
            XCTAssertTrue(Self.close(line.text, body), "\(what): the text in its role, \(line.text ?? [])")
            XCTAssertFalse(Self.close(line.marker, standardInk, within: 0.2), "\(what): never the default ink")
        }
    }

    // MARK: - Right to left

    /// Arabic and Hebrew words (strong right-to-left characters), enough to
    /// wrap an item on the page.
    static let arabic = Array(repeating: "هذه ملاحظة طويلة", count: 14).joined(separator: " ")
    static let hebrew = Array(repeating: "זוהי הערה ארוכה", count: 14).joined(separator: " ")

    /// A paragraph that runs RIGHT TO LEFT — an Arabic or Hebrew footnote:
    /// its first strong character decides, as the window's natural writing
    /// direction does — prints as the window draws it:
    /// never the left-to-right hang ([marker column][text] from the left
    /// edge) that a left-to-right paragraph gets (else the
    /// note's "1." printed at the left and its text at the hang, while the
    /// window puts "1." at the line's right end). The window takes its
    /// indents off the line's RIGHT side, so its first line is wider than
    /// the others: printed line by line as the window breaks it, every line
    /// starts and ends where the window's does (one flat `Text`, as print
    /// drew it before 1.17, wraps in the whole column: 13 lines for the
    /// window's 15 here). The rhythm measures it with its style. An Arabic or
    /// Hebrew LIST ITEM or NOTE is a left-to-right paragraph in the window
    /// since 1.17 (`MarkdownRenderer.applyHangingIndent`, as GitHub's list
    /// item; `FootnoteHang` for a note) whose text is a right-to-left
    /// embedding (`TextDirectionAttribute`): it hangs on paper too, its
    /// `Text` takes that order from its first letter with no mark in front,
    /// and its lines start and end where the window's do. Bullets, a task,
    /// an ordered item, a nested item, Hebrew, and notes on the list print
    /// draws. The right-to-left path stays for an indented paragraph that
    /// keeps the natural direction (a code line of a quote's box that starts
    /// in Arabic): an Arabic paragraph with such a style, by lines.
    @MainActor
    func testARightToLeftItemOrNotePrintsAsTheWindowDrawsIt() throws {
        let documents = [
            "- nnn \(Self.words)\n- \(Self.arabic)\n- [ ] \(Self.arabic)\n  - \(Self.hebrew)\n- nnn after",
            "1. nnn\n2. \(Self.arabic)\n3. nnn",
            "Nnn[^1][^2][^3].\n\n[^1]: \(Self.arabic)\n[^2]: nnn \(Self.words)\n[^3]: \(Self.hebrew)\n"]
        var rightToLeft = 0, leftToRight = 0, hungRightToLeftText = 0
        for markdown in documents {
            for block in PrintPreparation.printable(Self.parse(markdown)) {
                guard case .text(let attributed) = block.content else { continue }
                let before = rightToLeft, hungBefore = hungRightToLeftText
                let label = String(markdown.prefix(12))
                // The pieces: every item and note hangs; nothing of these
                // documents takes the right-to-left path (drawn by lines).
                var drawnByLines = 0
                for piece in PrintedText.pieces(of: attributed) ?? [] {
                    switch piece {
                    case .hanging(let hanging):
                        let text = String(hanging.text.characters)
                        if text.contains("هذه") || text.contains("זוהי") {
                            // An item or a note: hung as the window lays it out, its
                            // text embedded right to left there; its `Text` takes
                            // that order itself, no mark in front.
                            XCTAssertFalse(["\u{200E}", "\u{200F}"].contains(text.first), "\(label): no mark")
                            XCTAssertTrue(hanging.text.runs.contains { $0[TextDirectionAttribute.self] != nil }, label)
                            hungRightToLeftText += 1
                        }
                        if text.hasPrefix("nnn") { leftToRight += 1 }
                    case .rightToLeft(let paragraph):
                        drawnByLines += 1
                        // Each line `Text` runs right to left as its paragraph
                        // does, whatever its first word: a right-to-left mark.
                        let lines = PrintedText.windowLines(of: paragraph, width: Self.column)
                        XCTAssertGreaterThan(lines.count, 1, "\(label): the paragraph wraps")
                        XCTAssertTrue(lines.allSatisfy { $0.text.characters.first == "\u{200F}" }, label)
                    case .aligned(let lines, _):
                        XCTFail("no aligned paragraph here (no layout container): \(lines.characters.prefix(12))")
                    case .lines(let lines):
                        let text = String(lines.characters)
                        XCTAssertFalse(text.contains("هذه") || text.contains("זוהי"),
                                       "\(label): an indented right-to-left paragraph in a plain run")
                    }
                }
                // The rhythm: its style kept — TextKit breaks it as print draws it.
                let measured = PrintedText.measured(attributed)
                let string = measured.string as NSString
                for word in ["هذه", "זוהי"] where string.range(of: word).location != NSNotFound {
                    var location = 0
                    while true {
                        let found = string.range(of: word, range: NSRange(location: location,
                                                                          length: string.length - location))
                        guard found.location != NSNotFound else { break }
                        let paragraph = string.paragraphRange(for: found)
                        XCTAssertNotNil(measured.attribute(.paragraphStyle, at: paragraph.location, effectiveRange: nil),
                                        "\(label): measured with its style, as the window breaks it")
                        rightToLeft += 1
                        location = NSMaxRange(paragraph)
                        guard location < string.length else { break }
                    }
                }
                XCTAssertEqual(drawnByLines, 0, "\(label): no item or note by lines")
                XCTAssertEqual(hungRightToLeftText - hungBefore, rightToLeft - before, "\(label): every one hung")
                // The ink of the lists and the notes (the citing paragraph
                // is plain prose): every line starts and ends where the
                // window's does.
                guard PrintedText.pieces(of: attributed) != nil else { continue }
                let paper = try Self.printedInk(block)
                let window = try Self.screenInk(block)
                XCTAssertEqual(paper.count, window.count, "\(label) \(block.id): as many lines as the window")
                for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                    XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                                   "\(label) \(block.id) line \(index): where it starts")
                    XCTAssertEqual(printed.last?.upperBound ?? -1, drawn.last?.upperBound ?? -2, accuracy: 0.5,
                                   "\(label) \(block.id) line \(index): where it ends")
                }
            }
        }
        XCTAssertEqual(rightToLeft, 6, "six right-to-left paragraphs: three items, an ordered item, two notes")
        XCTAssertEqual(hungRightToLeftText, 6, "the three items, the ordered item and the two notes hang")
        XCTAssertGreaterThanOrEqual(leftToRight, 4, "the left-to-right items and notes still hang")
        // The right-to-left path: an indented Arabic paragraph whose style
        // keeps the natural direction is never hung; each window line is
        // printed behind a right-to-left mark.
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 12
        style.headIndent = 12
        var indented = AttributedString(Self.arabic + "\n")
        indented.mergeAttributes(try AttributeContainer([.paragraphStyle: style], including: \.appKit))
        let pieces = try XCTUnwrap(PrintedText.pieces(of: indented), "an indented right-to-left paragraph")
        let byLines = pieces.compactMap { piece -> AttributedString? in
            if case .rightToLeft(let paragraph) = piece { return paragraph } else { return nil }
        }
        guard byLines.count == 1, let paragraph = byLines.first else {
            return XCTFail("one right-to-left piece: \(pieces)")
        }
        let lines = PrintedText.windowLines(of: paragraph, width: Self.column)
        XCTAssertGreaterThan(lines.count, 1, "the paragraph wraps")
        XCTAssertTrue(lines.allSatisfy { $0.text.characters.first == "\u{200F}" }, "a right-to-left mark first")
    }

    /// Where a code span leads an item's text, the window's direction and
    /// the one a `Text` takes from its first strong character part: the
    /// window skips the code span (`TextDirection.firstStrong`), the `Text`
    /// reads the code's letters. So print puts a mark in front exactly there
    /// — a right-to-left one where the window embeds (`` `code` `` then
    /// Hebrew), a left-to-right one where it does not (`` `קוד` `` then
    /// English). A formula is a picture to both (the source of one that does
    /// not typeset is isolated in print, `PrintableMath.text`): no mark for
    /// it (`$w$`, `$\foo{x}$` then Hebrew); a mark it is still needed for
    /// (`$x$`, `` `קוד` ``, English) carries none of the formula's
    /// attributes, so the formula's source stays its own — the segmenter
    /// gives print every formula as written (else a mark that
    /// took the first run's attributes joined the formula's run, and
    /// "<RLM>$\foo{x}$" printed "$\foo{x}" with a stray "$" and the line
    /// left to right). An inline image's placeholder ("[Image: alt]") is a
    /// picture to the window and words to a `Text`: a right-to-left mark
    /// before Hebrew. Every printed line starts and ends where the window's
    /// does, formulas at their size (`ghostMath`: both draw the text's ink
    /// only), the line holding the source of `$\foo{x}$` too: print sets a
    /// source in the window's font, the theme's italic at the formula's size
    /// (earlier in `Text`'s own 13 pt system italic, and that
    /// line ended elsewhere; the source's place and direction:
    /// `RightToLeftPrintedItemTests
    /// .testAPrintedFormulasSourceReadsLeftToRightInRightToLeftText`).
    @MainActor
    func testAPrintedItemLedByACodeSpanTakesTheWindowsDirection() throws {
        let cases: [(markdown: String, mark: Character?, turned: Bool, formulas: [String])] = [
            ("- `code` \(Self.hebrew)\n", "\u{200F}", true, []),
            ("- `קוד` \(Self.words)\n", "\u{200E}", false, []),
            ("- $w$ \(Self.hebrew)\n", nil, true, ["w"]),
            ("- $\\foo{x}$ \(Self.hebrew)\n", nil, true, ["\\foo{x}"]),
            ("- $x$ `קוד` \(Self.words)\n", "\u{200E}", false, ["x"]),
            // An inline image's placeholder: a picture to the window, words to a `Text`.
            ("- ![alt](x.png) \(Self.hebrew)\n", "\u{200F}", true, []),
        ]
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let palette = PrintPalette.standard(theme: MarkdownTheme.cached(for: .light))
        for (markdown, mark, turned, formulas) in cases {
            let label = String(markdown.prefix(12))
            let blocks = PrintPreparation.printable(Self.parse(markdown))
            let block = try XCTUnwrap(blocks.first, label)
            guard case .text(let attributed) = block.content,
                  case .hanging(let hanging)? = PrintedText.pieces(of: attributed)?.first else {
                XCTFail("one hung item: \(label)"); continue
            }
            let first = try XCTUnwrap(hanging.text.characters.first, label)
            if let mark {
                XCTAssertEqual(first, mark, label)
                let run = try XCTUnwrap(hanging.text.runs.first, label)
                XCTAssertNil(run[InlineFormulaAttribute.self], "the mark is no part of a formula: \(label)")
                XCTAssertNil(run.link, "nor of a link: \(label)")
            } else {
                XCTAssertFalse(["\u{200E}", "\u{200F}"].contains(first), "no mark: \(label)")
            }
            // Such an item starts its list: the list stands on the right (#83),
            // so its text needs no embedding of its own; its code spans have
            // theirs (`TextDirection.embedCode`), only there.
            XCTAssertEqual(hanging.isRightToLeft, turned, label)
            for run in hanging.text.runs where run[TextDirectionAttribute.self] != nil {
                XCTAssertTrue(turned && TextDirection.isCode(run), label)
            }
            let printed = InlineMathSegmenter.pieces(of: hanging.text).compactMap { piece -> String? in
                if case .math(let latex) = piece.segment { return latex } else { return nil }
            }
            XCTAssertEqual(printed, formulas, "print typesets each formula as written: \(label)")
            let paper = try Self.printedInk(block) { text, width in
                PrintableMath.text(from: text, palette: palette, maxWidth: width)
            }
            let window = try Self.screenInk(block, math: Self.ghostMath)
            XCTAssertGreaterThan(window.count, 1, "\(label): the item wraps")
            XCTAssertEqual(paper.count, window.count, "\(label): as many lines as the window")
            for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                               "\(label) line \(index): where it starts")
                XCTAssertEqual(printed.last?.upperBound ?? -1, drawn.last?.upperBound ?? -2, accuracy: 0.5,
                               "\(label) line \(index): where it ends")
            }
        }
    }

    /// Only a strong right-to-left LETTER (or a right-to-left / Arabic letter
    /// mark) decides that a paragraph runs right to left; a byte order mark
    /// (U+FEFF, bidi BN) and a combining mark — a Hebrew point, an Arabic
    /// haraka (NSM) — are skipped, as the bidi rules skip them, and the next
    /// strong character decides (else an item starting with
    /// one of them, then Latin, took the right-to-left path). A combining
    /// mark is no left-to-right letter either: a point before Hebrew letters
    /// still runs right to left. Through the pieces too: such a Latin item
    /// hangs.
    func testOnlyAStrongLetterDecidesThatAParagraphRunsRightToLeft() throws {
        let style = NSParagraphStyle()
        func runsRightToLeft(_ text: String) -> Bool {
            let string = AttributedString(text)
            return PrintedText.runsRightToLeft(string[string.startIndex..<string.endIndex], style: style)
        }
        let cases: [(String, Bool)] = [
            ("\u{FEFF}nnn", false), ("\u{05B0}nnn", false), ("\u{064E}nnn", false), ("\u{0591}nnn", false),
            ("• \u{FEFF}nnn", false), ("\u{05B0}שלום", true), ("\u{064E}عربي", true), ("\u{FEFF}עברית", true),
            // Controls: letters, marks of direction, digits.
            ("שלום nnn", true), ("nnn שלום", false), ("عربي nnn", true), ("\u{200F}nnn", true),
            ("\u{061C}nnn", true), ("\u{200E}שלום", false), ("١٢٣ nnn", false), ("١٢٣ عربي", true), ("1. ", false),
        ]
        for (text, expected) in cases {
            XCTAssertEqual(runsRightToLeft(text), expected, text.unicodeScalars.map { String($0.value, radix: 16) }
                .joined(separator: " "))
        }
        for start in ["\u{FEFF}", "\u{05B0}"] {
            let block = try XCTUnwrap(Self.parse("- \(start)nnn \(Self.words)").first)
            guard case .text(let attributed) = block.content else { return XCTFail("a text block") }
            let pieces = try XCTUnwrap(PrintedText.pieces(of: attributed))
            XCTAssertTrue(pieces.contains { if case .hanging = $0 { return true } else { return false } }, start)
            XCTAssertFalse(pieces.contains { if case .rightToLeft = $0 { return true } else { return false } }, start)
        }
    }

    // MARK: - Footnotes on paper

    /// A document citing `count` notes in order. Notes 1, 9, 10 and the
    /// last wrap; the last has a later paragraph too (its own line: equal
    /// indents, no number). Every word of a note starts with an "n".
    static func footnoteDocument(_ count: Int) -> String {
        let citing = "Nnn" + (1...count).map { "[^\($0)]" }.joined() + " nnn."
        let notes = (1...count).map { number -> String in
            let note = "[^\(number)]: nnn \([1, 9, 10, count].contains(number) ? words : "note")"
            return number == count ? note + "\n\n    nnn a later paragraph \(words)" : note
        }
        return citing + "\n\n" + notes.joined(separator: "\n")
    }

    /// The footnote list on paper — the list print draws
    /// (`PrintPreparation.printable`: no back links) — hangs as the window
    /// draws it (`FootnoteHang`; on paper through each note's marked
    /// "N. " and the equal indents of its later lines): line by line against
    /// the window; every note's text and every later line of a note —
    /// wrapped, or a later paragraph — on ONE edge, under the text, not the
    /// number; the numbers right-aligned (their dots one above the other).
    /// 9, 10 and 100 notes (one, two and three digits), the standard look
    /// and Nord.
    @MainActor
    func testPrintedFootnotesHangAsInTheWindow() throws {
        let nord = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
        let looks: [(String, MarkdownTheme?, NSColor)] = [("standard", nil, .white),
                                                          ("Nord", nord, NSColor(nord.backgroundColor))]
        for (look, theme, page) in looks {
            for count in [9, 10, 100] {
                let label = "\(look), \(count) notes"
                let blocks = PrintPreparation.printable(Self.parse(Self.footnoteDocument(count), theme: theme))
                let block = try XCTUnwrap(blocks.last, label)
                XCTAssertTrue(block.isFootnoteList, label)
                // The notes are in the theme's secondary role: faint on Nord's page.
                let paper = try assertBlockPrintsAsTheWindowDraws(block, background: page, threshold: 16, label: label)
                let firsts = try Self.windowFirsts(block)
                let heads = try Self.windowHeads(block)
                XCTAssertEqual(paper.count, firsts.count, "\(label): every line found")
                guard paper.count == firsts.count else { continue }
                var edges: [CGFloat] = [], dots: [CGFloat] = [], later = 0
                for (index, (line, first)) in zip(paper, firsts).enumerated() {
                    if first.first?.isNumber == true {
                        let text = try XCTUnwrap(Self.textStart(line, head: heads[index]), "\(label) line \(index)")
                        edges.append(text)
                        dots.append(try XCTUnwrap(line.last { $0.upperBound <= text - 1 }, "\(label) line \(index)")
                            .upperBound)
                    } else if first == "n" {
                        later += 1
                        edges.append(try XCTUnwrap(line.first, "\(label) line \(index)").lowerBound)
                    }
                }
                XCTAssertEqual(dots.count, count, "\(label): one numbered line per note")
                XCTAssertGreaterThanOrEqual(later, 5, "\(label): wrapped lines and a later paragraph")
                let edge = try XCTUnwrap(edges.first, label)
                for (index, x) in edges.enumerated() {
                    XCTAssertEqual(x, edge, accuracy: 0.5, "\(label), text line \(index): on the notes' text edge")
                }
                for (number, dot) in zip(1..., dots) {
                    XCTAssertEqual(dot, dots[0], accuracy: 0.5, "\(label), note \(number): its number right-aligned")
                }
            }
        }
    }

    // MARK: - A note's display formula on paper

    /// A note's display formula prints in the note's HANGING column, as the
    /// window draws it (`MathEngineTests
    /// .testEveryDisplayFormulaOfANoteHasOneCentre` pins the window's rule):
    /// fitted to the column less the hang and centred between the hang and
    /// the column's end — not on the whole column, under the numbers. The
    /// list print draws (`PrintPreparation.printable`: no ↩), drawn as
    /// `PrintableTextWithFormulas` draws it (`PrintedFormulaTextBlock`; the
    /// formula as `PrintableMathBlockView` sizes and centres it: the
    /// palette's display formula box in a frame the width it is handed),
    /// against the window's TextKit layout of the same list
    /// (`makeMathString`, `lineFragmentPadding` 0): every formula centred
    /// where the window centres it (0.5 pt) and as wide as the window's (1
    /// pt: the window floors its line's width) — except one the window's
    /// room for a note's ↩ scales or breaks: the window fits every formula
    /// of the list to its line less twice the ↩'s width;
    /// paper has no ↩ and keeps the hanging column, so such a formula
    /// prints as the window's rule draws it in the hanging column, wider
    /// than in the window. The notes' text hangs (handed the column less the
    /// hang). A formula-only note, a formula between two lines of text, a
    /// wide one that is scaled, under a "10." hang.
    @MainActor
    func testANotesDisplayFormulaPrintsInItsHangingColumn() throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let wide = (1...16).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{16} a_i"#
        let source = "T " + (1...10).map { "[^\($0)]" }.joined(separator: " ")
            + ".\n\n[^1]: One.\n[^2]: $$x^2 + y^2 = z^2$$\n[^3]: See\n\n    $$a + b$$\n\n    after.\n"
            + (4...9).map { "[^\($0)]: Plain \($0).\n" }.joined() + "[^10]: Wide:\n\n    $$\n    \(wide)\n    $$\n"
        let theme = MarkdownTheme.cached(for: .light)
        let blocks = PrintPreparation.printable(MarkdownBlockParser(theme: theme, fontScale: 1).parse(source))
        guard let block = blocks.last, block.isFootnoteList, case .text(let list) = block.content else {
            return XCTFail("no footnote list")
        }
        let column = Self.column
        // The window: the list's shown string laid out in the column.
        let shown = BlockTextConverter.makeMathString(from: list, theme: theme, fontScale: 1, math: .swiftMath)
        let storage = NSTextStorage(attributedString: shown)
        let manager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: column, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var window: [(minX: CGFloat, maxX: CGFloat, hang: CGFloat, latex: String, natural: Bool)] = []
        let formulaSize = BlockTextConverter.displayFormulaSize(textSize: 12, fontScale: 1)
        let ink = NSColor(theme.secondaryTextColor), page = MathGround.page(theme)
        shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
            guard value is DisplayMathAttachment else { return }
            let glyphs = manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            let box = manager.boundingRect(forGlyphRange: glyphs, in: container)
            let style = shown.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
            let latex = shown.attribute(.qmdDisplayMathSource, at: range.location, effectiveRange: nil) as? String ?? ""
            let natural = MathFormula.displayBox(latex, fontSize: formulaSize, textColor: ink, background: page,
                                                 columnWidth: 10_000)?.width ?? 0
            window.append((box.minX, box.maxX, style?.headIndent ?? 0, latex, abs(box.width - natural) < 0.01))
        }
        XCTAssertEqual(window.count, 3, "three display formulas")
        // Paper: drawn as `PrintableTextWithFormulas` draws it, each formula
        // a red box of the palette's size, centred in the width it is handed.
        let palette = ExportOptions.standard(fonts: .system).palette
        var handed: [CGFloat] = [], textWidths: [CGFloat] = []
        let view = PrintedFormulaTextBlock(attributed: list, column: column) { text, width in
            textWidths.append(width)
            return Text(MarkdownRenderer.printedLines(text))
        } formula: { formula, width in
            handed.append(width)
            let box = palette.displayFormula(formula.latex, fontSize: formula.fontSize, column: width)?.box ?? .zero
            return Rectangle().fill(Color(red: 1, green: 0, blue: 0))
                .frame(width: box.width, height: max(4, box.height))
                .frame(width: width)
                .padding(.vertical, 6)
        }
        let image = try autoreleasepool {
            try Self.image(view.frame(width: column, alignment: .leading).background(Color.white)
                .fixedSize(horizontal: false, vertical: true))
        }
        let paper = Self.redBoxes(image)
        XCTAssertEqual(paper.count, window.count, "every formula printed")
        for (index, (printed, drawn)) in zip(paper, window).enumerated() {
            XCTAssertGreaterThan(drawn.hang, 10, "formula \(index): its line hangs in the window")
            XCTAssertEqual((printed.minX + printed.maxX) / 2, (drawn.minX + drawn.maxX) / 2, accuracy: 0.5,
                           "formula \(index): centred where the window centres it")
            XCTAssertEqual((drawn.minX + drawn.maxX) / 2, (drawn.hang + column) / 2, accuracy: 0.5,
                           "formula \(index): the window's centre is the hanging column's")
            if drawn.natural {
                XCTAssertEqual(printed.maxX - printed.minX, drawn.maxX - drawn.minX, accuracy: 1,
                               "formula \(index): as wide as the window's")
            } else {
                // Fitted to the hanging column, without the window's room for the ↩.
                let inColumn = try XCTUnwrap(MathFormula.displayBox(drawn.latex, fontSize: formulaSize, textColor: ink,
                                                                    background: page,
                                                                    columnWidth: floor(column - drawn.hang)))
                XCTAssertEqual(printed.maxX - printed.minX, inColumn.width, accuracy: 1,
                               "formula \(index): as the window's rule draws it in the hanging column")
                XCTAssertGreaterThan(printed.maxX - printed.minX, drawn.maxX - drawn.minX + 10,
                                     "formula \(index): wider than in the window, by its room for the ↩")
            }
        }
        XCTAssertEqual(window.map(\.natural), [true, true, false], "the wide one is scaled in the window")
        let hang = try XCTUnwrap(window.first?.hang)
        XCTAssertGreaterThanOrEqual(handed.count, 3, "every formula built (SwiftUI may build a piece twice)")
        for width in handed {
            XCTAssertEqual(width, column - hang, accuracy: 0.01, "a formula is handed the hanging column")
        }
        XCTAssertGreaterThanOrEqual(textWidths.filter { abs($0 - (column - hang)) < 0.01 }.count, 10,
                                    "every note's text hangs")
        XCTAssertTrue(textWidths.allSatisfy { abs($0 - column) < 0.01 || abs($0 - (column - hang)) < 0.01 },
                      "text in the column or the hanging column: \(textWidths)")
    }

    /// The red boxes of `image` (pure red, `testANotesDisplayFormulaPrintsInItsHangingColumn`),
    /// top to bottom: their left and right edges in points.
    static func redBoxes(_ image: CGImage) -> [(minX: CGFloat, maxX: CGFloat)] {
        let width = image.width, height = image.height
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { return [] }
        defer { withExtendedLifetime(context) {} }
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.bindMemory(to: UInt8.self, capacity: width * height * 4)
        func red(_ x: Int, _ y: Int) -> Bool {
            let offset = (y * width + x) * 4
            return pixels[offset] > 200 && pixels[offset + 1] < 60 && pixels[offset + 2] < 60
        }
        var boxes: [(CGFloat, CGFloat)] = []
        var y = 0
        while y < height {
            guard (0..<width).contains(where: { red($0, y) }) else { y += 1; continue }
            var low = width, high = 0
            while y < height, let first = (0..<width).first(where: { red($0, y) }) {
                let last = (0..<width).last(where: { red($0, y) }) ?? first
                low = min(low, first)
                high = max(high, last + 1)
                y += 1
            }
            boxes.append((CGFloat(low) / scale, CGFloat(high) / scale))
        }
        return boxes
    }

    // MARK: - Lists in a printed quote or alert

    /// The width a quote's body is drawn in, on paper and in the window
    /// alike (any width: both sides wrap in the same one).
    static let quoteWidth: CGFloat = 480

    /// The bodies of every quote and alert in `markdown`, a quote under an
    /// item included.
    static func quoteContents(_ markdown: String, theme: MarkdownTheme? = nil) -> [String] {
        parse(markdown, theme: theme).compactMap { block in
            switch block.content {
            case .blockquote(let content, _), .alert(_, let content): return content
            default: return nil
            }
        }
    }

    /// A quote's or an alert's body as `PrintableBlockquoteView.quoteBody`
    /// and `PrintableAlertView` print it: the drawn lines
    /// (`printedQuotedBody`) stacked as print stacks them
    /// (`PrintedText.quoteRuns`), 4 pt apart, a run of text a
    /// `PrintedTextBlock` (`PrintableMath.text` without a formula is
    /// `Text(printedLines(_:))`), a blank line a 12 pt space.
    @MainActor
    static func printedQuote(_ content: String, renderer: MarkdownRenderer, background: Color = .white) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(Array(PrintedText.quoteRuns(renderer.printedQuotedBody(content)).enumerated()),
                    id: \.offset) { _, line in
                switch line {
                case .blank:
                    Text(" ").font(renderer.theme.fonts.swiftUI(size: 12))
                case .text(let text):
                    PrintedTextBlock(attributed: text, column: quoteWidth) { text, _ in
                        Text(MarkdownRenderer.printedLines(text))
                    }
                case .formula:
                    EmptyView()
                case .code(let code, let indent, _):
                    PrintedQuotedCodeBlock(code: code, indent: indent, options: .standard())
                case .heading(let text, _):
                    PrintedTextBlock(attributed: text, column: quoteWidth) { text, _ in
                        Text(MarkdownRenderer.printedLines(text))
                    }
                    .padding(.top, BlockLayout.QuotedHeading.printedPadding(of: text).top)
                    .padding(.bottom, BlockLayout.QuotedHeading.printedPadding(of: text).bottom)
                case .table(let headers, let rows, let alignments, let style, let indent):
                    PrintedQuotedTable(headers: headers, rows: rows, alignments: alignments, style: style, indent: indent,
                                       column: quoteWidth, options: .standard())
                }
            }
        }
        .foregroundColor(.black)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background)
        .frame(width: quoteWidth)
        .fixedSize(horizontal: false, vertical: true)
    }

    /// The same body as the window lays it out and draws it: the shown
    /// string (`renderQuotedBody`), paragraph styles and all, on the
    /// measurer's TextKit 1 stack, `quoteWidth` wide — its ink and, per ink
    /// line, where its text starts (`textStart`'s split: the line's
    /// paragraph's `headIndent`).
    static func windowQuote(_ content: String,
                            renderer: MarkdownRenderer) throws -> (ink: [InkLine], heads: [CGFloat]) {
        try autoreleasepool {
            let storage = NSTextStorage(attributedString: try NSAttributedString(renderer.renderQuotedBody(content),
                                                                                 including: \.appKit))
            let layoutManager = NSLayoutManager()
            layoutManager.delegate = TaskBoxLine.rule
            let container = NSTextContainer(size: NSSize(width: quoteWidth, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            let height = ceil(layoutManager.usedRect(for: container).height)
            let width = Int(quoteWidth * scale), pixelHeight = Int(height * scale)
            let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
            let context = try XCTUnwrap(CGContext(data: nil, width: width, height: pixelHeight, bitsPerComponent: 8,
                                                  bytesPerRow: 0, space: space,
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(NSColor.white.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: pixelHeight))
            context.translateBy(x: 0, y: CGFloat(pixelHeight))
            context.scaleBy(x: scale, y: -scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
            layoutManager.drawGlyphs(forGlyphRange: layoutManager.glyphRange(for: container), at: .zero)
            NSGraphicsContext.restoreGraphicsState()
            return withExtendedLifetime(storage) {
                (inkLines(context.makeImage()!, background: .white),
                 lines(layoutManager, container, storage).map(\.head))
            }
        }
    }

    @MainActor
    static func printedQuoteInk(_ content: String, renderer: MarkdownRenderer) throws -> [InkLine] {
        try autoreleasepool { inkLines(try image(printedQuote(content, renderer: renderer)), background: .white) }
    }

    /// A printed quote's height, in points, and how many lines it draws.
    @MainActor
    static func printedQuoteHeight(_ markdown: String, renderer: MarkdownRenderer) throws -> (lines: Int, height: CGFloat) {
        let content = try XCTUnwrap(quoteContents(markdown).first, markdown)
        return try autoreleasepool {
            let picture = try image(printedQuote(content, renderer: renderer))
            return (inkLines(picture, background: .white).count, CGFloat(picture.height) / scale)
        }
    }

    static let quoteFixture = """
    > nnn paragraph<br>nnn after the tag
    > - nnn bullet \(words)
    > - [ ] nnn task open
    > - [x] nnn task done
    >   - nnn nested \(words)
    >     - nnn third
    > - nnn hard\u{20}\u{20}
    >   nnn after the break
    > - nnn<br>nnn after the tag

    > 1. nnn
    > 2. nnn \(words)
    > 3. nnn
    > 4. nnn
    > 5. nnn
    > 6. nnn
    > 7. nnn
    > 8. nnn
    > 9. nnn
    > 10. nnn \(words)
    > 11. nnn
    > 12. nnn

    > - nnn loose
    >
    >   nnn a later paragraph \(words)
    > - nnn after

    > [!IMPORTANT]
    > nnn before you upload<br>nnn check twice
    > - [x] nnn alert task done
    > - [ ] nnn alert task open \(words)

    - nnn an item

      > - nnn quoted list under an item
      > - nnn second quoted item
    """

    /// A list in a printed quote or alert has the window's columns — the
    /// marker, the text, the nested levels, the ordered numbers' hang, an
    /// item's wrapped lines and the lines after its breaks, an item's later
    /// paragraph — line by line as the window lays out the quote's shown
    /// string; in a quote, an alert and a quote under an item.
    @MainActor
    func testAListInAPrintedQuoteStandsWhereTheWindowDrawsIt() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        let bodies = Self.quoteContents(Self.quoteFixture)
        XCTAssertEqual(bodies.count, 5)
        for (number, content) in bodies.enumerated() {
            let paper = try Self.printedQuoteInk(content, renderer: renderer)
            let (window, heads) = try Self.windowQuote(content, renderer: renderer)
            XCTAssertEqual(paper.count, window.count, "quote \(number): as many lines as the window")
            XCTAssertEqual(heads.count, window.count, "quote \(number): one text x per ink line")
            for (index, ((printed, drawn), head)) in zip(zip(paper, window), heads).enumerated() {
                XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                               "quote \(number) line \(index): where it starts")
                XCTAssertEqual(Self.textStart(printed, head: head) ?? -1, Self.textStart(drawn, head: head) ?? -2,
                               accuracy: 0.5, "quote \(number) line \(index): where its text starts")
            }
        }
    }

    /// The lines of a list in a printed quote or alert are as far apart as
    /// the wrapped lines of its text: one line height each, no stack gap —
    /// bullets, tasks, nested and ordered items, an item's hard break, a
    /// list right under a paragraph line (in the window `> para⏎> - a` is as
    /// tall as `> para\⏎> b`, `QuoteListTests`). A blank `>` line still
    /// gives the list the quote's paragraph gap, exactly as between two
    /// paragraphs.
    @MainActor
    func testAPrintedQuotesListHasItsTextsLinePitch() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        let paragraph = try Self.printedQuoteHeight("> nnn \(Self.words) \(Self.words)", renderer: renderer)
        XCTAssertGreaterThanOrEqual(paragraph.lines, 3, "the paragraph wraps")
        let pitch = paragraph.height / CGFloat(paragraph.lines)
        for markdown in ["> - nnn\n> - nnn\n> - nnn",
                         "> - [ ] nnn\n> - [x] nnn\n>   - nnn\n>     - nnn",
                         "> 1. nnn\n> 2. nnn\n> 3. nnn",
                         "> - nnn hard\u{20}\u{20}\n>   nnn after\n> - nnn<br>nnn",
                         "> nnn para\n> - nnn\n> - nnn",
                         "> - nnn \(Self.words)\n> - nnn",
                         "> [!NOTE]\n> nnn\n> - [ ] nnn\n> - nnn"] {
            let list = try Self.printedQuoteHeight(markdown, renderer: renderer)
            XCTAssertEqual(list.height, CGFloat(list.lines) * pitch, accuracy: 0.26,
                           "\(markdown.debugDescription): \(list.lines) lines")
        }
        let spacedList = try Self.printedQuoteHeight("> nnn\n>\n> - nnn", renderer: renderer)
        let twoParagraphs = try Self.printedQuoteHeight("> nnn\n>\n> nnn", renderer: renderer)
        XCTAssertEqual(spacedList.height, twoParagraphs.height, accuracy: 0.01, "a blank line: the paragraph gap")
    }

    /// A quote or an alert without a list line AND without a hard break —
    /// every text line its own paragraph — prints exactly as before:
    /// nothing joined (`quoteRuns` hands back its lines) and every line one
    /// `Text` of its own string in the body's width, as in the old print — `<br>`,
    /// blank lines, a setext-looking line, a formula, every such quote and
    /// alert of the README and the CHANGELOG (not by pixels:
    /// `testProsePrintsAsBefore`). The lines a hard break separates are one
    /// run since 1.17 (`testAQuotesHardBreakLinesHaveItsTextsLinePitch`);
    /// since 1.17 the break is the `<br>` atom inside its line, so such a
    /// quote has no two text lines in a row: it is checked here with the
    /// others and prints as a `<br>` quote does. One with a list line joins
    /// its list's lines and the text lines next to them.
    @MainActor
    func testAQuoteWithoutAListOrAHardBreakPrintsAsBefore() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let documents = [try String(contentsOf: root.deletingLastPathComponent().appendingPathComponent("README.md"),
                                    encoding: .utf8),
                         try String(contentsOf: root.appendingPathComponent("CHANGELOG.md"), encoding: .utf8),
                         "> nnn \(Self.words)\n\n> nnn hard\u{20}\u{20}\n> nnn\n>\n> nnn<br>nnn\n\n> Title  \n> ===\n\n"
                            + "> [!NOTE]\n> nnn\n>\n> nnn\n\n> a\\\u{20}\n> b\n\n> nnn $x^2$ nnn `code`\n\n"
                            + "> > nnn nested\n\n> nnn\n>\n> $$x$$\n>\n> nnn\n\n> [!WARNING]\n> nnn<br>nnn\n> nnn\n\n"
                            + "> nnn first\n>\n> nnn second\n>\n> nnn third"]
        var quotes = 0, hardBreaks = 0
        for document in documents {
            for content in Self.quoteContents(document) {
                let lines = renderer.printedQuotedBody(content)
                let hangs = lines.contains { line in
                    if case .text(let text) = line { return PrintedText.pieces(of: text) != nil }
                    return false
                }
                guard !hangs else { continue }
                let adjacent = zip(lines, lines.dropFirst()).contains { pair in
                    if case .text = pair.0, case .text = pair.1 { return true }
                    return false
                }
                guard !adjacent else {
                    hardBreaks += 1
                    XCTAssertLessThan(PrintedText.quoteRuns(lines).count, lines.count,
                                      "a hard break's lines joined: \(content.prefix(24).debugDescription)")
                    continue
                }
                quotes += 1
                XCTAssertEqual(PrintedText.quoteRuns(lines), lines, content.prefix(24).debugDescription)
                for case .text(let line) in lines {
                    let built = Self.textsBuilt(line, column: Self.quoteWidth)
                    XCTAssertFalse(built.isEmpty)
                    for (text, width) in built {
                        XCTAssertEqual(text, line, content.prefix(24).debugDescription)
                        XCTAssertEqual(width, Self.quoteWidth)
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(quotes, 9, "the fixtures' quotes and alerts")
        XCTAssertEqual(hardBreaks, 0, "a hard break is inside its line (T5p): no two text lines in a row")
        let mixed = renderer.printedQuotedBody(try XCTUnwrap(Self.quoteContents(
            "> nnn first\n>\n> nnn para\n> - nnn a\n> - nnn b\n> nnn\n>\n> nnn last").first))
        XCTAssertEqual(PrintedText.quoteRuns(mixed).map { line -> String in
            if case .text(let text) = line { return String(text.characters) }
            return "|"
        }, ["nnn first", "|", "nnn para\n• nnn a\n• nnn b nnn", "|", "nnn last"])
    }

    /// A quote's or an alert's lines that a hard break separates (two
    /// trailing spaces, a backslash) are one line height
    /// apart on paper, as in the window, which draws the body as one string
    /// — not print's 4 pt stack gap further down (every shown line was a
    /// `Text` of its own). They are one run (`quoteRuns`: every run of
    /// consecutive text lines; since 1.17 the break is the `<br>` atom inside
    /// its line, so the run is that one line), and the break still starts a
    /// line of its own on paper; a blank line still gives the paragraph gap.
    @MainActor
    func testAQuotesHardBreakLinesHaveItsTextsLinePitch() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        let paragraph = try Self.printedQuoteHeight("> nnn \(Self.words) \(Self.words)", renderer: renderer)
        XCTAssertGreaterThanOrEqual(paragraph.lines, 3, "the paragraph wraps")
        let pitch = paragraph.height / CGFloat(paragraph.lines)
        for markdown in ["> nnn hard\u{20}\u{20}\n> nnn after", "> nnn a\\\n> nnn b\\\n> nnn c",
                         "> nnn \(Self.words)\u{20}\u{20}\n> nnn after a wrapped line", "> nnn<br>nnn\u{20}\u{20}\n> nnn",
                         "> [!NOTE]\n> nnn\u{20}\u{20}\n> nnn"] {
            let lines = renderer.printedQuotedBody(try XCTUnwrap(Self.quoteContents(markdown).first))
            XCTAssertEqual(PrintedText.quoteRuns(lines).count, 1, "\(markdown.debugDescription): one run")
            let quote = try Self.printedQuoteHeight(markdown, renderer: renderer)
            XCTAssertGreaterThanOrEqual(quote.lines, 2, "\(markdown.debugDescription): a hard break, a new line")
            XCTAssertEqual(quote.height, CGFloat(quote.lines) * pitch, accuracy: 0.26,
                           "\(markdown.debugDescription): \(quote.lines) lines")
        }
        // Two breaks, three lines: a lost second break would still pass the
        // checks above.
        XCTAssertEqual(try Self.printedQuoteHeight("> nnn a\\\n> nnn b\\\n> nnn c", renderer: renderer).lines, 3)
        // A blank line between: the paragraph gap, as between two paragraphs.
        let spaced = "> nnn\u{20}\u{20}\n> nnn\n>\n> nnn"
        XCTAssertEqual(PrintedText.quoteRuns(renderer.printedQuotedBody(try XCTUnwrap(Self.quoteContents(spaced).first)))
            .count, 3, "a run, the blank line, a line")
        let twoParagraphs = try Self.printedQuoteHeight("> nnn\n>\n> nnn", renderer: renderer)
        XCTAssertEqual(try Self.printedQuoteHeight(spaced, renderer: renderer).height, twoParagraphs.height + pitch,
                       accuracy: 0.26, "one line more than two paragraphs")
    }

    /// The quote's text line RIGHT AFTER a list line joins the list's run,
    /// as the one right before it does: the window draws the body as one
    /// string, so that line stands one line height under the list's last
    /// line, not print's 4 pt stack gap further down. Such a line is one
    /// that ends the list without a blank line and does not hang: a `***`
    /// line. A `#` line there is a heading since 1.17, a run of its own
    /// (`HeadingsInQuotesTests.testPrintDrawsAQuotedHeadingAsARunOfItsOwn`).
    @MainActor
    func testTheLineRightAfterAQuotesListJoinsItsRun() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        let paragraph = try Self.printedQuoteHeight("> nnn \(Self.words) \(Self.words)", renderer: renderer)
        let pitch = paragraph.height / CGFloat(paragraph.lines)
        for markdown in ["> 1. nnn a\n> ***"] {
            let lines = renderer.printedQuotedBody(try XCTUnwrap(Self.quoteContents(markdown).first))
            guard lines.count == 2, case .text(let item) = lines[0], case .text(let after) = lines[1] else {
                return XCTFail("\(markdown.debugDescription): an item line and a line of quote text, \(lines.count)")
            }
            XCTAssertNotNil(PrintedText.pieces(of: item), "\(markdown.debugDescription): the item hangs")
            XCTAssertNil(PrintedText.pieces(of: after), "\(markdown.debugDescription): the line after it does not")
            XCTAssertEqual(PrintedText.quoteRuns(lines), [.text(item + AttributedString("\n") + after)],
                           "\(markdown.debugDescription): the item and the line after it, one run")
            // By height: two line heights, as two wrapped lines of the
            // quote's text.
            let pair = try Self.printedQuoteHeight(markdown, renderer: renderer)
            XCTAssertEqual(pair.lines, 2, markdown.debugDescription)
            XCTAssertEqual(pair.height, 2 * pitch, accuracy: 0.26,
                           "\(markdown.debugDescription): no stack gap after the list's last line")
        }
    }

    /// The rhythm reads a quote printed as the window draws it (a themed
    /// export) by the lines print DRAWS: its first and its last drawn line
    /// (`printedQuotedBody`; a list line with its marker and its hang,
    /// measured with its paragraph style, `PrintedText.measured`), in the
    /// body's printed width — not the source line rendered flush left.
    /// Where the hang decides what the first or the last line holds (漢, in
    /// a taller fallback font, moved to the next line by the narrower text,
    /// or a word pushed onto a last line of its own), the two differ: found
    /// among items of 1…60 words, at the margin and under an item.
    func testTheRhythmReadsAPrintedQuotesListAsPrintDrawsIt() throws {
        let renderer = MarkdownRenderer(colorScheme: .light)
        typealias Quote = BlockLayout.Quote
        func edges(_ block: MarkdownBlock, drawn: Bool) throws -> BlockLayout.Spacing.Edges {
            guard case .blockquote(let content, let level) = block.content else {
                throw XCTSkip("not a quote: \(block.id)")
            }
            let indent = MarkdownRenderer.printedListIndent(block.listIndent)
            let width = Self.column - indent - Quote.printedLeadingInset(printedListIndent: indent)
                - CGFloat(level) * (Quote.barWidth + Quote.barGap)
            func flush(_ text: AttributedString) throws -> NSAttributedString {
                let ns = NSMutableAttributedString(attributedString: try NSAttributedString(text, including: \.appKit))
                ns.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: ns.length))
                return ns
            }
            var lines: [NSAttributedString?]
            if drawn {
                lines = renderer.printedQuotedBody(content).map {
                    if case .text(let text) = $0 { return PrintedText.measured(text) }
                    return nil
                }
            } else {
                lines = try MarkdownRenderer.quotedBodyLines(content, definitions: .none).map {
                    if case .text(let text) = $0 { return try flush(renderer.renderInline(text)) }
                    return nil
                }
            }
            let first = lines.first.flatMap { $0 }.map { BlockHeightMeasurer.textInk(text: $0, width: width) }
            let last = lines.last.flatMap { $0 }.map { BlockHeightMeasurer.textInk(text: $0, width: width) }
            let pad = Quote.verticalPadding
            return BlockLayout.Spacing.Edges(inkAbove: pad + (first.map { $0.firstBaseline - $0.firstCapHeight } ?? 0),
                                             inkBelow: pad + (last.map { $0.height - $0.lastBaseline } ?? 0),
                                             boxAbove: pad, boxBelow: pad)
        }
        func row(_ block: MarkdownBlock) -> BlockLayout.Spacing.Edges {
            PrintRhythm.row(for: block, renderer: renderer, width: Self.column, quoteBox: false).edges
        }
        // A quote without a list line: the drawn lines are the source's.
        for markdown in ["> nnn \(Self.words)", "> nnn hard\u{20}\u{20}\n> nnn\n>\n> nnn<br>nnn", "> Title  \n> ==="] {
            let block = try XCTUnwrap(Self.parse(markdown).first)
            XCTAssertEqual(row(block), try edges(block, drawn: false), markdown.debugDescription)
            XCTAssertEqual(row(block), try edges(block, drawn: true), markdown.debugDescription)
        }
        var decided = 0
        for count in 1...60 {
            let words = Array(repeating: "nnnn", count: count).joined(separator: " ")
            for markdown in ["> - \(words) 漢 \(Self.words)", "> 1. \(words) 漢 nnnn", "> - [ ] nnnn\n> - \(words) 漢 nnnn",
                             "- nnnn\n\n  > - \(words) 漢 nnnn"] {
                let block = try XCTUnwrap(Self.parse(markdown).first { block in
                    if case .blockquote = block.content { return true }
                    return false
                })
                let drawn = try edges(block, drawn: true)
                if drawn != (try edges(block, drawn: false)) { decided += 1 }
                XCTAssertEqual(row(block), drawn, "\(count) words: \(markdown.prefix(16))")
            }
        }
        XCTAssertGreaterThan(decided, 0, "some quote's first or last line differs with the hang")
    }

    // MARK: - The print views' wiring

    /// MarkdownExport.swift is not compiled here (by design, see
    /// `ExportOptionsTests`), so its call sites are read: every printed
    /// text goes through what this class pins. A text block: ONE
    /// `PrintedTextBlock` in the column its item leaves, each piece's
    /// formulas fitted to the width it is drawn in. A quote's and an
    /// alert's body: the runs of its drawn lines (`quoteRuns` of
    /// `printedQuotedBody`), each run a `PrintedTextBlock` in the body's
    /// width. Nothing else draws those strings: no other `PrintedTextBlock`,
    /// no body iterated unjoined. (Each pattern checked by breaking the call
    /// site on purpose.)
    @MainActor
    func testThePrintViewsDrawTheirTextThroughPrintedText() throws {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let code = ExportOptionsTests.code(try String(contentsOf: app.appendingPathComponent("MarkdownExport.swift"),
                                                      encoding: .utf8).components(separatedBy: "\n"))
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: code, range: NSRange(code.startIndex..., in: code)) ?? -1
        }
        XCTAssertEqual(count(#"PrintedTextBlock\("#), 6,
                       "a text block, a quote's body and its headings, an alert's body and its headings, an item's heading row")
        XCTAssertEqual(count(#"case \.heading\(let text, let level\):\s*(//.*\s*)*PrintedTextBlock\(attributed: text,\s*column: (maxWidth|PrintableQuotedFormula\.bodyWidth\(level: 0, listIndent: listIndent\))\)\s*\{\s*PrintableMath\.text\(from: \$0, palette: palette, fontSize: renderer\.headerFontSize\(level: level\),\s*maxWidth: \$1(, ground: ground)?\)\s*\}"#),
                       2, "a quote's and an alert's heading (1.17): in the body's width, at the heading's size")
        XCTAssertEqual(count(#"if block\.itemHeading != nil \{\s*(//.*\s*)*PrintedTextBlock\(attributed: renderer\.renderHeading\(title, level: level, row: block\.itemHeading\),\s*column: PrintableMath\.columnWidth - listIndent\) \{\s*PrintableMath\.text\(from: \$0, palette: palette, fontSize: renderer\.headerFontSize\(level: level\),\s*maxWidth: \$1, column: \$1\)\s*\}"#),
                       1, "an item's heading row: hanging in the column its item leaves, at the heading's size, broken there")
        XCTAssertEqual(count(#"PrintedTextBlock\(attributed: attributedString, column: PrintableMath\.columnWidth - listIndent\)\s*\{\s*PrintableMath\.text\(from: \$0, palette: palette, maxWidth: \$1, column: \$1\)\s*\}"#),
                       1, "a text block: in the column its item leaves, each piece at its own width, broken there")
        XCTAssertEqual(count(#"ForEach\(Array\(PrintedText\.quoteRuns\(renderer\.printedQuotedBody\(content\)\)\.enumerated\(\)\)"#),
                       2, "a quote's and an alert's body: the runs of its drawn lines")
        XCTAssertEqual(count(#"printedQuotedBody\("#), 2, "no body drawn line by line, unjoined")
        XCTAssertEqual(count(#"case \.text\(let text\):\s*PrintedTextBlock\(attributed: text,\s*column: (maxWidth|PrintableQuotedFormula\.bodyWidth\(level: 0, listIndent: listIndent\))\)\s*\{\s*PrintableMath\.text\(from: \$0, palette: palette, maxWidth: \$1(, ground: ground)?, column: \$1\)\s*\}"#),
                       2, "each run in the body's width, its formulas at the width it is drawn in, broken there")
        // The footnote list with display formulas: its text hangs, each
        // formula in its line's column (`PrintedFormulaTextBlock`).
        XCTAssertEqual(count(#"else if BlockTextConverter\.containsDisplayMath\(attributedString\) \{\s*PrintableTextWithFormulas\(attributed: attributedString, palette: palette,\s*column: PrintableMath\.columnWidth - listIndent\)"#),
                       1, "a text block with display formulas, in the column its item leaves")
        XCTAssertEqual(count(#"PrintedFormulaTextBlock\(attributed: attributed, column: column\) \{\s*PrintableMath\.text\(from: \$0, palette: palette, maxWidth: \$1, column: \$1\)\s*\} formula: \{ formula, width in\s*PrintableMathBlockView\(latex: formula\.latex, palette: palette, column: width, fontSize: formula\.fontSize,"#),
                       1, "its text hanging, each formula sized and centred in the width it is handed")
        XCTAssertEqual(count(#"printedPieces\("#), 0, "no piece drawn past PrintedFormulaTextBlock")
    }
}

/// The cost of a list's string (cost bisect 2026-11-29: lists measured 6 %
/// more after the print-lists change): print's count of a hanging paragraph's prefix
/// (`HangingPrefixLengthAttribute`) lies on the whole paragraph, the range
/// its style covers, so it adds no run — every conversion and scan of the
/// string walks its runs, and a mark on the prefix alone gave every plain
/// item one more. A work counter (runs), never the clock (constraint 28).
final class HangingPrefixRunTests: XCTestCase {
    private let theme = MarkdownTheme.cached(for: .light)

    func testThePrintCountAddsNoRun() {
        let markdown = """
        - plain item
        - item with **bold**, `code` and a [link](https://example.com)
          - nested item
            - deeper item
        1. numbered
        2. numbered *two*
        10. ten
        - [ ] a task
        - [x] a done task

        - item

          a later paragraph of the item

          ---

        Term
        : a definition

        Text with a note.[^1] And another.[^2]

        [^1]: The note.
        [^2]: A second note, with *emphasis*.
        """
        var counted = 0
        for block in MarkdownBlockParser(theme: theme).parse(markdown) {
            guard case .text(let attributed) = block.content else { continue }
            guard attributed.runs[HangingPrefixLengthAttribute.self].contains(where: { $0.0 != nil }) else { continue }
            counted += 1
            var stripped = attributed
            stripped[stripped.startIndex..<stripped.endIndex][HangingPrefixLengthAttribute.self] = nil
            XCTAssertEqual(attributed.runs.count, stripped.runs.count,
                           "the count adds no run: \(String(attributed.characters.prefix(24)))")
        }
        XCTAssertGreaterThanOrEqual(counted, 3, "lists, the definition and the footnote list carry the count")
    }

    /// Print still finds the prefix by the count: a plain item's markers in
    /// the marker column, its text at the hang.
    func testPrintFindsThePrefixByTheCount() throws {
        let blocks = MarkdownBlockParser(theme: theme).parse("- plain item\n  - nested item")
        guard case .text(let attributed)? = blocks.first?.content else { return XCTFail("a text block") }
        let pieces = try XCTUnwrap(PrintedText.pieces(of: attributed))
        var prefixes: [String] = []
        for piece in pieces {
            if case .hanging(let paragraph) = piece {
                prefixes.append(String(paragraph.prefix.characters))
                XCTAssertFalse(String(paragraph.text.characters).hasPrefix(" "), "the text after its markers")
            }
        }
        XCTAssertEqual(prefixes.count, 2, "both items hang")
        XCTAssertTrue(prefixes.allSatisfy { $0.contains("•") }, "each prefix holds its marker: \(prefixes)")
    }

    /// The count's UNIT is Characters — the renderer counts an item's
    /// markers so (`renderItemLine`: `characters.count`), and print reads it
    /// so (`PrintedText.layout`: `characters.index(_:offsetBy:)`). A prefix
    /// holding a character of several scalars (an emoji with a skin tone:
    /// 1 Character, 2 scalars, 4 UTF-16 units) is cut after it and its
    /// space; a count read in scalars or UTF-16 units cuts inside it.
    func testTheCountIsInCharacters() throws {
        let prefix = "\u{1F44D}\u{1F3FD} "
        XCTAssertEqual(prefix.count, 2)
        XCTAssertEqual(prefix.unicodeScalars.count, 3)
        XCTAssertEqual(prefix.utf16.count, 5)
        var paragraph = AttributedString(prefix + "nnn text")
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = 4
        style.headIndent = 40
        paragraph.mergeAttributes(try AttributeContainer([.paragraphStyle: style], including: \.appKit),
                                  mergePolicy: .keepNew)
        paragraph[paragraph.startIndex..<paragraph.endIndex][HangingPrefixLengthAttribute.self] = prefix.count
        let pieces = try XCTUnwrap(PrintedText.pieces(of: paragraph))
        guard case .hanging(let hanging)? = pieces.first else { return XCTFail("it hangs: \(pieces)") }
        XCTAssertEqual(String(hanging.prefix.characters), prefix, "the whole emoji and its space")
        XCTAssertEqual(String(hanging.text.characters), "nnn text")
    }

    /// The renderer's side of the unit: an item whose text starts with a
    /// combining mark (U+0301 after the marker's space: the space and the
    /// mark are ONE Character). The count, taken from the markers alone,
    /// reaches past the mark, as the window lays it out (the mark sits on
    /// the space); print's prefix and text together are the item, nothing
    /// lost or doubled, and the text starts at its first letter. A count in
    /// scalars or UTF-16 units would start the text with a lone mark.
    func testATextThatStartsWithACombiningMark() throws {
        let blocks = MarkdownBlockParser(theme: theme).parse("- \u{0301}x item")
        guard case .text(let attributed)? = blocks.first?.content else { return XCTFail("a text block") }
        let pieces = try XCTUnwrap(PrintedText.pieces(of: attributed), "\(String(attributed.characters).unicodeScalars.map { String($0.value, radix: 16) })")
        guard case .hanging(let hanging)? = pieces.first else { return XCTFail("it hangs: \(pieces)") }
        let prefix = String(hanging.prefix.characters)
        let text = String(hanging.text.characters)
        XCTAssertEqual(text, "x item", "prefix: \(prefix.unicodeScalars.map { String($0.value, radix: 16) })")
        XCTAssertEqual(prefix.unicodeScalars.last, "\u{0301}", "the mark stays on the space, as in the window")
        XCTAssertEqual(prefix + text, String(attributed.characters))
    }
}

// MARK: - Right-to-left items on paper (1.17)

/// A list item in Hebrew or Arabic prints as the window draws it (1.17): a
/// left-to-right paragraph, its marker in the prefix column at the left, its
/// text after the marker — words in the window's order — at the text column
/// an English item's text starts at. `PrintedText.runsRightToLeft` reads the
/// item's explicit direction before its first letter.
final class RightToLeftPrintedItemTests: XCTestCase {

    /// Every word an export of `markdown` prints: its text, page and box.
    @MainActor
    private func exportedWords(_ markdown: String) async throws -> [(text: String, page: Int, box: CGRect)] {
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        let pattern = try NSRegularExpression(pattern: #"\S+"#)
        var words: [(text: String, page: Int, box: CGRect)] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string else { continue }
            for match in pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
                guard let box = page.selection(for: match.range)?.bounds(for: page), box.width > 0 else { continue }
                words.append(((text as NSString).substring(with: match.range), index, box))
            }
        }
        return words
    }

    /// Every printed character but white space: its character and box —
    /// the box of a selection of that one character (`characterBounds(at:)`
    /// places a right-to-left run's characters in their logical order, as
    /// if they ran left to right; a selection's bounds are where they are).
    /// The bidi controls print may add to a `Text` (marks, isolates): none
    /// of them reaches the page's text (copy, search, a screen reader).
    @MainActor
    private func exportedCharacters(_ markdown: String) async throws -> [(character: Character, box: CGRect)] {
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        var characters: [(character: Character, box: CGRect)] = []
        for index in 0..<pdf.pageCount {
            guard let page = pdf.page(at: index), let text = page.string as NSString? else { continue }
            let controls = (page.string ?? "").unicodeScalars.filter {
                [0x200E, 0x200F, 0x061C].contains($0.value) || (0x2066...0x2069).contains($0.value)
                    || (0x202A...0x202E).contains($0.value)
            }
            XCTAssertTrue(controls.isEmpty, "no bidi control in the page's text: \(markdown)")
            for offset in 0..<text.length {
                guard let scalar = Unicode.Scalar(text.character(at: offset)),
                      !CharacterSet.whitespacesAndNewlines.contains(scalar),
                      let box = page.selection(for: NSRange(location: offset, length: 1))?.bounds(for: page),
                      box.width > 0 else { continue }
                characters.append((Character(scalar), box))
            }
        }
        return characters
    }

    /// A bullet, a numbered and a task item whose text starts in Hebrew, one
    /// in Arabic, and a Hebrew and an Arabic footnote: on the printed page the
    /// item's marker is RIGHT of the text (#83) and the note's number left of
    /// it; the text runs right to left — zq01 RIGHT of zq02, the full stop at
    /// the LEFT end of the words. The item's text is as far from the
    /// column's right edge as an English twin's from its left; the note's
    /// starts (its full stop) where the twin's text starts. The lines' starts and ends against the
    /// window's: `PrintedListTests.testARightToLeftItemOrNotePrintsAsTheWindowDrawsIt`.
    @MainActor
    func testARightToLeftItemOrNotePrintsItsMarkerWhereItReadsFrom() async throws {
        let item = { (marker: String, words: String) in "\(marker) \(words)\n" }
        let note = { (_: String, words: String) in "Cited[^1].\n\n[^1]: \(words)\n" }
        let cases: [(document: (String, String) -> String, marker: String, first: String)] = [
            (item, "-", "שלום"), (item, "1.", "שלום"), (item, "- [ ]", "שלום"), (item, "-", "مرحبا"),
            (note, "note", "שלום"), (note, "note", "مرحبا"),
        ]
        for (document, marker, first) in cases {
            let label = "\(marker) \(first)"
            let words = try await exportedWords(document(marker, "\(first) zq01 עולם zq02."))
            let twin = try await exportedWords(document(marker, "hello zq01 world zq02."))
            func box(_ text: String, in words: [(text: String, page: Int, box: CGRect)]) -> CGRect? {
                words.first { $0.text.contains(text) }?.box
            }
            guard let one = box("zq01", in: words), let two = box("zq02", in: words),
                  let twinOne = box("zq01", in: twin), let twinTwo = box("zq02", in: twin) else {
                XCTFail("tags not printed: \(label)"); continue
            }
            XCTAssertGreaterThan(one.minX, two.minX, "right to left: zq01 right of zq02: \(label)")
            XCTAssertLessThan(twinOne.minX, twinTwo.minX, "the English twin left to right: \(label)")
            let isNote = marker == "note"
            // The line's characters: the marker's and the text's; the full
            // stop is the "." furthest from the marker (a number has one too).
            let characters = try await exportedCharacters(document(marker, "\(first) zq01 עולם zq02."))
            let twinCharacters = try await exportedCharacters(document(marker, "hello zq01 world zq02."))
            func line(_ characters: [(character: Character, box: CGRect)], at y: CGFloat, height: CGFloat)
                -> [(character: Character, box: CGRect)] {
                characters.filter { abs($0.box.midY - y) < height / 2 }
            }
            let printed = line(characters, at: one.midY, height: one.height)
            let letters = printed.filter { $0.character.isLetter }
            let stops = printed.filter { $0.character == "." }.sorted { $0.box.minX < $1.box.minX }
            guard let stop = isNote ? stops.last : stops.first,
                  let leftmostLetter = letters.map(\.box.minX).min(), let textEnd = letters.map(\.box.maxX).max() else {
                XCTFail("the line printed: \(label)"); continue
            }
            XCTAssertLessThanOrEqual(stop.box.maxX, leftmostLetter + 0.5, "the full stop at the left end: \(label)")
            let markers = printed.filter {
                !$0.character.isLetter && (isNote ? $0.box.maxX < stop.box.minX - 0.5 : $0.box.minX > textEnd - 0.5)
            }
            XCTAssertFalse(markers.isEmpty, "the marker printed, on the side the line starts: \(label)")
            let twinLine = line(twinCharacters, at: twinOne.midY, height: twinOne.height)
            let twinStart = twinLine.filter { $0.character.isLetter }.map(\.box.minX).min() ?? -1
            // US Letter is 612 pt wide, its margins equal.
            XCTAssertEqual(isNote ? stop.box.minX : 612 - textEnd, twinStart, accuracy: 1, "the text column: \(label)")
        }
    }

    /// The printed characters on the line of `character`'s first box.
    private func line(of character: Character, in characters: [(character: Character, box: CGRect)])
        -> [(character: Character, box: CGRect)] {
        guard let box = characters.first(where: { $0.character == character })?.box else { return [] }
        return characters.filter { abs($0.box.midY - box.midY) < box.height / 2 }
    }

    /// On paper too, every line after a hard break reads in its own
    /// direction (as the window, `RightToLeftListItemTests
    /// .testEveryLineAfterAHardBreakReadsInItsOwnDirection`): a `Text` is
    /// ONE bidi paragraph, so print gives each part between breaks an
    /// isolate of its own direction when they differ
    /// (`PrintedText.directed`). The Hebrew line: its full stop left of
    /// its letters, its first word rightmost; the English line: its full
    /// stop right of its letters, left to right. Items and notes, both
    /// orders. No control character reaches the page's text.
    @MainActor
    func testEveryPrintedLineAfterAHardBreakReadsInItsOwnDirection() async throws {
        let item = { (first: String, second: String) in "- \(first)<br>\(second)\n" }
        let note = { (first: String, second: String) in "Cited[^1].\n\n[^1]: \(first)<br>\(second)\n" }
        for (kind, document) in [("item", item), ("note", note)] {
            for (first, second) in [("שלום עולם.", "hello world."), ("hello world.", "שלום עולם.")] {
                let label = "\(kind) \(first.prefix(5))/\(second.prefix(5))"
                let characters = try await exportedCharacters(document(first, second))
                let hebrew = line(of: "ש", in: characters), english = line(of: "h", in: characters)
                let hebrewLetters = hebrew.filter { $0.character.isLetter }.map(\.box)
                let latinLetters = english.filter { $0.character.isLetter }.map(\.box)
                guard let hebrewLeft = hebrewLetters.map(\.minX).min(), let latinRight = latinLetters.map(\.maxX).max(),
                      let shin = hebrew.first(where: { $0.character == "ש" }), let ayin = hebrew.first(where: { $0.character == "ע" }),
                      let h = english.first(where: { $0.character == "h" }), let w = english.first(where: { $0.character == "w" }),
                      abs(shin.box.midY - h.box.midY) > shin.box.height / 2 else {
                    XCTFail("two printed lines: \(label)"); continue
                }
                let hebrewStops = hebrew.filter { $0.character == "." }.map(\.box)
                XCTAssertFalse(hebrewStops.isEmpty, label)
                XCTAssertTrue(hebrewStops.allSatisfy { $0.maxX <= hebrewLeft + 0.5 }, "Hebrew: the full stop at the left: \(label)")
                XCTAssertGreaterThan(shin.box.minX, ayin.box.minX, "Hebrew: its first word rightmost: \(label)")
                let latinStop = try XCTUnwrap(english.filter { $0.character == "." }.map(\.box).max { $0.minX < $1.minX }, label)
                XCTAssertGreaterThanOrEqual(latinStop.minX, latinRight - 0.5, "English: the full stop at the right: \(label)")
                XCTAssertLessThan(h.box.minX, w.box.minX, "English: left to right: \(label)")
            }
        }
    }

    /// A formula that does not typeset, printed as its source, in Hebrew
    /// text: no "$" printed (else a mark that took the first
    /// run's attributes joined a leading formula's run — "$\foo{x}" with a
    /// stray "$" at the left, the line left to right); the source reads left
    /// to right — its backslash its leftmost glyph — and stands where the
    /// text's reading puts it (`PrintableMath.text`): leading the item or a
    /// line after a hard break, at the right end (print sets an item's
    /// direction itself); between two words, between them; the full stop at
    /// the left end. Items and a paragraph. A paragraph, a quote, a heading
    /// and a table cell of the natural direction LED by the source read
    /// right to left too: the source is neutral for their direction, as a
    /// typeset formula is (on paper the
    /// window's own means: the source a left-to-right
    /// embedding, a right-to-left mark before it where it leads words that
    /// read right to left, `PrintedSourceLeads`) — the source
    /// at the right end, the full stop at the left, as the window's
    /// (`RightToLeftListItemTests
    /// .testAFormulasSourceReadsLeftToRightInRightToLeftText`); led by the
    /// source and an English word, left to right (the words decide). Before,
    /// these read left to right on paper and in the window, as the source's
    /// "f" said. A left-to-right text prints its source as it did.
    @MainActor
    func testAPrintedFormulasSourceReadsLeftToRightInRightToLeftText() async throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let source = "\\foo{x}"
        let cases: [(markdown: String, leads: Bool)] = [
            ("- $\(source)$ שלום עולם.\n", true), ("- שלום $\(source)$ עולם.\n", false),
            ("שלום $\(source)$ עולם.\n", false), ("- hello<br>$\(source)$ שלום עולם.\n", true),
        ]
        for (markdown, leads) in cases {
            let characters = try await exportedCharacters(markdown)
            XCTAssertFalse(characters.contains { $0.character == "$" }, "no $ printed: \(markdown)")
            let printed = line(of: "ש", in: characters)
            let code = printed.filter { $0.character.isASCII && $0.character != "." && !"•".contains($0.character) }
            XCTAssertEqual(code.sorted { $0.box.minX < $1.box.minX }.map(\.character), Array(source),
                           "the source left to right, its backslash leftmost: \(markdown)")
            let first = try XCTUnwrap(printed.first { $0.character == "ש" }?.box, markdown)
            let last = try XCTUnwrap(printed.first { $0.character == "ע" }?.box, markdown)
            let stop = try XCTUnwrap(printed.filter { $0.character == "." }.map(\.box).min { $0.minX < $1.minX }, markdown)
            let codeLeft = code.map(\.box.minX).min() ?? 0, codeRight = code.map(\.box.maxX).max() ?? 0
            let hebrewLeft = printed.filter { !$0.character.isASCII && $0.character.isLetter }.map(\.box.minX).min() ?? 0
            if leads {
                XCTAssertGreaterThan(codeLeft, first.maxX, "leading: the source at the right end: \(markdown)")
            } else {
                XCTAssertGreaterThan(first.minX, codeRight, "the word before it on its right: \(markdown)")
                XCTAssertLessThan(last.maxX, codeLeft, "the word after it on its left: \(markdown)")
            }
            XCTAssertLessThanOrEqual(stop.maxX, hebrewLeft + 0.5, "the full stop at the left end: \(markdown)")
        }
        let naturals: [(markdown: String, rightToLeft: Bool)] = [
            ("$\(source)$ שלום עולם.\n", true), ("> $\(source)$ שלום עולם.\n", true),
            ("# $\(source)$ שלום עולם.\n", true), ("| a |\n|---|\n| $\(source)$ שלום עולם. |\n", true),
            ("$\(source)$ yes שלום עולם.\n", false),
        ]
        for (markdown, rightToLeft) in naturals {
            let characters = try await exportedCharacters(markdown)
            XCTAssertFalse(characters.contains { $0.character == "$" }, "no $ printed: \(markdown)")
            let printed = line(of: "ש", in: characters)
            let code = printed.filter { Set(source).contains($0.character) }
            XCTAssertEqual(code.sorted { $0.box.minX < $1.box.minX }.map(\.character), Array(source),
                           "the source left to right, its backslash leftmost: \(markdown)")
            let hebrew = printed.filter { !$0.character.isASCII && $0.character.isLetter }.map(\.box)
            let stop = try XCTUnwrap(printed.first { $0.character == "." }?.box, markdown)
            let codeLeft = code.map(\.box.minX).min() ?? -1, codeRight = code.map(\.box.maxX).max() ?? .infinity
            let hebrewLeft = hebrew.map(\.minX).min() ?? .infinity, hebrewRight = hebrew.map(\.maxX).max() ?? -1
            if rightToLeft {
                XCTAssertGreaterThan(codeLeft, hebrewRight - 0.5, "the source at the right end: \(markdown)")
                XCTAssertLessThanOrEqual(stop.maxX, hebrewLeft + 0.5, "the full stop at the left end: \(markdown)")
            } else {
                XCTAssertLessThan(codeRight, hebrewLeft, "the words decide: the source at the left end: \(markdown)")
                XCTAssertGreaterThanOrEqual(stop.minX, hebrewRight - 0.5, "the full stop at the right end: \(markdown)")
            }
        }
        let english = try await exportedCharacters("- hello $\(source)$ world.\n")
        let code = english.filter { "\\{}".contains($0.character) || ["f", "x"].contains($0.character) }
        XCTAssertEqual(code.sorted { $0.box.minX < $1.box.minX }.first?.character, "\\", "left to right")
    }

    /// A formula's source beside digits, code and words prints in the
    /// window's order. In the window the source is a left-to-right
    /// embedding: its letters decide nothing (`leadingSourcesAreNeutral`)
    /// but to the text beside it it is a left-to-right edge — Arabic-Indic
    /// digits before it stay left of it. Print printed it as an isolate,
    /// neutral to its neighbours: "- ١٢٣ $\foo{a}$ `שלום` hello" drew
    /// "• ١٢٣ \foo{a} םולש hello" in the window and "• םולש \foo{a} ١٢٣
    /// hello" on paper; "שלום $\foo{a}$ hello." ". \foo{a} hello םולש" and
    /// ". hello \foo{a} םולש". Now the window's own means
    /// on paper (`PrintableMath.printedSource`, `PrintedSourceLeads`). Per
    /// case the parts' order left to right on the source's line — a part's
    /// place the mean of its glyphs' left edges (the window's from the
    /// layout's glyph origin: one glyph's bounding rect in a right-to-left
    /// run is not its own) — window = paper; for an item, a
    /// numbered item and a note led by digits, the window's order
    /// (digits, source, code, word).
    @MainActor
    func testASourceBesideDigitsPrintsInTheWindowsOrder() async throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        typealias Part = (name: String, matches: (Character) -> Bool)
        func of(_ characters: String) -> (Character) -> Bool { { characters.contains($0) } }
        // PDFKit may read Arabic letters as their presentation forms.
        let arabic: (Character) -> Bool = {
            $0.unicodeScalars.contains { (0x0620...0x064A).contains($0.value) || (0xFB50...0xFEFF).contains($0.value) }
        }
        let indic = of("١٢٣"), source: Part = ("source", of("\\")), hello: Part = ("hello", of("h"))
        let leading: [String] = ["digits", "source", "code", "hello"]
        let cases: [(markdown: String, parts: [Part], expected: [String]?)] = [
            ("- ١٢٣ $\\foo{a}$ `שלום` hello", [("digits", indic), source, ("code", of("שלום")), hello], leading),
            ("1. ١٢ $\\foo{a}$ `مرحبا` hello", [("digits", indic), source, ("code", arabic), hello], leading),
            ("Cited[^1].\n\n[^1]: ١٢٣ $\\foo{a}$ `שלום` hello",
             [("digits", indic), source, ("code", of("שלום")), hello], leading),
            ("שלום $\\foo{a}$ hello.", [("hebrew", of("שלום")), source, hello, ("stop", of("."))], nil),
            ("مرحبا $\\foo{a}$ 12 hello", [("arabic", arabic), source, ("digits", of("12")), hello], nil),
            ("hello ١٢٣ $\\foo{a}$ שלום", [hello, ("digits", indic), source, ("hebrew", of("שלום"))], nil),
            ("- שלום $\\foo{a}$ hello.", [("hebrew", of("שלום")), source, hello, ("stop", of("."))], nil),
        ]
        let theme = MarkdownTheme.cached(for: .light)
        for (markdown, parts, expected) in cases {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                       contentWidth: PrintedListTests.column, math: .swiftMath)
            let block = try XCTUnwrap(blocks.last, markdown)
            let string = try XCTUnwrap(measured.converted[block.id], markdown)
            // The parts left to right on the line that holds the source.
            func order(_ lines: [DrawnLine]) -> [String] {
                guard let line = lines.first(where: { $0.contains { source.matches($0.character) } }) else { return [] }
                return parts.compactMap { part -> (String, CGFloat)? in
                    let placed = line.filter { part.matches($0.character) }
                    guard !placed.isEmpty else { return nil }
                    return (part.name, placed.map(\.minX).reduce(0, +) / CGFloat(placed.count))
                }.sorted { $0.1 < $1.1 }.map { $0.0 }
            }
            let window = order(windowLines(string, width: PrintedListTests.column))
            let paper = order(try await paperLines(markdown + "\n"))
            XCTAssertEqual(window.count, parts.count, "every part drawn in the window: \(markdown)")
            XCTAssertEqual(paper, window, "paper in the window's order: \(markdown)")
            if let expected { XCTAssertEqual(window, expected, "the window's order: \(markdown)") }
        }
    }

    /// One drawn line of a text: its characters' boxes, left to right as
    /// laid out (no white space, no control, no formula picture).
    private typealias DrawnLine = [(character: Character, minX: CGFloat, maxX: CGFloat)]

    /// The window's lines of `string` laid out `width` wide (a document text
    /// view's stack, `DrawnLines.laidOut`), top to bottom: each character's
    /// x from the layout — its glyph's origin on the line (`boundingRect`
    /// of one glyph inside a right-to-left run is not where it is drawn) —
    /// a formula's attachment and the layout's marks left out.
    private func windowLines(_ string: NSAttributedString, width: CGFloat) -> [DrawnLine] {
        let view = DrawnLines.laidOut(string, width: width)
        guard let manager = view.layoutManager, let container = view.textContainer else { return [] }
        let text = string.string as NSString
        var placed: [(character: Character, minX: CGFloat, maxX: CGFloat, midY: CGFloat, height: CGFloat)] = []
        for index in 0..<text.length {
            guard let scalar = Unicode.Scalar(text.character(at: index)), Self.isDrawnLetter(scalar) else { continue }
            let glyphs = manager.glyphRange(forCharacterRange: NSRange(location: index, length: 1),
                                            actualCharacterRange: nil)
            guard glyphs.length > 0 else { continue }
            let rect = manager.boundingRect(forGlyphRange: glyphs, in: container)
            guard rect.width > 0 else { continue }
            let fragment = manager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
            let x = manager.location(forGlyphAt: glyphs.location).x + fragment.minX
            placed.append((Character(scalar), x, x + rect.width, rect.midY, rect.height))
        }
        return Self.lines(placed, downward: true)
    }

    /// The printed lines of `markdown` exported to PDF, top to bottom.
    @MainActor
    private func paperLines(_ markdown: String) async throws -> [DrawnLine] {
        let characters = try await exportedCharacters(markdown)
        return Self.lines(characters.compactMap { character, box in
            guard let scalar = character.unicodeScalars.first, Self.isDrawnLetter(scalar) else { return nil }
            return (character, box.minX, box.maxX, box.midY, box.height)
        }, downward: false)
    }

    /// A character that draws a glyph of the text (no space, line end, bidi
    /// control, joiner or attachment).
    private static func isDrawnLetter(_ scalar: Unicode.Scalar) -> Bool {
        !CharacterSet.whitespacesAndNewlines.contains(scalar) && scalar.value != 0xFFFC && scalar.value != 0x2060
            && scalar.value != 0x061C && !(0x200B...0x200F).contains(scalar.value)
            && !(0x2066...0x2069).contains(scalar.value) && !(0x202A...0x202E).contains(scalar.value)
            && !(0x2028...0x2029).contains(scalar.value)
    }

    /// `placed` grouped into lines by their middles, top to bottom
    /// (`downward`: y grows down the page, as in a flipped view), each line
    /// left to right.
    private static func lines(_ placed: [(character: Character, minX: CGFloat, maxX: CGFloat, midY: CGFloat,
                                          height: CGFloat)], downward: Bool) -> [DrawnLine] {
        let sorted = placed.sorted { downward ? $0.midY < $1.midY : $0.midY > $1.midY }
        var result: [(y: CGFloat, height: CGFloat, line: DrawnLine)] = []
        for item in sorted {
            if let last = result.last, abs(item.midY - last.y) < max(last.height, item.height) / 2 {
                result[result.count - 1].line.append((item.character, item.minX, item.maxX))
            } else {
                result.append((item.midY, item.height, [(item.character, item.minX, item.maxX)]))
            }
        }
        return result.map { $0.line.sorted { $0.minX < $1.minX } }
    }

    /// Every line after a hard break draws on paper as the window reads it,
    /// in every text kind: a paragraph, a quote, an alert, a heading, a table
    /// cell, a footnote and a definition (else a
    /// paragraph's, a quote's, an alert's, a heading's and a cell's
    /// "hello<br>שלום עולם." read its second line right to left in the
    /// window and left to right on paper — a `Text` reads one paragraph in
    /// one direction, TextKit each line between hard breaks by its own first
    /// strong letter: `PrintedText.naturalLines`). Per line, top to bottom in
    /// the source's order, the window's and the paper's: where its first
    /// glyph (`anchor`) stands, where the line starts, and on which side of
    /// its letters its full stop is. A line with no strong letter ("123.", a
    /// formula and a full stop, a formula's source) reads left to right as
    /// the window's; a line led by a code span reads by the code's letters
    /// in a paragraph (TextKit's) and past them in an item or a note (the
    /// window's embedding). In a `Text` that holds a link, PDFKit's box of a
    /// Hebrew letter is not that glyph's: there only the side of the full
    /// stop is compared. On paper a note has no ↩: its line's start is not
    /// compared where the window's holds one.
    @MainActor
    func testEveryHardBreakLineOfEveryTextKindPrintsInTheWindowsDirection() async throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let kinds: [(kind: String, make: (String) -> String)] = [
            ("paragraph", { "\($0)\n" }), ("quote", { "> \($0)\n" }), ("alert", { "> [!NOTE]\n> \($0)\n" }),
            ("heading", { "## \($0)\n" }), ("cell", { "| a |\n|---|\n| \($0) |\n" }),
            ("note", { "Text[^1].\n\n[^1]: \($0)\n" }), ("definition", { "Term\n: \($0)\n" }),
        ]
        // Each case: its lines (joined by `<br>`) and each line's first glyph
        // (nil: a line of only a formula, which draws no letter).
        let cases: [[(line: String, anchor: Character?)]] = [
            [("hello", "h"), ("שלום עולם.", "ש")],
            [("hello", "h"), ("$y^2$ שלום עולם.", "ש")],
            [("hello", "h"), ("$\\foo{a}$ שלום עולם.", "\\")],
            [("שלום", "ש"), ("hello", "h"), ("עולם", "ע")],
            [("שלום עולם.", "ש"), ("hello world.", "h"), ("עולם שלום.", "ע")],
            [("שלום עולם.", "ש"), ("$y^2$", nil), ("hello world.", "h")],
            [("שלום עולם.", "ש"), ("$y^2$.", "."), ("hello", "h")],
            [("hello world.", "h"), ("[שלום עולם.](https://e.com)", "ש")],
            [("שלום עולם.", "ש"), ("[hello world.](https://e.com)", "h")],
            [("שלום עולם.", "ש"), ("123.", "1"), ("hello world.", "h")],
            [("hello world.", "h"), ("123.", "1"), ("שלום עולם.", "ש")],
            [("שלום עולם.", "ש"), ("$\\foo{a}$.", "\\")],
            [("hello", "h"), ("`code` שלום עולם.", "c")],
        ]
        let theme = MarkdownTheme.cached(for: .light)
        var compared = 0
        for (kind, make) in kinds {
            for parts in cases {
                let markdown = make(parts.map(\.line).joined(separator: "<br>"))
                let label = "\(kind): \(parts.map(\.line).joined(separator: " | "))"
                let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                           contentWidth: PrintedListTests.column, math: .swiftMath)
                let block = try XCTUnwrap(blocks.last, label)
                var string = try XCTUnwrap(measured.converted[block.id] ?? measured.tables[block.id]?.string, label)
                if block.drawnAlignment == .right {
                    // The heading's view lines its text up (`drawnAlignment`), the measured string does not say it.
                    let style = NSMutableParagraphStyle()
                    style.alignment = .right
                    let lined = NSMutableAttributedString(attributedString: string)
                    lined.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: lined.length))
                    string = lined
                }
                // The lines of the case, in the source's order: for each, the
                // first line after the last one found that holds its anchor;
                // a note's number ("1.") and the window's ↩ are not its text.
                func ours(_ lines: [DrawnLine]) -> [(line: DrawnLine, backLink: Bool)?] {
                    var next = 0
                    return parts.map { part in
                        guard let anchor = part.anchor,
                              let found = lines[next...].firstIndex(where: { $0.contains { $0.character == anchor } })
                        else { return nil }
                        var line = lines[found]
                        if kind == "note", next == 0, let number = line.firstIndex(where: { $0.character == "1" }) {
                            line.remove(at: number)
                            if let stop = line.firstIndex(where: { $0.character == "." }) { line.remove(at: stop) }
                        }
                        next = found + 1
                        let backLink = line.contains { $0.character == "\u{21A9}" }
                        line.removeAll { $0.character == "\u{21A9}" }
                        return (line, backLink)
                    }
                }
                let window = ours(windowLines(string, width: PrintedListTests.column))
                let paper = ours(try await paperLines(markdown))
                let link = markdown.contains("](https:")
                func left(_ lines: [(line: DrawnLine, backLink: Bool)?]) -> CGFloat {
                    lines.compactMap { $0?.line.map(\.minX).min() }.min() ?? 0
                }
                let windowLeft = left(window), paperLeft = left(paper)
                for (index, part) in parts.enumerated() {
                    guard let anchor = part.anchor else { continue }
                    let what = "\(label) line \(index + 1)"
                    guard let (drawn, backLink) = window[index], let (printed, _) = paper[index] else {
                        XCTFail("\(what): in the window \(window[index] != nil), on paper \(paper[index] != nil)")
                        continue
                    }
                    // The full stop's side: right of the letters left to right, left of them right to left.
                    func stopLeft(_ line: DrawnLine) -> Bool? {
                        guard let stop = line.last(where: { $0.character == "." }),
                              let letter = line.first(where: { $0.character.isLetter }) else { return nil }
                        return stop.minX < letter.minX
                    }
                    XCTAssertEqual(stopLeft(printed), stopLeft(drawn), "\(what): the full stop's side")
                    guard !link else { continue }
                    let windowStart = drawn.map(\.minX).min() ?? 0, paperStart = printed.map(\.minX).min() ?? 0
                    if !backLink {
                        XCTAssertEqual(paperStart - paperLeft, windowStart - windowLeft, accuracy: 1,
                                       "\(what): where the line starts")
                    }
                    let windowFirst = drawn.first { $0.character == anchor }?.minX ?? -100
                    let paperFirst = printed.first { $0.character == anchor }?.minX ?? 100
                    XCTAssertEqual(paperFirst - paperStart, windowFirst - windowStart, accuracy: 1,
                                   "\(what): where its first glyph stands")
                    compared += 1
                }
            }
        }
        XCTAssertGreaterThan(compared, 150, "the lines compared")
    }
}

// MARK: - The side a paragraph, a heading and a list stand on (#83)

/// A Hebrew or Arabic paragraph and heading stand at the column's right
/// edge, and so does a list that starts in one, whole: nested items, its
/// later paragraphs and the blocks its items own. A document without such a
/// letter is never read for it. Controls, each made to fail once by hand:
/// - `mayHoldRightToLeft` without the F0 9E bytes →
///   `testEveryRightToLeftLetterIsNoticedInTheSource`;
/// - `mayHoldRightToLeft` always true → `testALeftToRightDocumentIsNeverReadForItsSides`
///   (`findsSides` alone always true reads no line either: each line is
///   asked again before it is read, so that costs a second pass, no more);
/// - `isStated` ignored → `testAParagraphAndAHeadingStandWhereTheyReadFrom`;
/// - each item by its own first letter → `testAListHasOneSide`;
/// - `numberWidening` 0 → `testTheTextsOfANumberedListFromTheRightEdgeShareOneEdge`;
/// - print's `turned` always false → `testAListFromTheRightEdgePrintsAsTheWindowDrawsIt`;
/// - `embedCode` writing nothing → `testCodeInALineFromTheRightEdgeKeepsTheOrderOfItsSigns`;
/// - `codeEmbedded` returning its text → `testCodeInALineFromTheRightEdgePrintsAsTheWindowDrawsIt`;
/// - `drawnAlignment` without the list's side → `testWhatAnItemOfATurnedListHoldsEndsAtTheRightEdge`;
/// - `outerMarker` nil → `testAnotherMarkerStartsAListWithItsOwnSide`;
/// - any embedding read as right to left → `testALinkedFormulaReadsAsItsItemDoes`;
/// - `orItsSide` false → `testAParagraphThatStartsWithAFormulaKeepsItsSide`.
final class RightToLeftSideTests: XCTestCase {

    /// Each drawn paragraph that holds one of `words`: its style.
    private static func styles(_ markdown: String, of words: [String]) throws -> [NSParagraphStyle?] {
        let texts = PrintedListTests.parse(markdown).compactMap { block -> NSAttributedString? in
            guard case .text(let text) = block.content else { return nil }
            return try? NSAttributedString(text, including: \.documentText)
        }
        return try words.map { word in
            let text = try XCTUnwrap(texts.first { $0.string.contains(word) }, "\(word) is drawn")
            let found = (text.string as NSString).range(of: word)
            return text.attribute(.paragraphStyle, at: found.location, effectiveRange: nil) as? NSParagraphStyle
        }
    }

    /// The quick look at the source misses no scalar print or the window
    /// would read as right to left: every one of them, in one string each.
    func testEveryRightToLeftLetterIsNoticedInTheSource() {
        var strong = 0
        for value in UInt32(0)...0x10FFFF {
            guard let scalar = Unicode.Scalar(value), PrintedText.isStrongRightToLeft(scalar) else { continue }
            strong += 1
            XCTAssertTrue(TextDirection.mayHoldRightToLeft("a \(scalar) b"), "U+\(String(value, radix: 16))")
        }
        XCTAssertGreaterThan(strong, 1000, "the scalars asked")
        for plain in ["", "plain ASCII, `code` & more", "zażółć gęślą jaźń", "Привет, мир", "中文文档 日本語 한국어", "café — “x” … 😀 ✅"] {
            XCTAssertFalse(TextDirection.mayHoldRightToLeft(plain), plain)
        }
        XCTAssertTrue(TextDirection.mayHoldRightToLeft("&#1513;"), "a letter written as an entity")
    }

    /// No line of a left-to-right document is read for its side, however
    /// many it has; one Hebrew list reads lines of its own (the control
    /// that the counter counts).
    func testALeftToRightDocumentIsNeverReadForItsSides() {
        #if DEBUG
        func read(_ markdown: String) -> Int {
            let before = TextDirection.linesReadForTesting.count
            _ = PrintedListTests.parse(markdown)
            return TextDirection.linesReadForTesting.count - before
        }
        let part = "# Title\n\nText — “quoted”, zażółć, 中文.\n\n- one\n  - two\n\n    more\n\n1. three\n\n> quote\n\n"
        XCTAssertEqual(read(String(repeating: part, count: 200)), 0)
        XCTAssertGreaterThan(read(part + "- שלום\n"), 0)
        #endif
    }

    /// A paragraph or a heading by its first strong letter; an `align` of
    /// its own, or its container's, wins, `left` too.
    func testAParagraphAndAHeadingStandWhereTheyReadFrom() throws {
        let cases: [(markdown: String, word: String, side: NSTextAlignment?)] = [
            ("שלום world.", "שלום", .right), ("مرحبا world.", "مرحبا", .right), ("123 (שלום)", "שלום", .right),
            ("**שלום** world", "שלום", .right), ("Hello שלום.", "שלום", nil), ("Hello.", "Hello", nil),
            ("<p align=\"left\">שלום</p>", "שלום", nil), ("<p align=\"center\">שלום</p>", "שלום", .center),
            ("<div align=\"left\">\n\nשלום\n\n</div>\n\nעולם", "שלום", nil),
            ("<div align=\"left\">\n\nשלום\n\n</div>\n\nעולם", "עולם", .right),
        ]
        for (markdown, word, side) in cases {
            let style = try Self.styles(markdown, of: [word])[0]
            let found = style?.alignment ?? .natural
            XCTAssertEqual(found == .natural || found == .left ? nil : found, side, markdown)
        }
        let headings: [(markdown: String, side: MarkdownBlock.Alignment)] = [
            ("# שלום", .right), ("## Hello שלום", .natural), ("# Hello", .natural),
            ("<h2 align=\"left\">שלום</h2>", .natural), ("<h2 align=\"center\">שלום</h2>", .center),
            ("<div align=\"left\">\n\n# שלום\n\n</div>", .natural),
        ]
        for (markdown, side) in headings {
            let heading = PrintedListTests.parse(markdown).first {
                if case .heading = $0.content { return true } else { return false }
            }
            XCTAssertEqual(heading?.drawnAlignment, side, markdown)
        }
    }

    /// A list has ONE side, its first strong letter's: English items of a
    /// Hebrew list, nested ones and an item's later paragraph stand on the
    /// right with it; a Hebrew item of an English list stays on the left; a
    /// code span decides nothing. The next list is its own.
    func testAListHasOneSide() throws {
        let cases: [(markdown: String, words: [String], turned: [Bool])] = [
            ("- שלום\n- hello\n  - nested\n\n    later\n\nplain\n\n- after\n", ["שלום", "hello", "nested", "later", "after"],
             [true, true, true, true, false]),
            ("- hello\n- שלום\n", ["hello", "שלום"], [false, false]),
            ("- `code` שלום\n", ["שלום"], [true]), ("- `קוד` hello\n", ["hello"], [false]),
            ("- 123\n- שלום\n", ["123", "שלום"], [true, true]),
            ("1. שלום\n2. hello\n", ["שלום", "hello"], [true, true]),
            ("- [ ] שלום\n- [x] hello\n", ["שלום", "hello"], [true, true]),
        ]
        for (markdown, words, turned) in cases {
            let styles = try Self.styles(markdown, of: words)
            XCTAssertEqual(styles.map { $0?.baseWritingDirection == .rightToLeft }, turned, markdown)
            XCTAssertEqual(styles.map { $0?.alignment == .right }, turned, markdown)
        }
        // A block an item owns takes its indent off the list's side.
        for (first, side) in [("שלום", true), ("hello", false)] {
            let blocks = PrintedListTests.parse("- \(first)\n\n  ```\n  let x = 1\n  ```\n\n  | a | b |\n  |---|---|\n  | 1 | 2 |\n")
            let owned = blocks.filter { $0.listIndent > 0 }
            XCTAssertEqual(owned.count, 2, first)
            XCTAssertTrue(owned.allSatisfy { $0.isInRightToLeftList == side }, first)
        }
    }

    /// A heading or a picture an item owns, and an item's heading row, end
    /// at the list's right edge, window and print alike (`drawnAlignment`).
    func testWhatAnItemOfATurnedListHoldsEndsAtTheRightEdge() {
        for (content, count) in [("- ## Title", 1), ("\n  ## Title", 1), ("\n  ![a](x.png)", 1)] {
            for (first, side) in [("שלום", MarkdownBlock.Alignment.right), ("hello", .natural)] {
                let drawn = PrintedListTests.parse("- \(first)\n\(content)\n").filter {
                    switch $0.content { case .heading, .image: return true; default: return false }
                }
                XCTAssertEqual(drawn.map(\.drawnAlignment), Array(repeating: side, count: count), "\(first) \(content)")
            }
        }
    }

    /// Another marker at the outermost level starts another list, with a
    /// side of its own; a nested list has its list's.
    func testAnotherMarkerStartsAListWithItsOwnSide() throws {
        let cases: [(markdown: String, words: [String], turned: [Bool])] = [
            ("- שלום\n\n1. First\n2. Second", ["שלום", "First", "Second"], [true, false, false]),
            ("- שלום\n* English", ["שלום", "English"], [true, false]),
            ("- hello\n\n1. שלום", ["hello", "שלום"], [false, true]),
            ("- שלום\n  1. nested\n- more", ["שלום", "nested", "more"], [true, true, true]),
        ]
        for (markdown, words, turned) in cases {
            XCTAssertEqual(try Self.styles(markdown, of: words).map { $0?.alignment == .right }, turned, markdown)
        }
    }

    /// A paragraph that starts with a formula stands where it reads from in
    /// both spacings (TextKit reads its style at the formula).
    func testAParagraphThatStartsWithAFormulaKeepsItsSide() throws {
        for spacing in BodySpacing.allCases {
            let theme = MarkdownTheme.exportTheme(for: .light).withSpacing(spacing)
            let math = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 10, height: 10)) },
                                     displayHeight: MathRendering.swiftMath.displayHeight)
            for (markdown, side) in [("$x$ שלום", NSTextAlignment.right), ("<p align=\"center\">$x$ שלום</p>", .center)] {
                guard case .text(let text) = PrintedListTests.parse(markdown, theme: theme)[0].content else { return XCTFail(markdown) }
                let drawn = BlockTextConverter.makeNSAttributedString(from: text, hasInlineMath: true, theme: theme,
                                                                      fontScale: 1, math: math)
                let style = drawn.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                XCTAssertEqual(style?.alignment, side, "\(spacing) \(markdown)")
            }
        }
    }

    /// The code spans of the lines the next tests read: in a paragraph
    /// (alone in the middle, at both ends of the line, with a digit or a
    /// full stop right after it), in items (its text's only word, too) and
    /// wrapped over several lines.
    static let codeLines: [(markdown: String, code: [String])] = [
        ("הפעילו עם `--port 8080` עכשיו.", ["--port 8080"]),
        ("`--8080` פותח את `./run.sh`", ["--8080", "./run.sh"]),
        ("הריצו `./run -v`5 פעמים, ואז `npm -i`.", ["./run -v", "npm -i"]),
        ("- שלום `--port 8080`.\n- `./run.sh`", ["--port 8080", "./run.sh"]),
        ("השתמשו `\(longCode)` עכשיו.", [longCode]),
        ("- שלום `\(longCode) \(longCode)`5 עכשיו.", ["\(longCode) \(longCode)"]),
    ]
    static let longCode = "--one 1 --two 2 --three 3 --four 4 --five 5 --six 6 --seven 7 --eight 8 --nine 9 --ten 10 --last 11"

    /// Code reads left to right inside a line that reads right to left
    /// ("--port 8080" was drawn "port 8080--"): on each line its characters
    /// go from left to right in the string's order; the full stop after it
    /// stays at its left, a digit written right after it joins it (TextKit
    /// has no isolate). The string is the document's and the text as tall as
    /// without it; a left-to-right text is given nothing.
    func testCodeInALineFromTheRightEdgeKeepsTheOrderOfItsSigns() throws {
        for (markdown, codes) in Self.codeLines {
            let block = try XCTUnwrap(PrintedListTests.parse(markdown).first)
            let (layout, container, storage, _) = try PrintedListTests.windowLayout(block)
            let string = storage.string as NSString
            func place(_ index: Int) -> (line: CGFloat, x: CGFloat) {
                let glyph = layout.glyphIndexForCharacter(at: index)
                let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                return (line.minY, line.minX + layout.location(forGlyphAt: glyph).x)
            }
            for code in codes {
                let found = string.range(of: code)
                XCTAssertNotEqual(found.location, NSNotFound, "\(code): the string is the document's")
                let places = (found.location..<NSMaxRange(found))
                    .filter { string.character(at: $0) != 0x20 }.map(place)
                for (one, next) in zip(places, places.dropFirst()) where one.line == next.line {
                    XCTAssertLessThan(one.x, next.x, "\(code) in \(markdown)")
                }
                let after = NSMaxRange(found)
                guard after < string.length, let first = places.first, let last = places.last else { continue }
                if string.character(at: after) == 0x2E { XCTAssertLessThan(place(after).x, first.x, "the full stop: \(markdown)") }
                if string.character(at: after) == 0x35 { XCTAssertGreaterThan(place(after).x, last.x, "the digit: \(markdown)") }
            }
            let height = layout.usedRect(for: container).height
            storage.removeAttribute(.writingDirection, range: NSRange(location: 0, length: storage.length))
            layout.ensureLayout(for: container)
            XCTAssertEqual(layout.usedRect(for: container).height, height, "as tall as without it: \(markdown)")
        }
        // A heading's title, as the view and the measurer draw it; a title
        // or a text that reads left to right is given nothing.
        let renderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
        func spans(_ text: AttributedString) -> [String] {
            text.runs.filter { $0[TextDirectionAttribute.self] == [TextDirectionAttribute.leftToRightEmbedding] }
                .map { String(text.characters[$0.range]) }
        }
        XCTAssertEqual(spans(renderer.renderHeading("כותרת `--port 8080`", level: 2, row: nil)), ["--port 8080"])
        XCTAssertEqual(spans(renderer.renderHeading("Title `--port 8080` שלום", level: 2, row: nil)), [])
        for markdown in ["Use `--port 8080` now.", "Use `--port 8080` שלום.", "- hello\n- שלום `--port 8080`"] {
            guard case .text(let text) = PrintedListTests.parse(markdown)[0].content else { return XCTFail(markdown) }
            XCTAssertEqual(spans(text), [], markdown)
        }
    }

    /// Print orders the signs of code, and what stands right beside it, as
    /// the window does: the same ink on every line.
    @MainActor
    func testCodeInALineFromTheRightEdgePrintsAsTheWindowDrawsIt() throws {
        let palette = PrintPalette.standard(theme: MarkdownTheme.cached(for: .light))
        var compared = 0
        for (markdown, _) in Self.codeLines {
            let block = try XCTUnwrap(PrintPreparation.printable(PrintedListTests.parse(markdown)).first)
            // Print's own text: the plain one draws "port 8080--" here.
            let paper = try PrintedListTests.printedInk(block) { text, width in
                PrintableMath.text(from: text, palette: palette, maxWidth: width, column: width)
            }
            let window = try PrintedListTests.screenInk(block)
            XCTAssertEqual(paper.count, window.count, "as many lines: \(markdown)")
            for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                XCTAssertEqual(printed.count, drawn.count, "line \(index), as many pieces of ink: \(markdown)")
                for (one, other) in zip(printed, drawn) {
                    compared += 1
                    XCTAssertEqual(one.lowerBound, other.lowerBound, accuracy: 0.6, "line \(index): \(markdown)")
                    XCTAssertEqual(one.upperBound, other.upperBound, accuracy: 0.6, "line \(index): \(markdown)")
                }
            }
        }
        XCTAssertGreaterThan(compared, 60, "the pieces compared")
    }

    /// The underline of a linked formula goes by the way its words read: in
    /// an English item of such a list left to right (its embedding is the
    /// left-to-right one), in a Hebrew item of an English list right to left.
    func testALinkedFormulaReadsAsItsItemDoes() throws {
        let palette = PrintPalette.standard(theme: MarkdownTheme.cached(for: .light))
        for (markdown, rightToLeft) in [("- שלום\n- [$x^2$ hello](https://e.com/a) world", false),
                                        ("- hello\n- [$x^2$ שלום](https://e.com/a) עולם", true)] {
            guard case .text(let text) = PrintedListTests.parse(markdown)[0].content else { return XCTFail(markdown) }
            let run = try XCTUnwrap(text.runs.first { $0[InlineFormulaAttribute.self] != nil }, markdown)
            let link = try XCTUnwrap(PrintedFormula.LinkUnderline(run: run, in: text, from: run.range.lowerBound,
                                                                  to: run.range.upperBound, palette: palette), markdown)
            XCTAssertEqual(link.rightToLeft, rightToLeft, markdown)
        }
    }

    /// Print draws a list from the right edge where the window does: as many
    /// lines, each starting and ending at the window's x within 0.5 pt —
    /// wrapped lines, markers, a task box, a nested item, an English item, an
    /// item's later paragraph.
    @MainActor
    func testAListFromTheRightEdgePrintsAsTheWindowDrawsIt() throws {
        let documents = [
            "- \(PrintedListTests.hebrew)\n- [ ] \(PrintedListTests.arabic)\n  - \(PrintedListTests.hebrew)\n- nnn after.",
            "1. שלום\n2. \(PrintedListTests.arabic)\n3. nnn \(PrintedListTests.words)",
            "9. שלום `x`.\n10. nnn שלום.\n\n    \(PrintedListTests.hebrew)",
        ]
        var compared = 0
        for markdown in documents {
            for block in PrintPreparation.printable(PrintedListTests.parse(markdown)) {
                guard case .text(let text) = block.content else { continue }
                for case .hanging(let hanging) in PrintedText.pieces(of: text) ?? [] {
                    XCTAssertTrue(hanging.isRightToLeft, "\(markdown.prefix(12)): from the right edge")
                }
                let paper = try PrintedListTests.printedInk(block)
                let window = try PrintedListTests.screenInk(block)
                XCTAssertEqual(paper.count, window.count, "\(markdown.prefix(12)): as many lines")
                for (index, (printed, drawn)) in zip(paper, window).enumerated() {
                    compared += 1
                    XCTAssertEqual(printed.first?.lowerBound ?? -1, drawn.first?.lowerBound ?? -2, accuracy: 0.5,
                                   "\(markdown.prefix(12)) line \(index): its left end")
                    XCTAssertEqual(printed.last?.upperBound ?? -1, drawn.last?.upperBound ?? -2, accuracy: 0.5,
                                   "\(markdown.prefix(12)) line \(index): its right end")
                    XCTAssertGreaterThan(drawn.last?.upperBound ?? 0, PrintedListTests.column / 2,
                                         "\(markdown.prefix(12)) line \(index): on the right")
                }
            }
        }
        XCTAssertGreaterThan(compared, 12, "the lines compared")
    }

    /// Every item's text starts at one x, its wrapped lines too, whatever
    /// its number: "7." is 1.5 pt wider from the right edge than from the
    /// left (no kerning between the digit and the full stop there).
    func testTheTextsOfANumberedListFromTheRightEdgeShareOneEdge() throws {
        let items = (6...12).map { "\($0). \(Array(repeating: "ששש", count: 60).joined(separator: " "))" }
        let block = try XCTUnwrap(PrintedListTests.parse(items.joined(separator: "\n")).first)
        let (layout, container, storage, _) = try PrintedListTests.windowLayout(block)
        var edges: [CGFloat] = [], firstLines = 0
        layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { fragment, _, _, glyphs, _ in
            let range = layout.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let letter = (storage.string as NSString).range(of: "ש", range: range)
            guard letter.location != NSNotFound else { return }
            if letter.location > range.location { firstLines += 1 }
            let glyph = layout.glyphIndexForCharacter(at: letter.location)
            edges.append(fragment.minX + layout.location(forGlyphAt: glyph).x)
        }
        XCTAssertEqual(firstLines, 7, "seven lines start with a number")
        XCTAssertGreaterThan(edges.count, 14, "and wrap")
        XCTAssertLessThan((edges.max() ?? 1) - (edges.min() ?? 0), 0.05, "\(edges)")
    }
}
