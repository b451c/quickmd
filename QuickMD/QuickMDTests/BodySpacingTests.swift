import XCTest
import SwiftUI
import AppKit
import PDFKit

// MARK: - Body spacing (Settings ▸ Fonts ▸ Spacing, #67, D37)

/// The spacing setting: Compact (the default) draws every string exactly as
/// before the setting; Comfortable gives every line of BODY text 1.4 × its
/// size and 0.25 × the body size between list items (`BodySpacing`,
/// `BodyLeading`), and nothing else. Checked as a text view lays the strings
/// out (`DrawnLines.laidOut`: `configureForSelfSizing`, the document
/// selection's layout manager), at three zoom steps; expected numbers are
/// worked out here from the definition (1.4 × size and half the extra, both
/// to whole points) and TextKit's own plain line for the font — never font
/// metrics written down (they differ between macOS versions).
final class BodySpacingTests: XCTestCase {

    /// Every formula's ink reading forgotten before and after each test:
    /// several tests here draw made-up pictures under a formula's source
    /// (`x`), which the readings are kept by (`FittingMathAttachment.EmInk`).
    override func setUp() {
        super.setUp()
        FittingMathAttachment.EmInk.forgetAllForTesting()
    }

    override func tearDown() {
        FittingMathAttachment.EmInk.forgetAllForTesting()
        super.tearDown()
    }

    private static let zooms: [CGFloat] = [0.7, 1.0, 2.0]

    private func theme(_ spacing: BodySpacing, dark: Bool = false) -> MarkdownTheme {
        MarkdownTheme.cached(for: dark ? .dark : .light).withSpacing(spacing)
    }

    private let math = MathRendering(
        inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
        displayHeight: { _, _, _ in 40 }
    )

    /// The item gap, from the definition: 0.25 × the body size, to a whole
    /// point (4 pt at 100 %).
    private static func itemGap(zoom: CGFloat) -> CGFloat { (0.25 * 14 * zoom).rounded() }

    /// What a followed line at `size` must be, from the definition: its box,
    /// the font's own line and how far its glyphs are raised.
    private struct Expected {
        let height: CGFloat
        let natural: CGFloat
        let offset: CGFloat
        /// Where a line's baseline moves from the top of its box.
        var baselineShift: CGFloat { height - natural - offset }
    }

    private func expected(size: CGFloat) -> Expected {
        let font = NSFont.systemFont(ofSize: size)
        let natural = NSLayoutManager().defaultLineHeight(for: font)
        let height = (1.4 * size).rounded()
        return Expected(height: height, natural: natural, offset: ((height - natural) / 2).rounded())
    }

    /// One drawn line: its line fragment, its used rect (the line box, the
    /// item gap left out), its baseline (from the used rect's top), text,
    /// and the largest leading of the fonts drawn on it (a glyph SF lacks
    /// comes from a fallback with a leading of its own: the rule's "─" from
    /// Helvetica Neue, 0.392 pt at 14 pt, which TextKit adds below the line
    /// in both looks).
    private struct Line {
        let text: String
        let fragment: CGRect
        let used: CGRect
        let baseline: CGFloat
        let startsParagraph: Bool
        let fontLeading: CGFloat
        /// The line the fonts drawn on it make by themselves: the tallest
        /// default line height plus the largest leading (TextKit's line with
        /// no paragraph style; a line break's own font left out).
        let fontLine: CGFloat
        var gap: CGFloat { used.minY - fragment.minY }
    }

    private func lines(of string: NSAttributedString, width: CGFloat) -> [Line] {
        let view = DrawnLines.laidOut(string, width: width)
        guard let layoutManager = view.layoutManager, let storage = view.textStorage else { return [] }
        let characters = string.string as NSString
        var result: [Line] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { rect, used, _, glyphs, _ in
            let range = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let text = characters.substring(with: range).trimmingCharacters(in: .whitespacesAndNewlines)
            let baseline = rect.minY + layoutManager.location(forGlyphAt: glyphs.location).y - used.minY
            let starts = range.location == 0 || [0x0A, 0x2029].contains(characters.character(at: range.location - 1))
            var fontLeading: CGFloat = 0, fontHeight: CGFloat = 0
            storage.enumerateAttribute(.font, in: range) { value, run, _ in
                // A line's ending break is not drawn: its font does not count.
                let drawn = characters.substring(with: run).trimmingCharacters(in: .newlines)
                guard let font = value as? NSFont, !drawn.isEmpty else { return }
                fontLeading = max(fontLeading, font.leading)
                fontHeight = max(fontHeight, layoutManager.defaultLineHeight(for: font))
            }
            result.append(Line(text: text, fragment: rect, used: used, baseline: baseline, startsParagraph: starts,
                               fontLeading: fontLeading, fontLine: fontHeight + fontLeading))
        }
        return result
    }

    /// Every text-kind row of `markdown` in `spacing` at `zoom`, as the views
    /// show it (`BlockTextConverter`): its block and string.
    private func shown(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat, math: MathRendering? = nil,
                       bodyFamily: String = "")
        -> [(block: MarkdownBlock, string: NSAttributedString)] {
        let math = math ?? self.math
        let theme = theme(spacing).resolvingFonts(defaults: DocumentFonts(body: bodyFamily, code: ""))
        let renderer = MarkdownRenderer(theme: theme, fontScale: zoom)
        return MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown).compactMap { block in
            switch block.content {
            case .text(let attributed):
                return (block, BlockTextConverter.makeNSAttributedString(
                    from: attributed, hasInlineMath: BlockTextConverter.containsInlineMath(attributed),
                    theme: theme, fontScale: zoom, math: math))
            case .blockquote(let content, _), .alert(_, let content):
                return (block, BlockTextConverter.quotedBody(renderer.renderQuotedBody(content), renderer: renderer,
                                                             math: math))
            default:
                return nil
            }
        }
    }

    /// Every kind of BODY line, each wrapping at the test's width.
    private static let bodyDocument = """
        A paragraph with `a code chip`, **bold** text and a [link](https://e.com), long enough to wrap \
        onto a second line and a third at the width used here.
        A line after a hard break,\\
        and the line after it, long enough to wrap onto a line of its own as well.

        - The first item, long enough to wrap onto a second line at the narrow width used here.
        - [ ] An unchecked task
        - [x] A checked task
        - A third item
          - A nested item, long enough to wrap onto a second line at the narrow width used here.

        1. One

           A later paragraph of the item, long enough to wrap at the narrow width used here.

           ---
        2. Two

        ---

        > A quote's text, long enough to wrap onto a second line at the narrow width used here.
        > - A quoted item
        > - Another quoted item, long enough to wrap onto a second line at this width.

        > [!NOTE]
        > An alert's text, long enough to wrap onto a second line at the narrow width used here.

        Term
        : The definition, long enough to wrap onto a second line at the narrow width used here.

        <details>
        <summary>A summary caption, long enough to wrap onto a second line at this width</summary>

        The body of the details.
        </details>

        <br>
        <br>

        A note[^1].

        [^1]: The note's text, long enough to wrap onto a second line at the narrow width used here.
        """

    /// What a quote, an alert and a quoted item can hold since 1.17: a code
    /// box, a rule and a display formula between lines of text, and a note
    /// with a display formula and list lines in its body.
    private static let quotedBlocksDocument = """
        > A quote's text before its code, long enough to wrap onto a second line at the narrow width.
        > ```swift
        > let answer = 42
        >   // an indented comment line
        > ```
        > The quote's text after its code, long enough to wrap onto a second line at the narrow width.

        > Text above a quoted rule, long enough to wrap onto a second line at the narrow width used here.
        > ***
        > Text below the quoted rule.

        > - A quoted item that owns a code box, long enough to wrap onto a second line at this width.
        >
        >   ```
        >   code under the item
        >   ```
        > - The next quoted item

        > [!TIP]
        > An alert's text above its code, long enough to wrap onto a second line at the narrow width.
        > ```
        > alert code
        > ```

        > A quote's text above a formula, long enough to wrap onto a second line at the narrow width.
        >
        > $$x^2 + y^2$$
        >
        > The quote's text below it.

        A second note[^2].

        [^2]: A note with a formula and list lines, long enough to wrap onto a second line here.

            $$a + b$$

            - a list line in the note
            - another list line
        """

    // MARK: - Compact is the release

    /// The SETTING defaults to Comfortable (owner, 2026-12-03): a missing
    /// key and garbage read as Comfortable, "compact" as Compact. A theme as
    /// it is made stays compact (print, tests, every theme built directly),
    /// and Compact's strings — every block kind, every attribute — are the
    /// ones a theme without the setting draws (the release's: the probe dump
    /// of 36 documents compared byte for byte at 8521de0). No compact string
    /// holds a minimum line height, an item gap or a raised run.
    func testComfortableIsTheDefaultAndCompactDrawsWhatItAlwaysDrew() throws {
        let suite = try TemporaryDefaults("BodySpacing")
        defer { suite.remove() }
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .comfortable, "a missing key")
        suite.defaults.set("roomy", forKey: BodySpacing.defaultsKey)
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .comfortable, "garbage")
        suite.defaults.set(BodySpacing.compact.rawValue, forKey: BodySpacing.defaultsKey)
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .compact, "chosen")
        suite.defaults.set(BodySpacing.comfortable.rawValue, forKey: BodySpacing.defaultsKey)
        XCTAssertEqual(BodySpacing.stored(in: suite.defaults), .comfortable)
        XCTAssertEqual(MarkdownTheme.cached(for: .light).spacing, .compact)
        XCTAssertNil(MarkdownRenderer(theme: MarkdownTheme.cached(for: .light)).leading)

        // Every text kind, laid out: each line is exactly the line its fonts
        // make (the tallest default line height plus the largest leading —
        // numbers from the fonts, not from the renderer), nothing above an
        // item, nothing raised, no minimum height, no space before. (The
        // release's strings themselves are the probe dump's to compare.)
        for zoom in Self.zooms {
            let compact = shown(Self.bodyDocument, .compact, zoom: zoom)
            XCTAssertGreaterThanOrEqual(compact.count, 12)
            for (block, string) in compact {
                let full = NSRange(location: 0, length: string.length)
                string.enumerateAttributes(in: full) { attributes, range, _ in
                    XCTAssertNil(attributes[.baselineOffset], "no raised run @\(zoom) \(range)")
                    if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                        XCTAssertEqual(style.minimumLineHeight, 0, "no line height @\(zoom)")
                        XCTAssertEqual(style.paragraphSpacingBefore, 0, "no space before @\(zoom)")
                    }
                }
                for line in lines(of: string, width: 300 * zoom) where !line.text.isEmpty {
                    XCTAssertEqual(line.gap, 0, "\(line.text) in \(block.content) @\(zoom)")
                    // A task box's fallback font adds nothing (`TaskBoxLine`);
                    // a rule's dashes come from a fallback font whose line,
                    // mixed with the item's spaces, is not the larger of the
                    // two (TextKit mixes ascents and descents).
                    guard !["☐", "☑"].contains(where: { line.text.hasPrefix($0) }),
                          !line.text.allSatisfy({ $0 == "─" }) else { continue }
                    XCTAssertEqual(line.used.height, line.fontLine, accuracy: 0.001,
                                   "\(line.text) in \(block.content) @\(zoom)")
                }
            }
        }
    }

    // MARK: - Comfortable: which lines, how tall, where the glyphs sit

    /// Every kind of body line at three zoom steps: the line box is 1.4 ×
    /// the body size (whole points) — plus a fallback font's own leading,
    /// which TextKit adds below the line in both looks (a rule) — the glyphs
    /// are raised by half the extra (whole points), so every line's baseline
    /// moves down by the extra less the offset and the glyphs sit in the
    /// middle of the box (within the rounding to a whole point), and the text
    /// wraps exactly as compact (the same lines). The footnote list follows
    /// at its own 12 pt.
    func testEveryBodyLineTakesTheComfortableLineAtEveryZoom() {
        for zoom in Self.zooms {
            let body = expected(size: 14 * zoom), note = expected(size: 12 * zoom)
            let width = 300 * zoom
            let compact = shown(Self.bodyDocument, .compact, zoom: zoom)
            let comfortable = shown(Self.bodyDocument, .comfortable, zoom: zoom)
            XCTAssertEqual(compact.count, comfortable.count)
            XCTAssertGreaterThanOrEqual(comfortable.count, 12, "every kind is a row")
            for ((block, before), (_, after)) in zip(compact, comfortable) {
                let isNotes = block.isFootnoteList
                let line = isNotes ? note : body
                let old = lines(of: before, width: width), new = lines(of: after, width: width)
                let label = "\(block.content) @\(zoom)"
                XCTAssertEqual(new.map(\.text), old.map(\.text), "the same lines: \(label)")
                // A row of `<br>` lines of space: every line is a body line.
                let spaceOnly = after.string.unicodeScalars.allSatisfy {
                    CharacterSet.whitespacesAndNewlines.contains($0) || $0 == "\u{2028}"
                }
                for (was, now) in zip(old, new) where !now.text.isEmpty || spaceOnly {
                    // A task box's fallback font adds nothing (`TaskBoxLine`).
                    let isTask = ["☐", "☑"].contains { now.text.hasPrefix($0) }
                    XCTAssertEqual(now.used.height, line.height + (isTask ? 0 : now.fontLeading), accuracy: 0.001,
                                   "\(now.text) \(label)")
                    guard now.fontLeading == 0 else { continue }
                    let extra = line.height - was.used.height
                    XCTAssertEqual(now.baseline - was.baseline, extra - line.offset,
                                   accuracy: 0.01, "raised by half the extra: \(now.text) \(label)")
                    XCTAssertLessThanOrEqual(abs(2 * (now.baseline - was.baseline) - extra), 1 + 0.01,
                                             "the glyphs in the middle of the box: \(now.text) \(label)")
                }
            }
            // The definition, rounded to whole points: 20 / +2 at 14 pt.
            XCTAssertEqual(body.height, (19.6 * zoom).rounded())
            XCTAssertLessThanOrEqual(abs(body.offset - (body.height - body.natural) / 2), 0.5)
            XCTAssertEqual(MarkdownRenderer(theme: theme(.comfortable), fontScale: zoom).leading?.body?.height,
                           body.height)
        }
    }

    /// The item gap: 0.25 × the body size (whole points) above every list
    /// item but a row's first — nested items, tasks and items in a quote
    /// too — never above a wrapped line, an item's later paragraph or a rule;
    /// and it is no part of the line box (`used`), which a selection, a code
    /// chip and a search hit fill.
    func testListItemsAreSeparatedByTheItemGapOnly() {
        for zoom in Self.zooms {
            let gap = Self.itemGap(zoom: zoom)
            for (block, string) in shown(Self.bodyDocument, .comfortable, zoom: zoom) {
                let drawn = lines(of: string, width: 300 * zoom)
                for (index, line) in drawn.enumerated() {
                    // A note's "1." is no list item: notes have no gap.
                    let isItem = !block.isFootnoteList
                        && ["•", "☐", "☑", "1.", "2."].contains { line.text.hasPrefix($0) }
                    let expectedGap: CGFloat = isItem && line.startsParagraph && index > 0 ? gap : 0
                    XCTAssertEqual(line.gap, expectedGap, "\(line.text) in \(block.content) @\(zoom)")
                }
            }
            // Compact: none anywhere.
            for (_, string) in shown(Self.bodyDocument, .compact, zoom: zoom) {
                XCTAssertTrue(lines(of: string, width: 300 * zoom).allSatisfy { $0.gap == 0 })
            }
        }
    }

    /// What a quote, an alert and a quoted item hold since 1.17 takes the
    /// kind it is (`BodyLeading.follows`): a code box is code — no line, no
    /// raise, its characters' attributes and its laid-out box exactly
    /// Compact's; a rule is a rule (the body line, raised, still one clipped
    /// line); a display formula takes no line; the text around them, an
    /// item's lines included, takes the Comfortable line.
    @MainActor
    func testAQuotesCodeRuleAndFormulaTakeTheirKind() {
        let texts = ["A quote's text before", "The quote's text after", "Text above a quoted rule",
                     "Text below the quoted rule", "A quoted item that owns", "The next quoted item",
                     "An alert's text above", "A quote's text above a formula", "The quote's text below"]
        for zoom in Self.zooms {
            let line = expected(size: 14 * zoom)
            let quoted: (BodySpacing) -> [NSAttributedString] = { spacing in
                self.shown(Self.quotedBlocksDocument, spacing, zoom: zoom).compactMap { block, string in
                    switch block.content {
                    case .blockquote, .alert: return string
                    default: return nil
                    }
                }
            }
            let comfortable = quoted(.comfortable), compact = quoted(.compact)
            XCTAssertEqual(comfortable.count, 5, "@\(zoom)")
            var boxes = 0, rules = 0, formulas = 0, textLines = 0
            for (new, old) in zip(comfortable, compact) {
                XCTAssertEqual(new.string, old.string)
                let full = NSRange(location: 0, length: new.length)
                let text = new.string as NSString
                // Code: every attribute Compact's (the box compared by what it draws).
                new.enumerateAttribute(.quotedCode, in: full) { value, range, _ in
                    guard let box = value as? QuotedCodeBox else { return }
                    boxes += 1
                    var oldRange = NSRange()
                    let oldBox = old.attribute(.quotedCode, at: range.location, longestEffectiveRange: &oldRange,
                                               in: full) as? QuotedCodeBox
                    XCTAssertEqual(oldRange, range, "@\(zoom)")
                    XCTAssertEqual(oldBox?.leading, box.leading)
                    XCTAssertEqual(oldBox?.verticalPadding, box.verticalPadding)
                    XCTAssertEqual(oldBox?.language, box.language)
                    let code = [new, old].map { string -> NSAttributedString in
                        let piece = NSMutableAttributedString(attributedString: string.attributedSubstring(from: range))
                        piece.removeAttribute(.quotedCode, range: NSRange(location: 0, length: piece.length))
                        return piece
                    }
                    XCTAssertEqual(code[0], code[1], "the code is Compact's: \(text.substring(with: range)) @\(zoom)")
                }
                // The laid-out boxes: Compact's sizes, wherever the taller text puts them.
                let laid = [new, old].map { string in
                    let view = DrawnLines.laidOut(string, width: 300 * zoom)
                    return (view.layoutManager as? DocumentSelectionLayoutManager)?
                        .quotedCodeBoxRects(origin: .zero).map(\.rect.size) ?? []
                }
                XCTAssertEqual(laid[0], laid[1], "the boxes are Compact's @\(zoom)")
                // A rule: the body line, raised, one clipped line.
                let rule = text.range(of: "─")
                if rule.location != NSNotFound {
                    rules += 1
                    let style = new.attribute(.paragraphStyle, at: rule.location, effectiveRange: nil) as? NSParagraphStyle
                    XCTAssertEqual(style?.minimumLineHeight, line.height, "@\(zoom)")
                    XCTAssertEqual(style?.lineBreakMode, MarkdownRenderer.ruleParagraphStyle.lineBreakMode)
                    XCTAssertEqual(new.attribute(.baselineOffset, at: rule.location, effectiveRange: nil) as? Double,
                                   line.offset, "@\(zoom)")
                    XCTAssertNil(old.attribute(.baselineOffset, at: rule.location, effectiveRange: nil))
                }
                // A display formula: no line, no raise.
                new.enumerateAttribute(.qmdDisplayMathSource, in: full) { value, range, _ in
                    guard value != nil else { return }
                    formulas += 1
                    let style = new.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
                    XCTAssertEqual(style?.minimumLineHeight ?? 0, 0, "@\(zoom)")
                    XCTAssertNil(new.attribute(.baselineOffset, at: range.location, effectiveRange: nil), "@\(zoom)")
                }
                // The text around them: the Comfortable line, raised.
                for phrase in texts {
                    let found = text.range(of: phrase)
                    guard found.location != NSNotFound else { continue }
                    textLines += 1
                    let style = new.attribute(.paragraphStyle, at: found.location, effectiveRange: nil) as? NSParagraphStyle
                    XCTAssertEqual(style?.minimumLineHeight, line.height, "\(phrase) @\(zoom)")
                    XCTAssertEqual(new.attribute(.baselineOffset, at: found.location, effectiveRange: nil) as? Double,
                                   line.offset, "\(phrase) @\(zoom)")
                }
            }
            XCTAssertEqual(boxes, 3, "the quote's, the item's and the alert's box @\(zoom)")
            XCTAssertEqual(rules, 1, "@\(zoom)")
            XCTAssertEqual(formulas, 1, "@\(zoom)")
            XCTAssertEqual(textLines, texts.count, "@\(zoom)")
        }
    }

    /// What is not body text does not follow: headings (an item's heading
    /// row too), code, table cells, display formulas and a quote's blank
    /// line draw exactly the compact strings.
    func testHeadingsCodeTablesAndFormulasKeepTheirLines() {
        let markdown = "# A heading\n\n- ## A heading item\n\n```swift\nlet x = 1\n```\n\n| a | b |\n|---|---|\n| c | d |\n\n"
            + "> text\n>\n> $$x^2$$\n"
        for zoom in Self.zooms {
            let compact = theme(.compact), comfortable = theme(.comfortable)
            let blocksA = MarkdownBlockParser(theme: compact, fontScale: zoom).parse(markdown)
            let blocksB = MarkdownBlockParser(theme: comfortable, fontScale: zoom).parse(markdown)
            XCTAssertEqual(blocksA.count, blocksB.count)
            let rendererA = MarkdownRenderer(theme: compact, fontScale: zoom)
            let rendererB = MarkdownRenderer(theme: comfortable, fontScale: zoom)
            for (a, b) in zip(blocksA, blocksB) {
                switch (a.content, b.content) {
                case (.heading(let level, let title, _), .heading):
                    XCTAssertEqual(rendererA.renderHeading(title, level: level, row: a.itemHeading),
                                   rendererB.renderHeading(title, level: level, row: b.itemHeading), "heading @\(zoom)")
                case (.codeBlock(let code, _), .codeBlock):
                    XCTAssertEqual(BlockTextConverter.plainCode(code, theme: compact, fontScale: zoom),
                                   BlockTextConverter.plainCode(code, theme: comfortable, fontScale: zoom))
                case (.table(let headers, let rows, let alignments, let style), .table):
                    // A table's text blocks are objects compared by identity:
                    // compared here are the characters and every line attribute.
                    let before = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments,
                                                        style: style, theme: compact, fontScale: zoom, math: .none).string
                    let after = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments,
                                                       style: style, theme: comfortable, fontScale: zoom, math: .none).string
                    XCTAssertEqual(before.string, after.string)
                    after.enumerateAttributes(in: NSRange(location: 0, length: after.length)) { attributes, range, _ in
                        XCTAssertNil(attributes[.baselineOffset], "a cell is not raised @\(zoom)")
                        let style = attributes[.paragraphStyle] as? NSParagraphStyle
                        let twin = before.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                            as? NSParagraphStyle
                        XCTAssertEqual(style?.minimumLineHeight, twin?.minimumLineHeight, "@\(zoom)")
                        XCTAssertEqual(style?.paragraphSpacingBefore, twin?.paragraphSpacingBefore, "@\(zoom)")
                        XCTAssertEqual(style?.minimumLineHeight, 0, "@\(zoom)")
                    }
                case (.blockquote(let content, _), .blockquote):
                    let before = lines(of: BlockTextConverter.quotedBody(rendererA.renderQuotedBody(content),
                                                                         renderer: rendererA, math: math), width: 400)
                    let after = lines(of: BlockTextConverter.quotedBody(rendererB.renderQuotedBody(content),
                                                                        renderer: rendererB, math: math), width: 400)
                    XCTAssertEqual(before.count, 3)
                    XCTAssertEqual(after.count, 3)
                    // The text follows; the blank line and the formula's line keep theirs.
                    XCTAssertEqual(after[0].used.height, expected(size: 14 * zoom).height)
                    XCTAssertEqual(after[1].fragment, before[1].fragment.offsetBy(dx: 0, dy: after[0].used.height
                                                                                  - before[0].used.height))
                    XCTAssertEqual(after[2].fragment.height, before[2].fragment.height, "the display formula's line")
                default:
                    break
                }
            }
        }
    }

    /// A task box keeps its line (T5h) at the taller line too: unchecked,
    /// checked and plain items are as tall as each other at every zoom, the
    /// box's fallback font adding nothing (`TaskBoxLine` measures its probes
    /// at the line's minimum height).
    func testATaskBoxKeepsTheComfortableLine() {
        for zoom in Self.zooms {
            for spacing in BodySpacing.allCases {
                let markdown = "- plain item\n- [ ] open task\n- [x] done task\n- last"
                guard let (_, string) = shown(markdown, spacing, zoom: zoom).first else { return XCTFail() }
                let drawn = lines(of: string, width: 600)
                XCTAssertEqual(drawn.count, 4)
                // To a thousandth: TextKit's sums differ in the last bit.
                func rounded(_ values: [CGFloat]) -> Set<CGFloat> { Set(values.map { ($0 * 1_000).rounded() }) }
                XCTAssertEqual(rounded(drawn.map(\.used.height)).count, 1, "\(spacing) @\(zoom): \(drawn.map(\.used.height))")
                XCTAssertEqual(rounded(drawn.dropFirst().map(\.fragment.height)).count, 1, "\(spacing) @\(zoom)")
                XCTAssertEqual(rounded(drawn.map(\.baseline)).count, 1, "one baseline in every box \(spacing) @\(zoom)")
            }
        }
    }

    /// Headings in quotes and alerts (1.17): a heading, an item's heading
    /// row and a heading an item owns, between body lines.
    private static let quotedHeadingsDocument = """
        > A quote's text before its heading, long enough to wrap onto a second line at the narrow width.
        >
        > ## A heading in a quote
        > The quote's text under the heading.

        > [!NOTE]
        > ### A heading in an alert
        > The alert's text under it.

        > - ## A quoted item that is a heading
        > - A quoted item
        >
        >   #### A heading the item owns
        >   The item's later text.
        """

    /// A heading in a quote or an alert is a heading (`BodyLeading.Kind
    /// .heading`): it takes no Comfortable body line — its line box is the
    /// same in both spacings at 100 % and 125 % (the lines around it are
    /// taller in Comfortable: the air between them and the heading is the
    /// pair's in both, `HeadingsInQuotesTests`), and a quote or an alert of
    /// headings only is drawn exactly as in Compact.
    func testAQuotedHeadingTakesNoComfortableLine() {
        let titles = ["A heading in a quote", "A heading in an alert", "A quoted item that is a heading",
                      "A heading the item owns"]
        for zoom in [CGFloat(1), 1.25] {
            func headingLines(_ spacing: BodySpacing) -> [String: CGFloat] {
                var boxes: [String: CGFloat] = [:]
                for (block, string) in shown(Self.quotedHeadingsDocument, spacing, zoom: zoom) {
                    guard case .blockquote = block.content else {
                        if case .alert = block.content {} else { continue }
                        for line in lines(of: string, width: 700 * zoom) { boxes[line.text] = line.used.height }
                        continue
                    }
                    for line in lines(of: string, width: 700 * zoom) { boxes[line.text] = line.used.height }
                }
                return boxes
            }
            let comfortable = headingLines(.comfortable), compact = headingLines(.compact)
            for title in titles {
                let key = comfortable.keys.first { $0.hasSuffix(title) }
                XCTAssertNotNil(key, "\(title) @\(zoom)")
                guard let key else { continue }
                XCTAssertEqual(comfortable[key], compact[key], "\(title) @\(zoom)")
            }
            // The text under a heading does take the line (the control).
            let text = "The quote's text under the heading."
            XCTAssertGreaterThan(comfortable[text] ?? 0, compact[text] ?? .infinity, "@\(zoom)")
            // Headings only: the very string Compact draws.
            let only = "> # One\n>\n> ## Two\n\n> [!TIP]\n> ### Three\n\n> - ## Four\n> - ## Five"
            let pairs = zip(shown(only, .comfortable, zoom: zoom), shown(only, .compact, zoom: zoom))
            XCTAssertEqual(Array(pairs).count, 3)
            for (new, old) in pairs {
                XCTAssertEqual(new.string, old.string, "@\(zoom)")
            }
        }
    }

    // MARK: - A quote's paragraph break (D57)

    /// Quotes and alerts with a paragraph break (a blank `>` line): plain, an
    /// alert, a nested quote, a quoted list's loose items, a break of two
    /// blank lines, one next to a heading.
    private static let quoteBreaksDocument = """
        > A quote's first paragraph, long enough to wrap onto a second line at the narrow width.
        >
        > Its second paragraph.

        > [!NOTE]
        > An alert's first paragraph.
        >
        > Its second paragraph.

        > > A nested quote's first paragraph.
        > >
        > > Its second paragraph.

        > - A quoted list's first item
        >
        > - Its second item, loose

        > Two blank lines are one break.
        >
        >
        > After them.

        > Text above a heading.
        >
        > ## A heading
        >
        > Text below it.
        """

    /// A quote's or an alert's paragraph break — its blank `>` line, in a
    /// nested quote and between a quoted list's loose items alike — is one
    /// rhythm unit at every zoom step, on whole points (14 pt at 100 %, 18 at
    /// 125 %, 28 at 200 %), in both spacings (D57); next to a heading it
    /// still takes no height. Until D57 the blank line had no font and was
    /// TextKit's default font's 14 pt at every zoom. In Comfortable every line
    /// of the bodies still starts on a whole point.
    func testAQuotesParagraphBreakIsOneUnitAtEveryZoom() {
        for zoom in MarkdownZoom.steps.map({ CGFloat($0) }) {
            let unit = (14 * zoom).rounded()
            XCTAssertEqual(BlockLayout.Spacing.quoteParagraphBreak(fontScale: zoom), unit, "@\(zoom)")
            for spacing in BodySpacing.allCases {
                let rows = shown(Self.quoteBreaksDocument, spacing, zoom: zoom)
                XCTAssertEqual(rows.count, 6, "@\(zoom)")
                var breaks = 0, collapsed = 0
                for (block, string) in rows {
                    let label = "\(spacing) @\(zoom) \(block.content)"
                    for line in lines(of: string, width: 300 * zoom) where line.text.isEmpty {
                        if line.fragment.height <= BlockLayout.QuotedHeading.collapsedLine {
                            collapsed += 1
                        } else {
                            XCTAssertEqual(line.fragment.height, unit, label)
                            breaks += 1
                        }
                    }
                    guard spacing == .comfortable else { continue }
                    // Whole points, a collapsed blank line next to a heading
                    // too (`QuotedHeading.collapsedLine`).
                    for line in lines(of: string, width: 300 * zoom) {
                        XCTAssertEqual(line.fragment.minY, line.fragment.minY.rounded(), accuracy: 0.001,
                                       "\(line.text) \(label)")
                    }
                }
                XCTAssertEqual(breaks, 5, "\(spacing) @\(zoom)")
                XCTAssertEqual(collapsed, 2, "the blank lines next to the heading \(spacing) @\(zoom)")
            }
        }
    }

    /// A blank `>` line next to a quoted heading takes one whole point, which
    /// the heading's air counts (`QuotedHeading.collapsedLine`): a quote of
    /// 30 headings, each with a paragraph and blank lines around it, starts
    /// every line on a whole point in Comfortable at 100 % and 125 % (and
    /// each line of Compact as far from the next as without the blank
    /// lines), and a quote measures the same with and without the blank
    /// lines next to its headings, in both spacings. rev-h1: the line was
    /// 0.01 pt, which the whole-point spacing could not take back, so the
    /// last line started 0.59 pt off and such a row measured a point taller.
    func testABlankLineNextToAQuotedHeadingKeepsEveryLineOnWholePoints() {
        let steps = (1...30).map { "> ## Step \($0)\n>\n> Text with a [link](https://e.com)" }
        let withBlanks = steps.joined(separator: "\n>\n")
        let without = (1...30).map { "> ## Step \($0)\n> Text with a [link](https://e.com)" }.joined(separator: "\n")
        for spacing in BodySpacing.allCases {
            for zoom in [1.0, 1.25] as [CGFloat] {
                let label = "\(spacing) @\(zoom)"
                let blank = lines(of: shown(withBlanks, spacing, zoom: zoom)[0].string, width: 600 * zoom)
                let tight = lines(of: shown(without, spacing, zoom: zoom)[0].string, width: 600 * zoom)
                let drawn = blank.filter { !$0.text.isEmpty }
                XCTAssertEqual(drawn.map(\.text), tight.map(\.text), label)
                // Each line's glyphs exactly where they are without the blank
                // lines (a heading's fragment starts after the blank line
                // above it, its spacing before inside the fragment).
                for (line, twin) in zip(drawn, tight) {
                    XCTAssertEqual(line.used.minY, twin.used.minY, accuracy: 0.001, "\(line.text) \(label)")
                }
                guard spacing == .comfortable else { continue }
                for line in blank {
                    XCTAssertEqual(line.fragment.minY, line.fragment.minY.rounded(), accuracy: 0.001,
                                   "\(line.text) \(label)")
                    XCTAssertEqual(line.used.minY, line.used.minY.rounded(), accuracy: 0.001,
                                   "\(line.text) \(label)")
                }
            }
        }
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            for zoom in [1.0, 1.25] as [CGFloat] {
                func height(_ markdown: String) -> CGFloat? {
                    let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                               contentWidth: 700, math: math)
                    return blocks.isEmpty ? nil : measured.table.heights[0]
                }
                XCTAssertEqual(height("> text\n>\n> ## H\n>\n> more"), height("> text\n> ## H\n> more"),
                               "\(spacing) @\(zoom)")
                XCTAssertEqual(height(withBlanks), height(without), "\(spacing) @\(zoom)")
            }
        }
    }

    /// The measurer and the view agree on every row with a paragraph break,
    /// at 70 %, 100 %, 125 % and 200 %, in both spacings: a quote's row is its
    /// string's height plus the quote's padding, an alert's the same chrome
    /// in both spacings.
    func testTheMeasurerAgreesWithTheViewOnAQuotesBreaks() {
        var alertChrome: [String: CGFloat] = [:]
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            for zoom in [0.7, 1.0, 1.25, 2.0] as [CGFloat] {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(Self.quoteBreaksDocument)
                let width = 500 * zoom
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                           contentWidth: width, math: math)
                for (index, block) in blocks.enumerated() {
                    guard let string = measured.converted[block.id] else { continue }
                    let label = "\(spacing) @\(zoom) \(block.content)"
                    switch block.content {
                    case .blockquote(_, let level):
                        let body = BlockLayout.Quote.bodyWidth(contentWidth: width, level: level, listInset: 0)
                        XCTAssertEqual(measured.table.heights[index],
                                       Self.drawnHeight(string, width: body) + 2 * BlockLayout.Quote.verticalPadding,
                                       label)
                    case .alert:
                        let body = Self.drawnHeight(string, width: BlockLayout.Alert.bodyWidth(contentWidth: width))
                        let key = "\(zoom)"
                        if let chrome = alertChrome[key] {
                            XCTAssertEqual(measured.table.heights[index] - body, chrome, label)
                        } else {
                            alertChrome[key] = measured.table.heights[index] - body
                        }
                    default:
                        continue
                    }
                }
            }
        }
        XCTAssertEqual(alertChrome.count, 4)
    }

    /// On paper the break is the window's share of print's text size: 12 pt
    /// between the two paragraphs' lines beyond a line's own step (14 pt × 12
    /// / 14), in a quote and an alert, two blank lines too (D57). Until then a
    /// line of 12 pt text in the theme's font sat between print's run gaps:
    /// 23 pt, near two units where the window keeps one.
    @MainActor
    func testPrintKeepsTheQuotesBreakShare() async throws {
        XCTAssertEqual(BlockLayout.QuotedHeading.printedParagraphBreak,
                       14 * BlockLayout.QuotedHeading.printedScale - 2 * BlockLayout.QuotedHeading.printedRunGap)
        let markdown = "> Pa1x one\\\n> Pb1x two\n\n> Pa2x one\n>\n> Pb2x two\n\n> [!NOTE]\n> Pa3x one\n>\n> Pb3x two"
            + "\n\n> Pa4x one\n>\n>\n> Pb4x two\n"
        let document = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let pdf = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document).flatMap(PDFDocument.init(data:)))
        func step(_ pair: Int) throws -> CGFloat {
            let above = try XCTUnwrap(pdf.findString("Pa\(pair)x", withOptions: []).first)
            let below = try XCTUnwrap(pdf.findString("Pb\(pair)x", withOptions: []).first)
            let page = try XCTUnwrap(above.pages.first)
            return above.bounds(for: page).minY - below.bounds(for: page).minY
        }
        let line = try step(1)
        XCTAssertGreaterThan(line, 10)
        for pair in 2...4 {
            XCTAssertEqual(try step(pair) - line, 12, accuracy: 0.01, "pair \(pair)")
        }
    }

    // MARK: - Measured == drawn

    /// A letter pasted with two accents (x + U+0302 + U+0307) is the nested
    /// `\dot{\hat{x}}` since v1.17, a formula taller than the one character
    /// it was: its paragraph is measured as its view lays it out, in both
    /// spacings at 100 % and 125 %; the pasted and the typed formula take
    /// the same box in the line (`FittingMathAttachment`), taller than one
    /// accent's, and the same row height — both draw one image (constraint
    /// 29). The real engine, fonts from the source tree.
    @MainActor
    func testANestedAccentIsMeasuredAsItsViewShowsIt() {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            for zoom in [1.0, 1.25] as [CGFloat] {
                var heights: [CGFloat] = []
                var boxes: [CGFloat] = []
                for formula in ["x\u{0302}\u{0307}", #"\dot{\hat{x}}"#, #"\hat{x}"#] {
                    let markdown = "A line with $\(formula)$ in it, then words."
                    let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                    let width = 500 * zoom
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                               contentWidth: width, math: .swiftMath)
                    guard let block = blocks.first, let string = measured.converted[block.id] else {
                        XCTFail("\(formula) \(spacing) @\(zoom)"); continue
                    }
                    let textWidth = BlockLayout.ContainerSummary.textWidth(
                        of: block, textWidth: BlockLayout.clampedWidth(width), contentWidth: width, fontScale: zoom)
                    XCTAssertEqual(measured.table.heights[0], Self.drawnHeight(string, width: textWidth),
                                   "\(formula) \(spacing) @\(zoom): measured as drawn")
                    heights.append(measured.table.heights[0])
                    string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                        guard let formula = value as? FittingMathAttachment else { return }
                        boxes.append(formula.attachmentBounds(for: nil, proposedLineFragment: CGRect(x: 0, y: 0, width: textWidth, height: 100),
                                                              glyphPosition: .zero, characterIndex: range.location).height)
                    }
                }
                XCTAssertEqual(boxes.count, 3, "\(spacing) @\(zoom): one formula each")
                if boxes.count == 3 {
                    XCTAssertEqual(boxes[0], boxes[1], "\(spacing) @\(zoom): the pasted formula's box is the typed one's")
                    XCTAssertGreaterThan(boxes[1], boxes[2], "\(spacing) @\(zoom): two accents stand taller than one")
                }
                XCTAssertEqual(heights.count, 3)
                guard heights.count == 3 else { continue }
                XCTAssertEqual(heights[0], heights[1], "\(spacing) @\(zoom): pasted as typed")
                XCTAssertGreaterThanOrEqual(heights[1], heights[2], "\(spacing) @\(zoom): two accents are no lower than one")
            }
        }
    }

    /// The measurer and the view agree to the point for both values at
    /// three zoom steps and two widths: every text and quote row's height —
    /// a quote inside a list item too — is what its string takes in a text
    /// view (the display container, as `BlockHeightMeasurerTests`), and an
    /// alert's row is its string's height plus the same chrome in both
    /// values; the rows a long list is cut into too. Negative control: the comfortable string laid out WITHOUT its
    /// line heights differs on every row that has a line — the check sees a
    /// wrong height.
    func testTheMeasurerAgreesWithTheViewForBothValues() {
        let markdown = Self.bodyDocument + "\n\n- An item with a quote under it\n\n  > A quote inside the item, long "
            + "enough to wrap onto a second line at the narrow width used here.\n\n" + Self.quotedBlocksDocument
            + "\n\nA list cut into rows:\n\n" + (1...35).map { "- cut item \($0)" }.joined(separator: "\n")
            + "\n\n" + Self.quotedHeadingsDocument
        var alertChrome: [String: CGFloat] = [:]
        var alertsSeen = 0, quotesInItems = 0
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            for zoom in Self.zooms {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                XCTAssertTrue(blocks.contains { $0.joinsPrevious }, "the rows around a cut too @\(zoom)")
                for width in [300 * zoom, 700 * zoom] {
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                               contentWidth: width, math: math)
                    var controlsSeen = 0
                    for (index, block) in blocks.enumerated() {
                        guard let string = measured.converted[block.id] else { continue }
                        let label = "\(spacing) @\(zoom) \(width) \(block.content)"
                        // The column the row's view is laid out in, as the measurer's.
                        let listInset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: width)
                        let column = width - listInset
                        let textWidth: CGFloat
                        let chrome: CGFloat
                        switch block.content {
                        case .text:
                            textWidth = BlockLayout.ContainerSummary.textWidth(
                                of: block, textWidth: BlockLayout.clampedWidth(column), contentWidth: column,
                                fontScale: zoom)
                            chrome = 0
                        case .blockquote(_, let level):
                            textWidth = BlockLayout.Quote.bodyWidth(contentWidth: column, level: level,
                                                                    listInset: listInset)
                            chrome = 2 * BlockLayout.Quote.verticalPadding
                            if listInset > 0 { quotesInItems += 1 }
                        case .alert:
                            let body = Self.drawnHeight(string, width: BlockLayout.Alert.bodyWidth(contentWidth: column))
                            let key = "\(zoom) \(width) \(index)"
                            if spacing == .compact {
                                alertChrome[key] = measured.table.heights[index] - body
                            } else {
                                XCTAssertEqual(measured.table.heights[index] - body, alertChrome[key], label)
                                alertsSeen += 1
                            }
                            continue
                        default:
                            continue
                        }
                        let drawn = Self.drawnHeight(string, width: textWidth)
                        XCTAssertEqual(measured.table.heights[index], drawn + chrome, label)
                        guard spacing == .comfortable else { continue }
                        let stripped = NSMutableAttributedString(attributedString: string)
                        stripped.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: stripped.length)) {
                            value, range, _ in
                            guard let style = value as? NSParagraphStyle, style.minimumLineHeight > 0,
                                  let plain = style.mutableCopy() as? NSMutableParagraphStyle else { return }
                            plain.minimumLineHeight = 0
                            stripped.addAttribute(.paragraphStyle, value: plain, range: range)
                        }
                        let wrong = Self.drawnHeight(stripped, width: textWidth)
                        if wrong + chrome != measured.table.heights[index] { controlsSeen += 1 }
                    }
                    if spacing == .comfortable {
                        XCTAssertGreaterThanOrEqual(controlsSeen, 10, "the control sees every row @\(zoom) \(width)")
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(alertsSeen, 12, "both alerts at every zoom and width")
        XCTAssertGreaterThanOrEqual(quotesInItems, 12, "a quote inside a list item, both values")
    }

    /// A long list is cut into rows (`MarkdownBlockParser
    /// .textChunkLineLimit`), and a row's first item loses the gap TextKit
    /// gives only between two paragraphs of one text: the row takes it back
    /// as its space above (`Spacing.Row.joinGap`). Item N and item N+1 are
    /// as far apart across a cut as inside a row — 35 items (one cut) and 70
    /// (two), at 100 % and 125 %, in both values (Compact: no gap anywhere,
    /// one pitch too) — and a selection over a row stops at its line boxes,
    /// so the gap across the cut stays unselected as it does inside a row.
    @MainActor
    func testACutListKeepsItsItemGap() {
        for count in [35, 70] {
            let markdown = (1...count).map { "- item \($0)" }.joined(separator: "\n")
            for zoom in [1.0, 1.25] as [CGFloat] {
                for spacing in BodySpacing.allCases {
                    let theme = theme(spacing)
                    let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                    let width = 600 * zoom
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                               contentWidth: width, math: math)
                    let label = "\(count) items, \(spacing) @\(zoom)"
                    XCTAssertEqual(blocks.count, count == 35 ? 2 : 3, "rows \(label)")
                    var top: CGFloat = 0
                    var itemTops: [CGFloat] = []
                    for (index, block) in blocks.enumerated() {
                        top += measured.table.spacing(index)
                        guard let string = measured.converted[block.id] else { XCTFail(label); continue }
                        itemTops += lines(of: string, width: width).filter(\.startsParagraph).map { top + $0.used.minY }
                        let view = DrawnLines.laidOut(string, width: width)
                        guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager,
                              let container = view.textContainer else { XCTFail(label); continue }
                        layoutManager.selectionCoveredRange = NSRange(location: 0, length: string.length)
                        let rects = layoutManager.selectionRects(in: view)
                        XCTAssertEqual(rects.map(\.minY).min(), 0, "the selection starts at the first line \(label)")
                        XCTAssertEqual(rects.map(\.maxY).max(), layoutManager.usedRect(for: container).maxY,
                                       "the selection ends at the last line \(label)")
                        top += measured.table.heights[index]
                    }
                    XCTAssertEqual(itemTops.count, count, label)
                    let pitches = Set(zip(itemTops, itemTops.dropFirst()).map { $1 - $0 })
                    XCTAssertEqual(pitches.count, 1, "one pitch, across the cuts too: \(pitches) \(label)")
                    if spacing == .comfortable {
                        XCTAssertEqual(pitches.first, expected(size: 14 * zoom).height + Self.itemGap(zoom: zoom),
                                       label)
                    }
                }
            }
        }
    }

    /// Where a list's items are not one text for another reason — a block
    /// under an item (code, a table, a picture, a quote, a formula), an
    /// item's heading row, a loose list's blank line — the rhythm's own gap
    /// is the space between them and the item gap adds nothing to it: every
    /// such pair of rows is as far apart in Comfortable as in Compact (edge
    /// to edge: the block margin), though the item after it starts with an
    /// item line that carries a gap. Only a row cut from the one before it
    /// gets the gap its first line dropped.
    func testABlockGapBetweenItemsTakesNoItemGap() {
        let markdown = """
            - item one

              ```
              code under it
              ```
            - item two

              | a | b |
              |---|---|
              | c | d |
            - item three

              ![a picture](missing.png)
            - item four

              > a quote under it
            - item five

              $$x^2$$
            - # A heading item
            - item six

            - a loose item

            - another loose item
            """
        let width: CGFloat = 600
        var rows: [BodySpacing: (spacing: [CGFloat], rhythm: [BlockLayout.Spacing.Row], gaps: [CGFloat])] = [:]
        for spacing in BodySpacing.allCases {
            let theme = theme(spacing)
            let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                       contentWidth: width, math: math)
            let gaps = blocks.map { block -> CGFloat in
                guard case .text = block.content, let string = measured.converted[block.id], string.length > 0
                else { return 0 }
                return BodyLeading.itemGap(above: string.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                                           as? NSParagraphStyle)
            }
            XCTAssertFalse(blocks.contains(where: \.joinsPrevious), "no row is cut")
            rows[spacing] = ((0..<blocks.count).map { measured.table.spacing($0) }, measured.rhythm, gaps)
        }
        guard let compact = rows[.compact], let comfortable = rows[.comfortable],
              compact.spacing.count == comfortable.spacing.count else { return XCTFail() }
        var edgeToEdge = 0
        for index in 1..<compact.spacing.count {
            let pair = (comfortable.rhythm[index - 1].role, comfortable.rhythm[index].role)
            if case .heading = pair.0 { continue }
            if case .heading = pair.1 { continue }
            edgeToEdge += 1
            XCTAssertEqual(comfortable.spacing[index], compact.spacing[index], "row \(index)")
        }
        XCTAssertGreaterThanOrEqual(edgeToEdge, 10)
        // The case is real: those items start with an item line that has a gap.
        XCTAssertGreaterThanOrEqual(comfortable.gaps.filter { $0 > 0 }.count, 6)
        XCTAssertTrue(compact.gaps.allSatisfy { $0 == 0 })
        // The rule itself: only a row cut from the one before it takes its gap.
        let text = BlockLayout.Spacing.Edges.box(top: 0, bottom: 0)
        var cut = BlockLayout.Spacing.Row(role: .text, edges: text, joinsPrevious: true)
        cut.joinGap = 4
        var after = BlockLayout.Spacing.Row(role: .text, edges: text, joinsPrevious: false)
        let plain = BlockLayout.Spacing.above(after, after: .init(role: .box, edges: text, joinsPrevious: false),
                                              fontScale: 1)
        after.joinGap = 4
        XCTAssertEqual(BlockLayout.Spacing.above(cut, after: after, fontScale: 1), 4)
        XCTAssertEqual(BlockLayout.Spacing.above(after, after: .init(role: .box, edges: text, joinsPrevious: false),
                                                 fontScale: 1), plain)
        XCTAssertEqual(BlockLayout.Spacing.above(cut, after: nil, fontScale: 1), 0, "a document's first row")
    }

    /// The height a text view gives `string` at `width` (`ceil` of its used
    /// rect, as `SelfSizingTextView.measuredHeight`).
    private static func drawnHeight(_ string: NSAttributedString, width: CGFloat) -> CGFloat {
        let view = DrawnLines.laidOut(string, width: width)
        return ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
    }

    /// A row whose formulas wait for the main thread stands at ONE line of
    /// its spacing until it is measured (`pendingParagraphHeight`).
    func testAPendingRowStandsAtOneLineOfItsSpacing() {
        for zoom in Self.zooms {
            for spacing in BodySpacing.allCases {
                let theme = theme(spacing)
                let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse("Einstein wrote $E = mc^2$.")
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                           contentWidth: 600, math: nil)
                XCTAssertEqual(measured.mathPendingRows, [0])
                let line = spacing == .comfortable ? expected(size: 14 * zoom).height
                    : BlockLayout.singleLineHeight(for: theme.fonts.appKit(size: 14 * zoom))
                XCTAssertEqual(measured.table.heights[0], line, "\(spacing) @\(zoom)")
            }
        }
    }

    // MARK: - Lines of a paragraph, formulas

    /// A hard break's line is a line like a wrapped one: the same pitch at
    /// every zoom, in a paragraph, an item and a quote.
    func testAHardBreakLineHasTheWrappedPitch() {
        let markdown = "First line,\\\nsecond line\\\nthird.\n\n- An item,\\\n  its second line\n\n> A quote,\\\n> its second line"
        for zoom in Self.zooms {
            let line = expected(size: 14 * zoom).height
            for (block, string) in shown(markdown, .comfortable, zoom: zoom) {
                let drawn = lines(of: string, width: 2_000)
                XCTAssertGreaterThanOrEqual(drawn.count, 2, "\(block.content)")
                for pair in zip(drawn, drawn.dropFirst()) {
                    XCTAssertEqual(pair.1.used.minY - pair.0.used.minY, line, "\(block.content) @\(zoom)")
                }
            }
        }
    }

    /// An inline formula is raised with its text: where it sits on its
    /// line's baseline does not change; and a paragraph that STARTS with a
    /// formula keeps the line (TextKit reads a paragraph's style at its
    /// first character, the attachment's).
    func testAFormulaSitsOnItsTextsRaisedBaseline() {
        for zoom in Self.zooms {
            var placements: [BodySpacing: CGFloat] = [:]
            for spacing in BodySpacing.allCases {
                for markdown in ["See $x^2$ here.", "$x^2$ starts this one."] {
                    guard let (_, string) = shown(markdown, spacing, zoom: zoom).first else { return XCTFail() }
                    let view = DrawnLines.laidOut(string, width: 600)
                    let layoutManager = view.layoutManager!
                    var attachment = NSNotFound
                    string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { v, r, _ in
                        if v != nil { attachment = r.location }
                    }
                    XCTAssertNotEqual(attachment, NSNotFound, markdown)
                    let glyph = layoutManager.glyphIndexForCharacter(at: attachment)
                    let text = layoutManager.glyphIndexForCharacter(at: (string.string as NSString)
                        .range(of: "here").location == NSNotFound ? string.length - 3 : (string.string as NSString)
                        .range(of: "here").location)
                    let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                    let formulaBottom = layoutManager.location(forGlyphAt: glyph).y
                    let textBaseline = layoutManager.location(forGlyphAt: text).y
                    if markdown.hasPrefix("See") { placements[spacing] = formulaBottom - textBaseline }
                    if spacing == .comfortable {
                        XCTAssertEqual(used.height, expected(size: 14 * zoom).height, "\(markdown) @\(zoom)")
                        XCTAssertEqual(fragment.height, used.height)
                    }
                }
            }
            XCTAssertEqual(placements[.comfortable] ?? .nan, placements[.compact] ?? -1, accuracy: 0.01,
                           "the formula's place on its text's baseline @\(zoom)")
        }
    }

    // MARK: - Selection, search, chips

    /// A selection across two items — a list's and a quoted list's: each
    /// line's rect is the line box (the line height, symmetric around the
    /// raised glyphs), and the item gap
    /// between them is left unselected. A point in that gap hits the next
    /// item (a drag that ends there ends in it); a code chip and a search
    /// hit fill the line box of their line.
    func testSelectionChipsAndSearchHitsFillTheLineBox() {
        for zoom in Self.zooms {
            let line = expected(size: 14 * zoom)
            let gap = Self.itemGap(zoom: zoom)
            // At the top level and in a quote (whose list is drawn as one).
            for markdown in ["- first `chip` item\n- second item", "> - first `chip` item\n> - second item"] {
                guard let (_, string) = shown(markdown, .comfortable, zoom: zoom).first else {
                    return XCTFail()
                }
                let view = DrawnLines.laidOut(string, width: 600)
                guard let layoutManager = view.layoutManager as? DocumentSelectionLayoutManager else { return XCTFail() }
                let text = string.string as NSString
                let from = text.range(of: "first").location, to = NSMaxRange(text.range(of: "second"))
                layoutManager.selectionCoveredRange = NSRange(location: from, length: to - from)
                let rects = layoutManager.selectionRects(in: view)
                XCTAssertEqual(rects.count, 2, "@\(zoom)")
                for rect in rects { XCTAssertEqual(rect.height, line.height, "a selected line is its line box @\(zoom)") }
                if rects.count == 2 {
                    XCTAssertEqual(rects[1].minY - rects[0].maxY, gap, "the gap stays unselected @\(zoom)")
                    let inGap = NSPoint(x: rects[1].minX + 2, y: rects[0].maxY + gap / 2)
                    let hit = view.characterIndexForInsertion(at: inGap)
                    XCTAssertGreaterThanOrEqual(hit, text.range(of: "second").location - 2, "the gap is the next item's @\(zoom)")
                }
                let chip = text.range(of: "chip")
                let chipRects = layoutManager.lineGlyphRects(forGlyphRange: layoutManager.glyphRange(
                    forCharacterRange: chip, actualCharacterRange: nil), origin: .zero).rects
                XCTAssertEqual(chipRects.map(\.height), [line.height], "@\(zoom)")
                let used = layoutManager.lineFragmentUsedRect(forGlyphAt: layoutManager.glyphIndexForCharacter(at: chip.location),
                                                              effectiveRange: nil)
                XCTAssertEqual(chipRects.first?.minY, used.minY, "the chip is the line box @\(zoom)")
                applyNSSearchHighlight(in: view, term: "second", focusedOccurrence: 0)
                let match = text.range(of: "second")
                let hitRects = layoutManager.lineGlyphRects(forGlyphRange: layoutManager.glyphRange(
                    forCharacterRange: match, actualCharacterRange: nil), origin: .zero).rects
                XCTAssertEqual(hitRects.map(\.height), [line.height], "a search hit fills its line box @\(zoom)")
            }
        }
    }

    /// The body fonts the underline pins run with: the system font and the
    /// families a half-point line got wrong (rev-s, 2026-12-03). A family
    /// missing on this Mac is skipped, never failed (CI).
    private static let pinnedFamilies = ["", "Georgia", "Times New Roman", "Helvetica Neue", "Optima"]

    private static func installed(_ families: [String]) -> [String] {
        let available = Set(NSFontManager.shared.availableFontFamilies)
        return families.filter { $0.isEmpty || available.contains($0) }
    }

    /// Comfortable's line height, raise and item gap are WHOLE points at
    /// every zoom step of the app, in every pinned body font and for
    /// footnotes, from the code's own numbers: text and its underline then
    /// move by the same whole points wherever a line starts, so AppKit draws
    /// the underline as in Compact (owner, 2026-12-03, variant W; the item
    /// gap since rev-s2: on half points it put every other item of a tight
    /// list of wrapped links a pixel off at 125 % on a 1× screen). And in a
    /// list, every item's line starts on a whole point.
    func testLinesAndRaisesAreWholePointsAtEveryZoom() {
        for family in Self.installed(Self.pinnedFamilies) {
            for zoom in MarkdownZoom.steps.map({ CGFloat($0) }) {
                let label = "\(family.isEmpty ? "system" : family) @\(zoom)"
                guard let leading = BodyLeading.make(spacing: .comfortable, fontScale: zoom,
                                                     fonts: DocumentFonts(body: family, code: "")),
                      let body = leading.body else { XCTFail(label); continue }
                for line in [body, leading.footnote].compactMap({ $0 }) {
                    XCTAssertEqual(line.height, line.height.rounded(), "line \(label)")
                    XCTAssertEqual(line.baselineOffset, line.baselineOffset.rounded(), "raise \(label)")
                    XCTAssertGreaterThan(line.baselineOffset, 0, label)
                }
                XCTAssertEqual(leading.itemGap, leading.itemGap.rounded(), "item gap \(label)")
                XCTAssertEqual(leading.itemGap, Self.itemGap(zoom: zoom), label)
            }
        }
        let items = (1...6).map { "- item \($0) " + String(repeating: "and more words ", count: $0) }
            .joined(separator: "\n")
        for zoom in [1.0, 1.25] as [CGFloat] {
            guard let (_, string) = shown(items, .comfortable, zoom: zoom).first else { return XCTFail() }
            let drawn = lines(of: string, width: 300 * zoom)
            XCTAssertGreaterThan(drawn.count, 6)
            for line in drawn {
                XCTAssertEqual(line.used.minY, line.used.minY.rounded(), "\(line.text) @\(zoom)")
                XCTAssertEqual(line.fragment.minY, line.fragment.minY.rounded(), "\(line.text) @\(zoom)")
            }
        }
    }

    /// A link's underline sits as far below the glyphs as in Compact: the
    /// free pixel rows between the glyphs' bottom and the underline are
    /// Compact's on every line, at every zoom step, at 1× and 2×, in every
    /// pinned body font — both values drawn in the same run, so however this
    /// macOS rounds an underline, both sides round alike. It holds by
    /// construction when the line and the raise are whole points (text and
    /// underline move together); the pin is there for the day a half-point
    /// line comes back (measured then: 125 of 792 cases a pixel off, even
    /// with a correction; a half-point item gap: every other item of a tight
    /// list of wrapped links at 125 % on 1×). Cases: a wrapped link, a link
    /// in a list item, tight items that are each a wrapped link (a list of
    /// two, and one of three with a nested item: the second item starts
    /// after the first one's gap), and a link with formulas as tall as a
    /// lowercase letter (their underline
    /// is ours, from the drawn baseline: a pixel off the text's splits the
    /// band and loses the line here). Not pinned: formulas in Baskerville,
    /// Gill Sans and Hoefler Text, where Compact itself splits the underline
    /// at some zooms. A formula reaching below the text, underlined at its
    /// formula's own ink: `testADeepFormulasUnderlineLiesUnderItsOwnInk`.
    @MainActor
    func testALinkUnderlineSitsAsInCompact() {
        let words = Array(repeating: "xxxx xxx", count: 14).joined(separator: " ")
        let withFormulas = Array(repeating: "xxxx $x$ xxx", count: 12).joined(separator: " ")
        let item = Array(repeating: "xxxx xxx", count: 8).joined(separator: " ")
        let cases: [(name: String, markdown: String)] = [
            ("a wrapped link", "[" + words + "](https://e.com)"),
            ("a link in an item", "- [" + words + "](https://e.com)"),
            ("two tight items", "- [" + item + "](https://e.com)\n- [" + item + "](https://e.com)"),
            ("three items, one nested", "- [" + item + "](https://e.com)\n  - [" + item + "](https://e.com)\n- ["
                + item + "](https://e.com)"),
            ("a link with formulas", "[" + withFormulas + "](https://e.com)"),
        ]
        for family in Self.installed(Self.pinnedFamilies) {
            for zoom in MarkdownZoom.steps.map({ CGFloat($0) }) {
                for scale in [1, 2] as [CGFloat] {
                    for (name, markdown) in cases {
                        var gaps: [BodySpacing: [Int]] = [:]
                        for spacing in BodySpacing.allCases {
                            guard let (_, string) = shown(markdown, spacing, zoom: zoom, math: Self.textSizedFormulas,
                                                          bodyFamily: family).first else { return XCTFail() }
                            gaps[spacing] = Self.underlineGaps(string, width: 220 * zoom, scale: scale)
                        }
                        let label = "\(family.isEmpty ? "system" : family) \(name) @\(zoom) \(scale)x"
                        XCTAssertGreaterThanOrEqual(gaps[.compact]?.count ?? 0, 3, label)
                        XCTAssertEqual(gaps[.comfortable], gaps[.compact], label)
                    }
                }
            }
        }
    }

    /// A formula as tall as a lowercase letter: inside its text's line.
    private static let textSizedFormulas = MathRendering(
        inlineImage: { _, _, fontSize in NSImage(size: NSSize(width: 2 * fontSize, height: 0.45 * fontSize)) },
        displayHeight: { _, _, _ in 40 }
    )

    /// Per underline of `string` drawn at `scale` (black text, white
    /// ground): the free pixel rows between it and the glyphs above. An
    /// underline row is one at least 85 % covered across the middle of the
    /// column (the text: 'x' only, no descenders).
    @MainActor
    private static func underlineGaps(_ string: NSAttributedString, width: CGFloat, scale: CGFloat) -> [Int] {
        let plain = NSMutableAttributedString(attributedString: string)
        let full = NSRange(location: 0, length: plain.length)
        plain.addAttribute(.foregroundColor, value: NSColor.black, range: full)
        let view = DrawnLines.laidOut(plain, width: width)
        view.linkTextAttributes = [:]
        view.drawsBackground = true
        view.backgroundColor = .white
        let height = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale),
                                            pixelsHigh: Int(height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0) else { return [] }
        bitmap.size = NSSize(width: width, height: height)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        // The middle of the column: past a list item's marker and hang,
        // short of where a wrapped line may end.
        let columns = Int(width * scale * 0.3)..<Int(width * scale * 0.6)
        // The red byte of each pixel, read in place (black ink on white: one
        // channel is the coverage); `colorAt` per pixel made this pin a
        // minute slower.
        guard let pixels = bitmap.bitmapData, bitmap.samplesPerPixel == 4, bitmap.bitsPerSample == 8 else { return [] }
        let rowBytes = bitmap.bytesPerRow
        let coverage: [Double] = (0..<bitmap.pixelsHigh).map { y in
            var ink = 0
            for x in columns { ink += 255 - Int(pixels[y * rowBytes + x * 4]) }
            return Double(ink) / 255 / Double(columns.count)
        }
        var gaps: [Int] = []
        var y = 0
        while y < coverage.count {
            guard coverage[y] > 0.85 else { y += 1; continue }
            var ink = y - 1
            while ink >= 0, coverage[ink] < 0.15 { ink -= 1 }
            gaps.append(y - ink - 1)
            while y < coverage.count, coverage[y] > 0.85 { y += 1 }
        }
        return gaps
    }

    /// A linked formula's underline takes the same look in both spacings
    /// where its line's room is the same (`underlineLook`, from its ink in
    /// ems: a box reaching deep does not make it deep), and one at the words'
    /// rows is underlined exactly as in Compact: its free pixel rows down to
    /// the underline are the same, at 100 % and 125 %, on 1× and 2×, in the
    /// pinned body fonts. The order of the looks, asked directly:
    /// `testALinkedFormulasLookIsTheFirstThatKeepsHalf`.
    @MainActor
    func testALinkedFormulasUnderlineSitsAsInCompact() throws {
        // Ink in the box's top half: the free rows under it end at the underline.
        func formulas(_ height: CGFloat) -> MathRendering {
            MathRendering(inlineImage: { _, _, fontSize in
                NSImage(size: NSSize(width: 2 * fontSize, height: height * fontSize), flipped: false) { rect in
                    NSColor.black.setFill()
                    NSRect(x: 0, y: rect.midY, width: rect.width, height: rect.height / 2).fill()
                    return true
                }
            }, displayHeight: { _, _, _ in 40 })
        }
        let link = "[" + Array(repeating: "xxxx $x$ xxx", count: 12).joined(separator: " ") + "](https://e.com)"
        for family in Self.installed(Self.pinnedFamilies) {
            for (kind, height, look) in [("shallow", 0.45, FittingMathAttachment.UnderlineLook.words),
                                         ("deep box, its ink ending at the cap height's middle", 2.0, .words)] {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    for scale in [1, 2] as [CGFloat] {
                        let label = "\(family.isEmpty ? "system" : family) \(kind) @\(zoom) \(scale)x"
                        var underlines: [BodySpacing: [Int?]] = [:]
                        for spacing in BodySpacing.allCases {
                            guard let (_, string) = shown(link, spacing, zoom: zoom, math: formulas(height),
                                                          bodyFamily: family).first else { return XCTFail(label) }
                            let found = Self.formulaUnderlines(string, width: 220 * zoom, scale: scale)
                            XCTAssertEqual(found.count, 12, "\(label) \(spacing): every formula")
                            XCTAssertTrue(found.allSatisfy { $0.gap != nil && $0.look == look },
                                          "\(label) \(spacing): underlined, \(look): \(found.map(\.look))")
                            underlines[spacing] = found.map(\.gap)
                        }
                        XCTAssertEqual(underlines[.comfortable], underlines[.compact], label)
                    }
                }
            }
        }
    }

    /// Per linked formula of `string` drawn at `scale` (white ground; its
    /// ink ends at its box's middle): the free pixel rows between its ink
    /// and its underline across the middle of its box (nil: none found), and
    /// its underline's look.
    @MainActor
    private static func formulaUnderlines(_ string: NSAttributedString, width: CGFloat,
                                          scale: CGFloat) -> [(gap: Int?, look: FittingMathAttachment.UnderlineLook)] {
        let view = DrawnLines.laidOut(string, width: width)
        view.linkTextAttributes = [:]
        view.drawsBackground = true
        view.backgroundColor = .white
        let height = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height)
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale),
                                            pixelsHigh: Int(height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                            bytesPerRow: 0, bitsPerPixel: 0),
              let pixels = bitmap.bitmapData else { return [] }
        bitmap.size = NSSize(width: width, height: height)
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        let rowBytes = bitmap.bytesPerRow
        let laidOut = FittingMathAttachment.linkUnderlineLooks(of: view.layoutManager!, at: view.textContainerOrigin)
            .map { (frame: $0.frame, look: $0.look) }
        return laidOut.map { frame, look in
            let columns = Int((frame.minX + frame.width * 0.3) * scale)..<Int((frame.minX + frame.width * 0.7) * scale)
            func ink(_ y: Int) -> Bool {
                guard y >= 0, y < bitmap.pixelsHigh else { return false }
                var dark = 0
                for x in columns where Int(pixels[y * rowBytes + x * 4]) < 128 { dark += 1 }
                return dark * 2 > columns.count
            }
            // From inside the ink (above the box's middle) down to its end,
            // then to the next ink: the underline.
            var y = Int(frame.midY * scale) - 2
            while y < bitmap.pixelsHigh, ink(y) { y += 1 }
            let below = y
            while y < bitmap.pixelsHigh, !ink(y) { y += 1 }
            return (y < bitmap.pixelsHigh ? y - below : nil, look)
        }
    }

    // MARK: - A link's underline and its formula's ink

    /// The view strings of `markdown` (every block kind: paragraphs, items,
    /// quotes, headings, tables) as the window lays them out, through the
    /// measurer with `math`.
    @MainActor
    private func viewStrings(_ markdown: String, _ spacing: BodySpacing, zoom: CGFloat, math: MathRendering,
                             bodyFamily: String = "") -> [NSAttributedString] {
        let theme = theme(spacing).resolvingFonts(defaults: DocumentFonts(body: bodyFamily, code: ""))
        let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom, contentWidth: 400 * zoom,
                                              math: nil)
        let measured = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks, theme: theme,
                                                           fontScale: zoom, contentWidth: 400 * zoom, math: math)
        return blocks.compactMap { measured.converted[$0.id] ?? measured.tables[$0.id]?.string }
    }

    /// The real formulas from the source tree's fonts, in black (their link
    /// underline keeps the link's colour), for `body`.
    private static func withBlackFormulas(_ body: (MathRendering) throws -> Void) rethrows {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        var math = MathRendering.swiftMath
        let inColor = math.inlineImageInColor
        math.inlineImageInColor = { latex, theme, size, _, ground in inColor?(latex, theme, size, .black, ground) }
        try body(math)
    }

    /// Which texts can hold a space between two linked formulas
    /// (`FittingMathAttachment.hasSpaceBetweenLinkedFormulas`, read once per
    /// edit by `DocumentSelectionLayoutManager`: a text without one asks
    /// nothing per draw): one link with two formulas and white space between
    /// them, a no-break space too — not two links, a word between them, or
    /// formulas outside a link. And the layout manager follows an edit: ½a½
    /// in one link, drawn, then replaced in place by ½ ½ (the same length)
    /// draws a line under their space.
    @MainActor
    func testATextKnowsWhetherItHoldsASpaceBetweenLinkedFormulas() throws {
        try Self.withBlackFormulas { math in
            @MainActor func strings(_ markdown: String) -> [NSAttributedString] {
                viewStrings(markdown, .compact, zoom: 1, math: math)
            }
            @MainActor func has(_ markdown: String) -> Bool {
                strings(markdown).contains { FittingMathAttachment.hasSpaceBetweenLinkedFormulas(in: $0) }
            }
            XCTAssertTrue(has(#"hello [$x^2$ $y^2$](https://e.com) world"#), "one link, a space")
            XCTAssertTrue(has(#"hello [$x^2$&nbsp;$y^2$](https://e.com) world"#), "a no-break space")
            XCTAssertFalse(has(#"hello [$x^2$](https://e.com) [$y^2$](https://e.com) world"#),
                           "two links: the space between them is no link text")
            XCTAssertFalse(has(#"hello [$x^2$ and $y^2$](https://e.com) world"#), "a word between them")
            XCTAssertFalse(has(#"hello $x^2$ $y^2$ world"#), "no link")
            guard let letter = strings(#"hello [$\frac12$a$\frac12$](https://e.com) world"#).first,
                  let space = strings(#"hello [$\frac12$ $\frac12$](https://e.com) world"#).first else {
                return XCTFail("no text")
            }
            XCTAssertEqual(letter.length, space.length, "the edit keeps the text's length")
            let view = DrawnLines.laidOut(letter, width: 400)
            view.frame = NSRect(x: 0, y: 0, width: 400, height: 200)
            func draw() {
                guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else {
                    return XCTFail("no bitmap")
                }
                view.cacheDisplay(in: view.bounds, to: bitmap)
            }
            let first = FittingMathAttachment.spacePlansMadeForTesting
            draw()
            XCTAssertEqual(FittingMathAttachment.spacePlansMadeForTesting, first, "½a½: no space line")
            view.textStorage!.setAttributedString(space)
            draw()
            XCTAssertGreaterThan(FittingMathAttachment.spacePlansMadeForTesting, first,
                                 "½ ½ in its place: the line under their space")
        }
    }

    /// The white space between two formulas of one link is underlined on
    /// their line (round 6; the lead's window run of 2026-12-05 on the
    /// release head: AppKit set the space's line by the formulas' depth,
    /// about 2 pt under their words' line, where the page drew it level):
    /// every inner device column of the space has the line in the rows of
    /// the HIGHER of the two formulas' DRAWN lines (`drawSpaceUnderline`,
    /// after `levelOwnLines`; AppKit's line of the words a row of slack
    /// either way) and no ink outside them — drawn with room under the line,
    /// which a row's clip would hide. x² y² (the lead's case), with two
    /// spaces and a no-break space: where x² keeps the words' line, that
    /// line (where its words' cut would keep under half, rule H gives it
    /// its own row and the two own rows are levelled); ½ ½: one line under
    /// both; x² ½: the words' line (the deep formula steps lower, as beside
    /// words). Both spacings, the zoom ladder, 1x and 2x.
    @MainActor
    func testTheSpaceBetweenTwoLinkedFormulasIsUnderlinedOnTheirLine() throws {
        let cases = [("x² y²", #"hello [$x^2$ $y^2$](https://e.com) world"#),
                     ("x²  y²", #"hello [$x^2$&nbsp; $y^2$](https://e.com) world"#),
                     ("x²~y²", #"hello [$x^2$&nbsp;$y^2$](https://e.com) world"#),
                     ("½ ½", #"hello [$\frac12$ $\frac12$](https://e.com) world"#),
                     ("x² ½", #"hello [$x^2$ $\frac12$](https://e.com) world"#)]
        var drawnAsOwn = 0, checked = 0
        try Self.withBlackFormulas { math in
            for (name, markdown) in cases {
                for spacing in BodySpacing.allCases {
                    for zoom in [0.7, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0] as [CGFloat] {
                        for scale in [1, 2] as [CGFloat] {
                            let label = "\(name), \(spacing) @\(zoom) \(scale)x"
                            guard let string = viewStrings(markdown, spacing, zoom: zoom, math: math).first else {
                                XCTFail("\(label): no text"); continue
                            }
                            let recorded = FittingMathAttachment.plansRecordedForTesting
                            let recordedLines = FittingMathAttachment.drawnLinesRecordedForTesting
                            FittingMathAttachment.plansRecordedForTesting = []
                            FittingMathAttachment.drawnLinesRecordedForTesting = []
                            let drawn = Self.drawnBitmap(string, width: 400 * zoom, scale: scale, room: 12 * zoom)
                            let plans = FittingMathAttachment.plansRecordedForTesting ?? []
                            let lines = FittingMathAttachment.drawnLinesRecordedForTesting ?? []
                            FittingMathAttachment.plansRecordedForTesting = recorded
                            FittingMathAttachment.drawnLinesRecordedForTesting = recordedLines
                            let frames = FittingMathAttachment.linkUnderlineLooks(
                                of: drawn.view.layoutManager!, at: drawn.view.textContainerOrigin).map(\.frame)
                            guard plans.count == 2, lines.count == 2, frames.count == 2 else {
                                XCTFail("\(label): \(plans.count) plans, \(lines.count) lines, \(frames.count) formulas")
                                continue
                            }
                            let high = drawn.bitmap.pixelsHigh, wide = drawn.bitmap.pixelsWide
                            // Each DRAWN line's rows from the bitmap's top (after
                            // levelling, `levelOwnLines`): AppKit's words' line a
                            // row of slack either way, a filled one exact.
                            let bands = zip(plans, lines).map { plan, line -> (top: Int, rows: Range<Int>, words: Bool) in
                                let offset = plan.baselineRow < 0 ? high : 0
                                let band = (Int(line.rows.lowerBound) + offset)..<(Int(line.rows.upperBound) + offset)
                                return line.words ? (band.lowerBound, (band.lowerBound - 1)..<(band.upperBound + 1), true)
                                    : (band.lowerBound, band, false)
                            }
                            // `drawSpaceUnderline`: the higher line; level, the words'.
                            let higher = bands[0].top != bands[1].top ? bands.min { $0.top < $1.top }!
                                : (bands[0].words ? bands[0] : bands[1])
                            if name.hasPrefix("x²"), bands[0].words {
                                XCTAssertEqual(higher.rows, bands[0].rows, "\(label): the words' line, x²'s")
                            }
                            if !higher.words { drawnAsOwn += 1 }
                            let left = Int((frames[0].maxX * scale).rounded()) + 1
                            let right = Int((frames[1].minX * scale).rounded()) - 1
                            // (70 % at 1x: a space under three columns has no inner one.)
                            guard right > left else { continue }
                            checked += 1
                            let bytes = [UInt8](drawn.data), rowBytes = drawn.bitmap.bytesPerRow
                            func inked(_ x: Int, _ y: Int) -> Bool {
                                let at = y * rowBytes + x * 4
                                return (0..<3).contains { bytes[at + $0] < 230 }
                            }
                            let top = max(0, Int(frames.map(\.minY).min()! * scale))
                            var outside = Set<Int>()
                            for x in left..<min(right, wide) {
                                XCTAssertTrue(higher.rows.contains { $0 >= 0 && $0 < high && inked(x, $0) },
                                              "\(label): column \(x) of the space underlined on the line \(higher.rows)")
                                for y in top..<high where inked(x, y) && !higher.rows.contains(y) { outside.insert(y) }
                            }
                            XCTAssertTrue(outside.isEmpty,
                                          "\(label): nothing else under the space (line \(higher.rows)): rows \(outside.sorted())")
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(drawnAsOwn, 0, "½ ½: their own line across the space")
        XCTAssertGreaterThanOrEqual(checked, 200, "spaces checked (of 220)")
    }

    /// Deep formulas as link text where a line ends at their ink (Compact)
    /// or not (Comfortable): `F` is the formula.
    private static let deepLinkCases: [(name: String, markdown: String)] = [
        ("mid-line, words below", "[xxxx $F$ xxx](https://e.com)\\\nxxxx xxxx xxxx xxxx"),
        ("mid-line, capitals below", "[xxxx $F$ xxx](https://e.com)\\\nHdlk Hdlk Hdlk Hdlk"),
        ("mid-line, accented capitals below", "[xxxx $F$ xxx](https://e.com)\\\nÀÉÎ ÀÉÎ ÀÉÎ ÀÉÎ"),
        ("a paragraph's last line", "xxxx xxxx\\\n[xxxx $F$ xxx](https://e.com)"),
        ("two lines, a formula on each", "[xxxx $F$ xxx\\\nxxxx $F$ xxx](https://e.com)"),
        ("a list item", "- [xxxx $F$ xxx](https://e.com)\n- xxxx xxxx"),
        ("a quote", "> [xxxx $F$ xxx](https://e.com)\\\n> xxxx xxxx"),
        ("a quote's paragraph before another", "> [xxxx $F$ xxx](https://e.com)\n>\n> xxxx xxxx"),
        ("a heading", "## [xxxx $F$ xxx](https://e.com)"),
        ("a table cell", "| a | b |\n|---|---|\n| [xxxx $F$ xxx](https://e.com) | c |\n| d | e |"),
        // A deeper formula sets the line's bottom: F's own ink ends above it.
        ("beside a deeper formula, words below",
         "[xxxx $F$ and $\\sum_{k=0}^{n} k$ xxx](https://e.com)\\\nxxxx xxxx xxxx xxxx"),
        ("beside a deeper formula, accented capitals below",
         "[xxxx $F$ and $\\sum_{k=0}^{n} k$ xxx](https://e.com)\\\nÀÉÎÀÉÎ ÀÉÎÀÉÎ ÀÉÎÀÉÎ ÀÉÎÀÉÎ"),
    ]

    /// What the window draws is the plan it made, and never nothing (the
    /// lead's rule of 2026-12-04, round 5, rule A): p_n² and ½ as link text
    /// in every deep case (mid-line with words, capitals or accented
    /// capitals below, a paragraph's last line, two lines, a list item, a
    /// quote with a line or a paragraph after it, a heading, a table cell,
    /// beside a deeper sum — the sum's own underline included), at 100 % and
    /// 125 %, on 1× and 2×, in the pinned body fonts and both spacings — per
    /// linked formula (`plannedUnderlines`):
    /// - its plan keeps at least half of its columns, and so does the
    ///   drawing (underline pixels in the plan's rows);
    /// - every underline pixel under it lies in the plan's rows (a filled
    ///   line exactly there; AppKit's line of the words a row either way);
    /// - every gap of a line that is not its own (the words', the release's)
    ///   holds its ink: such a line is cut only where it crosses ink;
    /// - its plan's look is the one `linkUnderlineLooks` reports.
    /// The words' line cut around the ink (√x: a descender-sized dip), the
    /// formula's own line with air and tight (½: deep, round 6) and the
    /// release's each happen (the words' whole line: shallow formulas,
    /// `testOnlyADeepFormulasUnderlineChanges`).
    @MainActor
    func testALinkedFormulasUnderlineIsDrawnAsPlanned() throws {
        var happened = Set<String>()
        try Self.withBlackFormulas { math in
            for family in Self.installed(Self.pinnedFamilies) {
                for (formula, latex) in [("p_n^2", "p_n^2"), ("a half", #"\frac{1}{2}"#), ("a root", #"\sqrt{x}"#)] {
                    for (name, markdown) in Self.deepLinkCases {
                        let source = markdown.replacingOccurrences(of: "$F$", with: "$\(latex)$")
                        for spacing in BodySpacing.allCases {
                            for zoom in [1.0, 1.25] as [CGFloat] {
                                for scale in [1, 2] as [CGFloat] {
                                    let label = "\(family.isEmpty ? "system" : family) \(formula), \(name), \(spacing) @\(zoom) \(scale)x"
                                    var formulas = 0
                                    for string in viewStrings(source, spacing, zoom: zoom, math: math, bodyFamily: family) {
                                        for underline in Self.plannedUnderlines(string, width: 400 * zoom, scale: scale,
                                                                                label) {
                                            formulas += 1
                                            let look = Self.lookName(underline.look)
                                            happened.insert(String(look.prefix { $0 != "(" }))
                                            let at = "\(label) [\(look)]"
                                            XCTAssertEqual(underline.planned, underline.look, "\(at): the plan's look")
                                            XCTAssertGreaterThanOrEqual(underline.kept * 2, underline.whole,
                                                                        "\(at): the plan keeps half")
                                            XCTAssertGreaterThanOrEqual(underline.drawnColumns * 2, underline.columns - 2,
                                                                        "\(at): drawn across half of it")
                                            XCTAssertEqual(underline.outside, 0, "\(at): in the plan's rows")
                                            // An own line (with air or tight) is cut at other ink
                                            // only; every other line only at its own.
                                            if underline.look != .own && underline.look != .ownTight {
                                                XCTAssertEqual(underline.gapsWithoutInk, 0, "\(at): cut only at its ink")
                                            }
                                        }
                                    }
                                    let expected = name.hasPrefix("two lines") || name.hasPrefix("beside") ? 2 : 1
                                    XCTAssertEqual(formulas, expected, "\(label): its formulas")
                                }
                            }
                        }
                    }
                }
            }
        }
        for look in ["wordsCut", "own", "ownTight", "release"] {
            XCTAssertTrue(happened.contains(look), "\(look) happens: \(happened.sorted())")
        }
    }

    /// Only a formula whose ink reaches the words' line changes: a link of
    /// words and a formula whose ink stays above that line (x, y, n) draws
    /// exactly as the release (6b03eee, `drawsAsReleaseForTesting`), pixel
    /// for pixel, at 100 % and 125 %, on 1× and 2×, in the pinned body fonts
    /// and both spacings; a deep formula does change. (x², ϕ(n), y₁ reach
    /// the words' line at their feet, and a+b — centred lower for its b — on
    /// 2×: the line is cut there now, round 5, rule B.2 and C —
    /// `testALinkedFormulasUnderlineIsDrawnAsPlanned`.)
    @MainActor
    func testOnlyADeepFormulasUnderlineChanges() throws {
        try Self.withBlackFormulas { math in
            for family in Self.installed(Self.pinnedFamilies) {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    for scale in [1, 2] as [CGFloat] {
                        for spacing in BodySpacing.allCases {
                            let label = "\(family.isEmpty ? "system" : family) \(spacing) @\(zoom) \(scale)x"
                            let unchanged = ["A [link of words, long enough to wrap onto a second line here](https://e.com) and more.",
                                             "- [an item's link](https://e.com)\n\n> [a quoted link](https://e.com)"]
                                + ["x", "y", "n"].map { "Shallow [$\($0)$ xxxx](https://e.com) here." }
                            for markdown in unchanged {
                                for string in viewStrings(markdown, spacing, zoom: zoom, math: math, bodyFamily: family) {
                                    XCTAssertEqual(Self.drawn(string, width: 400 * zoom, scale: scale, asRelease: true),
                                                   Self.drawn(string, width: 400 * zoom, scale: scale, asRelease: false),
                                                   "\(label): \(markdown.prefix(28)) as the release")
                                }
                            }
                            // A fraction beside a deeper sum: at the line's bottom
                            // in the release, under its own ink now (both spacings).
                            let deep = viewStrings("[xxxx $\\frac{1}{2}$ and $\\sum_{k=0}^{n} k$ xxx](https://e.com)\\\nxxxx xxxx",
                                                   spacing, zoom: zoom, math: math, bodyFamily: family)
                            XCTAssertNotEqual(deep.map { Self.drawn($0, width: 400 * zoom, scale: scale, asRelease: true) },
                                              deep.map { Self.drawn($0, width: 400 * zoom, scale: scale, asRelease: false) },
                                              "\(label): a deep formula changes")
                        }
                    }
                }
            }
        }
    }

    /// An underline that lies under its formula's ink, in the top of the
    /// next line, is there however the view is redrawn: drawing only the
    /// next line's rect (a selection or a search match changing there; the
    /// formula on the third of five lines) draws the same pixels in that
    /// rect as drawing the whole text, from the plan the whole draw made
    /// (`testALinkUnderlineIsPlannedOncePerPlacement`).
    @MainActor
    func testAnUnderlineUnderTheInkSurvivesARedrawOfTheNextLine() throws {
        try Self.withBlackFormulas { math in
            for (formula, latex) in [("a fraction", #"\frac{1}{2}"#), ("a sum with limits", #"\sum_{k=0}^{n} k"#)] {
                for zoom in [1.0, 1.25] as [CGFloat] {
                    for scale in [1, 2] as [CGFloat] {
                        let label = "\(formula) @\(zoom) \(scale)x"
                        let markdown = "xxxx xxxx\\\nxxxx xxxx\\\n[xxxx $\(latex)$ xxx](https://e.com)\\\nxxxx xxxx xxxx xxxx\\\nxxxx xxxx"
                        guard let string = viewStrings(markdown, .compact, zoom: zoom, math: math).first
                        else { return XCTFail(label) }
                        let whole = Self.drawnBitmap(string, width: 400 * zoom, scale: scale)
                        let plans = FittingMathAttachment.underlinePlansMadeForTesting
                        let layout = whole.view.layoutManager!
                        // The formula's line and the one after it.
                        var lines: [NSRange] = []
                        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                            _, _, _, range, _ in lines.append(range)
                        }
                        guard lines.count == 5 else { return XCTFail("\(label): \(lines.count) lines") }
                        let next = layout.lineFragmentRect(forGlyphAt: lines[3].location, effectiveRange: nil)
                        // The next line alone, as the view redraws it: from a device
                        // pixel below the formula's line, so that line is not
                        // drawn (a rect touching it draws it too).
                        let rect = NSRect(x: 0, y: next.minY + 1 / scale, width: whole.view.bounds.width,
                                          height: next.height - 1 / scale)
                        let part = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * scale),
                                                    pixelsHigh: Int(rect.height * scale), bitsPerSample: 8,
                                                    samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                    colorSpaceName: .deviceRGB, bytesPerRow: Int(rect.width * scale) * 4,
                                                    bitsPerPixel: 32)!
                        part.size = rect.size
                        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                            whole.view.cacheDisplay(in: rect, to: part)
                        }
                        let rowBytes = whole.bitmap.bytesPerRow, top = Int(rect.minY * scale)
                        var differing = 0
                        for y in 0..<part.pixelsHigh where top + y < whole.bitmap.pixelsHigh {
                            for x in 0..<part.pixelsWide {
                                for channel in 0..<3 where abs(Int(part.bitmapData![y * part.bytesPerRow + x * 4 + channel])
                                    - Int(whole.bitmap.bitmapData![(top + y) * rowBytes + x * 4 + channel])) > 40 {
                                    differing += 1
                                }
                            }
                        }
                        XCTAssertEqual(differing, 0, "\(label): the next line redrawn alone")
                        // Redrawn: the plan made for the whole draw.
                        XCTAssertEqual(FittingMathAttachment.underlinePlansMadeForTesting, plans,
                                       "\(label): planned once per placement")
                    }
                }
            }
        }
    }

    /// The ladder (the lead's rule of 2026-12-04, round 5): fifteen
    /// formulas (p_n², f_g, √x, √y, √2, x_{i_{j_k}}, ½, ∫f, lim_n, x_i, x, y,
    /// ŷ, Σ, Σ with limits) as link text in seven contexts (a paragraph's line with its next
    /// line below, a paragraph's last line, alone in a paragraph, a list
    /// item, a table cell, a heading, a footnote), a regular and a bold link,
    /// in the pinned body fonts and both spacings, at every zoom from 70 % to
    /// 300 % in steps of ten, on 1× and 2× — as the window plans them
    /// (`plansRecordedForTesting`, no pixels):
    /// - ONE look per formula, weight, context, font and spacing, at every
    ///   zoom and scale (rule C: chosen in ems; the grid only places it);
    /// - every plan keeps at least half of the formula's width (rule A);
    /// - its ink's role (round 6, `EmFont.descenderSized`): ½, ∫f, lim_n, Σ
    ///   and Σ with limits are deep, every other formula descender-sized, in
    ///   every font and weight — one role per formula at every zoom;
    /// - a deep formula's line never runs through a glyph's body (the
    ///   lead's answer B): its looks are `deepLadderLooks`.
    /// In the pinned body fonts and Palatino (`ladderFamilies`).
    @MainActor
    func testALinkedFormulaKeepsOneLookOnTheLadder() throws {
        try Self.withBlackFormulas { math in
            for family in Self.installed(Self.ladderFamilies) {
                for bold in [false, true] {
                    for spacing in BodySpacing.allCases {
                        let label = "\(family.isEmpty ? "system" : family) \(bold ? "bold" : "regular") \(spacing)"
                        var looks: [String: Set<String>] = [:]
                        var roles: [String: Set<Bool>] = [:]
                        var leastShare: [String: (share: CGFloat, at: String)] = [:]
                        for step in 7...30 {
                            let zoom = CGFloat(step) / 10
                            autoreleasepool {
                                let strings = viewStrings(Self.ladderMarkdown(bold: bold), spacing, zoom: zoom,
                                                          math: math, bodyFamily: family)
                                for string in strings {
                                    let view = DrawnLines.laidOut(string, width: 400 * zoom)
                                    for scale in [1, 2] as [CGFloat] {
                                        for (key, plan) in Self.ladderPlans(view, scale: scale, label) {
                                            looks[key, default: []].insert(Self.lookName(plan.look))
                                            roles[key, default: []].insert(plan.deep)
                                            let share = plan.kept / max(plan.whole, 1)
                                            if share < leastShare[key]?.share ?? .infinity {
                                                leastShare[key] = (share, "@\(zoom) \(scale)x")
                                            }
                                        }
                                    }
                                }
                                // This zoom's pictures are not drawn again: let
                                // them go (the process stays small).
                                MathFormula.resetCachesForTesting()
                            }
                            Self.releaseDrawnViews()
                        }
                        XCTAssertEqual(looks.count, Self.ladderFormulas.count * Self.ladderContexts.count,
                                       "\(label): every formula in every context")
                        for (key, found) in looks.sorted(by: { $0.key < $1.key }) {
                            XCTAssertEqual(found.count, 1, "\(label) \(key): one look at every zoom and scale, not \(found.sorted())")
                            let formula = String(key.drop { $0 != " " }.dropFirst())
                            XCTAssertEqual(roles[key], [Self.deepLadderFormulas.contains(formula)],
                                           "\(label) \(key): deep only for ½, ∫f, lim_n and the sums")
                            if let allowed = Self.deepLadderLooks[formula] {
                                XCTAssertTrue(found.isSubset(of: allowed),
                                              "\(label) \(key): \(found.sorted()), not a line through a glyph's body")
                            }
                            if let least = leastShare[key] {
                                XCTAssertGreaterThanOrEqual(least.share, 0.5, "\(label) \(key) \(least.at): at least half kept")
                            }
                        }
                    }
                }
            }
        }
    }

    /// The ladder's lines on the ink (round 8, rev-u4's S-3): look names
    /// alone let B-3 through (Times New Roman bold, Comfortable, last lines:
    /// the line through p_n²'s subscript, fused with Σ's bar). The ladder
    /// in the system face, Times New Roman, Helvetica Neue and Palatino, a
    /// regular and a bold link, both spacings, at 80, 160 and 300 %, 1x and
    /// 2x: every linked formula's line lies on no more of its ink than the
    /// release's line at the same placement (`assertNoMoreInkThanTheRelease`,
    /// item 1's invariant). A family missing on this Mac is skipped, never
    /// failed (CI).
    @MainActor
    func testTheLaddersLinesLieOnNoMoreInkThanTheRelease() throws {
        var checked = 0
        try Self.withBlackFormulas { math in
            for family in Self.installed(["", "Times New Roman", "Helvetica Neue", "Palatino"]) {
                for bold in [false, true] {
                    for spacing in BodySpacing.allCases {
                        for zoom in [0.8, 1.6, 3.0] as [CGFloat] {
                            autoreleasepool {
                                let strings = viewStrings(Self.ladderMarkdown(bold: bold), spacing, zoom: zoom,
                                                          math: math, bodyFamily: family)
                                for (block, string) in strings.enumerated() {
                                    for scale in [1, 2] as [CGFloat] {
                                        let label = "\(family.isEmpty ? "system" : family) \(bold ? "bold" : "regular") "
                                            + "\(spacing) @\(zoom) \(scale)x block \(block)"
                                        Self.assertNoMoreInkThanTheRelease(string, width: 400 * zoom, scale: scale, label)
                                        checked += 1
                                    }
                                }
                                MathFormula.resetCachesForTesting()
                            }
                            Self.releaseDrawnViews()
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 24 * 2, "drawn (the system face alone: every block twice per zoom)")
    }

    /// The page chooses the window's look (rule D): the ladder exported as
    /// PDF (always Compact), a regular and a bold link, in the pinned body
    /// fonts — every linked formula's look on the page
    /// (`PrintedFormula.LinkUnderline.looksRecordedForTesting`) is the one
    /// the window chooses for it in Compact (at 100 %: one look at every
    /// zoom, `testALinkedFormulaKeepsOneLookOnTheLadder`).
    @MainActor
    func testThePageChoosesTheWindowsLook() async throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        for family in Self.installed(Self.pinnedFamilies) {
            for bold in [false, true] {
                let label = "\(family.isEmpty ? "system" : family) \(bold ? "bold" : "regular")"
                let (window, printed) = await windowAndPageLooks(Self.ladderMarkdown(bold: bold), family: family, label)
                XCTAssertEqual(window.count, Self.ladderFormulas.count * Self.ladderContexts.count, "\(label): the window's")
                XCTAssertEqual(Set(printed.keys), Set(window.keys), "\(label): the same formulas printed")
                for (key, look) in window.sorted(by: { $0.key < $1.key }) {
                    XCTAssertEqual(printed[key], [look], "\(label) \(key): the page's look is the window's")
                }
            }
        }
    }

    /// The page chooses the window's look in a table's header cells and in
    /// right-to-left text too (round 7). Header cells (rev-u3's S2): the
    /// header row is raised to its weight after conversion
    /// (`TableTextBuilder.raiseToHeaderWeight`), and now its formulas' link
    /// font with it — the window read the regular font's metrics where the
    /// page read the semibold's: x², j and \vec{v} took `.own` on paper and
    /// `.wordsCut` in the window, \sum_i and the large fraction two other
    /// pairs. Round 8 (the lead's decision on rev-u4's B-4): both choose the
    /// look with the REGULAR link font, as in a body cell; the header's
    /// weight gives only the line's thickness (`FittingMathAttachment
    /// .withLineFont`, `HeaderWeightAttribute` on paper). Right to left (S1): the page
    /// counts what follows a formula on its line in the text's order, on its
    /// LEFT (`PrintedFormula.LinkUnderline.plan`) — counted on its right it
    /// found nothing, and the next paragraph's line set `nextIsParagraph`: ½
    /// own on paper, tight in the window. rev-u3's 30 formulas in a header
    /// cell; its five right-to-left formulas and a left-to-right ½, each
    /// followed by another paragraph.
    @MainActor
    func testThePageChoosesTheWindowsLookInHeaderCellsAndRightToLeftText() async throws {
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let header = Self.headerCellFormulas.enumerated().map { index, formula in
            "| A [link $\(formula)$ here](https://e.com/h\(index)) and | b |\n|---|---|\n| a | b |"
        }.joined(separator: "\n\n")
        let rightToLeft = ([#"\frac12"#, #"\sum_i"#, #"\int_0^1 f"#, #"\binom{n}{k}"#, #"\dfrac{1}{2}"#].enumerated().map {
            "ט [$\($1)$ שלום עולם](https://e.com/r\($0)) עוד מילים כאן."
        } + [#"word [$\frac12$ hello world](https://e.com/l0) more words here."#])
            .map { $0 + "\n\nNext paragraph gjpq here." }.joined(separator: "\n\n")
        for family in Self.installed(Self.pinnedFamilies) {
            for (name, markdown, count) in [("header cells", header, Self.headerCellFormulas.count),
                                            ("right to left", rightToLeft, 6)] {
                let label = "\(family.isEmpty ? "system" : family) \(name)"
                let (window, printed) = await windowAndPageLooks(markdown, family: family, label)
                XCTAssertEqual(window.count, count, "\(label): the window's")
                XCTAssertEqual(Set(printed.keys), Set(window.keys), "\(label): the same formulas printed")
                for (key, look) in window.sorted(by: { $0.key < $1.key }) {
                    XCTAssertEqual(printed[key], [look], "\(label) \(key): the page's look is the window's")
                }
            }
        }
    }

    /// rev-u3's thirty formulas (its header cells, its alone sweep).
    private static let headerCellFormulas = [
        #"\frac{\frac{a}{b}}{c}"#, #"\dfrac{1}{2}"#, #"\binom{n}{k}"#, #"\sqrt[3]{x}"#,
        #"\begin{pmatrix}a\\b\end{pmatrix}"#, #"\underbrace{a+b}_{n}"#, #"\overline{x}"#, #"\vec{v}"#, #"\text{gy}"#,
        #"\int_0^1 f"#, #"\prod_{i=1}^n x_{i_{j_k}}"#, #"\frac{\sum_{i=1}^{n} x_i}{\prod_{j=1}^{m} y_j}"#, "g", "j", "Q",
        #"\left(\frac12\right)"#, "x^{2^{2}}", #"\lim_{x\to 0}"#, #"\sum_i"#, #"\bigcup_{i}"#, #"\sqrt{\frac{a}{b}}"#,
        #"a_{\text{max}}"#, #"\frac{1}{\sqrt{2}}"#, "p_n^2", #"\frac12"#, "f_g", #"\sqrt{x}"#, "y", "x^2",
    ]

    /// The looks of `markdown`'s linked formulas, keyed "link formula" (the
    /// link's last path component): the window's (Compact, 100 %, `family`)
    /// and the page's (Export as PDF: every look it chose for the key).
    @MainActor
    private func windowAndPageLooks(_ markdown: String, family: String, _ label: String) async
        -> (window: [String: String], printed: [String: Set<String>]) {
        var window: [String: String] = [:]
        for string in viewStrings(markdown, .compact, zoom: 1, math: .swiftMath, bodyFamily: family) {
            let view = DrawnLines.laidOut(string, width: 400)
            let looks = FittingMathAttachment.linkUnderlineLooks(of: view.layoutManager!, at: view.textContainerOrigin)
            let links = Self.ladderLinks(view)
            for entry in looks {
                window["\(links[ObjectIdentifier(entry.formula)] ?? "?") \(entry.formula.linkUnderline?.formula ?? "?")"]
                    = Self.lookName(entry.look)
            }
        }
        let previousLooks = PrintedFormula.LinkUnderline.looksRecordedForTesting
        PrintedFormula.LinkUnderline.looksRecordedForTesting = []
        defer { PrintedFormula.LinkUnderline.looksRecordedForTesting = previousLooks }
        let options = ExportOptions.standard(fonts: DocumentFonts(body: family, code: ""))
        let document = await PrintPreparation.prepare(documentText: markdown, options: options) { _ in
            DiagramPictures.Collected()
        }
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(document), label)
        var printed: [String: Set<String>] = [:]
        for entry in PrintedFormula.LinkUnderline.looksRecordedForTesting ?? [] {
            printed["\(entry.link) \(entry.formula)", default: []].insert(Self.lookName(entry.look))
        }
        return (window, printed)
    }

    /// A formula alone on its paragraph's LAST line keeps its whole line in
    /// the window, drawn with no room under the text (round 7, rev-u3's B1:
    /// a row's clip ends at its text; the pins drew 12 pt × zoom more, which
    /// hid it). 547ad2a drew AppKit's rows for the words' looks without
    /// asking where the row ends (only `.own` was kept in it) and read the
    /// raise from the font's ascender, descender and leading (Palatino: 0.15
    /// em of raise TextKit's line does not have): ∛x alone in Compact at
    /// 80 % lost its line, a_max in Palatino Comfortable at every zoom. Now
    /// a words' band that ends past the row's last device row is the own
    /// line kept in it (`makePlan`) and the raise is read from TextKit's
    /// line (`raiseInEms(multiple:font:)`). Alone, after a hard break, in a
    /// quote, in an item; the system face, Palatino, Georgia; both spacings;
    /// 80, 100, 160 and 220 %; 1x and 2x: every row of the planned line lies
    /// inside the drawn text and holds the line over at least half of the
    /// formula's columns. Round 8 (rev-u4's S-3): the system face, Palatino,
    /// Georgia and Helvetica Neue in a regular link, Times New Roman in a
    /// regular and a bold one (B-3), and the line lies on no more of the
    /// formula's ink than the release's at the same placement
    /// (`assertNoMoreInkThanTheRelease`). A family missing on this Mac is
    /// skipped, never failed (CI).
    @MainActor
    func testAFormulaOnALastLineKeepsItsWholeLine() {
        let formulas = [#"\sqrt[3]{x}"#, #"a_{\text{max}}"#, "x^2", #"\vec{v}"#, "j", "x^{2^2}"]
        let contexts: [(name: String, make: (String) -> String)] = [
            ("alone", { "[$\($0)$](https://e.com/a)" }),
            ("after a hard break", { "words before\\\n[$\($0)$](https://e.com/b)" }),
            ("in a quote", { "> [$\($0)$](https://e.com/c)" }),
            ("in an item", { "- [$\($0)$](https://e.com/d)" }),
        ]
        var checked = 0
        let faces = Self.installed(["", "Palatino", "Georgia", "Helvetica Neue", "Times New Roman"]).flatMap { family in
            (family == "Times New Roman" ? [false, true] : [false]).map { (family: family, bold: $0) }
        }
        Self.withBlackFormulas { math in
            for (family, bold) in faces {
                for spacing in BodySpacing.allCases {
                    for zoom in [0.8, 1.0, 1.6, 2.2] as [CGFloat] {
                        autoreleasepool {
                            for formula in formulas {
                                for (context, make) in contexts {
                                    let markdown = make(formula)
                                    guard let string = viewStrings(bold ? "**\(markdown)**" : markdown, spacing, zoom: zoom,
                                                                   math: math, bodyFamily: family).first else {
                                        XCTFail("\(markdown): no text"); continue
                                    }
                                    for scale in [1, 2] as [CGFloat] {
                                        let label = "\(family.isEmpty ? "system" : family)\(bold ? " bold" : "") \(spacing) "
                                            + "@\(zoom) \(scale)x \(formula) \(context)"
                                        checked += 1
                                        Self.assertWholeLastLine(string, zoom: zoom, scale: scale, label)
                                        Self.assertNoMoreInkThanTheRelease(string, width: 400 * zoom, scale: scale, label)
                                    }
                                }
                            }
                            MathFormula.resetCachesForTesting()
                        }
                        Self.releaseDrawnViews()
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 384, "drawn (the system face alone: 384)")
    }

    /// Rule H in the window (round 8, rev-u4's B-2): no piece of a linked
    /// formula's line is left enclosed by the formula's own ink
    /// (`inkAgainstTheRelease`'s `enclosed`: the bar of a sigma, the inside
    /// of a cup) under Σ and ∏ with limits and ⋃ with a subscript, alone, in
    /// an item and on a last line, in Palatino on Comfortable and the system
    /// face on both spacings, at three zooms, 1x and 2x. The control: with
    /// the islands kept (`keepsIslandsForTesting`) the same drawings hold
    /// enclosed pieces. And the two lines rev-u4 found cut too eagerly (S-2:
    /// a wide formula with no ink below its line inside it, a subscript word
    /// on a last line) are drawn exactly as with the islands kept: rule H
    /// takes nothing of them.
    @MainActor
    func testNoPieceOfALinkedFormulasLineIsEnclosedByItsInk() {
        let formulas = [#"\sum_{i=1}^{n}"#, #"\bigcup_{i}"#, #"\prod_{i=1}^n"#]
        let contexts: [(name: String, make: (String) -> String)] = [
            ("alone", { "[$\($0)$](https://e.com/alone)" }),
            ("in an item", { "- [$\($0)$](https://e.com/item)" }),
            ("on a last line", { "words before\\\nA [link $\($0)$ here](https://e.com/last) and" }),
        ]
        let untouched = ["A long line of words before the formula goes on [link $a+b+c+d+e+f+g+h$ here](https://e.com/ww) and more",
                         "[words gypsy\\\n$a_{\\text{max}}$](https://e.com/wraphb)"]
        let faces = Self.installed(["Palatino"]).map { (family: $0, spacing: BodySpacing.comfortable) }
            + BodySpacing.allCases.map { (family: "", spacing: $0) }
        var checked = 0, keptEnclosed = 0
        defer { FittingMathAttachment.keepsIslandsForTesting = false }
        Self.withBlackFormulas { math in
            for (family, spacing) in faces {
                for zoom in [0.8, 1.0, 1.6] as [CGFloat] {
                    autoreleasepool {
                        for scale in [1, 2] as [CGFloat] {
                            let face = "\(family.isEmpty ? "system" : family) \(spacing) @\(zoom) \(scale)x"
                            for formula in formulas {
                                for (context, make) in contexts {
                                    // A fresh text each time: an attachment keeps its plans.
                                    for islands in [false, true] {
                                        FittingMathAttachment.keepsIslandsForTesting = islands
                                        guard let string = viewStrings(make(formula), spacing, zoom: zoom, math: math,
                                                                       bodyFamily: family).first else {
                                            XCTFail("\(formula) \(context): no text"); continue
                                        }
                                        let enclosed = Self.inkAgainstTheRelease(string, width: 400 * zoom, scale: scale)
                                            .reduce(0) { $0 + $1.enclosed }
                                        if islands {
                                            keptEnclosed += enclosed
                                        } else {
                                            checked += 1
                                            XCTAssertEqual(enclosed, 0, "\(face) \(formula) \(context): enclosed pieces")
                                        }
                                    }
                                }
                            }
                            for markdown in untouched {
                                var drawings: [Data] = []
                                for islands in [false, true] {
                                    FittingMathAttachment.keepsIslandsForTesting = islands
                                    if let string = viewStrings(markdown, spacing, zoom: zoom, math: math,
                                                                bodyFamily: family).first {
                                        drawings.append(Self.drawn(string, width: 400 * zoom, scale: scale))
                                    }
                                }
                                XCTAssertTrue(drawings.count == 2 && drawings[0] == drawings[1],
                                              "\(face) \(markdown): rule H took a piece of its line")
                            }
                            FittingMathAttachment.keepsIslandsForTesting = false
                        }
                        MathFormula.resetCachesForTesting()
                    }
                    Self.releaseDrawnViews()
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 108, "drawn (the system face alone: 108)")
        XCTAssertGreaterThan(keptEnclosed, 0, "control: with the islands kept, pieces inside the formulas' ink")
    }

    /// B-1 (round 8, rev-u4): a linked formula's line moves up only where
    /// the view really clips it — the text view's own bottom (in a table
    /// cell, the cell's bottom inside its border; `InkAround.clipBottom`) —
    /// drawn into a text view placed at a fractional origin (y 3.3 in a
    /// flipped box, as a row of the list may stand on the device) as high as
    /// its text (`ceil(usedRect)`, `exactHeight`). Clipped there: ∛x alone in
    /// the system face on Compact at 80 % and a_max alone in Palatino on
    /// Comfortable — the line ends at or above the view's last device row,
    /// every row of a filled one drawn over at least half of the formula's
    /// columns; with the clip not read (`ignoresClipForTesting`, the
    /// control) one of them ends past that row. With room below (rev-u4's
    /// lines the clamp moved: a term's definition in Helvetica Neue at 70 %,
    /// a footnote in Times New Roman at 80 %, √2 in a table cell, all on
    /// Compact): the lines exactly as with the clip not read.
    @MainActor
    func testALinkedFormulasLineMovesOnlyWhereTheViewClipsIt() {
        typealias Case = (markdown: String, family: String, spacing: BodySpacing, zoom: CGFloat)
        let clipped: [Case] = [
            ("[$\\sqrt[3]{x}$](https://e.com/c)", "", .compact, 0.8),
            ("[$a_{\\text{max}}$](https://e.com/a)", "Palatino", .comfortable, 1.0),
        ]
        let roomy: [Case] = [
            ("Term\n: [$x^2$](https://e.com/t)", "Helvetica Neue", .compact, 0.7),
            ("Text[^1].\n\n[^1]: A [$a_{\\text{max}}$](https://e.com/fn) note.", "Times New Roman", .compact, 0.8),
            ("| h | k |\n|---|---|\n| [$\\sqrt{2}$](https://e.com/m) | x |\n| b | gypsy |", "", .compact, 1.0),
        ]
        let present = Set(Self.installed(["", "Palatino", "Helvetica Neue", "Times New Roman"]))
        defer { FittingMathAttachment.ignoresClipForTesting = false }
        var checked = 0, pastTheEdge = 0
        Self.withBlackFormulas { math in
            @MainActor func drawn(_ item: Case, scale: CGFloat, readsClip: Bool)
                -> [(lines: [(words: Bool, rows: Range<Int>)], frames: [CGRect], bytes: [UInt8], rowBytes: Int, edge: CGFloat)] {
                FittingMathAttachment.ignoresClipForTesting = !readsClip
                var views: [(lines: [(words: Bool, rows: Range<Int>)], frames: [CGRect], bytes: [UInt8], rowBytes: Int,
                             edge: CGFloat)] = []
                for string in viewStrings(item.markdown, item.spacing, zoom: item.zoom, math: math,
                                          bodyFamily: item.family) {
                    let view = Self.drawnAtAFractionalOrigin(string, width: 400 * item.zoom, scale: scale)
                    if !view.frames.isEmpty { views.append(view) }
                }
                return views
            }
            for item in clipped where present.contains(item.family) {
                for scale in [1, 2] as [CGFloat] {
                    let label = "\(item.family.isEmpty ? "system" : item.family) \(item.spacing) @\(item.zoom) \(scale)x \(item.markdown)"
                    let now = drawn(item, scale: scale, readsClip: true), free = drawn(item, scale: scale, readsClip: false)
                    guard now.count == 1, free.count == 1, let view = now.first, view.lines.count == 1,
                          view.frames.count == 1, let line = view.lines.first, let frame = view.frames.first else {
                        XCTFail("\(label): \(now.count) | \(free.count) texts with formulas, lines "
                                + "\(now.map(\.lines.count)) | \(free.map(\.lines.count)), frames \(now.map(\.frames.count))")
                        continue
                    }
                    checked += 1
                    let edge = Int(view.edge.rounded(.down))
                    XCTAssertLessThanOrEqual(line.rows.upperBound, edge, "\(label): its line on rows \(line.rows)")
                    if free.first?.lines.first.map({ $0.rows.upperBound > edge }) == true { pastTheEdge += 1 }
                    guard !line.words else { continue }
                    let columns = max(0, Int((frame.minX * scale).rounded()))..<Int((frame.maxX * scale).rounded())
                    for row in line.rows {
                        let lined = columns.filter { x in
                            let at = row * view.rowBytes + x * 4
                            return Int(view.bytes[at + 2]) - Int(view.bytes[at]) > 40
                        }.count
                        XCTAssertGreaterThanOrEqual(lined * 2, columns.count,
                                                    "\(label): row \(row) of \(line.rows) drawn (\(lined) of \(columns.count))")
                    }
                }
            }
            for item in roomy where present.contains(item.family) {
                for scale in [1, 2] as [CGFloat] {
                    let label = "\(item.family.isEmpty ? "system" : item.family) \(item.spacing) @\(item.zoom) \(scale)x \(item.markdown)"
                    func rows(_ views: [(lines: [(words: Bool, rows: Range<Int>)], frames: [CGRect], bytes: [UInt8],
                                         rowBytes: Int, edge: CGFloat)]) -> [[Int]] {
                        views.flatMap { $0.lines.map { [$0.words ? 1 : 0, $0.rows.lowerBound, $0.rows.upperBound] } }
                    }
                    let now = rows(drawn(item, scale: scale, readsClip: true))
                    checked += 1
                    XCTAssertFalse(now.isEmpty, "\(label): no line drawn")
                    XCTAssertEqual(now, rows(drawn(item, scale: scale, readsClip: false)), "\(label): moved by the clip")
                }
            }
            MathFormula.resetCachesForTesting()
            Self.releaseDrawnViews()
        }
        XCTAssertGreaterThanOrEqual(checked, 6, "drawn (the system face alone: 6)")
        XCTAssertGreaterThan(pastTheEdge, 0, "control: with the clip not read, a line ends past the view")
    }

    /// `string` in a text view as high as its text plus `room`, placed at
    /// y 3.3 in a flipped box and drawn at `scale`: each linked formula's
    /// line as drawn (`drawnLinesRecordedForTesting`, rows of the box's
    /// bitmap from its top), the formulas' frames (the view's x is the
    /// box's), the bitmap's bytes, and the view's bottom in device rows.
    @MainActor
    private static func drawnAtAFractionalOrigin(_ string: NSAttributedString, width: CGFloat, scale: CGFloat,
                                                 room: CGFloat = 0)
        -> (lines: [(words: Bool, rows: Range<Int>)], frames: [CGRect], bytes: [UInt8], rowBytes: Int, edge: CGFloat) {
        final class Flipped: NSView { override var isFlipped: Bool { true } }
        let view = DrawnLines.laidOut(string, width: width)
        view.linkTextAttributes = [:]
        view.drawsBackground = true
        view.backgroundColor = .white
        let top: CGFloat = 3.3
        let height = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height) + room
        view.frame = NSRect(x: 0, y: top, width: width, height: height)
        let high = Int(((top + height) * scale).rounded(.up)), wide = Int(width * scale)
        let box = Flipped(frame: NSRect(x: 0, y: 0, width: width, height: CGFloat(high) / scale))
        box.addSubview(view)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: wide, pixelsHigh: high, bitsPerSample: 8,
                                      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: wide * 4, bitsPerPixel: 32)!
        bitmap.size = box.bounds.size
        let recorded = FittingMathAttachment.drawnLinesRecordedForTesting
        FittingMathAttachment.drawnLinesRecordedForTesting = []
        defer { FittingMathAttachment.drawnLinesRecordedForTesting = recorded }
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { box.cacheDisplay(in: box.bounds, to: bitmap) }
        var lines = (FittingMathAttachment.drawnLinesRecordedForTesting ?? []).map { line -> (words: Bool, rows: Range<Int>) in
            let offset = line.rows.lowerBound < 0 ? high : 0
            return (line.words, (Int(line.rows.lowerBound) + offset)..<(Int(line.rows.upperBound) + offset))
        }
        let frames = FittingMathAttachment.linkUnderlineLooks(of: view.layoutManager!, at: view.textContainerOrigin)
            .map(\.frame)
        // The box's `cacheDisplay` first draws the text view once more, on
        // a grid of its own (rows that do not depend on `scale`): the
        // bitmap's lines are the last ones (the pixels checked prove it).
        if lines.count > frames.count { lines = Array(lines.suffix(frames.count)) }
        return (lines, frames, [UInt8](Data(bytes: bitmap.bitmapData!, count: wide * 4 * high)), wide * 4,
                (top + height) * scale)
    }

    /// Levelling in the window (round 8, the lead's decision;
    /// `levelOwnLines`): own lines of one link's formulas on one line,
    /// joined by white space only, are drawn at the deepest of them where
    /// the deepest and the shallowest lie at most 3 pt apart and each fits
    /// its own room (`PlanRecord.own`); a run of three as a whole. Every
    /// line drawn is where that rule puts the plans (`plansRecordedForTesting`,
    /// made before levelling; `drawnLinesRecordedForTesting`, after): p_n²
    /// f_g, ½ f_g, ∫₀¹ Σᵢ and p_n² f_g y; a word between two formulas and a
    /// wrap: as planned. The system face and Palatino, both spacings, four
    /// zooms, 1x and 2x. The control: with the levelling off
    /// (`skipsLevellingForTesting`) the drawing misses the rule somewhere.
    @MainActor
    func testOwnLinesOfOneLinkAreDrawnAtOneDepth() {
        let cases: [(name: String, markdown: String, joined: Bool)] = [
            ("p_n² f_g", "hello [$p_n^2$ $f_g$](https://e.com/1) world.", true),
            ("½ f_g", "hello [$\\frac12$ $f_g$](https://e.com/2) world.", true),
            ("∫ Σ", "hello [$\\int_0^1$ $\\sum_i$](https://e.com/3) world.", true),
            ("p_n² f_g y", "hello [$p_n^2$ $f_g$ $y$](https://e.com/4) world.", true),
            ("a word between", "hello [$p_n^2$ and $f_g$](https://e.com/5) world.", false),
            ("a wrap", "hello [$p_n^2$\\\n$f_g$](https://e.com/6) world.", false),
        ]
        let previous = (FittingMathAttachment.plansRecordedForTesting, FittingMathAttachment.drawnLinesRecordedForTesting)
        defer {
            FittingMathAttachment.skipsLevellingForTesting = false
            FittingMathAttachment.plansRecordedForTesting = previous.0
            FittingMathAttachment.drawnLinesRecordedForTesting = previous.1
        }
        var levelled: [String: Int] = [:], missedUnlevelled = 0, checked = 0
        Self.withBlackFormulas { math in
            for family in Self.installed(["", "Palatino"]) {
                for spacing in BodySpacing.allCases {
                    for zoom in [0.8, 1.0, 1.6, 2.2] as [CGFloat] {
                        autoreleasepool {
                            for scale in [1, 2] as [CGFloat] {
                                for (name, markdown, joined) in cases {
                                    for levels in [true, false] {
                                        let label = "\(family.isEmpty ? "system" : family) \(spacing) @\(zoom) \(scale)x \(name)"
                                        FittingMathAttachment.skipsLevellingForTesting = !levels
                                        guard let string = viewStrings(markdown, spacing, zoom: zoom, math: math,
                                                                       bodyFamily: family).first else {
                                            XCTFail("\(label): no text"); continue
                                        }
                                        FittingMathAttachment.plansRecordedForTesting = []
                                        FittingMathAttachment.drawnLinesRecordedForTesting = []
                                        _ = Self.drawn(string, width: 400 * zoom, scale: scale)
                                        let plans = FittingMathAttachment.plansRecordedForTesting ?? []
                                        let drawn = (FittingMathAttachment.drawnLinesRecordedForTesting ?? []).map(\.rows)
                                        guard plans.count >= 2, drawn.count == plans.count else {
                                            XCTFail("\(label): \(plans.count) plans, \(drawn.count) lines"); continue
                                        }
                                        // The rule, on the plans.
                                        var expected = plans.map(\.band), start = 0
                                        while joined, start < plans.count {
                                            var end = start + 1
                                            while end < plans.count, plans[end - 1].own != nil, plans[end].own != nil { end += 1 }
                                            defer { start = end }
                                            guard end - start > 1 else { continue }
                                            let run = start..<end
                                            let tops = run.map { plans[$0].band.lowerBound }
                                            let deepest = tops.max()!, step = deepest - tops.min()!
                                            let thick = { (index: Int) in plans[index].band.upperBound - plans[index].band.lowerBound }
                                            guard step > 0, step <= 3 * scale + 0.001,
                                                  run.allSatisfy({ deepest + thick($0) <= plans[$0].own! }) else { continue }
                                            for index in run { expected[index] = deepest..<(deepest + thick(index)) }
                                        }
                                        if levels {
                                            checked += 1
                                            XCTAssertEqual(drawn, expected, "\(label): planned \(plans.map(\.band)), rooms "
                                                           + "\(plans.map { $0.own.map { "\($0)" } ?? "-" })")
                                            if expected != plans.map(\.band) { levelled[name, default: 0] += 1 }
                                        } else if drawn != expected {
                                            missedUnlevelled += 1
                                        }
                                    }
                                }
                            }
                            MathFormula.resetCachesForTesting()
                        }
                        Self.releaseDrawnViews()
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 96, "drawn (the system face alone: 96)")
        XCTAssertGreaterThan(missedUnlevelled, 0, "control: with the levelling off, lines off the rule; levelled \(levelled)")
        XCTAssertNil(levelled["a word between"], "a word between: never levelled")
        XCTAssertNil(levelled["a wrap"], "a wrap: never levelled")
    }

    /// The ink a line is placed by is read per size (round 8, `EmInk.key`
    /// holds the em's size): a formula's line never depends on the zoom
    /// drawn first. f_g in a list item drawn at 100 % 2x after a fresh start
    /// and after the same item at 70 % 2x: the same pixels, in the system
    /// face, Palatino and Times New Roman on both spacings. The control:
    /// with the size left out of the key (`keysInkWithoutSizeForTesting`,
    /// 421bf35's key) 70 %'s reading is handed on and one drawing differs.
    @MainActor
    func testALinkedFormulasLineDoesNotDependOnTheZoomDrawnFirst() {
        let markdown = "- [$f_g$](https://e.com/item) and words"
        defer {
            FittingMathAttachment.keysInkWithoutSizeForTesting = false
            FittingMathAttachment.EmInk.forgetAllForTesting()
        }
        var checked = 0, differedWithoutSize = 0
        Self.withBlackFormulas { math in
            @MainActor func drawn(_ family: String, _ spacing: BodySpacing, after first: CGFloat?) -> Data? {
                FittingMathAttachment.EmInk.forgetAllForTesting()
                MathFormula.resetCachesForTesting()
                if let first, let string = viewStrings(markdown, spacing, zoom: first, math: math, bodyFamily: family).first {
                    _ = Self.drawn(string, width: 400 * first, scale: 2)
                }
                guard let string = viewStrings(markdown, spacing, zoom: 1, math: math, bodyFamily: family).first else {
                    return nil
                }
                return Self.drawn(string, width: 400, scale: 2)
            }
            for family in Self.installed(["", "Palatino", "Times New Roman"]) {
                for spacing in BodySpacing.allCases {
                    autoreleasepool {
                        let label = "\(family.isEmpty ? "system" : family) \(spacing)"
                        for withoutSize in [false, true] {
                            FittingMathAttachment.keysInkWithoutSizeForTesting = withoutSize
                            guard let fresh = drawn(family, spacing, after: nil),
                                  let afterwards = drawn(family, spacing, after: 0.7) else {
                                XCTFail("\(label): no text"); continue
                            }
                            if withoutSize {
                                if fresh != afterwards { differedWithoutSize += 1 }
                            } else {
                                checked += 1
                                XCTAssertEqual(fresh, afterwards, "\(label): f_g at 100 % 2x drawn otherwise after 70 %")
                            }
                        }
                        FittingMathAttachment.keysInkWithoutSizeForTesting = false
                    }
                    Self.releaseDrawnViews()
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 2)
        XCTAssertGreaterThan(differedWithoutSize, 0, "control: without the size in the key, a drawing depends on the order")
    }

    /// B-3 (round 8, rev-u4): a bold link's formula on a last line in Times
    /// New Roman on Comfortable — p_n² and Σ — lies on no more of its ink
    /// than the release's line (`inkAgainstTheRelease`): AppKit's line ran
    /// through the subscript at every zoom. The cause: the raise floored to
    /// whole units of 64 an em (Times' 7.81 taken as 7: the bold line's
    /// thickness then missed its own row by that unit); it is rounded to the
    /// nearest. Without the guard the fixed raise alone keeps every line off
    /// the ink (on it no more than the release's + 1; a tight own line may
    /// stand beside it, which the guard takes); the controls: floored and
    /// unguarded (`floorsRaiseForTesting`, `skipsReleaseGuardForTesting`) a
    /// line lies on more of the ink, and floored with the guard none lies on
    /// or beside more of it (item 1 catches the cause too).
    @MainActor
    func testABoldLinksFormulaOnALastLineInTimesLiesOnNoMoreInkThanTheRelease() throws {
        let family = "Times New Roman"
        try XCTSkipIf(Self.installed([family]).isEmpty, "\(family) is not installed")
        let markdowns = ["words before\\\nA **[link $p_n^2$ here](https://e.com/last)** and",
                         "words before\\\nA **[link $\\sum$ here](https://e.com/last)** and"]
        defer {
            FittingMathAttachment.floorsRaiseForTesting = false
            FittingMathAttachment.skipsReleaseGuardForTesting = false
        }
        var worseFlooredUnguarded = 0, checked = 0
        Self.withBlackFormulas { math in
            for zoom in [0.8, 1.0, 1.6, 3.0] as [CGFloat] {
                autoreleasepool {
                    for scale in [1, 2] as [CGFloat] {
                        for markdown in markdowns {
                            let label = "\(family) bold comfortable @\(zoom) \(scale)x \(markdown)"
                            /// Each formula's (on its ink, touching it) now and the release's, where the
                            /// release's line holds.
                            @MainActor func measured(floors: Bool, guards: Bool)
                                -> [(onInk: (now: Int, release: Int), touch: (now: Int, release: Int))] {
                                FittingMathAttachment.floorsRaiseForTesting = floors
                                FittingMathAttachment.skipsReleaseGuardForTesting = !guards
                                guard let string = viewStrings(markdown, .comfortable, zoom: zoom, math: math,
                                                               bodyFamily: family).first else {
                                    XCTFail("\(label): no text"); return []
                                }
                                var found: [(onInk: (now: Int, release: Int), touch: (now: Int, release: Int))] = []
                                for item in Self.inkAgainstTheRelease(string, width: 400 * zoom, scale: scale)
                                where item.releaseHolds {
                                    found.append((item.onInk, item.touch))
                                }
                                return found
                            }
                            func onMore(_ items: [(onInk: (now: Int, release: Int), touch: (now: Int, release: Int))]) -> [String] {
                                items.filter { $0.onInk.now > $0.onInk.release + 1 }.map { "on ink \($0.onInk)" }
                            }
                            func touchingMore(_ items: [(onInk: (now: Int, release: Int), touch: (now: Int, release: Int))])
                                -> [String] {
                                items.filter { $0.touch.now > $0.touch.release + 1 }.map { "touching \($0.touch)" }
                            }
                            checked += 1
                            let fixed = measured(floors: false, guards: true)
                            XCTAssertEqual(onMore(fixed) + touchingMore(fixed), [], "\(label): against the release")
                            XCTAssertEqual(onMore(measured(floors: false, guards: false)), [], "\(label): unguarded")
                            let caught = measured(floors: true, guards: true)
                            XCTAssertEqual(onMore(caught) + touchingMore(caught), [], "\(label): floored, guarded")
                            worseFlooredUnguarded += onMore(measured(floors: true, guards: false)).count
                        }
                    }
                    MathFormula.resetCachesForTesting()
                }
                Self.releaseDrawnViews()
            }
        }
        XCTAssertEqual(checked, 16)
        XCTAssertGreaterThan(worseFlooredUnguarded, 0, "control: the raise floored and unguarded lies on more ink")
    }

    /// The guard reads the formula as this device draws it (round 8,
    /// `makePlan`'s `inkDrawn`): p_n² in a bold link on a last line, the
    /// system face on Compact at 80 %, 2x (the ladder's ink bound found it).
    /// The readings in units of an em put the chosen line on less ink than
    /// the release's, but a thin serif under the p, split between two device
    /// rows, is drawn darker than either reading; the guard draws the
    /// release's line (`PlanRecord.guarded`), on no more of the ink than the
    /// release's. The control: unguarded (`skipsReleaseGuardForTesting`) the
    /// line lies on more than a pixel more of it.
    @MainActor
    func testTheGuardReadsTheFormulaAsTheDeviceDrawsIt() {
        let markdown = "words before\\\nA **[link $p_n^2$ here](https://e.com/last)** and"
        let recorded = FittingMathAttachment.plansRecordedForTesting
        defer {
            FittingMathAttachment.plansRecordedForTesting = recorded
            FittingMathAttachment.skipsReleaseGuardForTesting = false
        }
        Self.withBlackFormulas { math in
            for guards in [true, false] {
                FittingMathAttachment.skipsReleaseGuardForTesting = !guards
                FittingMathAttachment.plansRecordedForTesting = []
                guard let string = viewStrings(markdown, .compact, zoom: 0.8, math: math).first else {
                    return XCTFail("no text")
                }
                let measured = Self.inkAgainstTheRelease(string, width: 320, scale: 2)
                guard measured.count == 1, let ink = measured.first, ink.releaseHolds else {
                    return XCTFail("\(measured.count) formulas, the release's line kept: \(measured.first?.releaseHolds == true)")
                }
                if guards {
                    XCTAssertTrue(FittingMathAttachment.plansRecordedForTesting?.contains { $0.guarded } == true,
                                  "the guard drew the release's line")
                    XCTAssertLessThanOrEqual(ink.onInk.now, ink.onInk.release + 1,
                                             "on the formula's ink \(ink.onInk.now), the release \(ink.onInk.release)")
                } else {
                    XCTAssertGreaterThan(ink.onInk.now, ink.onInk.release + 1,
                                         "control: unguarded on \(ink.onInk.now), the release \(ink.onInk.release)")
                }
            }
        }
    }

    /// Header cells (round 8, rev-u4's B-4 and S-1; the lead's decision): a
    /// formula's look in a header cell comes from the regular link font, as
    /// in a body cell; only the line's thickness from the header's weight
    /// (`withLineFont`), grown downward where the clip allows. ŷ, √2, a_max
    /// and Σ with limits, each in the header cell and the body cell of one
    /// table, the system face and Times New Roman, both spacings, 100 % and
    /// 160 %, 1x and 2x: the same look, the line's top as far below the
    /// baseline (exactly where the two baselines stand on the same phase of
    /// the device grid, else within its row), the header's line no thinner.
    /// The page takes the window's look in header cells
    /// (`testThePageChoosesTheWindowsLookInHeaderCellsAndRightToLeftText`).
    @MainActor
    func testAHeaderCellsFormulaTakesTheBodyCellsLook() {
        let formulas = [#"\hat{y}"#, #"\sqrt{2}"#, #"a_{\text{max}}"#, #"\sum_{i=1}^{n}"#]
        let recorded = FittingMathAttachment.plansRecordedForTesting
        defer { FittingMathAttachment.plansRecordedForTesting = recorded }
        var checked = 0
        Self.withBlackFormulas { math in
            for family in Self.installed(["", "Times New Roman"]) {
                for spacing in BodySpacing.allCases {
                    for zoom in [1.0, 1.6] as [CGFloat] {
                        autoreleasepool {
                            for formula in formulas {
                                let markdown = "| [$\(formula)$](https://e.com/h) | b |\n|---|---|\n| [$\(formula)$](https://e.com/b) | b |"
                                guard let string = viewStrings(markdown, spacing, zoom: zoom, math: math,
                                                               bodyFamily: family).first else {
                                    XCTFail("\(formula): no table"); continue
                                }
                                for scale in [1, 2] as [CGFloat] {
                                    let label = "\(family.isEmpty ? "system" : family) \(spacing) @\(zoom) \(scale)x \(formula)"
                                    FittingMathAttachment.plansRecordedForTesting = []
                                    _ = Self.drawn(string, width: 400 * zoom, scale: scale)
                                    let plans = FittingMathAttachment.plansRecordedForTesting ?? []
                                    guard plans.count == 2 else { XCTFail("\(label): \(plans.count) plans"); continue }
                                    let header = plans[0], body = plans[1]
                                    checked += 1
                                    XCTAssertEqual(Self.lookName(header.look), Self.lookName(body.look),
                                                   "\(label): the header cell's look")
                                    let phase = header.baselineRow - body.baselineRow
                                    let drop = (header.band.lowerBound - header.baselineRow)
                                        - (body.band.lowerBound - body.baselineRow)
                                    XCTAssertLessThanOrEqual(abs(drop), abs(phase - phase.rounded()) < 0.01 ? 0.01 : 1,
                                                             "\(label): the line's top (header \(header.band), body \(body.band))")
                                    XCTAssertGreaterThanOrEqual(header.band.upperBound - header.band.lowerBound,
                                                                body.band.upperBound - body.band.lowerBound,
                                                                "\(label): the header's line no thinner")
                                }
                            }
                            MathFormula.resetCachesForTesting()
                        }
                        Self.releaseDrawnViews()
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, 32, "drawn (the system face alone: 32)")
    }

    /// `string`'s one linked formula drawn with no room under its text
    /// (`drawnBitmap`): its planned line lies inside the bitmap, every row
    /// of it in the link's colour over at least half of the formula's
    /// device columns.
    @MainActor
    private static func assertWholeLastLine(_ string: NSAttributedString, zoom: CGFloat, scale: CGFloat, _ label: String,
                                            file: StaticString = #filePath, line: UInt = #line) {
        let recorded = FittingMathAttachment.plansRecordedForTesting
        FittingMathAttachment.plansRecordedForTesting = []
        let drawn = drawnBitmap(string, width: 400 * zoom, scale: scale)
        let plans = FittingMathAttachment.plansRecordedForTesting ?? []
        FittingMathAttachment.plansRecordedForTesting = recorded
        let frames = FittingMathAttachment.linkUnderlineLooks(of: drawn.view.layoutManager!,
                                                              at: drawn.view.textContainerOrigin).map(\.frame)
        guard plans.count == 1, frames.count == 1, let plan = plans.first, let frame = frames.first else {
            return XCTFail("\(label): \(plans.count) plans, \(frames.count) formulas", file: file, line: line)
        }
        let high = drawn.bitmap.pixelsHigh, wide = drawn.bitmap.pixelsWide
        let offset = plan.baselineRow < 0 ? high : 0
        let band = (Int(plan.band.lowerBound) + offset)..<(Int(plan.band.upperBound) + offset)
        guard !band.isEmpty, band.lowerBound >= 0, band.upperBound <= high else {
            return XCTFail("\(label): \(lookName(plan.look)) on rows \(band), the text drawn on \(high)",
                           file: file, line: line)
        }
        let bytes = [UInt8](drawn.data), rowBytes = drawn.bitmap.bytesPerRow
        let columns = max(0, Int((frame.minX * scale).rounded()))..<min(wide, Int((frame.maxX * scale).rounded()))
        for row in band {
            // The link's colour: blue over red (the formula is black).
            let lined = columns.filter { x in
                let at = row * rowBytes + x * 4
                return Int(bytes[at + 2]) - Int(bytes[at]) > 40
            }.count
            XCTAssertGreaterThanOrEqual(lined * 2, columns.count,
                                        "\(label): \(lookName(plan.look)) row \(row) of \(band) drawn (\(lined) of \(columns.count))",
                                        file: file, line: line)
        }
    }

    /// rev-u4's ink measures (round 8, item 7) for every linked formula of
    /// `string`, laid out `width` wide and drawn at `scale` three times on
    /// the same grid: as the window draws it, as the release (78f4d89,
    /// `drawsAsReleaseForTesting`) and with no formula's line
    /// (`drawsNoLinkUnderlineForTesting`). A line pixel is one in the link's
    /// colour that the bare drawing has not, in the formula's device columns,
    /// from its top down to the next linked formula in those columns (a list
    /// or a table holds several). `onInk`: line pixels on the bare drawing's
    /// ink (dark, or the link's colour); `touch`: line pixels on or beside
    /// (4-neighbour) a gray pixel of the formula's columns; `releaseHolds`:
    /// the release's line covers at least half of the columns (else it was
    /// lost or clipped at this placement, B-1's case); `enclosed`: pieces of
    /// the window's line with the formula's own ink on both sides (rev-u4's
    /// measure: inside a glyph, the bar of a sigma, the bowl of a cup).
    @MainActor
    private static func inkAgainstTheRelease(_ string: NSAttributedString, width: CGFloat, scale: CGFloat)
        -> [(formula: String, onInk: (now: Int, release: Int), touch: (now: Int, release: Int), releaseHolds: Bool,
             enclosed: Int)] {
        let now = drawnBitmap(string, width: width, scale: scale)
        let release = drawnBitmap(string, width: width, scale: scale, asRelease: true)
        let bare = drawnBitmap(string, width: width, scale: scale, underlines: false)
        let wide = bare.bitmap.pixelsWide, high = bare.bitmap.pixelsHigh, rowBytes = bare.bitmap.bytesPerRow
        guard [now, release].allSatisfy({ $0.bitmap.pixelsWide == wide && $0.bitmap.pixelsHigh == high }) else {
            XCTFail("three drawings of one text differ in size")
            return []
        }
        let looks = FittingMathAttachment.linkUnderlineLooks(of: now.view.layoutManager!, at: now.view.textContainerOrigin)
        let frames = looks.map(\.frame)
        let ground = [UInt8](bare.data), drawnNow = [UInt8](now.data), drawnRelease = [UInt8](release.data)
        func channels(_ bytes: [UInt8], _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
            let at = y * rowBytes + x * 4
            return (Int(bytes[at]), Int(bytes[at + 1]), Int(bytes[at + 2]))
        }
        func inside(_ x: Int, _ y: Int) -> Bool { x >= 0 && x < wide && y >= 0 && y < high }
        func linkColoured(_ bytes: [UInt8], _ x: Int, _ y: Int) -> Bool {
            let p = channels(bytes, x, y)
            return p.b - p.r > 60
        }
        func ink(_ x: Int, _ y: Int) -> Bool {
            guard inside(x, y) else { return false }
            let p = channels(ground, x, y)
            return p.r + p.g + p.b < 480 || linkColoured(ground, x, y)
        }
        var measured: [(formula: String, onInk: (now: Int, release: Int), touch: (now: Int, release: Int),
                        releaseHolds: Bool, enclosed: Int)] = []
        for entry in looks {
            let frame = entry.frame
            let x0 = max(0, Int((frame.minX * scale).rounded(.down)))
            let x1 = min(wide, Int((frame.maxX * scale).rounded(.up)))
            let below = frames.filter { $0.minY >= frame.maxY && $0.minX < frame.maxX && $0.maxX > frame.minX }
            let top = max(0, Int((frame.minY * scale).rounded(.down)))
            let bottom = min(high, below.map { Int(($0.minY * scale).rounded(.down)) }.min() ?? high)
            func gray(_ x: Int, _ y: Int) -> Bool {
                guard inside(x, y), x >= x0, x < x1 else { return false }
                let p = channels(ground, x, y)
                return p.r + p.g + p.b < 600 && max(p.r, p.g, p.b) - min(p.r, p.g, p.b) < 40
            }
            func measure(_ bytes: [UInt8]) -> (onInk: Int, touch: Int, columns: Int, enclosed: Int) {
                var onInk = 0, touch = 0, rowsOf: [Int: ClosedRange<Int>] = [:]
                for y in top..<max(top, bottom) {
                    for x in x0..<max(x0, x1) where linkColoured(bytes, x, y) && !linkColoured(ground, x, y) {
                        rowsOf[x] = rowsOf[x].map { min($0.lowerBound, y)...max($0.upperBound, y) } ?? y...y
                        if ink(x, y) { onInk += 1 }
                        if [(x, y), (x - 1, y), (x + 1, y), (x, y - 1), (x, y + 1)].contains(where: { gray($0.0, $0.1) }) {
                            touch += 1
                        }
                    }
                }
                // rev-u4's enclosed pieces: a run of lined columns at no
                // edge of the formula's with its gray ink within 2 + scale
                // columns on each side, in the run's rows and one more each way.
                var enclosed = 0, x = x0
                let reach = 2 + Int(scale)
                while x < x1 {
                    guard rowsOf[x] != nil else { x += 1; continue }
                    var end = x
                    while end < x1, rowsOf[end] != nil { end += 1 }
                    let rows = (x..<end).compactMap { rowsOf[$0] }
                    let ys = (rows.map(\.lowerBound).min()! - 1)...(rows.map(\.upperBound).max()! + 1)
                    func inked(_ columns: Range<Int>) -> Bool { columns.contains { cx in ys.contains { gray(cx, $0) } } }
                    if x > x0, end < x1, inked(max(x0, x - reach)..<x), inked(end..<min(x1, end + reach)) { enclosed += 1 }
                    x = end
                }
                return (onInk, touch, rowsOf.count, enclosed)
            }
            let mine = measure(drawnNow), theirs = measure(drawnRelease)
            measured.append((entry.formula.linkUnderline?.formula ?? "?", (mine.onInk, theirs.onInk),
                             (mine.touch, theirs.touch), theirs.columns * 2 >= x1 - x0, mine.enclosed))
        }
        return measured
    }

    /// Item 1's invariant in pixels (round 8): every linked formula's line
    /// lies on no more of its ink than the release's line at the same
    /// placement, a device pixel of tolerance, unless the release's line is
    /// lost or clipped there (`inkAgainstTheRelease`).
    @MainActor
    private static func assertNoMoreInkThanTheRelease(_ string: NSAttributedString, width: CGFloat, scale: CGFloat,
                                                      _ label: String, file: StaticString = #filePath, line: UInt = #line) {
        for measured in inkAgainstTheRelease(string, width: width, scale: scale) where measured.releaseHolds {
            XCTAssertLessThanOrEqual(measured.onInk.now, measured.onInk.release + 1,
                                     "\(label) \(measured.formula): on the formula's ink \(measured.onInk.now), the release "
                                     + "\(measured.onInk.release) (touch \(measured.touch.now) | \(measured.touch.release))",
                                     file: file, line: line)
            XCTAssertLessThanOrEqual(measured.touch.now, measured.touch.release + 1,
                                     "\(label) \(measured.formula): touching the formula's ink \(measured.touch.now), the release "
                                     + "\(measured.touch.release) (on ink \(measured.onInk.now) | \(measured.onInk.release))",
                                     file: file, line: line)
        }
    }

    /// The window's joins are geometric (round 7, rev-u3's N1): a linked
    /// formula's underlined neighbours are read on the side they STAND
    /// (`InkAround.underlinedLeft` / `.underlinedRight`, the edges of the
    /// line's columns `pieces(of:cutAt:shortest:joinsLeft:joinsRight:)`
    /// keeps whole), as the page reads them. 547ad2a passed the text's order
    /// (the glyph before as the left): in right-to-left text the formula
    /// ending a link joined toward the words after it, on its left, and cut
    /// its line short on its right, where the link's words stand. Hebrew:
    /// inside a link, ending it, starting it; English: ending, starting.
    @MainActor
    func testTheWindowsJoinsAreTheSidesTheWordsStandOn() {
        let cases: [(markdown: String, left: Bool, right: Bool)] = [
            ("טקסט [שלום $x^2$ עולם](https://e.com/1) עוד.", true, true),
            ("טקסט [שלום $x^2$](https://e.com/2) עוד.", false, true),
            ("טקסט [$x^2$ שלום](https://e.com/3) עוד.", true, false),
            ("text [word $x^2$](https://e.com/4) more.", true, false),
            ("text [$x^2$ word](https://e.com/5) more.", false, true),
        ]
        Self.withBlackFormulas { math in
            for (markdown, left, right) in cases {
                guard let string = viewStrings(markdown, .compact, zoom: 1, math: math).first else {
                    XCTFail("\(markdown): no text"); continue
                }
                let view = DrawnLines.laidOut(string, width: 400)
                let layout = view.layoutManager!, storage = layout.textStorage!
                let origin = view.textContainerOrigin
                let looks = FittingMathAttachment.linkUnderlineLooks(of: layout, at: origin)
                guard looks.count == 1, let entry = looks.first else {
                    XCTFail("\(markdown): \(looks.count) linked formulas"); continue
                }
                let formula = entry.formula, frame = entry.frame
                var character = NSNotFound
                storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, stop in
                    if (value as AnyObject?) === formula { character = range.location; stop.pointee = true }
                }
                let baseline = frame.maxY + formula.bottomAboveBaseline(laidOut: frame.size)
                let near = FittingMathAttachment.inkAround(formulaAt: layout.glyphIndexForCharacter(at: character),
                                                           frame: frame, baseline: baseline, of: layout, at: origin)
                XCTAssertEqual(near.underlinedLeft, left, "\(markdown): underlined words on its left")
                XCTAssertEqual(near.underlinedRight, right, "\(markdown): underlined words on its right")
            }
        }
    }

    /// Lets AppKit free the text views a test laid out: a released
    /// NSTextView is freed by a block on the main run loop, which a
    /// synchronous test never turns — the ladder's tens of thousands of views
    /// stayed alive (4.5 GB) until the next test that turned it, and that
    /// test then spent minutes freeing them, each taking its notification
    /// observers out of a list as long as the views still alive.
    @MainActor
    private static func releaseDrawnViews() {
        RunLoop.main.run(until: Date())
    }

    /// The ladder's body fonts: the pinned ones and Palatino, whose line
    /// TextKit lays out a fifth of an em taller than its ascender, descender
    /// and leading (round 7, rev-u3's S3: a raise read from those gave its
    /// Comfortable footnotes two looks across the zoom ladder, and its
    /// formulas alone on a last line a line under the row's end, B1).
    private static let ladderFamilies = pinnedFamilies + ["Palatino"]

    private static let ladderFormulas = ["p_n^2", "f_g", #"\sqrt{x}"#, #"\sqrt{y}"#, #"\sqrt{2}"#, "x_{i_{j_k}}",
                                         #"\frac12"#, #"\int f"#, #"\lim_{n}"#, "x_i", "x", "y", #"\hat{y}"#,
                                         #"\sum"#, #"\sum_{k=0}^{n} k"#]
    /// The ladder's formulas whose ink is deeper than a descender (round 6).
    private static let deepLadderFormulas: Set<String> = [#"\frac12"#, #"\int f"#, #"\lim_{n}"#, #"\sum"#,
                                                          #"\sum_{k=0}^{n} k"#]
    /// The looks a deep ladder formula may take (round 6, the lead's answer
    /// B of 2026-12-05): ½ and Σ stand on a flat foot — their own line, with
    /// air or tight, never the words' line beside the 2's body; ∫f and lim_n
    /// have no flat foot and a body the words' rows run through (∫'s tail,
    /// the n) — their own line, else the release's at the line's bottom (the
    /// stepped look); Σ with limits — its own line, else the words' line,
    /// level under the Σ's foot, cut at the limits.
    /// Round 7 let ∫f, lim_n and Σ with limits take their own line tight
    /// too: the raise read from the line TextKit lays out was floored a unit
    /// of 64 lower (the system face 6.78 to 6, Times New Roman 7.81 to 7),
    /// and in bold the three missed `.own`'s unit of air. Round 8 (rev-u4's
    /// B-3) rounds the raise to the nearest unit and the round-6 looks hold
    /// again; the ladder's lines are bound by their ink as well
    /// (`testTheLaddersLinesLieOnNoMoreInkThanTheRelease`).
    private static let deepLadderLooks: [String: Set<String>] = {
        let release: Set<String> = ["release(words: false, cut: true)", "release(words: false, cut: false)"]
        return [#"\frac12"#: ["own", "ownTight"], #"\sum"#: ["own", "ownTight"],
                #"\int f"#: release.union(["own"]), #"\lim_{n}"#: release.union(["own"]),
                #"\sum_{k=0}^{n} k"#: ["own", "words", "wordsCut"]]
    }()
    private static let ladderContexts = ["line", "last", "alone", "item", "cell", "heading", "note"]

    /// One document with every ladder formula in every context; each link's
    /// URL ends in its context's name.
    private static func ladderMarkdown(bold: Bool) -> String {
        let formulas = ladderFormulas
        func link(_ text: String, _ context: String) -> String {
            let made = "[\(text)](https://e.com/\(context))"
            return bold ? "**\(made)**" : made
        }
        var blocks: [String] = []
        for f in formulas { blocks.append("A \(link("link $\(f)$ here", "line")) and\\\nwords below it here") }
        for f in formulas { blocks.append("words before\\\nA \(link("link $\(f)$ here", "last")) and") }
        for f in formulas { blocks.append(link("$\(f)$", "alone")) }
        blocks.append(formulas.map { "- \(link("link $\($0)$ here", "item"))\n- words below it here" }
            .joined(separator: "\n"))
        blocks.append("| a | b |\n|---|---|\n"
            + formulas.map { "| \(link("link $\($0)$ here", "cell")) | b |" }.joined(separator: "\n"))
        for f in formulas { blocks.append("## \(link("link $\(f)$ here", "heading"))") }
        blocks.append("Text" + formulas.indices.map { "[^\($0 + 1)]" }.joined() + ".")
        for (i, f) in formulas.enumerated() {
            blocks.append("[^\(i + 1)]: A \(link("link $\(f)$ here", "note")) and more.")
        }
        return blocks.joined(separator: "\n\n")
    }

    /// The context of each linked formula of `view` (its link's last part).
    @MainActor
    private static func ladderLinks(_ view: NSTextView) -> [ObjectIdentifier: String] {
        let storage = view.textStorage!
        var links: [ObjectIdentifier: String] = [:]
        storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let formula = value as? FittingMathAttachment, formula.linkUnderline != nil else { return }
            let link = storage.attribute(.link, at: range.location, effectiveRange: nil)
            links[ObjectIdentifier(formula)] = (link as? URL)?.lastPathComponent
                ?? (link as? String).map { ($0 as NSString).lastPathComponent } ?? "?"
        }
        return links
    }

    /// Every linked formula of `view` as the window plans its underline on
    /// a device grid at `scale` (`drawLinkUnderlines` into a context of a
    /// few pixels): "context formula" and its plan.
    @MainActor
    private static func ladderPlans(_ view: NSTextView, scale: CGFloat, _ label: String)
        -> [(key: String, plan: FittingMathAttachment.PlanRecord)] {
        let layout = view.layoutManager!
        let looks = FittingMathAttachment.linkUnderlineLooks(of: layout, at: view.textContainerOrigin)
        guard !looks.isEmpty, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 4, height: 4, bitsPerComponent: 8, bytesPerRow: 16, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        // Flipped, `scale` pixels a point, as a view draws into a window.
        let height = ceil(layout.usedRect(for: view.textContainer!).maxY + 2 * view.textContainerOrigin.y)
        context.translateBy(x: 0, y: height * scale)
        context.scaleBy(x: scale, y: -scale)
        let recorded = FittingMathAttachment.plansRecordedForTesting
        FittingMathAttachment.plansRecordedForTesting = []
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        FittingMathAttachment.drawLinkUnderlines(of: layout, forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs),
                                                 at: view.textContainerOrigin)
        NSGraphicsContext.restoreGraphicsState()
        let plans = FittingMathAttachment.plansRecordedForTesting ?? []
        FittingMathAttachment.plansRecordedForTesting = recorded
        guard plans.count == looks.count else {
            XCTFail("\(label): \(plans.count) plans for \(looks.count) linked formulas")
            return []
        }
        let links = ladderLinks(view)
        return zip(looks, plans).map { entry, plan in
            ("\(links[ObjectIdentifier(entry.formula)] ?? "?") \(entry.formula.linkUnderline?.formula ?? "?")", plan)
        }
    }

    /// A look's name (its case and values): what the pins compare.
    private static func lookName(_ look: FittingMathAttachment.UnderlineLook) -> String {
        String(describing: look)
    }

    /// The underline is planned once per placement, never per draw
    /// (constraint 7; rev-u1 measured 4cdf1f7 reading a glyph's outline into
    /// a bitmap per next-line glyph per draw): fifteen linked fractions over
    /// lines of accented capitals, drawn once, then drawn again three times
    /// in the same view — no new plan, no new reading of a formula's ink, no
    /// new device raster. A work count, never the clock.
    @MainActor
    func testALinkUnderlineIsPlannedOncePerPlacement() throws {
        let markdown = Array(repeating: "A [link $\\frac{1}{2}$ i](https://e.com) word\\\nÀÉÎ ŚŻ ÀÉÎ ÓĆ", count: 15)
            .joined(separator: "\\\n")
        try Self.withBlackFormulas { math in
            for spacing in BodySpacing.allCases {
                for scale in [1, 2] as [CGFloat] {
                    let label = "\(spacing) \(scale)x"
                    guard let string = viewStrings(markdown, spacing, zoom: 1, math: math).first else { return XCTFail(label) }
                    let plans = FittingMathAttachment.underlinePlansMadeForTesting
                    let drawn = Self.drawnBitmap(string, width: 400, scale: scale)
                    XCTAssertEqual(FittingMathAttachment.underlinePlansMadeForTesting - plans, 15, "\(label): one plan each")
                    let counts = (FittingMathAttachment.underlinePlansMadeForTesting,
                                  FittingMathAttachment.emInksMadeForTesting,
                                  FittingMathAttachment.textUnderlineReadingsForTesting,
                                  FittingMathAttachment.picturesDrawnForTesting)
                    for _ in 0..<3 {
                        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                            drawn.view.cacheDisplay(in: drawn.view.bounds, to: drawn.bitmap)
                        }
                    }
                    XCTAssertEqual(FittingMathAttachment.underlinePlansMadeForTesting, counts.0, "\(label): no new plan")
                    XCTAssertEqual(FittingMathAttachment.emInksMadeForTesting, counts.1, "\(label): no new ink reading")
                    XCTAssertEqual(FittingMathAttachment.textUnderlineReadingsForTesting, counts.2,
                                   "\(label): no new reading of the words' line")
                    XCTAssertEqual(FittingMathAttachment.picturesDrawnForTesting, counts.3,
                                   "\(label): no formula drawn again for the guard's dark pixels")
                }
            }
        }
    }

    /// A formula's ink is read once per formula, never per placement (the
    /// lead's rule of 2026-12-04, round 5, rule E): ten and forty linked
    /// fractions in one paragraph, each drawn with every reading forgotten
    /// first, in both spacings, on 1× and 2× — the same readings for both
    /// (its reference in ems and its picture at this size: at most two),
    /// and no more readings of AppKit's underline rows than the paragraph
    /// has lines (one per font and grid phase). A work count, never the
    /// clock.
    @MainActor
    func testAFormulasInkIsReadOncePerFormula() throws {
        try Self.withBlackFormulas { math in
            for spacing in BodySpacing.allCases {
                for scale in [1, 2] as [CGFloat] {
                    let label = "\(spacing) \(scale)x"
                    var made: [Int] = []
                    for count in [10, 40] {
                        // Words of their own: a string no other drawing laid out.
                        let markdown = Array(repeating: "A [link $\\frac{1}{2}$ i](https://e.com) w\(Int(scale))", count: count)
                            .joined(separator: " ")
                        guard let string = viewStrings(markdown, spacing, zoom: 1, math: math).first else {
                            return XCTFail(label)
                        }
                        FittingMathAttachment.EmInk.forgetAllForTesting()
                        let inks = FittingMathAttachment.emInksMadeForTesting
                        let readings = FittingMathAttachment.textUnderlineReadingsForTesting
                        let drawn = Self.drawnBitmap(string, width: 400, scale: scale)
                        made.append(FittingMathAttachment.emInksMadeForTesting - inks)
                        let layout = drawn.view.layoutManager!
                        var lines = 0
                        layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                            _, _, _, _, _ in lines += 1
                        }
                        XCTAssertLessThanOrEqual(FittingMathAttachment.textUnderlineReadingsForTesting - readings, lines,
                                                 "\(label) \(count): the words' line read per line at most")
                    }
                    XCTAssertGreaterThan(made[0], 0, "\(label): read")
                    XCTAssertLessThanOrEqual(made[0], 2, "\(label): its reference and its picture at this size")
                    XCTAssertEqual(made[1], made[0], "\(label): forty formulas read as ten")
                }
            }
        }
    }

    /// The ink around linked formulas is read once per line per drawing
    /// pass, never once per formula on it (rev-u1's cost: a paragraph of 200
    /// linked fractions spent 41 ms of its first draw at 2x reading the same
    /// lines again): twelve fractions in one wrapped paragraph, drawn once —
    /// no more lines read than the paragraph has —, and the ink found around
    /// each formula through the shared lines is the ink found reading its
    /// lines on its own. A work count, never the clock.
    @MainActor
    func testALineIsReadOncePerDrawingPass() throws {
        let markdown = Array(repeating: "A [link $\\frac{1}{2}$ i](https://e.com) word", count: 12).joined(separator: " ")
        try Self.withBlackFormulas { math in
            for spacing in BodySpacing.allCases {
                guard let string = viewStrings(markdown, spacing, zoom: 1, math: math).first else { return XCTFail() }
                let read = FittingMathAttachment.inkLinesReadForTesting
                let drawn = Self.drawnBitmap(string, width: 300, scale: 2)
                let layout = drawn.view.layoutManager!
                var lines = 0
                layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layout.numberOfGlyphs)) {
                    _, _, _, _, _ in lines += 1
                }
                XCTAssertGreaterThan(lines, 2, "\(spacing): the paragraph wraps")
                XCTAssertLessThanOrEqual(FittingMathAttachment.inkLinesReadForTesting - read, lines,
                                         "\(spacing): each line read once")
                let origin = drawn.view.textContainerOrigin
                let looks = FittingMathAttachment.linkUnderlineLooks(of: layout, at: origin)
                XCTAssertEqual(looks.count, 12, "\(spacing): every formula")
                let shared = FittingMathAttachment.LineInk()
                func described(_ near: FittingMathAttachment.InkAround) -> String {
                    let inks = (near.beside + near.below).map { ink -> String in
                        switch ink.kind {
                        case .formula(let box): return "f\(box)"
                        case .glyph(_, let glyph, let at): return "g\(glyph)@\(at)"
                        }
                    }
                    return "\(near.beside.count)/\(near.below.count) \(near.textDescender) \(near.otherDepth) \(near.lineHoldsText) "
                        + "\(String(describing: near.nextBottom)) \(near.nextTakesUnderline) "
                        + "\(near.underlinedLeft) \(near.underlinedRight) \(inks)"
                }
                let storage = layout.textStorage!
                for (formula, frame, _) in looks {
                    var character = NSNotFound
                    storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) {
                        value, range, stop in
                        if (value as AnyObject?) === formula { character = range.location; stop.pointee = true }
                    }
                    guard character != NSNotFound else { return XCTFail("\(spacing): its character") }
                    let glyph = layout.glyphIndexForCharacter(at: character)
                    let baseline = frame.maxY + formula.bottomAboveBaseline(laidOut: frame.size)
                    let alone = FittingMathAttachment.inkAround(formulaAt: glyph, frame: frame, baseline: baseline,
                                                                of: layout, at: origin)
                    let together = FittingMathAttachment.inkAround(formulaAt: glyph, frame: frame, baseline: baseline,
                                                                   of: layout, at: origin, lines: shared)
                    XCTAssertEqual(described(together), described(alone), "\(spacing) glyph \(glyph): the same ink")
                }
            }
        }
    }

    /// The glyphs beside and below a linked formula are read only for an
    /// underline under its own ink (`.own`, `.ownTight`: round 6), the
    /// looks placed among them; every other look is cut at the formula's
    /// own ink alone (round 5, rule E: reading them for every formula kept
    /// the first draw of 2 000 linked fractions 37 % over the release's). A
    /// paragraph whose links all take another look reads no line; one with
    /// an own line reads each line once at most. A work count, never the clock; the
    /// looks are the drawn plans' (`plansRecordedForTesting`).
    @MainActor
    func testOnlyTheOwnLineReadsTheGlyphsAroundIt() throws {
        var looks: Set<String> = []
        try Self.withBlackFormulas { math in
            for spacing in BodySpacing.allCases {
                for latex in ["x", "\\frac{1}{2}", "p_n^2", "\\sqrt{x}", "x_{i_{j_k}}"] {
                    let unit = "A [link $\(latex)$ i](https://e.com) word"
                    let paragraph = Array(repeating: unit, count: 12).joined(separator: " ")
                    let items = Array(repeating: "- " + unit, count: 4).joined(separator: "\n")
                    for (context, markdown) in [("paragraph", paragraph), ("items", items)] {
                        for string in viewStrings(markdown, spacing, zoom: 1, math: math) {
                            let label = "\(spacing) \(context) \(latex)"
                            let recorded = FittingMathAttachment.plansRecordedForTesting
                            FittingMathAttachment.plansRecordedForTesting = []
                            let read = FittingMathAttachment.inkLinesReadForTesting
                            let drawn = Self.drawnBitmap(string, width: 300, scale: 2)
                            let reads = FittingMathAttachment.inkLinesReadForTesting - read
                            let plans = FittingMathAttachment.plansRecordedForTesting ?? []
                            FittingMathAttachment.plansRecordedForTesting = recorded
                            let layout = drawn.view.layoutManager!
                            var lines = 0
                            layout.enumerateLineFragments(forGlyphRange: NSRange(location: 0,
                                                                                 length: layout.numberOfGlyphs)) {
                                _, _, _, _, _ in lines += 1
                            }
                            XCTAssertFalse(plans.isEmpty, "\(label): drawn")
                            func placedAmongGlyphs(_ plan: FittingMathAttachment.PlanRecord) -> Bool {
                                plan.look == .own || plan.look == .ownTight
                            }
                            looks.formUnion(plans.map { placedAmongGlyphs($0) ? "own" : "other" })
                            if plans.contains(where: placedAmongGlyphs) {
                                XCTAssertGreaterThan(reads, 0, "\(label): its own line is set among the glyphs")
                                XCTAssertLessThanOrEqual(reads, lines, "\(label): each line read once at most")
                            } else {
                                XCTAssertEqual(reads, 0, "\(label): no look but its own line reads the glyphs")
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(looks, ["own", "other"], "both kinds of look are drawn")
    }

    /// `string` laid out `width` wide and drawn at `scale` on white: its RGBA bytes.
    @MainActor
    private static func drawn(_ string: NSAttributedString, width: CGFloat, scale: CGFloat, asRelease: Bool = false,
                              underlines: Bool = true) -> Data {
        drawnBitmap(string, width: width, scale: scale, asRelease: asRelease, underlines: underlines).data
    }

    @MainActor
    private static func drawnBitmap(_ string: NSAttributedString, width: CGFloat, scale: CGFloat, asRelease: Bool = false,
                                    underlines: Bool = true, room: CGFloat = 0)
        -> (data: Data, view: NSTextView, bitmap: NSBitmapImageRep) {
        let view = DrawnLines.laidOut(string, width: width)
        view.linkTextAttributes = [:]
        view.drawsBackground = true
        view.backgroundColor = .white
        // `room`: points drawn under the text's used rect (what a row's
        // clip would hide).
        let height = ceil(view.layoutManager!.usedRect(for: view.textContainer!).height) + room
        view.frame = NSRect(x: 0, y: 0, width: width, height: height)
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale),
                                      pixelsHigh: Int(height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: Int(width * scale) * 4, bitsPerPixel: 32)!
        bitmap.size = NSSize(width: width, height: height)
        let release = FittingMathAttachment.drawsAsReleaseForTesting
        let none = FittingMathAttachment.drawsNoLinkUnderlineForTesting
        FittingMathAttachment.drawsAsReleaseForTesting = asRelease
        FittingMathAttachment.drawsNoLinkUnderlineForTesting = !underlines
        defer {
            FittingMathAttachment.drawsAsReleaseForTesting = release
            FittingMathAttachment.drawsNoLinkUnderlineForTesting = none
        }
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
        return (Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh), view, bitmap)
    }

    /// The look is the first of four that keeps a line over at least half
    /// the formula's width (the lead's rule of 2026-12-04, round 5, rule B),
    /// asked of the rule directly (`FittingMathAttachment.underlineChoice`)
    /// with made-up ink in units of 64 an em: the words' underline in unit
    /// rows 4..<8 below the baseline, the line's text 16 units deep (a
    /// quarter em) unless said otherwise.
    /// 1. No ink in the words' rows (ink ending where they start): the
    ///    words' line, whole.
    /// 2. A stroke across them: the words' line cut there, two units of air
    ///    each way (what is kept is more than half).
    /// 3. Ink across all of them: no half kept — under its own ink, where
    ///    the room holds it (its line's text, Settings ▸ Spacing's raise,
    ///    the next line's top when that line is its paragraph);
    /// 4. else the release's line: the words' (its ink inside the text's
    ///    descent), cut where that keeps half, else whole; with no text on
    ///    its line, the line's bottom, cut where that keeps half, else whole.
    /// And across 500 made-up inks and contexts: every cut look keeps half
    /// (rule A), never a line of less.
    func testALinkedFormulasLookIsTheFirstThatKeepsHalf() {
        typealias Attachment = FittingMathAttachment
        let font = Attachment.EmFont(words: 4..<8, ascender: 60, letterTop: 46)
        func ink(_ rows: [Range<Int>: [Range<Int>]]) -> Attachment.EmInk {
            var unitRows: [Int: [Range<Int>]] = [:]
            for (range, spans) in rows { for row in range { unitRows[row, default: []] += spans } }
            let columns = unitRows.values.flatMap { $0 }
            return Attachment.EmInk(perEm: 64, rows: unitRows,
                                    extent: (columns.map(\.lowerBound).min() ?? 0)..<(columns.map(\.upperBound).max() ?? 0),
                                    bottom: (unitRows.keys.max() ?? -1) + 1)
        }
        func choice(_ ink: Attachment.EmInk, depth: CGFloat = 0, text: Bool = true, descender: CGFloat = 0.25,
                    raise: CGFloat = 0, next: Bool = false) -> Attachment.UnderlineChoice {
            Attachment.underlineChoice(ink: ink, engineDepth: depth, font: font,
                                       context: .init(holdsText: text, descender: descender, raise: raise,
                                                      nextIsParagraph: next, joinsLeft: true, joinsRight: true))
        }
        let above = ink([-40..<4: [0..<64]])
        XCTAssertEqual(choice(above).look, .words, "1: ink ending where the words' rows start")
        let stroke = ink([-40..<0: [0..<64], 0..<10: [30..<34]])
        XCTAssertEqual(choice(stroke), .init(look: .wordsCut, rows: 4..<8, cuts: Array(repeating: 28..<36, count: 4)),
                       "2: a stroke across the words' rows")
        let across = ink([-40..<10: [4..<60]])
        XCTAssertEqual(choice(across).look, .own, "3: ink across the words' rows, its line 16 units deep")
        XCTAssertEqual(choice(across, descender: 0.2).look, .release(words: true, cut: false),
                       "4: no room under its ink (13 units), inside the text's descent: the words' line, whole")
        XCTAssertEqual(choice(across, descender: 0.2, raise: 0.05).look, .own, "3: Comfortable's raise gives the room")
        XCTAssertEqual(choice(across, descender: 0.2, next: true).look, .own,
                       "3: the next line is its paragraph: the room goes on to its letters")
        let shallowCut = ink([-40..<4: [0..<64], 4..<7: [30..<34]])
        XCTAssertEqual(choice(shallowCut, descender: 0.1),
                       .init(look: .release(words: true, cut: true), rows: 4..<8, cuts: Array(repeating: 28..<36, count: 3)),
                       "4: the words' rows past the room (7 units), half kept: the words' line cut")
        // Descender-sized ink (17 units, the font's boundary 17.28: round
        // 6) with no room under it: the release's line.
        let low = ink([-40..<17: [4..<60]])
        XCTAssertEqual(choice(low, depth: 0.2, text: false), .init(look: .release(words: false, cut: false), rows: 0..<0, cuts: []),
                       "4: no text, no room under its ink: the line's bottom, whole (a line over ink beats none)")
        let lowStroke = ink([-40..<13: [4..<60], 13..<17: [30..<34]])
        XCTAssertEqual(choice(lowStroke, depth: 0.2, text: false),
                       .init(look: .release(words: false, cut: true), rows: 13..<17, cuts: Array(repeating: 28..<36, count: 4)),
                       "4: the line's bottom crossing a stroke: cut there")
        // Rule A across made-up inks: a cut look keeps half of the ink's
        // width (its pieces as the rule cuts them).
        var random = SplitMix(state: 17)
        var cutLooks = 0
        for index in 0..<500 {
            var rows: [Range<Int>: [Range<Int>]] = [-30..<0: [0..<48]]
            for _ in 0..<Int.random(in: 1...4, using: &random) {
                let top = Int.random(in: 0..<20, using: &random), left = Int.random(in: 0..<44, using: &random)
                rows[top..<(top + Int.random(in: 1...8, using: &random)), default: []]
                    .append(left..<(left + Int.random(in: 1...20, using: &random)))
            }
            let made = ink(rows)
            let found = choice(made, depth: CGFloat.random(in: 0...0.4, using: &random), text: Bool.random(using: &random),
                               descender: CGFloat.random(in: 0.1...0.3, using: &random),
                               raise: Bool.random(using: &random) ? 0.05 : 0, next: Bool.random(using: &random))
            let whole = CGFloat(made.extent.lowerBound)..<CGFloat(made.extent.upperBound)
            switch found.look {
            case .wordsCut, .release(_, cut: true):
                cutLooks += 1
                // The line's bottom joins no words.
                let joins = found.look != .release(words: false, cut: true)
                let pieces = Attachment.pieces(of: whole, cutAt: found.cuts, shortest: 16, joinsLeft: joins,
                                               joinsRight: joins)
                XCTAssertTrue(Attachment.keepsHalf(pieces, of: whole), "ink \(index): \(found) keeps half")
            default:
                XCTAssertEqual(found.cuts, [], "ink \(index): \(found.look) is whole")
            }
        }
        XCTAssertGreaterThan(cutLooks, 0, "cut looks happen")
    }

    /// A deep formula's look (round 6, the lead's answer B of 2026-12-05),
    /// asked of the rule with made-up ink as above (the words' rows 4..<8,
    /// the line's text 16 units deep; ink deeper than 17.28 units is deep):
    /// 1. room under its ink with air: its own line;
    /// 2. its ink ending in the room's last rows on a FLAT foot (½'s 2): its
    ///    own line tight there; feet that only dot those rows: not;
    /// 3. else the words' line, whole or cut, unless a glyph it crosses
    ///    reaches below it by more than a quarter of its height (½'s 2,
    ///    lim's n, ∫'s tail): a Σ whose bar only dips through it is cut;
    /// 4. else the release's line.
    /// A descender-sized glyph keeps the words' line cut, body or not.
    func testADeepFormulasLookIsItsOwnLineFirst() {
        typealias Attachment = FittingMathAttachment
        let font = Attachment.EmFont(words: 4..<8, ascender: 60, letterTop: 46)
        func ink(_ rows: [(Range<Int>, Range<Int>)]) -> Attachment.EmInk {
            var unitRows: [Int: [Range<Int>]] = [:]
            for (range, span) in rows { for row in range { unitRows[row, default: []].append(span) } }
            for row in unitRows.keys { unitRows[row]?.sort { $0.lowerBound < $1.lowerBound } }
            let columns = unitRows.values.flatMap { $0 }
            return Attachment.EmInk(perEm: 64, rows: unitRows,
                                    extent: (columns.map(\.lowerBound).min() ?? 0)..<(columns.map(\.upperBound).max() ?? 0),
                                    bottom: (unitRows.keys.max() ?? -1) + 1)
        }
        func choice(_ ink: Attachment.EmInk, depth: CGFloat = 0) -> Attachment.UnderlineChoice {
            Attachment.underlineChoice(ink: ink, engineDepth: depth, font: font,
                                       context: .init(holdsText: true, descender: 0.25, joinsLeft: true, joinsRight: true))
        }
        // ½: a numerator, a bar, a 2 whose stem crosses the words' rows and
        // ends on a flat base (rows 26..<30, 40 of 64 columns).
        let frac = ink([(-40 ..< -20, 20..<44), (-18 ..< -16, 0..<64), (-12..<26, 30..<34), (26..<30, 12..<52)])
        XCTAssertTrue(choice(frac).deep, "½ is deep (30 units)")
        XCTAssertEqual(choice(frac, depth: 0.6).look, .own, "1: room under it with air (39 units)")
        XCTAssertEqual(choice(frac), .init(look: .ownTight, rows: 0..<0, cuts: [], deep: true, line: 26..<30),
                       "2: its flat foot on the room's last rows: its own line tight there")
        // lim_n: a word above the baseline, an n below whose stems reach the
        // room's last rows (6 of 64 columns there) and cross the words' rows.
        let limit = ink([(-40..<0, 0..<64), (6..<8, 24..<40), (8..<30, 24..<27), (8..<30, 37..<40)])
        XCTAssertEqual(choice(limit).look, .release(words: false, cut: true),
                       "4: no flat foot, the n's body under the words' rows: the release's line, cut at the stems")
        // Σ with a lower limit: its stem crosses the words' rows and its bar
        // ends 4 units below them (of 42); the limit lies wholly below.
        let sum = ink([(-30..<8, 20..<26), (8..<12, 4..<60), (14..<20, 28..<36)])
        XCTAssertTrue(choice(sum).deep, "Σ with a limit is deep (20 units)")
        XCTAssertEqual(choice(sum), .init(look: .wordsCut, rows: 4..<8, cuts: Array(repeating: 18..<28, count: 4), deep: true),
                       "3: no flat foot, the bar only dips through the words' rows: their line cut at the stem")
        // The same Σ with its bar 16 units below the words' rows (of 54):
        // the line would run through its body.
        let lowSum = ink([(-30..<20, 20..<26), (20..<24, 4..<60), (26..<30, 28..<36)])
        XCTAssertEqual(choice(lowSum).look, .release(words: false, cut: true),
                       "4: the bar far below the words' rows: not their line")
        // Descender-sized (17 units): a stem through the words' rows, deep in
        // its body, is cut as text is at a descender.
        let descender = ink([(-40..<0, 0..<64), (-10..<17, 30..<34)])
        XCTAssertFalse(choice(descender).deep, "17 units is descender-sized")
        XCTAssertEqual(choice(descender).look, .wordsCut, "a descender-sized stroke: the words' line cut")
    }

    /// A glyph's body (`FittingMathAttachment.cutsGlyphBody`): ink joined
    /// across neighbouring rows, corners included, that has ink in the
    /// words' rows and reaches below them by more than a quarter of its
    /// height; and a flat foot (`hasFlatFoot`): no ink in the band, or ink
    /// over at least half of the formula's width there.
    func testTheWordsLineRunsThroughNoGlyphsBody() {
        typealias Attachment = FittingMathAttachment
        func ink(_ rows: [(Range<Int>, Range<Int>)]) -> Attachment.EmInk {
            var unitRows: [Int: [Range<Int>]] = [:]
            for (range, span) in rows { for row in range { unitRows[row, default: []].append(span) } }
            for row in unitRows.keys { unitRows[row]?.sort { $0.lowerBound < $1.lowerBound } }
            let columns = unitRows.values.flatMap { $0 }
            return Attachment.EmInk(perEm: 64, rows: unitRows,
                                    extent: (columns.map(\.lowerBound).min() ?? 0)..<(columns.map(\.upperBound).max() ?? 0),
                                    bottom: (unitRows.keys.max() ?? -1) + 1)
        }
        let words = 4..<8
        XCTAssertFalse(Attachment.cutsGlyphBody(rows: words, ink: ink([(-30..<10, 10..<14)])),
                       "a stem 40 high ending 2 below the rows: its foot")
        XCTAssertFalse(Attachment.cutsGlyphBody(rows: words, ink: ink([(-28..<10, 10..<14)])),
                       "38 high, 2 below: a quarter is 9.5")
        XCTAssertFalse(Attachment.cutsGlyphBody(rows: words, ink: ink([(-8..<13, 10..<14)])),
                       "21 high, 5 below: not more than a quarter (5.25)")
        XCTAssertTrue(Attachment.cutsGlyphBody(rows: words, ink: ink([(-8..<14, 10..<14)])),
                      "22 high, 6 below: more than a quarter (5.5)")
        XCTAssertFalse(Attachment.cutsGlyphBody(rows: words, ink: ink([(-40..<0, 0..<64), (10..<40, 20..<30)])),
                       "a glyph wholly below the rows cuts nothing")
        XCTAssertTrue(Attachment.cutsGlyphBody(rows: words, ink: ink([(-30..<8, 10..<12), (8..<30, 12..<14)])),
                      "two strokes meeting at a corner are one glyph, 60 high and 22 below")
        XCTAssertFalse(Attachment.cutsGlyphBody(rows: words, ink: ink([(-30..<8, 10..<12), (8..<30, 13..<15)])),
                       "a column apart they are two: one ends at the rows, one lies below them")
        XCTAssertTrue(Attachment.cutsGlyphBody(rows: words, ink: ink([(-30..<10, 0..<4), (-8..<30, 40..<44)])),
                      "any glyph through its body is enough")
        let band = 26..<30
        XCTAssertTrue(Attachment.hasFlatFoot(ink([(-30..<20, 0..<64)]), in: band), "no ink in the band")
        XCTAssertTrue(Attachment.hasFlatFoot(ink([(-30..<26, 0..<64), (26..<30, 0..<32)]), in: band),
                      "ink over half of the width there")
        XCTAssertFalse(Attachment.hasFlatFoot(ink([(-30..<26, 0..<64), (26..<30, 0..<31)]), in: band),
                       "under half")
        XCTAssertFalse(Attachment.hasFlatFoot(ink([(-30..<26, 0..<64), (26..<30, 0..<8), (26..<30, 30..<38),
                                                   (26..<30, 56..<64)]), in: band),
                       "three feet dotting it: 24 of 64")
    }

    /// A line cut around ink (`FittingMathAttachment.pieces`): cut where a
    /// gap meets it; a piece under `shortest` left out, unless it is at an
    /// edge where it joins the words' line; and whether what is kept is at
    /// least half (`keepsHalf`, rule A).
    func testALineIsCutOnlyAtItsGapsAndKeepsHalf() {
        let whole: Range<CGFloat> = 0..<64
        func pieces(_ gaps: [Range<CGFloat>], before: Bool = false, after: Bool = false) -> [Range<CGFloat>] {
            FittingMathAttachment.pieces(of: whole, cutAt: gaps, shortest: 16, joinsLeft: before, joinsRight: after)
        }
        XCTAssertEqual(pieces([]), [whole], "no gap: whole")
        XCTAssertEqual(pieces([70..<80]), [whole], "a gap outside it: whole")
        XCTAssertEqual(pieces([28..<36]), [0..<28, 36..<64], "a gap across it")
        XCTAssertEqual(pieces([4..<12]), [12..<64], "a short edge piece joining nothing: left out")
        XCTAssertEqual(pieces([4..<12], before: true), [0..<4, 12..<64], "a short edge piece joining the words: kept")
        XCTAssertEqual(pieces([10..<20, 24..<40], before: true), [0..<10, 40..<64], "a speck between two gaps: left out")
        XCTAssertEqual(pieces([-2..<66], before: true, after: true), [], "cut away whole: nothing")
        XCTAssertTrue(FittingMathAttachment.keepsHalf([0..<32], of: whole), "exactly half")
        XCTAssertFalse(FittingMathAttachment.keepsHalf([0..<31], of: whole), "less than half")
        XCTAssertTrue(FittingMathAttachment.keepsHalf([-10..<20, 50..<64], of: whole), "counted inside it only: 34")
        XCTAssertFalse(FittingMathAttachment.keepsHalf([], of: whole), "nothing")
    }

    /// A seeded generator (SplitMix64): the same made-up inks every run.
    private struct SplitMix: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// Under its own ink the band keeps a device row of air above it where
    /// the room has one ("never touching"), is never on a row of ink, never
    /// past the room — and is never empty: the look was decided in points
    /// (`FittingMathAttachment.ownBand`; lowest ink row 30, room to row 36).
    func testAnOwnUnderlineKeepsARowOfAirWhereTheRoomHasIt() {
        func band(_ top: CGFloat, _ last: CGFloat, _ pixels: CGFloat = 2) -> Range<CGFloat> {
            FittingMathAttachment.ownBand(top: top, lowestInk: 30, lastRow: last, pixels: pixels)
        }
        XCTAssertEqual(band(32, 36), 32..<34, "snapped with air: where it is")
        XCTAssertEqual(band(31, 36), 32..<34, "touching the ink: a row down")
        XCTAssertEqual(band(29, 36), 32..<34, "on the ink: off it, with a row of air")
        XCTAssertEqual(band(31, 33), 31..<33, "no room for air: touching, never on the ink")
        XCTAssertEqual(band(34, 35), 33..<35, "past the room: up into the air")
        XCTAssertEqual(band(31, 32), 31..<32, "a room of one row: thinner")
        XCTAssertEqual(band(31, 31), 30..<31,
                       "no row of the room below the ink on this grid: its last row, never past it (decided in ems)")
        XCTAssertEqual(FittingMathAttachment.ownBand(top: 12, lowestInk: nil, lastRow: 20, pixels: 1), 12..<13,
                       "no ink in its columns: where it snapped")
        XCTAssertEqual(FittingMathAttachment.ownBand(top: 31, lowestInk: 30, lastRow: 40, pixels: 2, inkBelow: 34),
                       31..<33, "touching, the next line's ink two rows under: it stays (a row of air above that ink)")
        XCTAssertEqual(FittingMathAttachment.ownBand(top: 31, lowestInk: 30, lastRow: 40, pixels: 2, inkBelow: 35),
                       32..<34, "touching, room above the next line's ink: a row down")
    }

    /// `string` drawn at `scale` (white ground; the formulas black), per
    /// linked formula in drawing order: its look as `linkUnderlineLooks`
    /// reports it and as its plan recorded it (`plansRecordedForTesting`),
    /// the device columns its plan keeps and the whole, its device columns,
    /// how many of them have an underline pixel (the drawing with vs without
    /// the formulas' underlines) in the plan's rows, how many underline
    /// pixels under it lie outside those rows (a filled line: exactly its
    /// rows; AppKit's line of the words: a row of slack either way; down to
    /// the top of another formula under it, whose underline is that one's;
    /// another formula's line over these columns is that one's),
    /// and how many gaps (runs of its inner columns without underline) hold
    /// none of its own ink within two rows of the plan's and two columns.
    @MainActor
    private static func plannedUnderlines(_ string: NSAttributedString, width: CGFloat, scale: CGFloat,
                                          _ label: String)
        -> [(look: FittingMathAttachment.UnderlineLook, planned: FittingMathAttachment.UnderlineLook, kept: CGFloat,
             whole: CGFloat, columns: Int, drawnColumns: Int, outside: Int, gapsWithoutInk: Int)] {
        let recorded = FittingMathAttachment.plansRecordedForTesting
        FittingMathAttachment.plansRecordedForTesting = []
        let with = drawnBitmap(string, width: width, scale: scale)
        let plans = FittingMathAttachment.plansRecordedForTesting ?? []
        FittingMathAttachment.plansRecordedForTesting = recorded
        let without = drawnBitmap(string, width: width, scale: scale, underlines: false)
        let rowBytes = with.bitmap.bytesPerRow, high = with.bitmap.pixelsHigh, wide = with.bitmap.pixelsWide
        let a = [UInt8](with.data), b = [UInt8](without.data)
        func differs(_ x: Int, _ y: Int) -> Bool {
            let at = y * rowBytes + x * 4
            return (0..<3).contains { abs(Int(a[at + $0]) - Int(b[at + $0])) > 40 }
        }
        let looks = FittingMathAttachment.linkUnderlineLooks(of: with.view.layoutManager!, at: with.view.textContainerOrigin)
        guard plans.count == looks.count else {
            XCTFail("\(label): \(plans.count) plans for \(looks.count) linked formulas")
            return []
        }
        let frames = looks.map(\.frame)
        func deviceColumns(of frame: CGRect) -> Range<Int> {
            let left = Int((frame.minX * scale).rounded()), right = max(left + 1, Int((frame.maxX * scale).rounded()))
            return max(0, left)..<min(wide, right)
        }
        // Each plan's rows, from the bitmap's top: the device rows counted
        // down (`DeviceRows`) — from 0 at the top where the device's y grows
        // down (a view's cached display), from -high where it grows up; a
        // filled line exactly its rows, AppKit's line of the words a row of
        // slack either way.
        let bands = plans.map { plan -> (band: Range<Int>, allowed: Range<Int>) in
            let offset = plan.baselineRow < 0 ? high : 0
            let band = (Int(plan.band.lowerBound) + offset)..<(Int(plan.band.upperBound) + offset)
            switch plan.look {
            case .own, .ownTight, .release(words: false, _): return (band, band)
            default: return (band, (band.lowerBound - 1)..<(band.upperBound + 1))
            }
        }
        return zip(looks, plans).enumerated().map { index, item in
            let (entry, plan) = item
            let frame = entry.frame, columns = deviceColumns(of: frame)
            let (band, allowed) = bands[index]
            let end = min(high, frames.filter { other in
                other != frame && other.minY > frame.minY && deviceColumns(of: other).overlaps(columns)
            }.map { Int($0.minY * scale) }.min() ?? high)
            // The rows another formula's line takes over these columns (an
            // own line in the top of the next line's box, above its ink).
            let others = bands.indices.filter { $0 != index && deviceColumns(of: frames[$0]).overlaps(columns) }
                .map { bands[$0].allowed }
            let top = max(0, Int(frame.minY * scale))
            let outside = (top..<max(top, end)).filter { y in !allowed.contains(y) && !others.contains { $0.contains(y) } }
                .reduce(0) { sum, y in sum + columns.filter { differs($0, y) }.count }
            let lowest = min(high, max(0, allowed.lowerBound))
            let rows = lowest..<max(lowest, min(high, allowed.upperBound))
            let drawn = Set(columns.filter { x in rows.contains { differs(x, $0) } })
            let ink = ownInk(entry.formula, frame: frame, scale: scale, wide: wide, high: high, above: 20)
            func inked(_ x: Int) -> Bool {
                ((band.lowerBound - 2)..<(band.upperBound + 2)).contains { y in
                    y >= 0 && y < high && (x - 2...x + 2).contains { $0 >= 0 && $0 < wide && ink.contains(y * wide + $0) }
                }
            }
            // Runs of its inner columns (its edge columns may be shared
            // with the words' line beside it) with no underline.
            var gapsWithoutInk = 0
            var x = columns.lowerBound + 1
            while x < columns.upperBound - 1 {
                guard !drawn.contains(x) else { x += 1; continue }
                var run = x..<(x + 1)
                while run.upperBound < columns.upperBound - 1, !drawn.contains(run.upperBound) {
                    run = run.lowerBound..<(run.upperBound + 1)
                }
                if !run.contains(where: inked) { gapsWithoutInk += 1 }
                x = run.upperBound
            }
            return (entry.look, plan.look, plan.kept, plan.whole, columns.count, drawn.count, outside, gapsWithoutInk)
        }
    }

    /// The pixels (`y * wide + x`) where `formula`'s picture alone, drawn in
    /// `frame` as TextKit draws it (respecting the flipped drawing), has an
    /// alpha over `above` (of 255), on a `wide` × `high` grid at `scale`,
    /// rows down.
    @MainActor
    private static func ownInk(_ formula: FittingMathAttachment, frame: CGRect, scale: CGFloat, wide: Int,
                               high: Int, above: UInt8) -> Set<Int> {
        guard let image = formula.image(forBounds: CGRect(origin: .zero, size: frame.size), textContainer: nil,
                                        characterIndex: 0),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: wide, height: high, bitsPerComponent: 8, bytesPerRow: wide * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return [] }
        // Rows down from the top, as the text view draws.
        bitmap.translateBy(x: 0, y: CGFloat(high))
        bitmap.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        NSGraphicsContext.restoreGraphicsState()
        var found = Set<Int>()
        for index in 0..<(wide * high) where pixels[index * 4 + 3] > above { found.insert(index) }
        return found
    }

    // MARK: - Copy, print

    /// What a copy carries is the text's, never the window's spacing: the
    /// rich text on the pasteboard (and the RTF it writes) has no raised
    /// run, no line height and no item gap — the indents stay.
    func testACopyCarriesNoLineSpacing() throws {
        for zoom in Self.zooms {
            let parts = shown(Self.bodyDocument, .comfortable, zoom: zoom).map { SelectionPiece.text($0.string) }
            let output = DocumentCopyBuilder.build(parts)
            let full = NSRange(location: 0, length: output.rtf.length)
            var indents = 0
            output.rtf.enumerateAttributes(in: full) { attributes, range, _ in
                XCTAssertNil(attributes[.baselineOffset], "no raised run @\(zoom) \(range)")
                if let style = attributes[.paragraphStyle] as? NSParagraphStyle {
                    XCTAssertEqual(style.minimumLineHeight, 0, "@\(zoom)")
                    XCTAssertEqual(style.paragraphSpacingBefore, 0, "@\(zoom)")
                    if style.headIndent > 0 { indents += 1 }
                }
            }
            XCTAssertGreaterThan(indents, 0, "the items keep their indents @\(zoom)")
            let rtf = try output.rtf.data(from: full, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            let text = String(decoding: rtf, as: UTF8.self)
            XCTAssertFalse(text.contains("\\up") || text.contains("\\dn"), "no raised text in the RTF @\(zoom)")
            XCTAssertFalse(text.contains("\\sl"), "no line height in the RTF @\(zoom)")
            XCTAssertFalse(text.contains("\\sb"), "no space before in the RTF @\(zoom)")
            // The same copy from compact: the same characters, and the same
            // rich text, byte for byte (paragraphs, items, terms, quote and
            // alert text, summaries, notes).
            let compact = DocumentCopyBuilder.build(shown(Self.bodyDocument, .compact, zoom: zoom).map {
                SelectionPiece.text($0.string)
            })
            XCTAssertEqual(output.plain, compact.plain)
            let compactRTF = try compact.rtf.data(from: NSRange(location: 0, length: compact.rtf.length),
                                                  documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
            XCTAssertEqual(String(decoding: rtf, as: UTF8.self), String(decoding: compactRTF, as: UTF8.self),
                           "the rich text is Compact's @\(zoom)")
        }
        // A quote's code box, rule and formula, a quoted item and an alert:
        // Compact's rich text too. The space above a code box is the box's,
        // no spacing: it stays in the copy, in both values, as the release
        // copies it.
        for zoom in Self.zooms {
            var copies: [BodySpacing: DocumentCopyOutput] = [:]
            for spacing in BodySpacing.allCases {
                copies[spacing] = DocumentCopyBuilder.build(shown(Self.quotedBlocksDocument, spacing, zoom: zoom).map {
                    SelectionPiece.text($0.string)
                })
            }
            let output = try XCTUnwrap(copies[.comfortable]), compact = try XCTUnwrap(copies[.compact])
            XCTAssertEqual(output.plain, compact.plain)
            let rtf = [output, compact].map { copy in
                (try? copy.rtf.data(from: NSRange(location: 0, length: copy.rtf.length),
                                    documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]))
                    .map { String(decoding: $0, as: UTF8.self) } ?? ""
            }
            XCTAssertFalse(rtf[0].isEmpty)
            XCTAssertEqual(rtf[0], rtf[1], "the rich text is Compact's @\(zoom)")
            XCTAssertFalse(rtf[0].contains("\\up") || rtf[0].contains("\\dn") || rtf[0].contains("\\sl"), "@\(zoom)")
            for copy in [output, compact] {
                let text = copy.rtf.string as NSString
                let code = text.range(of: "let answer")
                guard code.location != NSNotFound else { XCTFail("@\(zoom)"); continue }
                let box = copy.rtf.attribute(.paragraphStyle, at: code.location, effectiveRange: nil) as? NSParagraphStyle
                XCTAssertEqual(box?.paragraphSpacingBefore ?? 0, BlockLayout.QuotedCode.air * zoom, accuracy: 0.001,
                               "the code box keeps its air @\(zoom)")
            }
        }
    }

    /// Print and Export as PDF are paper: every look they are made in draws
    /// compact (`ExportOptions`), so the PDF of a document is the same page
    /// for page, run for run, whichever spacing the window reads in.
    @MainActor
    func testPrintAndPDFStayCompact() async throws {
        // The math fonts from the source tree: a quote's formula is printed.
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let comfortable = theme(.comfortable), compact = theme(.compact)
        XCTAssertEqual(ExportOptions.documentTheme(comfortable).theme.spacing, .compact)
        XCTAssertTrue(ExportOptions.documentTheme(comfortable).preparesLike(.documentTheme(compact)))
        XCTAssertEqual(ExportOptions.standard().theme.spacing, .compact)
        let documents = Self.printedDocuments
        XCTAssertEqual(documents.count, 11)
        var printed: [[String]] = []
        for markdown in documents {
            var pages: [[String]] = []
            for look in [compact, comfortable] {
                let document = await PDFExportManager.prepare(documentText: markdown, options: .documentTheme(look))
                let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
                pages.append(Self.pageContents(data))
            }
            XCTAssertFalse(pages[0].isEmpty)
            XCTAssertEqual(pages[0], pages[1], String(markdown.prefix(40)))
            printed.append(pages[0])
        }
        // The comparison sees a difference where there is one: no two of
        // the documents print the same pages.
        XCTAssertEqual(Set(printed).count, documents.count)
    }

    /// Eleven documents print as they always did, every text kind in them
    /// (a quote's code box, rule and formula too: `PrintedQuotedCodeBlock`).
    private static let printedDocuments: [String] = [
        bodyDocument,
        "# Title\n\nA paragraph that wraps " + String(repeating: "and wraps ", count: 40) + "\n\n## Section\n\nMore.",
        "- a\n- b\n  - nested\n- [ ] task\n- [x] done\n\n1. one\n2. two\n\n   later paragraph\n",
        "> quote " + String(repeating: "text ", count: 60) + "\n>\n> second paragraph\n>\n> - item\n",
        "> [!WARNING]\n> An alert " + String(repeating: "body ", count: 50),
        "Term\n: definition " + String(repeating: "words ", count: 40) + "\n\nOther\n: another",
        "Text[^a] and more[^b].\n\n[^a]: First note " + String(repeating: "words ", count: 30) + "\n[^b]: Second.",
        "| a | b |\n|---|---|\n| c | d " + String(repeating: "cell ", count: 20) + "|\n\n```swift\nlet x = 1\n```",
        "Line one\\\nline two\\\nline three\n\n<br>\n<br>\n\n---\n\nAfter the rule.",
        String(repeating: "A long paragraph " + String(repeating: "of prose ", count: 30) + "\n\n", count: 30),
        quotedBlocksDocument,
    ]

    /// Every page of a PDF as its content stream's bytes (the document's
    /// dates and id differ between two exports, the pages do not).
    private static func pageContents(_ data: Data) -> [String] {
        guard let provider = CGDataProvider(data: data as CFData), let pdf = CGPDFDocument(provider) else { return [] }
        return (0..<pdf.numberOfPages).compactMap { index in
            guard let page = pdf.page(at: index + 1), let dictionary = page.dictionary else { return nil }
            var contents: CGPDFStreamRef?
            guard CGPDFDictionaryGetStream(dictionary, "Contents", &contents), let stream = contents else { return nil }
            var format = CGPDFDataFormat.raw
            guard let bytes = CGPDFStreamCopyData(stream, &format) as Data? else { return nil }
            return bytes.base64EncodedString()
        }
    }

    // MARK: - The setting

    /// A change of the stored value re-renders: the same text parses into
    /// other strings and other row heights (the window's `DocumentIdentity`
    /// holds the value, so a change starts that parse — as a font change
    /// does); setting it back draws exactly what was drawn before.
    func testAChangedSettingRendersTheDocumentAgain() throws {
        let suite = try TemporaryDefaults("BodySpacingSetting")
        defer { suite.remove() }
        func rendered() -> (strings: [AttributedString], heights: [CGFloat]) {
            let theme = MarkdownTheme.cached(for: .light).withSpacing(BodySpacing.stored(in: suite.defaults))
            let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(Self.bodyDocument)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 500,
                                                       math: math)
            return (blocks.compactMap { if case .text(let a) = $0.content { return a } else { return nil } },
                    measured.table.heights)
        }
        // Two themes that differ only in their spacing are two looks to
        // everything that compares themes (`drawsLike`, the export's
        // `preparesLike` before it forces Compact).
        let base = MarkdownTheme.cached(for: .light)
        XCTAssertFalse(base.drawsLike(base.withSpacing(.comfortable)), "a spacing-only difference is another look")
        XCTAssertTrue(base.drawsLike(base.withSpacing(.compact)))
        // Nothing stored: the default, Comfortable.
        let before = rendered()
        XCTAssertEqual(before.strings, Self.rendered(.comfortable, math: math).strings)
        suite.defaults.set(BodySpacing.compact.rawValue, forKey: BodySpacing.defaultsKey)
        let after = rendered()
        XCTAssertNotEqual(before.strings, after.strings)
        XCTAssertLessThan(after.heights.reduce(0, +), before.heights.reduce(0, +))
        suite.defaults.removeObject(forKey: BodySpacing.defaultsKey)
        let back = rendered()
        XCTAssertEqual(back.strings, before.strings)
        XCTAssertEqual(back.heights, before.heights)
    }

    /// The body document's text strings in `spacing`, as a window parses.
    private static func rendered(_ spacing: BodySpacing, math: MathRendering) -> (strings: [AttributedString], heights: [CGFloat]) {
        let theme = MarkdownTheme.cached(for: .light).withSpacing(spacing)
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(bodyDocument)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 500, math: math)
        return (blocks.compactMap { if case .text(let a) = $0.content { return a } else { return nil } },
                measured.table.heights)
    }

    /// The cost stays linear: a comfortable parse and measure of 8× the text
    /// costs about 8× (the line height is laid on once per line, never per
    /// run or per row of the document).
    func testComfortableParseAndMeasureStayLinear() {
        let theme = theme(.comfortable)
        let unit = "A paragraph with **bold**, `code` and a [link](https://e.com) in it.\n\n- an item\n- [ ] a task\n\n"
        let cost = CostScaling.compare(small: 200, limit: 24) { count in
            let text = String(repeating: unit, count: count)
            return {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(text)
                _ = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                math: nil)
            }
        }
        XCTAssertLessThan(cost.ratio, 24, cost.description)
    }
}
