import XCTest
import PDFKit
import SwiftUI
import AppKit

/// Inline-formatting tests for MarkdownRenderer: asserts on the rendered
/// plain text (markers consumed) and on semantic attributes (links).
final class RendererTests: XCTestCase {

    private var renderer: MarkdownRenderer {
        MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
    }

    private func rendered(_ text: String) -> String {
        String(renderer.renderInline(text).characters)
    }

    // MARK: - Emphasis

    func testBoldConsumesMarkers() {
        XCTAssertEqual(rendered("**bold**"), "bold")
        XCTAssertEqual(rendered("__bold__"), "bold")
    }

    func testItalicConsumesMarkers() {
        XCTAssertEqual(rendered("*italic*"), "italic")
    }

    func testBoldItalicConsumesMarkers() {
        XCTAssertEqual(rendered("***both***"), "both")
    }

    func testMidWordUnderscoreIsNotItalic() {
        XCTAssertEqual(rendered("snake_case_name"), "snake_case_name")
    }

    func testStrikethroughConsumesMarkers() {
        XCTAssertEqual(rendered("~~gone~~"), "gone")
    }

    func testNestedEmphasisInsideBold() {
        XCTAssertEqual(rendered("**bold *and italic* text**"), "bold and italic text")
    }

    // MARK: - Inline code

    func testInlineCodeSingleBacktick() {
        XCTAssertEqual(rendered("`code`"), "code")
    }

    func testInlineCodeDoubleBacktickStripsOneSpace() {
        XCTAssertEqual(rendered("`` `literal` ``"), "`literal`")
    }

    // MARK: - Escapes

    func testEscapedAsteriskIsLiteral() {
        XCTAssertEqual(rendered("\\*not italic\\*"), "*not italic*")
    }

    // MARK: - Links

    func testInlineLinkAttachesURL() {
        let attr = renderer.renderInline("[text](https://example.com)")
        XCTAssertEqual(String(attr.characters), "text")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString, "https://example.com")
    }

    func testLinkWithParenthesesInURL() {
        let attr = renderer.renderInline("[wiki](https://en.wikipedia.org/wiki/Foo_(bar))")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString,
                       "https://en.wikipedia.org/wiki/Foo_(bar)")
    }

    func testReferenceLinkResolvesFromDefinitions() {
        let refRenderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light),
                                           referenceDefinitions: ["ref": "https://example.com"])
        let attr = refRenderer.renderInline("[text][ref]")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString, "https://example.com")
    }

    func testInlineLinkTitleIsNotPartOfTheURL() {
        let attr = renderer.renderInline(#"[text](https://example.com "Title")"#)
        XCTAssertEqual(String(attr.characters), "text")
        XCTAssertEqual(attr.runs.compactMap(\.link).map(\.absoluteString), ["https://example.com"])
    }

    func testLinkTextMayContainBalancedBrackets() {
        let attr = renderer.renderInline("[a [b] c](https://example.com)")
        XCTAssertEqual(String(attr.characters), "a [b] c")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString, "https://example.com")
    }

    func testLinkDestinationWithSpacesIsKeptWhole() {
        let attr = renderer.renderInline("[doc](My Notes.md)")
        XCTAssertEqual(String(attr.characters), "doc")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString, "My%20Notes.md")
    }

    /// Runs `body` on a thread with the parse task's small (512 KB) stack, so
    /// unbounded recursion crashes here instead of passing on the 8 MB main stack.
    private func onSmallStack(_ body: @escaping () -> Void) {
        let done = DispatchSemaphore(value: 0)
        let thread = Thread { body(); done.signal() }
        thread.stackSize = 512 * 1024
        thread.start()
        XCTAssertEqual(done.wait(timeout: .now() + 30), .success)   // a hang detector, not a speed bound
    }

    /// Links cannot contain links: link text renders with links disabled, so
    /// nesting is bounded at one level however many brackets there are.
    /// Linear, not a wall-clock bound: 8× the nesting may cost at most 24×
    /// the CPU time (quadratic ≈ 64×) — `CostScaling`.
    func testDeeplyNestedLinkBracketsDoNotRecurse() {
        func nested(_ n: Int) -> String {
            String(repeating: "[", count: n) + "![a](b)" + String(repeating: "](u)", count: n)
        }
        let markdown = nested(5000)
        var text = ""
        onSmallStack {
            text = String(self.renderer.render(markdown).characters)
        }
        XCTAssertTrue(text.contains("[Image: a]"))
        let renderer = self.renderer
        let cost = CostScaling.compare(small: 625, limit: 24) { n in
            let markdown = nested(n)
            return { _ = renderer.render(markdown) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }

    /// Unclosed brackets cost O(1) each: the renderer keeps a bracket stack
    /// (no forward scan per `[`), and the only per-`]` work — checking the
    /// text as a reference label — is capped (`isLinkLabel`). Proved by
    /// counting that work for N and 4N, not by the clock (the 1 s assert
    /// this replaced depended on the machine).
    func testUnclosedBracketsRenderInLinearTime() {
        func labelWork(_ line: String) -> Int {
            var work = 0
            var openers: [String.Index] = []
            var index = line.startIndex
            while index < line.endIndex {
                let byte = line.utf8[index]
                if byte == UInt8(ascii: "[") { openers.append(line.utf8.index(after: index)) }
                if byte == UInt8(ascii: "]"), let open = openers.popLast() {
                    _ = InlineSyntaxScanner.isLinkLabel(line[open..<index], work: &work)
                }
                index = line.utf8.index(after: index)
            }
            return work
        }
        let small = String(repeating: "[[a] ", count: 5_000)
        let large = String(repeating: "[[a] ", count: 20_000)
        XCTAssertLessThanOrEqual(labelWork(large), 4 * labelWork(small))
        XCTAssertLessThanOrEqual(labelWork(large), large.utf8.count)
        // With a definition, so every `]` really asks for its label.
        let refRenderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light),
                                           referenceDefinitions: ["b": "https://b.example"])
        let text = String(refRenderer.render(large).characters)
        XCTAssertTrue(text.hasPrefix("[[a] [[a]"))
        XCTAssertEqual(text.count, large.count, "every character kept (trailing space trimmed, newline added)")
    }

    func testInlineScreenshotImageWithSpaces() {
        XCTAssertEqual(rendered("see ![shot](Screenshot 2024-10-01 at 10.00.00.png) here"),
                       "see [Image: shot] here")
    }

    // MARK: - Inline images (D10 / D11)

    private var refRenderer: MarkdownRenderer {
        MarkdownRenderer(theme: MarkdownTheme.cached(for: .light),
                         referenceDefinitions: ["ref": "https://x.org/ref.png"])
    }

    func testInlineHttpImageCarriesItsLink() {
        let attr = renderer.renderInline("see ![pic](https://x.org/p.png) here")
        XCTAssertEqual(String(attr.characters), "see [Image: pic] here")
        XCTAssertEqual(attr.runs.compactMap(\.link).map(\.absoluteString), ["https://x.org/p.png"])
    }

    /// Clicking an embedded image used to open a multi-MB "Open data: link?" alert.
    func testInlineDataImageHasNoLink() {
        let attr = renderer.renderInline("see ![pic](data:image/png;base64,iVBORw0KGgo=) and ![x](DATA:image/gif;base64,R0lG)")
        XCTAssertEqual(String(attr.characters), "see [Image: pic] and [Image: x]")
        XCTAssertTrue(attr.runs.compactMap(\.link).isEmpty)
    }

    func testInlineImageWithEmptyAlt() {
        XCTAssertEqual(rendered("![](https://x.org/p.png)"), "[Image]")
    }

    /// The placeholder's English byte for byte as before 1.18, now that its
    /// words are looked up once and filled per image (#69 part 3,
    /// `ImagePlaceholderWords`): the alt as written after its character
    /// references, a right-to-left alt with no isolate around it, an alt
    /// never read as a format (`%@`, `%%`) or for slots (U+E000), an
    /// isolate the AUTHOR wrote kept (only the lookup's own go), a linked
    /// picture alike. Held to English by `L10n`'s seam (the test bundle's
    /// en.lproj), whatever language the Mac runs in.
    func testAnInlineImagesPlaceholderReadsAsBefore() {
        let hebrew = "\u{05EA}\u{05DE}\u{05D5}\u{05E0}\u{05D4}"
        let cases: [(String, String)] = [
            ("![](p.png)", "[Image]"),
            ("![logo](p.png)", "[Image: logo]"),
            ("![a &amp; b &#169;](p.png)", "[Image: a & b \u{00A9}]"),
            ("![\(hebrew)](p.png) x", "[Image: \(hebrew)] x"),
            ("![50% %@ %lld %%](p.png)", "[Image: 50% %@ %lld %%]"),
            ("![\u{E000}x\u{E001}](p.png)", "[Image: \u{E000}x\u{E001}]"),
            ("![\u{2068}x\u{2069} e\u{0301}](p.png)", "[Image: \u{2068}x\u{2069} e\u{0301}]"),
            ("see [![b](i.svg)](https://x.org) here", "see [Image: b] here"),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(rendered(markdown).unicodeScalars.map(\.value), expected.unicodeScalars.map(\.value), markdown)
        }
    }

    func testInlineImageTitleAndPointyDestination() {
        let titled = renderer.renderInline(#"![a](https://x.org/p.png "t")"#)
        XCTAssertEqual(titled.runs.compactMap(\.link).map(\.absoluteString), ["https://x.org/p.png"])
        XCTAssertEqual(String(titled.characters), "[Image: a]")
        XCTAssertEqual(rendered("![a](<p q.png>) after"), "[Image: a] after")
    }

    func testInlineReferenceImagesResolve() {
        for markdown in ["![b][ref]", "![ref][]", "![ref]", "![b][REF]"] {
            let attr = refRenderer.renderInline(markdown)
            XCTAssertTrue(String(attr.characters).hasPrefix("[Image: "), "\(markdown) → \(String(attr.characters))")
            XCTAssertFalse(String(attr.characters).contains("!"), markdown)
            XCTAssertEqual(attr.runs.compactMap(\.link).map(\.absoluteString), ["https://x.org/ref.png"], markdown)
        }
    }

    func testUndefinedReferenceImageStaysLiteral() {
        XCTAssertEqual(String(refRenderer.renderInline("![b][nope]").characters), "![b][nope]")
        XCTAssertEqual(rendered("![b]"), "![b]")
    }

    /// The badge idiom: the link text holds an image. The placeholder carries
    /// the OUTER link; nothing of the syntax leaks into the text.
    func testLinkWrappedImageCarriesTheOuterLink() {
        let attr = renderer.renderInline("[![b](https://x.org/img.svg)](https://x)")
        let text = String(attr.characters)
        XCTAssertTrue(text.contains("Image: b"), text)
        XCTAssertFalse(text.contains("]("), text)
        XCTAssertEqual(Set(attr.runs.compactMap(\.link).map(\.absoluteString)), ["https://x"])
    }

    func testLinkWrappedReferenceImageCarriesTheOuterLink() {
        let attr = refRenderer.renderInline("[![b][ref]](https://x) and [![b][ref]][ref]")
        let text = String(attr.characters)
        XCTAssertEqual(text, "[Image: b] and [Image: b]")
        XCTAssertEqual(attr.runs.compactMap(\.link).map(\.absoluteString),
                       ["https://x", "https://x.org/ref.png"])
    }

    func testLinkWrappedDataImageCarriesTheOuterLinkOnly() {
        let attr = renderer.renderInline("[![b](data:image/png;base64,AAAA)](https://x)")
        XCTAssertEqual(String(attr.characters), "[Image: b]")
        XCTAssertEqual(Set(attr.runs.compactMap(\.link).map(\.absoluteString)), ["https://x"])
    }

    func testAutolink() {
        let attr = renderer.renderInline("see https://example.com/page now")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString, "https://example.com/page")
    }

    // MARK: - Task lists

    func testTaskListCheckboxes() {
        let unchecked = String(renderer.render("- [ ] todo").characters)
        let checked = String(renderer.render("- [x] done").characters)
        XCTAssertTrue(unchecked.contains("☐"))
        XCTAssertTrue(checked.contains("☑"))
    }

    // MARK: - List indentation

    /// Paragraph style of the first list item in `markdown`, as the NSTextView
    /// pipeline sees it (SwiftUI `Text` ignores paragraph styles entirely).
    private func listStyle(_ markdown: String, scale: CGFloat = 1.0) throws -> NSParagraphStyle {
        let r = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: scale)
        let ns = try NSAttributedString(r.render(markdown), including: \.appKit)
        let style = ns.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        return try XCTUnwrap(style, "list item carries no paragraph style")
    }

    /// The bug: with no hanging indent a wrapped item's continuation lines fall
    /// back to the marker's margin, so bullets/numbers and text share one edge.
    func testListItemHangsWrappedLinesPastItsMarker() throws {
        for markdown in ["- alpha", "1. alpha", "- [ ] alpha", "- [x] alpha"] {
            let style = try listStyle(markdown)
            XCTAssertGreaterThan(style.firstLineHeadIndent, 0,
                                 "\(markdown): marker sits flush against the text margin")
            XCTAssertGreaterThan(style.headIndent, style.firstLineHeadIndent,
                                 "\(markdown): wrapped lines are not hung under the item text")
        }
    }

    /// Every paragraph style in `markdown`, in document order.
    private func listStyles(_ markdown: String) throws -> [NSParagraphStyle] {
        let r = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
        let ns = try NSAttributedString(r.render(markdown), including: \.appKit)
        var out: [NSParagraphStyle] = []
        ns.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: ns.length)) { v, _, _ in
            if let style = v as? NSParagraphStyle { out.append(style) }
        }
        return out
    }

    /// The items of ONE list must share a hanging indent, or their text starts
    /// at a different x. The body font is not monospaced, so "1. " and "10. "
    /// are 18.47 pt and 31.00 pt wide at a 21 pt body — a 12.5 pt step, visible
    /// at a glance on any list that crosses ten items.
    func testOrderedItemsOfOneListShareTheirHangingIndent() throws {
        let markdown = (1...12).map { "\($0). alpha" }.joined(separator: "\n")
        let indents = Set(try listStyles(markdown).map { $0.headIndent })
        XCTAssertEqual(indents.count, 1,
                       "items of one list hang at \(indents.sorted()) instead of sharing one indent")
    }

    /// X where the item TEXT (after "N. ") starts on each line of `markdown`,
    /// laid out by TextKit exactly as the NSTextView pipeline does. This is the
    /// visual truth: a shared `headIndent` alone only aligns wrapped lines,
    /// while the first line starts wherever `firstLineHeadIndent` + the marker
    /// glyphs put it.
    private func textStartXs(_ markdown: String) throws -> [CGFloat] {
        let r = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
        let ns = try NSAttributedString(r.render(markdown), including: \.appKit)
        let storage = NSTextStorage(attributedString: ns)
        let layout = NSLayoutManager()
        let container = NSTextContainer(size: CGSize(width: 2000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layout.addTextContainer(container)
        storage.addLayoutManager(layout)
        layout.ensureLayout(for: container)

        let text = ns.string as NSString
        var xs: [CGFloat] = []
        for match in try NSRegularExpression(pattern: #"^ *\d+\. "#, options: .anchorsMatchLines)
            .matches(in: ns.string, range: NSRange(location: 0, length: text.length)) {
            let glyph = layout.glyphIndexForCharacter(at: match.range.upperBound)
            let fragment = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            xs.append(fragment.minX + layout.location(forGlyphAt: glyph).x)
        }
        return xs
    }

    private func assertOneTextEdge(_ markdown: String, items: Int,
                                   file: StaticString = #filePath, line: UInt = #line) throws {
        let xs = try textStartXs(markdown)
        XCTAssertEqual(xs.count, items, "items found", file: file, line: line)
        for x in xs.dropFirst() {
            XCTAssertEqual(x, xs[0], accuracy: 0.01,
                           "item text edges \(xs.map { ($0 * 100).rounded() / 100 })", file: file, line: line)
        }
    }

    /// The real requirement behind PR #27: the TEXT of every item of one list
    /// starts at the same x, markers right-aligned under the widest one.
    func testOrderedItemTextOfOneListStartsAtOneX() throws {
        try assertOneTextEdge((1...12).map { "\($0). alpha" }.joined(separator: "\n"), items: 12)
    }

    /// "9. " is wider than "1. " in the body font although both are three
    /// characters — the widest marker is measured, not counted.
    func testWidestMarkerIsMeasuredNotCounted() throws {
        try assertOneTextEdge((1...9).map { "\($0). alpha" }.joined(separator: "\n"), items: 9)
    }

    /// Blank lines (loose lists), nested bullets and continuation text between
    /// the items keep them in one list.
    func testLooseAndNestedContentKeepsOrderedListTogether() throws {
        let markdown = """
        1. alpha

        2. beta
           - nested bullet
             continued
        3. gamma
            1. nested ordered
            2. nested ordered
        10. delta
        """
        let xs = try textStartXs(markdown)
        XCTAssertEqual(xs.count, 6)
        for i in [1, 2, 5] { XCTAssertEqual(xs[i], xs[0], accuracy: 0.01, "outer list at \(xs)") }
        XCTAssertEqual(xs[3], xs[4], accuracy: 0.01, "nested list at \(xs)")
        XCTAssertGreaterThan(xs[3], xs[0], "nested list must sit deeper than its parent")
    }

    /// A paragraph at the list's own margin ends the list: the next ordered
    /// item is a new list and hangs under its own marker only.
    func testParagraphAtListMarginEndsTheList() throws {
        let xs = try textStartXs("1. alpha\n\nplain paragraph\n\n10. beta")
        XCTAssertEqual(xs.count, 2)
        XCTAssertGreaterThan(xs[1], xs[0], "separate lists keep their own marker widths")
    }

    /// The narrowest marker is pushed right, never left of the list gutter, and
    /// the widest one stays at the gutter itself.
    func testWidestMarkerStaysAtTheGutter() throws {
        let styles = try listStyles((1...10).map { "\($0). alpha" }.joined(separator: "\n"))
        let firstLines = styles.map { $0.firstLineHeadIndent }
        XCTAssertEqual(firstLines.min() ?? -1, try listStyle("- alpha").firstLineHeadIndent, accuracy: 0.01)
        XCTAssertEqual(firstLines.last ?? -1, firstLines.min() ?? -1, accuracy: 0.01, "item 10 is the widest")
        XCTAssertGreaterThan(firstLines[0], firstLines[9], "item 1 is pushed right under 10")
    }

    /// A wider marker has to hang further, or "10." would overlap its own text.
    func testWiderOrderedMarkerHangsFurther() throws {
        let single = try listStyle("1. alpha")
        let double = try listStyle("10. alpha")
        XCTAssertGreaterThan(double.headIndent, single.headIndent)
    }

    func testNestedItemsIndentDeeperThanTheirParent() {
        // Two-space and four-space nesting are both common, and neither may
        // collapse a level onto its parent's margin.
        for unit in ["  ", "    "] {
            let levels = (0...3).map { MarkdownRenderer.listLevel(for: Substring(String(repeating: unit, count: $0))) }
            XCTAssertEqual(levels, levels.sorted(), "unit '\(unit)': levels not monotonic")
            XCTAssertEqual(Set(levels).count, levels.count, "unit '\(unit)': two levels share one margin")
            XCTAssertEqual(levels.first, 0, "unit '\(unit)': top level must be 0")
        }
    }

    func testTabIndentIsOneNestingStep() {
        XCTAssertEqual(MarkdownRenderer.listLevel(for: "\t"), 1)
        XCTAssertEqual(MarkdownRenderer.listLevel(for: "\t\t"), 2)
    }

    func testListLevelIsCappedForRunawayIndents() {
        XCTAssertLessThanOrEqual(MarkdownRenderer.listLevel(for: Substring(String(repeating: " ", count: 400))), 8)
    }

    /// Indents are point values, so they have to follow ⌘+ / ⌘- like the fonts.
    func testListIndentScalesWithZoom() throws {
        let normal = try listStyle("- alpha")
        let zoomed = try listStyle("- alpha", scale: 2.0)
        XCTAssertEqual(zoomed.firstLineHeadIndent, normal.firstLineHeadIndent * 2, accuracy: 0.01)
        XCTAssertGreaterThan(zoomed.headIndent, normal.headIndent)
    }

    /// Nesting must stay in the characters too: the print/PDF pipeline renders
    /// through SwiftUI `Text`, which drops paragraph styles.
    func testNestingSurvivesInPlainTextForPrintPipeline() {
        let out = String(renderer.render("- top\n  - nested\n").characters)
        XCTAssertTrue(out.contains("• top"))
        XCTAssertTrue(out.contains("    • nested"))
    }

    // MARK: - Definition lists

    private func definitionList(_ groups: [MarkdownRenderer.DefinitionGroup],
                                scale: CGFloat = 1.0) -> AttributedString {
        MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: scale)
            .renderDefinitionList(groups: groups)
    }

    /// The indent has to live in the CHARACTERS as well: print/PDF renders the
    /// block through SwiftUI `Text`, which ignores NSParagraphStyle, so without
    /// the spaces a printed definition would share its term's left edge.
    func testDefinitionListPlainTextCarriesTheIndentForPrint() {
        let attr = definitionList([.init(terms: ["Apple"], definitions: ["A fruit"])])
        XCTAssertEqual(String(attr.characters), "Apple\n    A fruit\n")
    }

    func testDefinitionGroupsAreSeparatedByABlankLine() {
        let attr = definitionList([
            .init(terms: ["Apple"], definitions: ["fruit"]),
            .init(terms: ["Orange"], definitions: ["citrus"])
        ])
        XCTAssertEqual(String(attr.characters), "Apple\n    fruit\n\nOrange\n    citrus\n")
    }

    /// Paragraph style / font of the definition body, as only the NSTextView
    /// pipeline sees them.
    private func definitionBody(_ groups: [MarkdownRenderer.DefinitionGroup],
                                scale: CGFloat = 1.0) throws -> (font: NSFont, style: NSParagraphStyle) {
        let attr = definitionList(groups, scale: scale)
        let ns = try NSAttributedString(attr, including: \.appKit)
        // First character of the definition text, past "term\n" + the indent spaces.
        let plain = String(attr.characters)
        let offset = try XCTUnwrap(plain.range(of: "\n    ")).upperBound
        let index = plain.distance(from: plain.startIndex, to: offset)
        let font = try XCTUnwrap(ns.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
        let style = try XCTUnwrap(ns.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
                                  "definition body carries no paragraph style")
        return (font, style)
    }

    func testDefinitionBodyIsIndentedAndHangsItsWrappedLines() throws {
        let groups: [MarkdownRenderer.DefinitionGroup] = [.init(terms: ["Apple"], definitions: ["A fruit"])]
        let body = try definitionBody(groups)
        XCTAssertEqual(body.style.firstLineHeadIndent, 24, accuracy: 0.01)
        XCTAssertGreaterThan(body.style.headIndent, body.style.firstLineHeadIndent,
                             "wrapped lines must hang under the definition text, not under its indent spaces")

        // The term itself sits at the text margin, in semibold.
        let ns = try NSAttributedString(definitionList(groups), including: \.appKit)
        let termStyle = ns.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(termStyle?.firstLineHeadIndent ?? 0, 0, accuracy: 0.01)
        let termFont = try XCTUnwrap(ns.attribute(.font, at: 0, effectiveRange: nil) as? NSFont)
        XCTAssertTrue(termFont.fontDescriptor.symbolicTraits.contains(.bold), "term must be semibold")
        XCTAssertFalse(body.font.fontDescriptor.symbolicTraits.contains(.bold), "definition must not be bold")
    }

    /// Indents are point values, so ⌘+ / ⌘- has to move them like the fonts.
    func testDefinitionIndentScalesWithZoom() throws {
        let groups: [MarkdownRenderer.DefinitionGroup] = [.init(terms: ["Apple"], definitions: ["A fruit"])]
        let normal = try definitionBody(groups)
        let zoomed = try definitionBody(groups, scale: 2.0)
        XCTAssertEqual(zoomed.style.firstLineHeadIndent, normal.style.firstLineHeadIndent * 2, accuracy: 0.01)
        XCTAssertGreaterThan(zoomed.style.headIndent, normal.style.headIndent)
    }

    func testDefinitionListRendersInlineFormatting() {
        let attr = definitionList([.init(terms: ["**Apple** pie"],
                                         definitions: ["A [fruit](https://example.com)"])])
        XCTAssertEqual(String(attr.characters), "Apple pie\n    A fruit\n")
        XCTAssertEqual(attr.runs.compactMap(\.link).first?.absoluteString, "https://example.com")
    }

    func testDefinitionBodyJoinsSoftBreaks() {
        let attr = definitionList([.init(terms: ["Term"], definitions: ["first part\nwrapped tail"])])
        XCTAssertEqual(String(attr.characters), "Term\n    first part wrapped tail\n")
    }

    /// A hard break inside a definition keeps two lines — both still indented.
    func testDefinitionBodyKeepsHardBreaks() throws {
        let attr = definitionList([.init(terms: ["Term"], definitions: ["first part  \nsecond line"])])
        let lines = DrawnLines.of(attr)
        XCTAssertEqual(lines.first?.text, "Term")
        // The definition's next line, at its text — indented from the term.
        DrawnLines.assertBreaks(Array(lines.dropFirst()), ["first part", "second line"])
        XCTAssertGreaterThan(try XCTUnwrap(lines.last).x, try XCTUnwrap(lines.first).x + 24)
    }

    // MARK: - Soft line breaks

    /// CommonMark: a single newline inside a paragraph is a soft break,
    /// rendered as a space — not a visible line break.
    func testSingleNewlineJoinsParagraphLines() {
        let out = String(renderer.render("one\ntwo").characters)
        XCTAssertTrue(out.contains("one two"), "soft break rendered as line break: \(out)")
    }

    func testBlankLineStillSeparatesParagraphs() {
        let out = String(renderer.render("one\n\ntwo").characters)
        XCTAssertFalse(out.contains("one two"))
    }

    func testTrailingDoubleSpaceIsHardBreak() {
        DrawnLines.assertBreaks(DrawnLines.of(renderer.render("one  \ntwo")), ["one", "two"])
    }

    func testTrailingBackslashIsHardBreak() {
        let out = renderer.render("one\\\ntwo")
        DrawnLines.assertBreaks(DrawnLines.of(out), ["one", "two"])
        XCTAssertFalse(String(out.characters).contains("\\"), "hard-break backslash must be consumed")
    }

    /// Where QuickMD cuts what CommonMark calls one paragraph — a picture
    /// line, an `<img>` or `<picture>` line, a `<br>` line (folded into a
    /// break), a `$$` line, in a definition too — a backslash ending the
    /// line before the cut was CommonMark's hard break before that line,
    /// which the cut draws: it is no text (`MarkdownBlockParser
    /// .breakBeforeCut`, at every such cut). Since the backslash at a
    /// paragraph's end became text these drew "a\"; the release
    /// drew "a", CommonMark a break. A blank line before the picture, white
    /// space after the backslash, `\\`, and a line that interrupts the
    /// paragraph (an item) keep it literal, as CommonMark.
    func testABackslashBeforeALineQuickMDCutsOffIsABreak() throws {
        let theme = MarkdownTheme.cached(for: .light)
        func drawn(_ markdown: String) -> [String] {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            return blocks.map { block in
                if case .image = block.content { return "image" }
                if case .mathBlock = block.content { return "formula" }
                return measured.converted[block.id]?.string.replacingOccurrences(of: "\u{2028}", with: "⏎") ?? "?"
            }
        }
        let cases: [(String, [String])] = [
            ("Screenshot:\\\n![shot](s.png)", ["Screenshot:", "image"]),
            ("- a\\\n  ![x](y.png)", ["• a", "image"]),
            ("a\\\n<img src=\"x.png\">\nb", ["a", "image", "b"]),
            ("a\\\n<picture><img src=\"x.png\"></picture>", ["a", "image"]),
            // A `<br>` line folds in: the backslash's break and its own.
            ("a\\\n<br>\nb", ["a⏎⏎b"]),
            ("Term\n: def\\\n<br>\nmore", ["Term\n    def⏎⏎more"]),
            ("a\\\n$$x$$", ["a", "formula"]),
            // The ends of a quote and of a definition ("a\" here).
            ("> a\\\n![x](y.png)", ["a", "image"]),
            ("> [!NOTE]\n> a\\\n![x](y.png)", ["a", "image"]),
            ("> a\\\nb\\\n![x](y.png)", ["a⏎b", "image"]),
            ("Term\n: def\\\n  ![x](y.png)", ["Term\n    def", "image"]),
            ("Term\n: def\\\n$$x$$", ["Term\n    def", "formula"]),
            // Literal: the paragraph ended, or the backslash is no break.
            ("a\\\n\n![s](s.png)", ["a\\", "image"]),
            ("a\\  \n![s](s.png)", ["a\\", "image"]),
            ("a\\\\\n![s](s.png)", ["a\\", "image"]),
            ("a\\\n- b", ["a\\", "• b"]),
            ("> a\\\n# h", ["a\\", "h"]),
            ("Term\n: def\\\n# h", ["Term\n    def\\", "h"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(drawn(markdown), expected, markdown.debugDescription)
        }
    }

    /// Every hard break is one drawn break, a `<br>` line folded into
    /// the paragraph above too: after a line that ends in a break already
    /// (`a\`, `a␣␣`), after another `<br>` line, with two tags on its line,
    /// two breaks — as CommonMark (markdown-it-py `a<br />⏎<br>⏎b`) and as a
    /// quote's body draws the same lines; one tag after plain text is one
    /// break as before, a literal backslash stays text. Before the fix the fold
    /// drew one break for each of them, the quote two.
    func testEachLineBreakTagIsABreakOfItsOwn() {
        let theme = MarkdownTheme.cached(for: .light)
        func drawn(_ markdown: String) -> String? {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            return blocks.first.flatMap { measured.converted[$0.id]?.string }?
                .replacingOccurrences(of: "\u{2028}", with: "⏎")
        }
        let cases: [(String, String)] = [
            ("a\\\n<br>\nb", "a⏎⏎b"), ("a  \n<br>\nb", "a⏎⏎b"), ("a\n<br>\n<br>\nb", "a⏎⏎b"),
            ("a\n<br><br>\nb", "a⏎⏎b"), ("a\n<br>\nb", "a⏎b"), ("a\\  \n<br>\nb", "a\\⏎⏎b"),
            ("a\\\\\n<br>\nb", "a\\⏎b"),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(drawn(markdown), expected, markdown.debugDescription)
            let quote = markdown.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            XCTAssertEqual(drawn(quote), expected, quote.debugDescription)
        }
        XCTAssertEqual(drawn("- a\\\n  <br>\n  b"), "• a⏎⏎b")
        XCTAssertEqual(drawn("1. a\\\n   <br>\n   b\n2. c"), "1. a⏎⏎b\n2. c")
        XCTAssertEqual(drawn("Term\n: def\\\n<br>\nmore"), "Term\n    def⏎⏎more")
    }

    /// A line of `<br>` tags without the container's marker or indent is a
    /// LAZY line of a quote's, an alert's or a footnote's open paragraph, and
    /// so is every line after it that would be one: a tag alone cannot
    /// interrupt a paragraph (CommonMark, HTML block kind 7; markdown-it-py
    /// `<blockquote><p>a <br> b</p>`), as in an item (`- a⏎<br>⏎b`). Each
    /// draws as its twin with the markers / indent written out. Before
    /// the fix the quote and the note ended at the `<br>` line, `b` a
    /// paragraph of its own (the release drew it so too). A note's indented
    /// `<br>` no longer closes its paragraph either. A blank line still ends
    /// them, and a picture line is still our cut.
    func testALineBreakLineIsALazyLineOfAQuoteOrANote() {
        let theme = MarkdownTheme.cached(for: .light)
        func drawn(_ markdown: String) -> [String] {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            return blocks.compactMap { measured.converted[$0.id]?.string.replacingOccurrences(of: "\u{2028}", with: "⏎") }
        }
        let twins: [(lazy: String, written: String, drawn: [String])] = [
            ("> a\n<br>\nb", "> a\n> <br>\n> b", ["a⏎b"]),
            ("> a\n<br><br>\nb", "> a\n> <br><br>\n> b", ["a⏎⏎b"]),
            ("> a\n<br>\n<br>\nb", "> a\n> <br>\n> <br>\n> b", ["a⏎⏎b"]),
            ("> a\\\n<br>\nb", "> a\\\n> <br>\n> b", ["a⏎⏎b"]),
            ("> > a\n> <br>\n> b", "> > a\n> > <br>\n> > b", ["a⏎b"]),
            ("> - a\n<br>\nb", "> - a\n>   <br>\n>   b", ["• a⏎b"]),
            ("> [!NOTE]\n> a\n<br>\nb", "> [!NOTE]\n> a\n> <br>\n> b", ["a⏎b"]),
        ]
        for twin in twins {
            XCTAssertEqual(drawn(twin.lazy), twin.drawn, twin.lazy.debugDescription)
            XCTAssertEqual(drawn(twin.written), twin.drawn, twin.written.debugDescription)
        }
        // A note: the reference, then the notes list holding "a⏎b".
        for lazy in ["x[^1]\n\n[^1]: a\n<br>\nb", "x[^1]\n\n[^1]: a\n    <br>\nb"] {
            let notes = drawn(lazy)
            XCTAssertEqual(notes, drawn("x[^1]\n\n[^1]: a\n    <br>\n    b"), lazy.debugDescription)
            XCTAssertEqual(notes.count, 2, "\(notes)")
            XCTAssertTrue(notes.last?.contains("1. a⏎b") == true, "\(notes)")
        }
        // The definitions pre-pass reads them so too: the list after the
        // quote is a list (its note and link definition are its own), not
        // more of a paragraph `b` (`DefinitionPlacement`).
        for (lazy, written) in [
            ("> a\n<br>\nb\n2. x\n\n    [x]: http://u\n\n[a][x]", "> a\n> <br>\n> b\n2. x\n\n    [x]: http://u\n\n[a][x]"),
            ("> a\n<br>\nb\n2. x\n\n    [^1]: n\n\ny[^1]", "> a\n> <br>\n> b\n2. x\n\n    [^1]: n\n\ny[^1]"),
        ] {
            XCTAssertEqual(drawn(lazy), drawn(written), lazy.debugDescription)
            XCTAssertEqual(drawn(lazy).prefix(3), ["a⏎b", "2. x", lazy.hasSuffix("[a][x]") ? "a" : "y¹"])
        }
        XCTAssertEqual(drawn("> a\n<br>\n\nb"), ["a", "b"])
        let ended = drawn("x[^1]\n\n[^1]: a\n<br>\n\nb")
        XCTAssertEqual(ended.count, 3, "\(ended)")
        XCTAssertEqual(ended.dropFirst().first, "b")
        XCTAssertEqual(drawn("> a\n<img src=\"x.png\">\nb").first, "a")
        // Fewer markers than the quote: both passes group the `<br>` line
        // with the inner quote, so a definition after it is the
        // quote's text, as in its written-out twin, and `[t][x]` stays
        // literal (markdown-it).
        for (lazy, written) in [
            ("> > a\n> <br>\n> > [x]: http://u\n\n[t][x]", "> > a\n> > <br>\n> > [x]: http://u\n\n[t][x]"),
            ("> > a\n> <br>\n> > b", "> > a\n> > <br>\n> > b"),
            ("> > a\n> <br><br>\n> b", "> > a\n> > <br><br>\n> > b"),
            ("> > > a\n> <br>\n> > b", "> > > a\n> > > <br>\n> > > b"),
        ] {
            XCTAssertEqual(drawn(lazy), drawn(written), lazy.debugDescription)
            for markdown in [lazy, written] {
                // Every pair of lines both passes read into quote groups is
                // grouped alike by both (`HeadingsInItemsTests`' check).
                let trace = MarkdownBlockParser.tracingNesting { _ = MarkdownBlockParser(theme: theme).parse(markdown) }
                let lines = trace.prePassQuoteGroups.keys.filter { trace.loopQuoteGroups[$0] != nil }.sorted()
                XCTAssertEqual(lines.prefix(2), [0, 1], markdown.debugDescription)   // the `<br>` line is compared
                for (previous, line) in zip(lines, lines.dropFirst()) {
                    XCTAssertEqual(trace.prePassQuoteGroups[line] == trace.prePassQuoteGroups[previous],
                                   trace.loopQuoteGroups[line] == trace.loopQuoteGroups[previous],
                                   "\(markdown.debugDescription) line \(line)")
                }
            }
        }
        XCTAssertEqual(drawn("> > a\n> <br>\n> > [x]: http://u\n\n[t][x]"), ["a⏎[x]: http://u", "[t][x]"])
    }

    /// The same rule in every reader that ends a paragraph on its NEXT line,
    /// generated: each container — the margin, an item and its lazy line, a
    /// nested item, a quote and its lazy line, an alert and its lazy line, a
    /// nested quote with its outer quote's line and without a marker, a
    /// quoted item and its lazy line, a definition and its lazy line, a
    /// footnote and its lazy line, the same in an item, a `<details>` body —
    /// × each line QuickMD cuts off where CommonMark reads more of the
    /// paragraph (`MarkdownBlockParser.cutsParagraph`: a picture, a linked
    /// picture, `<img>`, `<br>`, `$$x$$`, a `$$` block): the backslash
    /// ending the text is a break, never drawn. × each line that starts a
    /// block in CommonMark too (a heading, a fence, a bullet, a rule): it
    /// stays text. Checks found a quote's lazy end and a definition's end
    /// drawing "a\" before a cut; a sweep found the nested
    /// quote's outer line, a footnote's lazy end, an `<img>` line and a
    /// table's header at the margin under an item's text too.
    func testEveryReaderDrawsABackslashBeforeOurCutAsABreak() {
        let theme = MarkdownTheme.cached(for: .light)
        func drawsBackslash(_ markdown: String) -> Bool {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            return blocks.contains { measured.converted[$0.id]?.string.contains("a\\") == true }
        }
        // A container: the document with `{X}` for the line after the text,
        // and what goes before that line's own later lines.
        let containers: [(template: String, prefix: String)] = [
            ("a\\\n{X}", ""), ("- a\\\n  {X}", "  "), ("- a\\\n{X}", ""), ("1. a\\\n   {X}", "   "),
            ("- x\n  - a\\\n    {X}", "    "),
            ("> a\\\n> {X}", "> "), ("> a\\\n{X}", ""), ("> [!NOTE]\n> a\\\n> {X}", "> "), ("> [!NOTE]\n> a\\\n{X}", ""),
            ("> > a\\\n> > {X}", "> > "), ("> > a\\\n> {X}", "> "), ("> > a\\\n{X}", ""),
            ("> - a\\\n>   {X}", ">   "), ("> - a\\\n{X}", ""),
            ("Term\n: a\\\n  {X}", "  "), ("Term\n: a\\\n{X}", ""),
            ("x[^n]\n\n[^n]: a\\\n    {X}", "    "), ("x[^n]\n\n[^n]: a\\\n{X}", ""),
            ("x[^n]\n\n- i\n\n  [^n]: a\\\n      {X}", "      "), ("x[^n]\n\n- i\n\n  [^n]: a\\\n{X}", ""),
            ("<details>\n\na\\\n{X}\n\n</details>", ""),
        ]
        let cuts = ["![x](y.png)", "[![x](y.png)](https://e.com)", "<img src=\"x.png\">",
                    "<a href=\"u\"><img src=\"x.png\"></a>", "<br>", "$$x$$", "$$\nx\n$$"]
        let blockStarts = ["# h", "```\nc\n```", "- b", "***"]
        for container in containers {
            func document(_ next: String) -> String {
                container.template.replacingOccurrences(
                    of: "{X}", with: next.replacingOccurrences(of: "\n", with: "\n" + container.prefix))
            }
            for cut in cuts {
                XCTAssertFalse(drawsBackslash(document(cut)), document(cut).debugDescription)
            }
            for start in blockStarts {
                XCTAssertTrue(drawsBackslash(document(start)), document(start).debugDescription)
            }
        }
        // A table's header at the margin under an item's text is a lazy line
        // (no table in CommonMark: the item's text); at the item's text, or
        // under a paragraph at the margin, it starts the table.
        XCTAssertFalse(drawsBackslash("- a\\\n| p | q |\n|---|---|"))
        XCTAssertTrue(drawsBackslash("- a\\\n  | p | q |\n  |---|---|"))
        XCTAssertTrue(drawsBackslash("a\\\n| p | q |\n|---|---|"))
        // A definition's lines are lazy ones: a line no block starts on but
        // no term either (a pipe row, a separator row) is more of its text;
        // a table, and any item against the document (`2. b` too), are not.
        XCTAssertFalse(drawsBackslash("Term\n: a\\\nx | y | z"))
        XCTAssertFalse(drawsBackslash("Term\n: a\\\n|---|---|"))
        XCTAssertTrue(drawsBackslash("Term\n: a\\\n| p | q |\n|---|---|"))
        XCTAssertTrue(drawsBackslash("Term\n: a\\\n2. b"))
        // A picture in a tag that starts an HTML block which may interrupt a
        // paragraph (kind 6) ends it in CommonMark too: the backslash stays.
        for template in ["a\\\n{X}", "- a\\\n{X}", "> a\\\n{X}", "Term\n: a\\\n{X}", "x[^n]\n\n[^n]: a\\\n{X}"] {
            let markdown = template.replacingOccurrences(of: "{X}", with: "<p align=\"center\"><img src=\"x.png\"></p>")
            XCTAssertTrue(drawsBackslash(markdown), markdown.debugDescription)
        }
    }

    /// A backslash hard break needs a line of the SAME paragraph after it
    /// (CommonMark): at a paragraph's end — before a blank line, a fence, a
    /// heading, a rule, a list item, a table, a quote, an HTML block, at the
    /// document's end — and on the last line of a list item, a quote, an
    /// alert, a footnote and a definition it is a literal `\`, drawn as
    /// written (markdown-it-py's CommonMark output for each, 2026-12-03).
    /// QuickMD dropped it there, in 1.16 too. A heading's and a table
    /// cell's `\` were text already; two trailing spaces at a paragraph's
    /// end are still no text; `\\` is one literal backslash; after white
    /// space a `\` is literal and two spaces after it break the line
    /// (CommonMark's rules; markdown-it-py draws `a\␣␣⏎b` without the break).
    func testABackslashAtTheEndOfABlockIsText() throws {
        let theme = MarkdownTheme.cached(for: .light)
        func drawn(_ markdown: String) -> [String] {
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700,
                                                       math: nil)
            return blocks.compactMap { measured.converted[$0.id]?.string }
                .map { $0.replacingOccurrences(of: "\u{2028}", with: "⏎") }
        }
        for after in ["\n\nb", "\n```\nx\n```", "\n# h", "\n***", "\n- i", "\n| x | y |\n|---|---|\n| 1 | 2 |", "\n> q",
                      "", "\n<div>x</div>"] {
            XCTAssertEqual(drawn("a\\" + after).first, "a\\", after.debugDescription)
        }
        let cases: [(String, [String])] = [
            ("- a\\\n- b", ["• a\\\n• b"]),
            ("- a\\", ["• a\\"]),
            ("1. a\\\n2. b", ["1. a\\\n2. b"]),
            ("- a\\\n\n  b\\", ["• a\\", "    b\\"]),
            ("> a\\", ["a\\"]),
            ("> [!NOTE]\n> a\\", ["a\\"]),
            ("> a\\\n> b\\", ["a⏎b\\"]),
            ("Term\n: def\\", ["Term\n    def\\"]),
            ("# a\\", ["a\\"]),
            ("a\\\n---", ["a\\"]),
            ("a\\\\", ["a\\"]),
            ("a\\ ", ["a\\"]),
            ("a \\", ["a \\"]),
            ("a\\  \nb", ["a\\⏎b"]),
            ("a\\\nb", ["a⏎b"]),
            ("a\\\n\\", ["a⏎\\"]),
            ("a\\\nb\\", ["a⏎b\\"]),
            ("a  \n\nb", ["a", "b"]),
            ("a  ", ["a"]),
            // A quote's line over its fence, its rule, its dashes (a Setext
            // heading, "a\\", since 1.17).
            ("> a\\\n> ```\n> x\n> ```", ["a\\\nx"]),
            ("> a\\\n> ---", ["a\\"]),
        ]
        for (markdown, expected) in cases {
            XCTAssertEqual(drawn(markdown), expected, markdown.debugDescription)
        }
        XCTAssertEqual(drawn("> a\\\n> ***").first?.components(separatedBy: "\n").first, "a\\")
        XCTAssertTrue(drawn("x[^1]\n\n[^1]: note\\").last?.contains("1. note\\") == true)
        guard case .table(let headers, let rows, _, _) = MarkdownBlockParser(theme: theme)
            .parse("| x\\ | y |\n|---|---|\n| 1\\ | 2 |").first?.content else { return XCTFail("a table") }
        XCTAssertEqual(headers + rows.flatMap { $0 }, ["x\\", "y", "1\\", "2"])
        // A copy and a search read the drawn text.
        let blocks = MarkdownBlockParser(theme: theme).parse("a\\\n\nb")
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700, math: nil)
        let first = try XCTUnwrap(measured.converted[blocks[0].id])
        XCTAssertEqual(DocumentCopyBuilder.build([.text(first)]).plain, "a\\")
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "a\\").matchBlockIds.count, 1)
        XCTAssertEqual(DocumentSearch.computeMatches(in: MarkdownBlockParser(theme: theme).parse("> q\\"), term: "q\\").matchBlockIds.count, 1)
    }

    /// Print draws the same text: the backslash at a paragraph's end is on
    /// the page.
    @MainActor
    func testABackslashAtAParagraphsEndPrints() async throws {
        let document = await PDFExportManager.prepare(documentText: "end\\\n\nnext\n", options: .standard())
        let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document))
        let text = try XCTUnwrap(PDFDocument(data: data)?.string)
        XCTAssertTrue(text.contains("end\\"), text)
    }

    func testEscapedTrailingBackslashIsNotHardBreak() {
        // `one\\` is a literal backslash, so the newline stays a soft break.
        let out = String(renderer.render("one\\\\\ntwo").characters)
        XCTAssertTrue(out.contains("one\\ two"))
    }

    func testStructuralLinesAreNotGluedIntoParagraph() {
        XCTAssertFalse(String(renderer.render("para\n# Title").characters).contains("para #"))
        XCTAssertFalse(String(renderer.render("para\n- item").characters).contains("para •"))
        XCTAssertFalse(String(renderer.render("para\n1. item").characters).contains("para 1."))
    }

    func testListItemsKeepTheirOwnLines() {
        let out = String(renderer.render("- one\n- two").characters)
        XCTAssertTrue(out.contains("• one\n"))
        XCTAssertTrue(out.contains("• two"))
    }

    func testContinuationLineLeadingIndentIsDropped() {
        let out = String(renderer.render("one\n   two").characters)
        XCTAssertTrue(out.contains("one two"))
    }

    /// The bug: wrapped item text on its own (indented) source lines fell out
    /// of the item and rendered as a flush-left paragraph. Lazy continuation
    /// pulls it back into the item, where the hanging indent applies.
    func testListItemAbsorbsWrappedContinuationLines() {
        let out = String(renderer.render("- first part,\n  wrapped middle,\n  wrapped tail").characters)
        XCTAssertTrue(out.contains("• first part, wrapped middle, wrapped tail"))
    }

    func testOrderedItemAbsorbsWrappedContinuationLines() {
        let out = String(renderer.render("1. first part\n   wrapped tail").characters)
        XCTAssertTrue(out.contains("1. first part wrapped tail"))
    }

    func testTaskItemAbsorbsWrappedContinuationLines() {
        let out = String(renderer.render("- [ ] first part\n  wrapped tail").characters)
        XCTAssertTrue(out.contains("☐ first part wrapped tail"))
    }

    func testNextListItemIsNotAbsorbedAsContinuation() {
        let out = String(renderer.render("- one\n- two").characters)
        XCTAssertTrue(out.contains("• one\n"))
        XCTAssertTrue(out.contains("• two"))
    }

    func testBlankLineEndsListItemParagraph() {
        let out = String(renderer.render("- item\n\npara").characters)
        XCTAssertFalse(out.contains("item para"))
    }

    // MARK: - Footnote references

    func testFootnoteReferenceRendersSuperscript() {
        let fnRenderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light),
                                          footnoteDefinitions: [(id: "note", content: "text")])
        let out = String(fnRenderer.renderInline("word[^note]").characters)
        XCTAssertEqual(out, "word\u{00B9}")
    }

    func testUnknownFootnoteReferenceLeftAsText() {
        let out = rendered("word[^missing]")
        XCTAssertEqual(out, "word[^missing]")
    }

    // MARK: - Dual-scope attributes (NSTextView pipeline)

    func testRenderedTextCarriesAppKitFontAndColor() throws {
        // TextBlockView converts via NSAttributedString(_, including: \.appKit).
        // If the renderer ever stops dual-stamping, the NSTextView pipeline
        // silently loses all fonts/colors — this pins the contract.
        let attr = renderer.renderInline("plain **bold** `code`")
        let ns = try NSAttributedString(attr, including: \.appKit)
        var fontsSeen = 0
        ns.enumerateAttribute(.font, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if value is NSFont { fontsSeen += 1 }
        }
        XCTAssertGreaterThan(fontsSeen, 0, "AppKit font attribute missing after conversion")
        var colorsSeen = 0
        ns.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if value is NSColor { colorsSeen += 1 }
        }
        XCTAssertGreaterThan(colorsSeen, 0, "AppKit color attribute missing after conversion")
    }

    func testLinkSurvivesAppKitConversion() throws {
        let attr = renderer.renderInline("[text](https://example.com)")
        let ns = try NSAttributedString(attr, including: \.appKit)
        var linkFound: URL?
        ns.enumerateAttribute(.link, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if let url = value as? URL { linkFound = url }
        }
        XCTAssertEqual(linkFound?.absoluteString, "https://example.com")
    }

    // MARK: - Inline math segmentation

    func testInlineMathSegmentation() {
        let segments = InlineMathSegmenter.split("before $x^2$ after")
        XCTAssertEqual(segments, [.text("before "), .math("x^2"), .text(" after")])
    }

    func testCurrencyIsNotMath() {
        let segments = InlineMathSegmenter.split("costs $100 and $200 total")
        XCTAssertEqual(segments, [.text("costs $100 and $200 total")])
    }

    /// v1.15: `$$…$$` inside text is an inline formula, as on GitHub
    /// (`para <math-renderer class="js-inline-math">$$v$$</math-renderer> inline`);
    /// until then the segmenter skipped it.
    func testDoubleDollarInTextIsInlineMath() {
        let segments = InlineMathSegmenter.split("a $$display$$ b")
        XCTAssertEqual(segments, [.text("a "), .math("display"), .text(" b")])
    }

    // MARK: - Headers

    func testRenderHeaderClampsLevel() {
        // Levels outside 1...6 must not crash (sizes array has 6 entries)
        _ = renderer.renderHeader("title", level: 0)
        _ = renderer.renderHeader("title", level: 99)
    }

    // MARK: - Zoom (⌘+ / ⌘-)

    /// Both style scopes must scale, or one of the two pipelines (SwiftUI Text
    /// vs. NSTextView) would keep rendering at the unzoomed size.
    func testFontScaleAppliesToBothScopes() {
        let scaled = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light), fontScale: 2.0)
        let run = scaled.renderHeader("title", level: 1).runs.first!
        XCTAssertEqual(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.pointSize, 64)  // 32 × 2
        XCTAssertNotNil(run.font)
    }

    /// Body paragraphs travel through the parser, not renderHeader — the path
    /// that was silently dropping the zoom in the first cut.
    func testFontScaleReachesBodyTextBlocks() {
        func bodySizes(_ scale: CGFloat) -> [CGFloat] {
            let parser = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: scale)
            return parser.parse("# Title\n\nSome **body** text.\n").flatMap { block -> [CGFloat] in
                guard case .text(let attr) = block.content else { return [] }
                return attr.runs.compactMap { $0[AttributeScopes.AppKitAttributes.FontAttribute.self]?.pointSize }
            }
        }
        XCTAssertEqual(bodySizes(1.0), [14, 14, 14])
        XCTAssertEqual(bodySizes(2.0), [28, 28, 28])
    }

    func testZoomStepsClampAtBothEnds() {
        let steps = MarkdownZoom.steps
        XCTAssertEqual(MarkdownZoom.bigger.applied(to: steps.last!, defaultScale: 1.0), steps.last!)
        XCTAssertEqual(MarkdownZoom.smaller.applied(to: steps.first!, defaultScale: 1.0), steps.first!)
        XCTAssertEqual(MarkdownZoom.bigger.applied(to: 1.0, defaultScale: 1.0), 1.1)
        XCTAssertEqual(MarkdownZoom.smaller.applied(to: 1.0, defaultScale: 1.0), 0.9)
        XCTAssertEqual(MarkdownZoom.actualSize.applied(to: 2.5, defaultScale: 1.0), 1.0)
        // An off-ladder value snaps to the nearest rung instead of getting stuck
        XCTAssertEqual(MarkdownZoom.bigger.applied(to: 1.04, defaultScale: 1.0), 1.1)
    }

    // MARK: Default zoom (#48)

    func testDefaultZoomChoicesAreRungsOfTheZoomLadder() {
        for choice in DefaultZoom.choices {
            XCTAssertTrue(MarkdownZoom.steps.contains(choice), "\(choice) is not a zoom step")
        }
    }

    func testDefaultZoomNormalizedKeepsExactChoices() {
        for choice in DefaultZoom.choices {
            XCTAssertEqual(DefaultZoom.normalized(choice), choice)
        }
    }

    func testDefaultZoomNormalizedSnapsToNearestChoice() {
        XCTAssertEqual(DefaultZoom.normalized(1.2), 1.25)
        XCTAssertEqual(DefaultZoom.normalized(1.6), 1.5)
        // Tie rule: exactly between two choices → the smaller one
        XCTAssertEqual(DefaultZoom.normalized(1.05), 1.0)
        XCTAssertEqual(DefaultZoom.normalized(1.875), 1.75)
        // Out of range clamps to the nearest end
        XCTAssertEqual(DefaultZoom.normalized(5.0), 2.0)
        XCTAssertEqual(DefaultZoom.normalized(0.1), 0.9)
    }

    func testDefaultZoomNormalizedRejectsGarbage() {
        XCTAssertEqual(DefaultZoom.normalized(0), 1.0)
        XCTAssertEqual(DefaultZoom.normalized(-1.25), 1.0)
        XCTAssertEqual(DefaultZoom.normalized(.nan), 1.0)
        XCTAssertEqual(DefaultZoom.normalized(.infinity), 1.0)
        XCTAssertEqual(DefaultZoom.normalized(-.infinity), 1.0)
    }

    /// Settings ▸ Fonts ▸ Default zoom names each choice as the zoom pill
    /// does (`ZoomText.percent`; the renderer's own `DefaultZoom.title` went
    /// in 1.18, nothing called it).
    func testDefaultZoomTitles() {
        XCTAssertEqual(ZoomText.percent(1.0), "100%")
        XCTAssertEqual(ZoomText.percent(1.25), "125%")
        XCTAssertEqual(ZoomText.percent(1.1), "110%")
        XCTAssertEqual(ZoomText.percent(0.9), "90%")
    }

    func testDefaultZoomStoredReadsItsOwnSuite() throws {
        let suite = try TemporaryDefaults("DefaultZoom")
        defer { suite.remove() }
        let defaults = suite.defaults

        XCTAssertEqual(DefaultZoom.stored(in: defaults), 1.0, "missing key")
        defaults.set(1.25, forKey: DefaultZoom.defaultsKey)
        XCTAssertEqual(DefaultZoom.stored(in: defaults), 1.25)
        defaults.set(1.2, forKey: DefaultZoom.defaultsKey)
        XCTAssertEqual(DefaultZoom.stored(in: defaults), 1.25)
        defaults.set("abc", forKey: DefaultZoom.defaultsKey)
        XCTAssertEqual(DefaultZoom.stored(in: defaults), 1.0, "non-numeric garbage")
    }

    func testActualSizeReturnsToTheDefaultAndStepsMoveFromThere() {
        XCTAssertEqual(MarkdownZoom.actualSize.applied(to: 2.5, defaultScale: 1.25), 1.25)
        XCTAssertEqual(MarkdownZoom.actualSize.applied(to: 1.25, defaultScale: 1.25), 1.25)
        XCTAssertEqual(MarkdownZoom.bigger.applied(to: 1.25, defaultScale: 1.25), 1.5)
        XCTAssertEqual(MarkdownZoom.smaller.applied(to: 1.25, defaultScale: 1.25), 1.1)
    }

    // MARK: - Character references (decoded like GitHub)

    /// Expected strings from `gh api markdown` (2026-11-04): named references
    /// from the full HTML5 table (`&ngE;` is two code points), numeric ones
    /// per CommonMark (0, a surrogate or > U+10FFFF → U+FFFD), a reference
    /// without its `;` or with an unknown name stays as written, and decoding
    /// happens after inline parsing (`&#42;x&#42;` is "*x*", not emphasis).
    func testCharacterReferencesDecodeLikeGitHub() {
        XCTAssertEqual(HTMLEntities.decode("AT&amp;T &copy; a&nbsp;b &rarr; &#35; &#0; &#xD800; &#1234567; &bogus; &amp &ngE; &#X41;"),
                       "AT&T © a\u{00A0}b → # \u{FFFD} \u{FFFD} \u{FFFD} &bogus; &amp \u{2267}\u{0338} A")
        XCTAssertEqual(HTMLEntities.decode("&CounterClockwiseContourIntegral; &#12345678; &#x1234567; &#; &#x; & ;"),
                       "\u{2233} &#12345678; &#x1234567; &#; &#x; & ;", "too many digits, no digits: literal")
        XCTAssertEqual(HTMLEntities.decode("&NewLine;&Tab;"), "\n\t")
        XCTAssertEqual(HTMLEntities.decode("no ampersand"), "no ampersand")

        let line = "AT&amp;T `&amp;` **&lt;b&gt;** ~~&gt;~~ ***&gt;*** [&amp;](http://x) ![a&amp;b](i.png) &#42;x&#42;"
        XCTAssertEqual(rendered(line), "AT&T &amp; <b> > > & [Image: a&b] *x*")
        let attributed = renderer.renderInline("&#42;x&#42;")
        XCTAssertEqual(attributed.runs.count, 1, "a decoded asterisk opens no emphasis")
    }

    /// Every kind that renders inline text decodes — paragraph, list, quote,
    /// alert, table cell, heading, footnote — and never a code block; a
    /// front-matter VALUE keeps its references, as GitHub shows front matter
    /// as plain text.
    func testCharacterReferencesDecodeInEveryTextKindButCodeAndFrontMatter() {
        let theme = MarkdownTheme.cached(for: .light)
        let md = """
        ---
        title: A&amp;B
        ---
        Para &copy; 2026[^n]

        - item &rarr; next

        > quote &amp; more

        > [!NOTE]
        > alert &hellip;

        | h&amp;h |
        |---|
        | cell&nbsp;x |

        ## Q&amp;A

        ```
        code &amp; stays
        ```

        ![a&amp;b](pic.png)

        [^n]: Note &amp; text
        """
        let blocks = MarkdownBlockParser(theme: theme).parse(md)
        let plain = MarkdownRenderer(theme: theme)
        var shown: [String] = []
        for block in blocks {
            switch block.content {
            case .text(let attributed): shown.append(String(attributed.characters))
            case .blockquote(let content, _), .alert(_, let content):
                shown.append(String(plain.renderQuotedBody(content).characters))
            case .table(let headers, let rows, let alignments, let style):
                shown.append(TableTextBuilder.plainString(headers: headers, rows: rows, alignments: alignments,
                                                          style: style, theme: theme, fontScale: 1))
            case .heading(let level, let title, _):
                shown.append(String(plain.renderHeader(title, level: level).characters))
            case .codeBlock(let code, _): shown.append(code)
            case .image(_, let alt, _, _): shown.append("image:" + alt)
            default: break
            }
        }
        let all = shown.joined(separator: "|")
        for expected in ["title\nA&amp;B\n", "Para © 2026", "item → next", "quote & more", "alert …",
                         "h&h\ncell\u{00A0}x\n", "Q&A", "code &amp; stays", "image:a&b", "Note & text"] {
            XCTAssertTrue(all.contains(expected), "\(expected.debugDescription) in \(all.debugDescription)")
        }
    }


    /// Review R5: CommonMark lets a backslash escape ANY ASCII punctuation
    /// (`\&amp;` is the text "&amp;"); expected from `gh api markdown`. `\$`
    /// is the one exception (keeps its backslash: inline math is found in the
    /// rendered text). The Contents sidebar shows exactly the heading's text.
    func testEveryASCIIPunctuationEscapesAndTheToCShowsTheHeadingText() {
        XCTAssertEqual(rendered("a \\&amp; \\< \\~x\\~ \\\" \\@ \\^ \\, b"), "a &amp; < ~x~ \" @ ^ , b")
        XCTAssertEqual(rendered("\\$5"), "$5", "an escaped dollar (R9: tagged, never math)")
        let heading = String(renderer.renderHeader("\\&amp; `&lt;x&gt;`", level: 1).characters)
        XCTAssertEqual(heading, "&amp; &lt;x&gt;")

        let entry = ToCEntry(id: "heading-0", level: 1, title: "\\&amp; `&lt;x&gt;` **Q&amp;A**", sourceLine: 0)
        XCTAssertEqual(entry.shownTitle(renderer: renderer), "&amp; &lt;x&gt; Q&A", "the ToC row = the heading")
        XCTAssertEqual(entry.shownTitle(renderer: renderer),
                       String(renderer.renderHeader(entry.title, level: 1).characters))
    }


    // MARK: - LaTeX escapes inside inline math (review R11)

    /// Inline math is found on the SOURCE line, before the escapes run (a
    /// formula is an atom whose characters are its source), so the formula
    /// reaches the engine with its LaTeX escapes (`$50\%$` typesets "50%": a bare `%` starts a TeX comment).
    /// Text outside the formula keeps Markdown's escapes. The copy tag carries
    /// the same LaTeX, and print uses the same `pieces(of:)`.
    func testInlineMathKeepsItsLaTeXEscapes() throws {
        for (source, latex) in [("$50\\%$", "50\\%"), ("$a\\,b$", "a\\,b"), ("$\\{x\\}$", "\\{x\\}"),
                                ("$a\\_b$", "a\\_b"), ("$a\\$b$", "a\\$b"), ("$a\\;b\\:c$", "a\\;b\\:c")] {
            XCTAssertEqual(shownParagraph("x " + source + " y").formulas, [latex], source)
        }
        let mixed = shownParagraph("Price \\$5, \\* and $a\\,b + \\{c\\}$ then \\_")
        XCTAssertEqual(mixed.formulas, ["a\\,b + \\{c\\}"])
        XCTAssertEqual(mixed.text, "Price $5, * and \u{FFFC} then _")

        // The copy tag (DocumentCopyBuilder writes `$<tag>$`) is the LaTeX too.
        let theme = MarkdownTheme.cached(for: .light)
        guard case .text(let attributed)? = MarkdownBlockParser(theme: theme).parse("t $50\\%$").first?.content else {
            return XCTFail("paragraph")
        }
        let ns = BlockTextConverter.makeNSAttributedString(
            from: attributed, hasInlineMath: true, theme: theme, fontScale: 1,
            math: MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 1, height: 1)) },
                                displayHeight: { _, _, _ in 0 }))
        var tags: [String] = []
        ns.enumerateAttribute(.qmdInlineMathSource, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
            if let value = value as? String { tags.append(value) }
        }
        XCTAssertEqual(tags, ["50\\%"])
        XCTAssertEqual(InlineMathSegmenter.pieces(of: attributed).map(\.length), [2, 6],
                       "the formula atom is its source: $50\\%$")
    }

    // MARK: - Formatting inside link text (review R13)

    /// A link's text is inline Markdown, as on GitHub (`gh api markdown`):
    /// `<a><strong>Docs</strong></a>`, `<a><em>plain</em></a>`,
    /// `<a><code>npm install</code></a>`, `<a><del>old</del></a>`,
    /// `<a>a <strong>b</strong> c</a>`, `<a href=u>https://x.com</a>`,
    /// `<a>a &amp; b</a>` — and the whole visible text carries the link.
    func testLinkTextIsInlineMarkdown() {
        let line = "[**Docs**](u) [*plain*](v) [`npm install`](u) [~~old~~](u) [a **b** c](u) [https://x.com](u) [a &amp; b](u)"
        let attributed = renderer.renderInline(line)
        XCTAssertEqual(String(attributed.characters), "Docs plain npm install old a b c https://x.com a & b")
        func run(_ text: String) -> AttributedString.Runs.Run? {
            attributed.runs.first { String(attributed[$0.range].characters) == text }
        }
        func font(_ text: String) -> NSFont? { run(text)?[AttributeScopes.AppKitAttributes.FontAttribute.self] }
        XCTAssertTrue(font("Docs")?.fontDescriptor.symbolicTraits.contains(.bold) ?? false)
        XCTAssertTrue(font("plain")?.fontDescriptor.symbolicTraits.contains(.italic) ?? false)
        XCTAssertTrue(font("npm install")?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? false)
        XCTAssertNotNil(run("old")?[AttributeScopes.AppKitAttributes.StrikethroughStyleAttribute.self])
        XCTAssertTrue(font("b")?.fontDescriptor.symbolicTraits.contains(.bold) ?? false)
        // Every visible character outside the spaces between links is linked;
        // the autolink-looking text links to the OUTER destination.
        for linked in ["Docs", "plain", "npm install", "old", "a ", "b", " c", "a & b"] {
            XCTAssertNotNil(run(linked)?.link, linked)
        }
        XCTAssertEqual(run("https://x.com")?.link?.absoluteString, "u")
    }

    // MARK: - Escapes in link text (review R12)

    /// A link's text with a backslash escape is parsed like the image case:
    /// GitHub shows "cost $5 and $6" (no formula) and "a * b"; a link without
    /// escapes or images keeps its exact plain text.
    func testLinkTextEscapesAreParsed() {
        let cost = shownParagraph("[cost \\$5 and \\$6](https://x.example)")
        XCTAssertEqual(cost.text, "cost $5 and $6")
        XCTAssertEqual(cost.formulas, [])
        let star = renderer.renderInline("[a \\* b](u) and [*plain*](v)")
        XCTAssertEqual(String(star.characters), "a * b and plain", "R13: link text is inline Markdown")
        XCTAssertEqual(Set(star.runs.compactMap { $0.link?.absoluteString }), ["u", "v"])
        XCTAssertTrue(star.runs.filter { String(star[$0.range].characters).contains("*") }.allSatisfy { $0.link != nil },
                      "the whole link text stays linked")
        // The same in a quote, through ReferenceLinks' rewrite.
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light))
            .parse("> [a \\* b][d] and [c \\$5][d]\n\n[d]: https://d.example")
        guard case .blockquote(let quote, _) = blocks[0].content else { return XCTFail("quote") }
        XCTAssertEqual(String(renderer.renderQuotedBody(quote).characters), "a * b and c $5")
    }

    // MARK: - Plain-text code blocks draw no token colours (1.15)

    /// Numbers, quoted strings, keyword-looking words and comment-looking
    /// lines — everything the generic highlighter colours.
    private static let colourBait = """
        Build finished in 42.5 s with 3 warnings
        Error: "config.yaml" not found, using 'defaults'
        if true then return nil for each Class
        # this looks like a comment
        // so does this one
        """

    /// The foreground colours of `string`, one per run.
    private func foregroundColours(_ string: NSAttributedString) -> Set<NSColor> {
        var colours = Set<NSColor>()
        string.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let colour = value as? NSColor { colours.insert(colour) }
        }
        return colours
    }

    /// ```` ```text ```` / ```` ```plaintext ```` (+ Linguist's one-word
    /// aliases of "Text"): GitHub draws them without any token colour —
    /// `gh api markdown -f mode=gfm` gives `<pre lang="text"><code>Build
    /// finished in 42.5 s …</code></pre>`, no `pl-*` span — so the block is
    /// `plainCode` exactly: one colour (the text colour), the same font, the
    /// same characters. Case and words after the language do not matter
    /// (`text title=a` → `<pre lang="text" data-meta="title=a">`).
    /// Since 1.17 NO info string is plain too (GitHub: `<pre><code>`,
    /// no span: log output, directory trees and prose were painted in code
    /// colours by a guess), and so are the words that say "do not
    /// highlight": `plain`, `none`, `nohighlight`, `no-highlight`, `output`,
    /// `log` (GitHub: no span for each, `gh api markdown` 2026-11-27) and
    /// `txt` (GitHub colours it as Linguist's "Adblock Filter List"; a
    /// writer means plain text by it).
    func testPlainTextCodeBlocksHaveNoTokenColours() {
        for scheme in [ColorScheme.light, .dark] {
            let theme = MarkdownTheme.cached(for: scheme)
            let plain = BlockTextConverter.plainCode(Self.colourBait, theme: theme, fontScale: 1.25)
            for language in ["text", "plaintext", "Text", "PLAINTEXT", "text title=a", "text\t{.x}",
                             "fundamental", "parindent",
                             "", " ", "plain", "Plain", "txt", "none", "nohighlight", "no-highlight",
                             "output", "OUTPUT title=run", "log"] {
                let shown = BlockTextConverter.highlightedCode(Self.colourBait, language: language,
                                                               theme: theme, fontScale: 1.25)
                XCTAssertTrue(shown.isEqual(to: plain), "```\(language) (\(scheme)) is plainCode")
                XCTAssertEqual(foregroundColours(shown), [NSColor(theme.textColor)], "```\(language)")
                XCTAssertFalse(BlockTextConverter.colorsCodeTokens(language: language))
            }
        }
    }

    /// Every other info string keeps the generic colouring, unchanged: real
    /// languages, an unknown word (1.17 leaves it as it was), `console`
    /// (GitHub colours a shell session), and a word that only STARTS like a
    /// plain one (`textile`, `plainly`, `logo`, `outputs`: the word, not a
    /// prefix). Only the colours differ from `plainCode`: characters and
    /// fonts are the same, so the measured height and search are unchanged.
    func testOtherCodeBlocksKeepTheirTokenColours() {
        let theme = MarkdownTheme.cached(for: .light)
        let plain = BlockTextConverter.plainCode(Self.colourBait, theme: theme, fontScale: 1)
        for language in ["swift", "json", "sh", "foobar", "console", "textile", "plainly", "logo", "outputs",
                         "python text"] {
            XCTAssertTrue(BlockTextConverter.colorsCodeTokens(language: language), "```\(language)")
            let shown = BlockTextConverter.highlightedCode(Self.colourBait, language: language,
                                                           theme: theme, fontScale: 1)
            XCTAssertEqual(shown.string, plain.string)
            XCTAssertFalse(shown.isEqual(to: plain), "```\(language) is coloured")
            let colours = foregroundColours(shown)
            for token in [theme.numberColor, theme.stringColor, theme.keywordColor, theme.commentColor] {
                XCTAssertTrue(colours.contains(NSColor(token)), "```\(language)")
            }
            var fontsMatch = true
            shown.enumerateAttribute(.font, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
                if (value as? NSFont) != (plain.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont) {
                    fontsMatch = false
                }
            }
            XCTAssertTrue(fontsMatch, "```\(language): colours only")
        }
    }

    /// Plain code through the parser: a fence with no info string, and code
    /// indented under a list item (which has none), come out plain; a named
    /// language keeps its colours.
    func testBlocksWithoutALanguageAreParsedToPlainCode() {
        let markdown = "```\nls -la # list \"files\"\n```\n\n- an item\n\n      indented 42 \"x\"\n\n```json\n{\"a\": 1}\n```\n"
        let languages = MarkdownBlockParser(colorScheme: .light).parse(markdown).compactMap { block -> String? in
            if case .codeBlock(_, let language) = block.content { return language }
            return nil
        }
        XCTAssertEqual(languages, ["", "", "json"])
        XCTAssertEqual(languages.map(BlockTextConverter.colorsCodeTokens(language:)), [false, false, true])
    }

    /// Top-level indented code (1.17) has no info
    /// string, so it is drawn plain like a bare fence — the same
    /// `plainCode`, in both schemes. GitHub: `<pre><code>` with no spans.
    func testTopLevelIndentedCodeIsPlain() throws {
        let code = "$ cmake -B build # \"Release\" 42\nReturn Value 0x1F"
        let blocks = MarkdownBlockParser(colorScheme: .light)
            .parse("Install:\n\n" + code.split(separator: "\n").map { "    " + $0 }.joined(separator: "\n"))
        guard case .codeBlock(let parsed, let language)? = blocks.last?.content else {
            return XCTFail("no top-level code block: \(blocks.map(\.id))")
        }
        XCTAssertEqual(parsed, code)
        XCTAssertEqual(language, "")
        for scheme in [ColorScheme.light, .dark] {
            let theme = MarkdownTheme.cached(for: scheme)
            let shown = BlockTextConverter.highlightedCode(parsed, language: language, theme: theme, fontScale: 1)
            XCTAssertTrue(shown.isEqual(to: BlockTextConverter.plainCode(parsed, theme: theme, fontScale: 1)), "\(scheme)")
            XCTAssertEqual(foregroundColours(shown), [NSColor(theme.textColor)], "\(scheme)")
        }
    }

    /// Plain code changes colours only: the same block laid out coloured (as it
    /// was) and plain (as it is now) has the same lines and every glyph in
    /// the same place, at a width that wraps — so the row the measurer sizes
    /// on `plainCode` is the view's either way.
    func testPlainAndColouredCodeLayOutTheSame() {
        let code = Self.colourBait + "\n" + String(repeating: "a long line that has to wrap 42 \"x\" ", count: 6)
        for scheme in [ColorScheme.light, .dark] {
            let theme = MarkdownTheme.cached(for: scheme)
            func layout(_ string: NSAttributedString) -> (lines: [NSRect], glyphs: [NSPoint], used: NSRect) {
                let storage = NSTextStorage(attributedString: string)
                let manager = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: 400, height: CGFloat.greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                manager.addTextContainer(container)
                storage.addLayoutManager(manager)
                manager.ensureLayout(for: container)
                var lines: [NSRect] = []
                manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) { rect, _, _, _, _ in
                    lines.append(rect)
                }
                let glyphs = (0..<manager.numberOfGlyphs).map { manager.location(forGlyphAt: $0) }
                return (lines, glyphs, manager.usedRect(for: container))
            }
            let coloured = layout(BlockTextConverter.highlightedCode(code, language: "swift", theme: theme, fontScale: 1))
            let plain = layout(BlockTextConverter.highlightedCode(code, language: "", theme: theme, fontScale: 1))
            XCTAssertGreaterThan(coloured.lines.count, code.split(separator: "\n").count, "the long line wraps")
            XCTAssertEqual(plain.lines, coloured.lines)
            XCTAssertEqual(plain.glyphs, coloured.glyphs)
            XCTAssertEqual(plain.used, coloured.used)
        }
    }

    // MARK: - Strings and comments: whichever starts first (1.17)

    /// Each UTF-16 unit of `code` as the window colours it in the light
    /// theme: `s` string, `c` comment, `n` number, `k` keyword, `t` type
    /// name, `.` the code colour.
    private func roles(_ code: String, _ language: String) -> String {
        let theme = MarkdownTheme.cached(for: .light)
        return Self.letters(BlockTextConverter.highlightedCode(code, language: language, theme: theme, fontScale: 1),
                            theme: theme)
    }

    private static func letters(_ shown: NSAttributedString, theme: MarkdownTheme) -> String {
        let roles: [(NSColor, Character)] = [(NSColor(theme.stringColor), "s"), (NSColor(theme.commentColor), "c"),
                                             (NSColor(theme.numberColor), "n"), (NSColor(theme.keywordColor), "k"),
                                             (NSColor(theme.typeColor), "t")]
        XCTAssertEqual(Set(roles.map(\.0)).count, roles.count, "the light theme tells the roles apart")
        var letters = [Character](repeating: ".", count: shown.length)
        shown.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
            guard let colour = value as? NSColor, let letter = roles.first(where: { $0.0 == colour })?.1 else { return }
            for index in range.lowerBound..<NSMaxRange(range) { letters[index] = letter }
        }
        return String(letters)
    }

    /// The highlighter before 1.17, as the reference for what the rule does
    /// not reach: every string first, a comment dropped where it overlaps
    /// one, then numbers, keywords and type names where neither is.
    private static func rolesBefore(_ code: String) -> String {
        let theme = MarkdownTheme.cached(for: .light)
        let shown = BlockTextConverter.plainCode(code, theme: theme, fontScale: 1).mutableCopy() as! NSMutableAttributedString
        let full = NSRange(location: 0, length: (code as NSString).length)
        var colored = IndexSet()
        for (pattern, colour) in [
            (#"\"[^\"]*\"|'[^']*'"#, theme.stringColor), (#"(//.*|#.*|--.*)"#, theme.commentColor),
            (#"\b\d+\.?\d*\b"#, theme.numberColor),
            (#"\b(func|function|def|class|struct|enum|let|var|const|if|else|for|while|return|import|from|pub|fn|async|await|try|catch|throw|new|self|this|nil|null|true|false|None|True|False)\b"#, theme.keywordColor),
            (#"\b[A-Z][a-zA-Z0-9]*\b"#, theme.typeColor),
        ] {
            for match in try! NSRegularExpression(pattern: pattern).matches(in: code, range: full) {
                guard let range = Range(match.range), !range.isEmpty, !colored.intersects(integersIn: range) else { continue }
                shown.addAttribute(.foregroundColor, value: NSColor(colour), range: match.range)
                colored.insert(integersIn: range)
            }
        }
        return letters(shown, theme: theme)
    }

    /// Every unit of `piece` (its first occurrence in `code`) has `role`.
    private func assertRole(_ code: String, _ language: String, _ piece: String, _ role: Character,
                            file: StaticString = #filePath, line: UInt = #line) {
        let range = (code as NSString).range(of: piece)
        guard range.location != NSNotFound else { return XCTFail("\(piece) not in \(code)", file: file, line: line) }
        let shown = Array(roles(code, language))[range.lowerBound..<NSMaxRange(range)]
        XCTAssertEqual(String(shown), String(repeating: role, count: range.length),
                       "```\(language): \(piece) in \(code)", file: file, line: line)
    }

    /// A comment that holds a quoted string is drawn as a comment, whole:
    /// it starts before the string, so it wins and runs to its end — it
    /// lost its colour before (the string won and the comment was dropped).
    /// A string before it on the line stays a string.
    func testACommentHoldingAQuoteIsAComment() {
        let cases: [(language: String, code: String, comment: String, string: String?)] = [
            ("swift", "let a = 1 // the \"Port\" table", "// the \"Port\" table", nil),
            ("swift", "// Step 35: read the tide table for \"Port 35\"", "// Step 35: read the tide table for \"Port 35\"", nil),
            ("js", "f() // it's 'here'", "// it's 'here'", nil),
            ("python", "print(\"a#b\")  # note \"q\"", "# note \"q\"", "\"a#b\""),
            ("console", "$ tides --port \"Brest\"   # two \"days\"", "# two \"days\"", "\"Brest\""),
            ("sql", "select 'a' -- the \"x\" column", "-- the \"x\" column", "'a'"),
            ("ruby", "x = 'a' # it's", "# it's", "'a'"),
        ]
        for (language, code, comment, string) in cases {
            assertRole(code, language, comment, "c")
            if let string { assertRole(code, language, string, "s") }
        }
    }

    /// An apostrophe in a comment (`// don't`) opens no string: before, it
    /// opened one that ran to the next apostrophe, a line further, and the
    /// code there took the string colour.
    func testAnApostropheInACommentOpensNoString() {
        let code = "// don't stop\nlet s = 'x' + \"y\""
        assertRole(code, "js", "// don't stop", "c")
        assertRole(code, "js", "let", "k")
        assertRole(code, "js", "'x'", "s")
        assertRole(code, "js", "\"y\"", "s")
        let python = "# it's here\nname = 'Brest'  # the port's name"
        assertRole(python, "python", "# it's here", "c")
        assertRole(python, "python", "'Brest'", "s")
        assertRole(python, "python", "# the port's name", "c")
    }

    /// A string holding `//`, `#`, `/*` or `--` stays a string (it starts
    /// first), and a comment after it on the line is a comment — before, the
    /// comment pattern started inside the string and was dropped with it.
    func testAStringHoldingACommentOpenerIsAString() {
        let swift = "let u = \"http://x#y/*z--w\" // note"
        assertRole(swift, "swift", "\"http://x#y/*z--w\"", "s")
        assertRole(swift, "swift", "// note", "c")
        let python = "u = 'a # b -- c // d'  # e"
        assertRole(python, "python", "'a # b -- c // d'", "s")
        assertRole(python, "python", "# e", "c")
        let c = "printf(\"/* not a comment */\"); /* one */"
        assertRole(c, "c", "\"/* not a comment */\"", "s")
        assertRole(c, "c", "/* one */", "c")
        let sql = "select '--x' -- y"
        assertRole(sql, "sql", "'--x'", "s")
        assertRole(sql, "sql", "-- y", "c")
        let shell = "echo \"${x#y}\""
        assertRole(shell, "console", "\"${x#y}\"", "s")
        XCTAssertFalse(roles(shell, "console").contains("c"))
    }

    /// `/* … */` in a language that has it: a comment over lines, quotes
    /// and apostrophes inside it, the code after it coloured as code.
    func testABlockCommentHoldingQuotesSpansLines() {
        let swift = "/* the \"Port\"\n   it's here */ let x = 1"
        assertRole(swift, "swift", "/* the \"Port\"\n   it's here */", "c")
        assertRole(swift, "swift", "let", "k")
        assertRole(swift, "swift", "1", "n")
        assertRole("a { color: red; } /* \"x\" */", "css", "/* \"x\" */", "c")
        let powershell = "<# it's\n \"here\" #> $a = \"x\""
        assertRole(powershell, "powershell", "<# it's\n \"here\" #>", "c")
        assertRole(powershell, "powershell", "\"x\"", "s")
    }

    /// No `c` in `piece` (its first occurrence in `code`).
    private func assertNoComment(_ code: String, _ language: String, _ piece: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        let range = (code as NSString).range(of: piece)
        guard range.location != NSNotFound else { return XCTFail("\(piece) not in \(code)", file: file, line: line) }
        let shown = String(Array(roles(code, language))[range.lowerBound..<NSMaxRange(range)])
        XCTAssertFalse(shown.contains("c"), "```\(language): \(piece) in \(code): \(shown)", file: file, line: line)
    }

    /// An opener the language has, in a place where it is no comment, opens
    /// none: the line's strings keep their colour (else each of
    /// these swallowed the rest of its line, a false `/*` the rest of the
    /// block). Where an earlier 1.17 highlighter (strings first) drew them right, they draw as
    /// it did (the 1.16 highlighter as reference); the others are better.
    func testAnOpenerWhereItIsNoCommentOpensNone() {
        let asBefore: [(String, String)] = [
            ("bash", "if [ $# -lt 1 ]; then echo \"usage: $0 <file>\"; exit 1; fi"),
            ("bash", "n=${#files[@]}; echo \"$n files\""),
            ("bash", "base=${path##*/}; echo \"$base\""),
            ("bash", "echo ${x#prefix} \"done\""),
            ("console", "$ curl https://x.io/#/a -H \"Accept: json\""),
            ("console", "# apt install foo \"bar\""),
            ("perl", "my $n = $#list; print \"n=$n\\n\";"),
            ("perl", "s#/+#/#g; print \"ok\";"),
            ("php", "#[Route('/blog', name: 'blog_list')]"),
            ("ts", "const re = /^https?:\\/\\//; const s = \"x\";"),
            ("tsx", "<a href=\"http://x\">see http://x</a>; const s = \"y\";"),
            ("scss", "url(http://x.com/a.png); content: \"y\";"),
            ("js", "p = p.replace(/\\/*$/, \"\");\nlet q = 1 // real\nlet r = \"z\""),
        ]
        for (language, code) in asBefore {
            XCTAssertEqual(roles(code, language), Self.rolesBefore(code), "```\(language): \(code)")
        }
        let powershell = "<# it's #> $a = \"x\""
        assertRole(powershell, "powershell", "<# it's #>", "c")
        assertRole(powershell, "powershell", "\"x\"", "s")
        assertNoComment(powershell, "powershell", "$a = ")
        let fetch = "fetch(`https://api.example.com/${id}`, { method: \"POST\" })"
        assertRole(fetch, "js", "`https://api.example.com/${id}`", "s")
        assertRole(fetch, "js", "\"POST\"", "s")
        XCTAssertFalse(roles(fetch, "js").contains("c"))
        let go = "regexp.MustCompile(`https?://\\S+`); s := \"x\""
        assertRole(go, "go", "`https?://\\S+`", "s")
        assertRole(go, "go", "\"x\"", "s")
        XCTAssertFalse(roles(go, "go").contains("c"))
        assertRole("x = '''it's # not a comment'''", "python", "'''it's # not a comment'''", "s")
        let haskell = "x --> y  -- \"c\""
        assertRole(haskell, "haskell", "-- \"c\"", "c")
        assertNoComment(haskell, "haskell", "x --> y  ")
        let kotlin = "\"${a + \"//\"}\"; val n = 1"
        assertRole(kotlin, "kotlin", "\"${a + \"//\"}\"", "s")
        assertRole(kotlin, "kotlin", "1", "n")
        XCTAssertFalse(roles(kotlin, "kotlin").contains("c"))
    }

    /// Only the language's own openers are comments: a `//` in YAML or
    /// Python, a `#` in Swift or C, a `--` in a shell or C opens none (the
    /// generic comment painted them grey up to the line's end, or dropped
    /// the language's real comment after them). `#if DEBUG` in Swift is
    /// code, as on GitHub.
    func testOnlyTheLanguagesOwnOpenersAreComments() {
        let yaml = "url: http://x.io  # the \"main\" one"
        assertRole(yaml, "yaml", "# the \"main\" one", "c")
        assertNoComment(yaml, "yaml", "url: http://x.io  ")
        let python = "mid = (lo + hi) // 2  # the \"mid\""
        assertRole(python, "python", "# the \"mid\"", "c")
        assertNoComment(python, "python", "(lo + hi) // 2  ")
        assertRole(python, "python", "2", "n")
        let swift = "#if DEBUG // note"
        assertRole(swift, "swift", "// note", "c")
        assertNoComment(swift, "swift", "#if DEBUG ")
        let shell = "ls --all  # list"
        assertRole(shell, "console", "# list", "c")
        assertNoComment(shell, "console", "ls --all  ")
        let c = "i--; // count down"
        assertRole(c, "c", "// count down", "c")
        assertNoComment(c, "c", "i--; ")
    }

    /// An opener with no closing after it costs at most its own line: a
    /// `/*` (or PowerShell's `<#`) whose closing is nowhere after it in the
    /// block opens nothing, so such a stray opener never greys the rest of
    /// the block. (A false opener that does find a closing runs to it; the
    /// walk knows those only by where they stand: regex literals, below.)
    func testAFalseOpenerCostsAtMostItsLine() {
        let swift = "let a = 1 /* never closed\nlet b = \"x\"\nlet c = 2"
        XCTAssertFalse(roles(swift, "swift").contains("c"))
        assertRole(swift, "swift", "\"x\"", "s")
        assertRole(swift, "swift", "2", "n")
        let powershell = "<# never closed\n$a = \"x\""
        assertRole(powershell, "powershell", "# never closed", "c")
        assertNoComment(powershell, "powershell", "$a = \"x\"")
        assertRole(powershell, "powershell", "\"x\"", "s")
    }

    /// A `/*` inside a JavaScript regex literal opens nothing (else
    /// it ran to a later doc comment's `*/`, and the lines between
    /// lost their colours). The regex line and the lines after it draw as
    /// the earlier highlighter drew them; the doc comment is a comment.
    func testARegexLiteralHoldingACommentOpenerOpensNone() {
        let code = "const re = /[/*]/g;\nfunction f() { return \"x\"; }\n/** Doc */"
        let docStart = (code as NSString).range(of: "/** Doc */").location
        for language in ["js", "ts"] {
            XCTAssertEqual(String(roles(code, language).prefix(docStart)), String(Self.rolesBefore(code).prefix(docStart)),
                           "```\(language): the lines before the doc comment")
            assertNoComment(code, language, "const re = /[/*]/g;")
            assertRole(code, language, "\"x\"", "s")
            assertRole(code, language, "/** Doc */", "c")
        }
        // Where a `/` begins a regex: after `=`, `(`, `=>`, at the block's
        // start; never after a name, `)` or `<` (a JSX tag).
        let quote = "x = /\"/; y = \"q\""
        assertRole(quote, "js", "\"q\"", "s")
        assertNoComment(quote, "js", "x = /\"/; ")
        let arrow = "list.filter(s => /^[/*]/.test(s)) // c\nlet n = 1 /* d */ / 2"
        assertNoComment(arrow, "js", "list.filter(s => /^[/*]/.test(s)) ")
        assertRole(arrow, "js", "// c", "c")
        assertNoComment(arrow, "js", "let n = 1 ")
        assertRole(arrow, "js", "/* d */", "c")
        let jsx = "<Input value={v} /> {/* c */}\n<p>x</p> {\"a\"}"
        assertRole(jsx, "jsx", "/* c */", "c")
        assertRole(jsx, "jsx", "\"a\"", "s")
        let postfix = "let h = a++ / 2 // half\nlet k = i-- / 2 // more"
        assertRole(postfix, "js", "// half", "c")
        assertRole(postfix, "js", "// more", "c")
        // Each regex reads as one: its quote or slashes open nothing.
        for code in ["return /'/", "a: /\"/", "f(s => /'/)", "/[//]/ // c", "/=/ // c"] {
            XCTAssertFalse(roles(code, "js").contains("s"), "```js: \(code)")
        }
        assertRole("/[//]/ // c", "js", "// c", "c")
        assertNoComment("/[//]/ // c", "js", "/[//]/ ")
        assertRole("b = a /= 2 // c", "js", "// c", "c")
    }

    /// A line that starts with `/` continues the line before it, as
    /// JavaScript reads it (no semicolon is inserted before a `/`;
    /// dprint puts the operator first on the next line, and
    /// `/ count /` was read as a regex): after an operand it divides, after
    /// `;` or an operator it begins a regex, and blank lines and comments
    /// between do not count.
    func testALineStartingWithASlashContinuesTheLineBefore() {
        let dprint = "const total = price\n  / count // per item\nx = {}\n/ 2 // c"
        for language in ["js", "ts"] {
            assertRole(dprint, language, "// per item", "c")
            assertNoComment(dprint, language, "  / count ")
            assertRole(dprint, language, "// c", "c")
        }
        let regex = "let a = 1;\n// the pattern\n\n/\"/.test(s) \"q\"\n/** Doc */"
        assertNoComment(regex, "js", "/\"/.test(s) ")
        assertRole(regex, "js", "\"q\"", "s")
        assertRole(regex, "js", "/** Doc */", "c")
    }

    /// A `/*` inside a `[…]` that opens right after a `/` (or `/^`) opens
    /// nothing: that class belongs to a regex the walk does not step over
    /// (after `)` in JavaScript, Swift's regex literal), and its `/*` ran to
    /// a later `*/` (right in the earlier highlighter, which had no `/* */`).
    /// Brackets elsewhere hold real comments.
    func testAClassRightAfterASlashHoldsNoBlockComment() {
        for (language, code) in [("js", "if (ok) /[/*]/.test(s)\nlet t = \"x\" /* real */"),
                                 ("js", "if (ok) /^[/*]/.test(s)\nlet t = \"x\" /* real */"),
                                 ("swift", "let r = /[/*]/\nlet t = \"x\" /* real */")] {
            assertNoComment(code, language, "[/*]/")
            assertRole(code, language, "\"x\"", "s")
            assertRole(code, language, "/* real */", "c")
        }
        let c = "a[0] = b; /* c */ x[1] /* d */\nint y = z/2; /* e */"
        assertRole(c, "c", "/* c */", "c")
        assertRole(c, "c", "/* d */", "c")
        assertRole(c, "c", "/* e */", "c")
        // A `\` escapes the next unit: `\\]` closes the class, `\]` does not.
        assertRole("if (ok) /[\\\\]/.test(s) /* c */", "js", "/* c */", "c")
        assertRole("let r = /[\\\\]/ /* c */", "swift", "/* c */", "c")
        let escaped = "if (ok) /[\\]/*]/.test(s) /* c */"
        assertNoComment(escaped, "js", "[\\]/*]/.test(s) ")
        assertRole(escaped, "js", "/* c */", "c")
    }

    /// A `<<` inside shell arithmetic is a shift and opens no heredoc, even
    /// when a later line is its right operand alone (else the
    /// lines between lost their comments).
    func testAShiftInArithmeticOpensNoHeredoc() {
        let code = "echo $(( a << b ))\n# c1\nb\n(( x = a << y ))\n# c2\ny\ncat <<EOF\n# body\nEOF"
        assertRole(code, "bash", "# c1", "c")
        assertRole(code, "bash", "# c2", "c")
        assertNoComment(code, "bash", "# body")
    }

    /// `#` is a line comment again in a ```sql block (MySQL's) and in
    /// AppleScript (the comment table had dropped it). In
    /// a generic sql block it is one where it begins the line or stands
    /// alone after white space; touching a word it stays code (a T-SQL
    /// temporary table, PostgreSQL's `#>`).
    func testAHashCommentInSQLAndAppleScriptIsAComment() {
        let sql = "# mysql note\nselect * from #temp where a #> b; # trailing"
        assertRole(sql, "sql", "# mysql note", "c")
        assertRole(sql, "sql", "# trailing", "c")
        assertNoComment(sql, "sql", "select * from #temp where a #> b; ")
        let applescript = "# note\nset x to \"a\" # more"
        assertRole(applescript, "applescript", "# note", "c")
        assertRole(applescript, "applescript", "\"a\"", "s")
        assertRole(applescript, "applescript", "# more", "c")
    }

    /// A label before `//` is no URL scheme (else `default:`
    /// read as one, and the comment after it lost its colour): a URL has
    /// its next character right after `://`, never a blank or the line's
    /// end. `/*` after a `:` is no URL either. A real URL stays uncoloured.
    func testALabelBeforeACommentIsNoURLScheme() {
        let c = "switch (x) {\ndefault:// fall\ncase X:/* two */ break;\n}\nhttp://x\nchar *u = \"https://a/b\";"
        assertRole(c, "c", "// fall", "c")
        assertRole(c, "c", "/* two */", "c")
        assertNoComment(c, "c", "http://x")
        assertRole(c, "c", "\"https://a/b\"", "s")
        assertNoComment(c, "c", "char *u = \"https://a/b\";")
    }

    /// Make reads `#` as a comment anywhere unless written `\#` (else
    /// `-O2#c` loses its comment); a recipe line (a tab first) is
    /// the shell's, where `a#b` holds none.
    func testAHashAnywhereInAMakefileLineIsAComment() {
        let make = "CFLAGS = -O2#c\nFOO = a\\#b # d\nall:\n\techo a#b # e"
        assertRole(make, "make", "#c", "c")
        assertNoComment(make, "make", "CFLAGS = -O2")
        assertNoComment(make, "make", "FOO = a\\#b ")
        assertRole(make, "make", "# d", "c")
        assertNoComment(make, "make", "\techo a#b ")
        assertRole(make, "make", "# e", "c")
    }

    /// A shell here-document's body opens no comment and its strings are
    /// strings, as the earlier highlighter drew them (else `# Title "x"` was one
    /// comment): every opener form, the body ending at the terminator line,
    /// two bodies of one line in order. A `<<` whose terminator line never
    /// comes opens nothing, so the rest of the block is read as without it.
    func testAHeredocBodyOpensNoComment() {
        for opener in ["<<EOF", "<<-EOF", "<<'EOF'", "<<\"EOF\"", "<< EOF"] {
            let tabs = opener.hasPrefix("<<-") ? "\t" : ""
            let code = "cat \(opener)\n\(tabs)# Title \"x\"\n\(tabs)EOF\necho a # c"
            assertNoComment(code, "bash", "# Title \"x\"")
            assertRole(code, "bash", "\"x\"", "s")
            assertRole(code, "bash", "# c", "c")
        }
        // B's body starts after A's terminator: the `B` inside A's body is
        // A's text, not B's terminator.
        let two = "cat <<A <<'B'\n# a\nB\nA\n# b \"y\"\nB\n# after"
        assertNoComment(two, "sh", "# a\nB\nA\n# b \"y\"\nB\n")
        assertRole(two, "sh", "\"y\"", "s")
        assertRole(two, "sh", "# after", "c")
        // The body's strings end inside it: an apostrophe there does not
        // reach the code after the terminator.
        let apostrophe = "cat <<EOF\ndon't\nEOF\necho 'x' # c"
        assertNoComment(apostrophe, "bash", "don't\nEOF\n")
        assertRole(apostrophe, "bash", "'x'", "s")
        assertRole(apostrophe, "bash", "# c", "c")
        // No terminator line: nothing changes.
        let open = "cat <<EOF\n# no end\necho $((1 << 2)) # c"
        assertRole(open, "bash", "# no end", "c")
        assertRole(open, "bash", "# c", "c")
    }

    /// A `#` inside a word opens no comment in a shell, inside `$( … )`
    /// too: `$((2#101))` is a number in base 2 (it was a doubtful opener,
    /// kept as a comment to the line's end). A `#` after white space
    /// there keeps the old handling.
    func testAHashInsideAWordInCommandSubstitutionOpensNone() {
        assertNoComment("echo $((2#101))", "bash", "echo $((2#101))")
        assertNoComment("x=$(echo a#b)", "bash", "x=$(echo a#b)")
        assertRole("x=$(date # now)", "bash", "# now)", "c")
    }

    /// What the rule does not reach is drawn as before (the 1.16
    /// highlighter as reference): a language the table does not know, a
    /// comment form a language does not have with a string on its line
    /// (`/* */` in Python, `#` in Swift), a shell's `#` inside `$( … )` (the
    /// old handling: a string after it wins) and inside `${x#y}`.
    func testWhatTheRuleDoesNotReachIsAsBefore() {
        let samples: [(String, String)] = [
            ("foobar", "x = 1 // a \"b\"\ny = 'it' # it's\n/* \"z\" */ w"),
            ("python", "/* \"a\" */ x = 2"),
            ("swift", "#warning(\"x\")"),
            ("console", "x=$(date # now)"),
            ("console", "x=$(date # now) \"s\""),
            ("console", "echo \"${x#y}\""),
            ("console", "echo ${x#y} \"done\""),
            ("json", Self.colourBait), ("foobar", Self.colourBait),
        ]
        for (language, code) in samples {
            XCTAssertEqual(roles(code, language), Self.rolesBefore(code), "```\(language): \(code)")
        }
    }

    /// The table of comment forms: the language is the info string's first
    /// word, case-insensitive, as for plain text; a word it does not know
    /// has none.
    func testTheCommentFormsFollowTheInfoStringsFirstWord() {
        XCTAssertTrue(CodeCommentStyle.of(language: "Swift title=a").isSuperset(of: [.slashes, .block]))
        XCTAssertTrue(CodeCommentStyle.of(language: "PYTHON").contains(.hash))
        XCTAssertFalse(CodeCommentStyle.of(language: "PYTHON").contains(.slashes))
        XCTAssertTrue(CodeCommentStyle.of(language: "sql").isSuperset(of: [.dashes, .block]))
        XCTAssertTrue(CodeCommentStyle.of(language: "console").isSuperset(of: [.hash, .hashShell, .prompt]))
        XCTAssertEqual(CodeCommentStyle.of(language: "foobar"), [])
        XCTAssertEqual(CodeCommentStyle.of(language: ""), [])
    }

    /// The scan stays linear on the inputs that could make it search again
    /// and again: runs of one quote, of slashes, 12 500 `/*` with
    /// no `*/`, an unclosed `/*` over 48 000 lines, 48 000 short Python
    /// lines, a session's prompts, a shell's `$( # …`, unclosed `"${`; and
    /// regex literals holding `/*` before one late `*/`, a line of
    /// regex classes that never close, many here-documents, one without its
    /// terminator, many stray `<<` with distinct words, a long Make recipe
    /// line of `#`, operator-first lines, line-start `/` after comments,
    /// arithmetic shifts before their operand's line, a line of `/[/*`.
    func testTheScanIsLinear() {
        let inputs: [(String, String, Int, (Int) -> String)] = [
            ("all \"", "swift", 12_500, { String(repeating: "\"", count: $0) }),
            ("all '", "python", 12_500, { String(repeating: "'", count: $0) }),
            ("all /", "swift", 12_500, { String(repeating: "/", count: $0) }),
            ("all / unknown", "foobar", 12_500, { String(repeating: "/", count: $0) }),
            ("/* x", "swift", 1_563, { String(repeating: "/* x ", count: $0) }),
            ("unclosed /*", "swift", 6_000, { "/* open\n" + String(repeating: "let x = 1\n", count: $0) }),
            ("python lines", "python", 6_000, { String(repeating: "x = 'a'  # c \"q\"\n", count: $0) }),
            ("prompts", "console", 6_000, { String(repeating: "# ls # \"a\" # b\n", count: $0) }),
            ("$( #", "bash", 12_500, { "x=$(" + String(repeating: "a # ", count: $0) + ")" }),
            ("unclosed ${", "kotlin", 12_500, { String(repeating: "\"${a ", count: $0) }),
            ("closed ${", "kotlin", 6_000, { String(repeating: "\"${a + \"b\"}\" ", count: $0) }),
            // Regex literals, here-documents, Make's recipe lines.
            ("regexes holding /*", "js", 3_000, { String(repeating: "x = /[/*]/g;\n", count: $0) + "/* late */" }),
            ("unclosed regex classes", "js", 12_500, { "= " + String(repeating: "/[ ", count: $0) }),
            ("heredocs", "bash", 2_000, { String(repeating: "cat <<EOF\n# t \"x\"\nEOF\n", count: $0) }),
            ("unterminated heredoc", "bash", 6_000, { "cat <<EOF\n" + String(repeating: "# t \"x\"\n", count: $0) }),
            ("stray <<", "bash", 2_000, { n in (0..<n).map { "echo $((a << b\($0))) # c\n" }.joined() }),
            ("recipe #", "make", 12_500, { "\t" + String(repeating: "a#", count: $0) }),
            ("operator-first lines", "js", 3_000, { String(repeating: "const t = price\n  / count // c\n", count: $0) }),
            ("/ after comments", "js", 3_000, { String(repeating: "x = 1; // note\n\n/\"/.test(s) /* c */\n", count: $0) }),
            ("shifts", "bash", 3_000, { String(repeating: "echo $(( a << b ))\n", count: $0) + "b\n" }),
            ("slash classes", "swift", 12_500, { String(repeating: "x /[/* ", count: $0) }),
        ]
        for (name, language, small, make) in inputs {
            let cost = CostScaling.compare(small: small, limit: 24) { n in
                let code = make(n)
                return { _ = CodeStringsAndComments.scan(code, language: language) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(name): \(cost.description)")
        }
    }

    // MARK: - Code spans outrank brackets (review R16)

    /// A `]` or `[` inside a code span pairs with nothing (CommonMark); cases
    /// and expected output from `gh api markdown`.
    func testCodeSpansOutrankBrackets() {
        func check(_ markdown: String, text: String, links: [String], code: [String],
                   file: StaticString = #filePath, line: UInt = #line) {
            let attributed = renderer.renderInline(markdown)
            XCTAssertEqual(String(attributed.characters), text, markdown, file: file, line: line)
            XCTAssertEqual(Set(attributed.runs.compactMap { $0.link?.absoluteString }), Set(links), markdown,
                           file: file, line: line)
            let monospaced = attributed.runs.filter {
                $0[AttributeScopes.AppKitAttributes.FontAttribute.self]?.fontDescriptor.symbolicTraits
                    .contains(.monoSpace) ?? false
            }.map { String(attributed[$0.range].characters) }
            XCTAssertEqual(monospaced, code, markdown, file: file, line: line)
        }
        check("[a `](` b](u)", text: "a ]( b", links: ["u"], code: ["]("])
        check("[x `]` y]", text: "[x ] y]", links: [], code: ["]"])
        check("[a ``]`` b](u)", text: "a ] b", links: ["u"], code: ["]"])
        check("[a ` b](u)", text: "a ` b", links: ["u"], code: [])
        check("[a \\` b](u) c`", text: "a ` b c`", links: ["u"], code: [])
        check("`[a](u)`", text: "[a](u)", links: [], code: ["[a](u)"])

        // A standalone image whose alt holds a code span with `]`.
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse("![alt `]` x](i.png)")
        guard case .image(let url, let alt, _, _)? = blocks.first?.content else { return XCTFail("image") }
        XCTAssertEqual(url, "i.png")
        XCTAssertEqual(alt, "alt `]` x")
    }

    /// The renderer's runs as "<link>text" / "`code`" pieces joined by "|".
    private func runs(_ markdown: String) -> String {
        let attributed = renderer.renderInline(markdown)
        return attributed.runs.map { run in
            let text = String(attributed[run.range].characters)
            let mono = run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.fontDescriptor.symbolicTraits
                .contains(.monoSpace) ?? false
            return (run.link.map { "<\($0.absoluteString)>" } ?? "") + (mono ? "`\(text)`" : text)
        }.joined(separator: "|")
    }

    /// The renderer never starts a code span inside a link destination it
    /// consumed, so the bracket scans must not either: a backtick in a URL
    /// must not swallow a later link's `[` (4c0afbf did). The reviewer's
    /// corpus; every case now renders as GitHub does (`gh api markdown`) —
    /// the last three differed until 1.15 (R17: emphasis/strikethrough won
    /// over code, 3+ backtick code spans were literal).
    func testLinkDestinationsHideBackticksFromTheBracketScan() {
        // GitHub: two links "a" and "b `c".
        XCTAssertEqual(runs("[a](u`x) and [b `c](v)"), "<u%60x>a| and |<v>b `c")
        // GitHub: both links, a trailing backtick.
        XCTAssertEqual(runs("[a](<u`>) [b](v) `"), "<u%60>a| |<v>b| `")
        // GitHub-equal.
        XCTAssertEqual(runs("[a `](` b](u)"), "<u>a |<u>`](`|<u> b")
        XCTAssertEqual(runs("![a`b](i.png) [c](u) x`y"), "![a|`b](i.png) [c](u) x`|y")
        XCTAssertEqual(runs("[x](u) `` [y]` `` [z](v)"), "<u>x| |`[y]``| |<v>z")
        XCTAssertEqual(runs("[a ``b]`` c](u)"), "<u>a |<u>`b]`|<u> c")
        // The escaped backtick is one run with its text (no escape tag since
        // the v1.15 seam review).
        XCTAssertEqual(runs("[a \\`b](u) c`"), "<u>a `b| c`")
        XCTAssertEqual(runs("[^n`] [d](u) `"), "[^n|`] [d](u) `")
        XCTAssertEqual(runs("`[` [a](u) `]`"), "`[`| |<u>a| |`]`")
        // Code outranks emphasis and strikethrough, and a ``` run is a code
        // span too (1.15; before, emphasis won and ``` stayed literal).
        // GitHub: `***a <code>b*** [c</code> d](u)`,
        // `~~x<code>~~ [y](u) z</code>`, `[a <code>b](u) c</code>`.
        XCTAssertEqual(runs("***a `b*** [c` d](u)"), "***a |`b*** [c`| d](u)")
        XCTAssertEqual(runs("~~x`~~ [y](u) z`"), "~~x|`~~ [y](u) z`")
        XCTAssertEqual(runs("[a ```b](u) c```"), "[a |`b](u) c`")
    }

    // MARK: - Link text = the same inline Markdown, linked (review R15)

    /// A link's text is drawn exactly as the same text outside a link (every
    /// character and attribute), plus the link colour, underline and URL — at
    /// any zoom. (Until 1.15 plain link text took a fast path that skipped
    /// the inline pass and this test pinned the two paths equal; the link
    /// text is now part of the line's one pass, so there is one path.)
    func testLinkTextIsTheSameInlineMarkdownLinked() {
        let texts = ["Install", "Read the guide", "Zażółć gęślą", "a & b", "AT&amp;T &copy;", "50% off $5",
                     "x < y > z", "e-mail: a@b.c", "1. not a list", "# not a heading", "  spaced  ", "emoji 🚀",
                     "a_b", "a \\* b", "`c` d", "~~s~~ t"]
        for scale in [1.0, 1.5] as [CGFloat] {
            let renderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .dark), fontScale: scale)
            for text in texts {
                var expected = renderer.renderInline(text)
                expected.setDualForeground(renderer.theme.linkColor)
                expected.setDualUnderline()
                expected.link = URL(string: "https://x.example")
                let linked = renderer.renderInline("[\(text)](https://x.example)")
                XCTAssertEqual(linked, expected, "\(text) @\(scale)")
                // Every run is the outer link — no e-mail (mailto:) or bare
                // autolink of its own inside a link's text (review N6).
                XCTAssertEqual(Set(linked.runs.map { $0.link?.absoluteString }), ["https://x.example"], text)
            }
        }
        XCTAssertTrue(renderer.renderInline("e-mail: a@b.c").runs.contains { $0.link?.scheme == "mailto" },
                      "outside a link the address IS linked")
    }

    // MARK: - Formula source in headings (review R14)

    /// A heading's formula keeps its LaTeX escapes in `renderHeader`:
    /// `# H \% $a\,b$` reads "H % $a\,b$" — the text the Contents sidebar
    /// reads. Since v1.15 the title view typesets the formulas (from that
    /// same text, with the escapes), so search counts them as a paragraph's:
    /// one attachment each, the LaTeX is not text. The id reads GitHub's text,
    /// which has no math: "H % $a,b$ and $50%$" (`headingAnchorText`; the
    /// slug is `h--ab-and-50` either way).
    func testHeadingFormulaSourceKeepsItsEscapes() {
        let title = "H \\% $a\\,b$ and $50\\%$"
        let shown = String(renderer.renderHeader(title, level: 1).characters)
        XCTAssertEqual(shown, "H % $a\\,b$ and $50\\%$")
        XCTAssertEqual(String(renderer.renderHeader("Price \\$5 and \\$6", level: 2).characters), "Price $5 and $6",
                       "escaped dollars are no formula")
        let entry = ToCEntry(id: "heading-0", level: 1, title: title, sourceLine: 0)
        XCTAssertEqual(entry.shownTitle(renderer: renderer), shown)
        let theme = MarkdownTheme.cached(for: .light)
        let blocks = MarkdownBlockParser(theme: theme).parse("# " + title)
        XCTAssertEqual(HeadingAnchors.headings(of: blocks, renderer: renderer).map(\.text), ["H % $a,b$ and $50%$"])
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "a\\,b").matchBlockIds.count, 0,
                       "a typeset formula is not text (as in a paragraph)")
        XCTAssertEqual(DocumentSearch.computeMatches(in: blocks, term: "H %").matchBlockIds.count, 1,
                       "search finds what the heading shows")
        var typeset: [String] = []
        let engine = MathRendering(inlineImage: { latex, _, _ in
            typeset.append(latex)
            return NSImage(size: NSSize(width: 1, height: 1))
        }, displayHeight: { _, _, _ in 0 })
        let typesetTitle = BlockTextConverter.headingTitle(renderer.renderHeader(title, level: 1), level: 1,
                                                    renderer: renderer, math: engine)
        XCTAssertEqual(typesetTitle.string, "H % \u{FFFC} and \u{FFFC}")
        XCTAssertEqual(typeset, ["a\\,b", "50\\%"], "the LaTeX keeps its escapes")
    }

    // MARK: - References in link destinations (review R10)

    /// A destination's character references are decoded (hrefs from
    /// `gh api markdown`: `a?b=1&amp;c=2` → `a?b=1&c=2`, `<a b&copy;>` →
    /// `a%20b%C2%A9`), in inline links, images and reference definitions; a
    /// definition inlined into a quote is decoded exactly once.
    func testLinkDestinationsDecodeCharacterReferences() {
        let theme = MarkdownTheme.cached(for: .light)
        let md = """
        [x](a?b=1&amp;c=2) [z](<a b&copy;>) [r] [twice] `[c](a&amp;b)`

        ![i](p&amp;q.png)

        > quoted [r] and [twice]

        [r]: /u?x=1&amp;y=2
        [twice]: /v?k=&amp;amp;
        """
        let blocks = MarkdownBlockParser(theme: theme).parse(md)
        func links(_ attributed: AttributedString) -> [String] {
            attributed.runs.compactMap { $0.link?.absoluteString }
        }
        guard case .text(let paragraph) = blocks[0].content else { return XCTFail("paragraph") }
        XCTAssertEqual(links(paragraph), ["a?b=1&c=2", "a%20b%C2%A9", "/u?x=1&y=2", "/v?k=&amp;"])
        XCTAssertTrue(String(paragraph.characters).hasSuffix("[c](a&amp;b)"), "code span untouched")
        guard case .image(let url, _, _, _) = blocks[1].content else { return XCTFail("image") }
        XCTAssertEqual(url, "p&q.png")
        guard case .blockquote(let quote, _) = blocks[2].content else { return XCTFail("quote") }
        XCTAssertEqual(links(renderer.renderQuotedBody(quote)), ["/u?x=1&y=2", "/v?k=&amp;"],
                       "inlined definitions are not decoded a second time")
    }

    // MARK: - Escaped dollars (review R9)

    /// The text a paragraph's row shows, with every formula as "⟨latex⟩" (a
    /// stub engine records what it was asked to typeset).
    private func shownParagraph(_ markdown: String) -> (text: String, formulas: [String]) {
        let theme = MarkdownTheme.cached(for: .light)
        var formulas: [String] = []
        let engine = MathRendering(inlineImage: { latex, _, _ in
            formulas.append(latex)
            return NSImage(size: NSSize(width: 1, height: 1))
        }, displayHeight: { _, _, _ in 0 })
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        guard case .text(let attributed)? = blocks.first?.content else { return ("", []) }
        let plain = String(attributed.characters)
        let ns = BlockTextConverter.makeNSAttributedString(
            from: attributed, hasInlineMath: BlockTextConverter.containsInlineMath(attributed),
            theme: theme, fontScale: 1, math: engine)
        return (ns.string, formulas)
    }

    /// `\$` is a dollar sign (GitHub: "Price $5 and $10"), never a delimiter;
    /// inside a formula it stays `\$` in the LaTeX; a dollar made by `&#36;`
    /// IS a delimiter (GitHub renders `&#36;x&#36;` as math); a code span keeps
    /// `\$` as written. Print (`PrintableMath.text`) and search use the same
    /// split (`literalDollars`).
    func testEscapedDollarsAreNeverMathDelimiters() {
        let price = shownParagraph("Price \\$5 and \\$10")
        XCTAssertEqual(price.text, "Price $5 and $10")
        XCTAssertEqual(price.formulas, [])

        let inside = shownParagraph("Cost $a\\$b$ here")
        XCTAssertEqual(inside.formulas, ["a\\$b"], "the escaped dollar goes back into the LaTeX")
        XCTAssertEqual(inside.text, "Cost \u{FFFC} here")

        let entity = shownParagraph("Then &#36;x^2&#36; is math")
        XCTAssertEqual(entity.formulas, ["x^2"], "a reference-made dollar is a delimiter")

        let code = shownParagraph("Use `\\$HOME` and \\$PATH")
        XCTAssertEqual(code.text, "Use \\$HOME and $PATH")
        XCTAssertEqual(code.formulas, [])

        // Table cells, quotes and alerts have no inline math: the dollar shows.
        let theme = MarkdownTheme.cached(for: .light)
        let cell = TableTextBuilder.plainString(headers: ["a"], rows: [["\\$5 and \\$10"]], alignments: [.leading],
                                                style: .grid, theme: theme, fontScale: 1)
        XCTAssertTrue(cell.contains("$5 and $10\n"))
        XCTAssertEqual(String(renderer.renderQuotedBody("Pay \\$5").characters), "Pay $5")
        // The segmenter itself, on source: an escaped dollar never delimits.
        XCTAssertEqual(InlineMathSegmenter.split("a \\$5 and \\$6$"), [.text("a \\$5 and \\$6$")])
    }

}

// MARK: - Ordinary Markdown renders exactly as before the 1.15 inline rewrite

extension RendererTests {

    /// A varied, ordinary document — no rare delimiter or link cases — whose
    /// rendered runs must not change when the inline parser does.
    static let ordinaryDocument = """
    # Release notes for **QuickMD** and `quickmd`

    A paragraph with **bold**, *italic*, __bold too__, _italic too_, ***both*** and ~~struck~~ text.
    Inline `code`, ``double `tick` code``, a [link](https://example.com), a [titled link](https://example.com/a "Title")
    and a [reference link][docs] plus [docs] as a shortcut. Snake_case_names and 2*3*4 stay plain.
    Escapes: \\*not italic\\*, \\_not\\_, \\[not a link\\], 50\\% and AT&amp;T &copy; 2026.
    A bare https://example.com/page link, an image ![logo](logo.png) and a footnote[^1].

    ## Lists

    - First item with **bold** and a [link](https://x.example/b)
    - Second item with `code` and *emphasis*
      - Nested item with ~~old~~ text
    1. Ordered **one**
    2. Ordered *two*
    - [ ] Task with `code`
    - [x] Done task with [link](https://x.example/c)

    > A quote with **bold**, *italic*, `code` and a [reference][docs].
    > Second line of the quote.

    > [!NOTE]
    > An alert with **bold** and a [link](https://x.example/d).

    | Column **A** | Column `B` | Link |
    |---|:---:|---:|
    | *one* | `two` | [three](https://x.example/e) |
    | ~~four~~ | five_six | https://x.example/f |

    Term
    : Definition with **bold** and `code`.

    Last paragraph: **bold with spaces inside**, *a phrase in italics*, and `x * y` code.

    [docs]: https://docs.example.com
    [^1]: The footnote with *emphasis*.
    """

    /// The rendered runs of every inline-rendered piece of `markdown`, one
    /// line per run, in ROLES rather than raw values so the dump is the same
    /// on every macOS the tests run on (CI's older SDK resolves the system
    /// blue and the system font names differently):
    /// - colours as the theme role they equal (`text`, `link`, `secondary`,
    ///   `code`, `checkbox` — the system green differs between macOS
    ///   versions too — compared with the role resolved the same way at test time),
    ///   `other(r,g,b,a)` only for a colour no role has;
    /// - fonts as size (0.01) + bold / italic / mono traits — no names;
    /// - every other attribute the renderer sets: underline, strikethrough,
    ///   link URL, baseline offset, superscript, the footnote tag, and
    ///   whether the SwiftUI scope carries font / colour /
    ///   background too.
    static func runDump(_ markdown: String) -> String {
        let theme = MarkdownTheme.cached(for: .light)
        let renderer = MarkdownRenderer(theme: theme)
        let roles: [(String, NSColor)] = [("text", NSColor(theme.textColor)), ("link", NSColor(theme.linkColor)),
                                          ("secondary", NSColor(theme.secondaryTextColor)),
                                          ("code", NSColor(theme.codeBackgroundColor)),
                                          ("checkbox", NSColor(theme.checkboxColor))]
        func components(_ color: NSColor) -> [CGFloat]? {
            guard let rgb = color.usingColorSpace(.sRGB) else { return nil }
            return [rgb.redComponent, rgb.greenComponent, rgb.blueComponent, rgb.alphaComponent]
        }
        func role(_ color: NSColor?) -> String {
            guard let color, let value = components(color) else { return "-" }
            for (name, roleColor) in roles {
                if let expected = components(roleColor), zip(value, expected).allSatisfy({ abs($0 - $1) < 0.002 }) {
                    return name
                }
            }
            return "other(" + value.map { String(format: "%.3f", $0) }.joined(separator: ",") + ")"
        }
        func font(_ font: NSFont?) -> String {
            guard let font else { return "-" }
            let traits = font.fontDescriptor.symbolicTraits
            var text = String(format: "%.2f", font.pointSize)
            if traits.contains(.bold) { text += " bold" }
            if traits.contains(.italic) { text += " italic" }
            if traits.contains(.monoSpace) { text += " mono" }
            return text
        }
        func dump(_ label: String, _ attributed: AttributedString) -> [String] {
            [label] + attributed.runs.map { run in
                var line = "  \"\(String(attributed[run.range].characters))\""
                line += " font=\(font(run[AttributeScopes.AppKitAttributes.FontAttribute.self]))"
                line += " fg=\(role(run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]))"
                line += " bg=\(role(run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self]))"
                if run[AttributeScopes.AppKitAttributes.UnderlineStyleAttribute.self] != nil { line += " u" }
                if run[AttributeScopes.AppKitAttributes.StrikethroughStyleAttribute.self] != nil { line += " s" }
                if let offset = run[AttributeScopes.AppKitAttributes.BaselineOffsetAttribute.self] {
                    line += " baseline=\(String(format: "%.2f", offset))"
                }
                if let superscript = run[AttributeScopes.AppKitAttributes.SuperscriptAttribute.self] {
                    line += " sup=\(superscript)"
                }
                if let link = run.link { line += " link=\(link.absoluteString)" }
                if let number = run[FootnoteNumberAttribute.self] { line += " fn=\(number)" }
                line += " ui=\(run.font != nil ? "f" : "-")\(run.foregroundColor != nil ? "c" : "-")"
                    + "\(run.backgroundColor != nil ? "b" : "-")"
                return line
            }
        }
        /// The task box's layout tag (`TaskBoxAttribute`), which splits
        /// a run without changing its look, and print's count of a hanging
        /// paragraph's prefix (`HangingPrefixLengthAttribute`), which
        /// does not; `FontTests` and `PrintedListTests` pin them.
        func withoutTaskBoxTag(_ attributed: AttributedString) -> AttributedString {
            var result = attributed
            result[result.startIndex..<result.endIndex][TaskBoxAttribute.self] = nil
            result[result.startIndex..<result.endIndex][HangingPrefixLengthAttribute.self] = nil
            return result
        }
        var lines: [String] = []
        for block in MarkdownBlockParser(theme: theme).parse(markdown) {
            switch block.content {
            case .text(let attributed): lines += dump("text", withoutTaskBoxTag(attributed))
            case .heading(let level, let title, _): lines += dump("h\(level)", renderer.renderHeader(title, level: level))
            case .blockquote(let content, _): lines += dump("quote", renderer.renderQuotedBody(content))
            case .alert(_, let content): lines += dump("alert", renderer.renderQuotedBody(content))
            case .table(let headers, let rows, _, _):
                for cell in headers + rows.flatMap({ $0 }) { lines += dump("cell", renderer.renderInline(cell)) }
            default: lines.append("other")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// Dumped (in roles, `runDump`) from the renderer BEFORE the 1.15
    /// rewrite — main 53ec549, regenerated there from a detached worktree
    /// when the dump format changed: every run of the ordinary document —
    /// characters, fonts, colours, decorations, links, tags — must stay
    /// exactly this. One run changed on
    /// purpose: the heading's code span `quickmd` is bold MONOSPACED at 13/14
    /// of the heading size (policy B, owner's board) — it was the bold body
    /// font at full size. The escapes' tag (`EscapedCharacterAttribute`) is
    /// gone since formulas are decided on the source (v1.15 seam review):
    /// with nothing left to tell them apart, the escaped characters are one
    /// run with the text around them — same characters, same look. Changed
    /// on purpose in 1.17: the footnote's `*emphasis*` is italic at the
    /// list's 12 pt — every run of a note was the plain body font before.
    /// And: the footnote reference is a link to its note (same font,
    /// colour, no underline: only `link=#fn:1` is new) and the note ends
    /// with its back link (a word joiner, a no-break space and ↩ in the link
    /// colour), after the note's own runs.
    static let ordinaryDocumentDump = #"""
    h1
      "Release notes for QuickMD and " font=32.00 bold fg=text bg=- ui=fc-
      "quickmd" font=29.71 bold mono fg=text bg=code ui=fcb
    text
      "A paragraph with " font=14.00 fg=text bg=- ui=fc-
      "bold" font=14.00 bold fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "italic" font=14.00 italic fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "bold too" font=14.00 bold fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "italic too" font=14.00 italic fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "both" font=14.00 bold italic fg=text bg=- ui=fc-
      " and " font=14.00 fg=text bg=- ui=fc-
      "struck" font=14.00 fg=text bg=- s ui=fc-
      " text. Inline " font=14.00 fg=text bg=- ui=fc-
      "code" font=13.00 mono fg=text bg=code ui=fcb
      ", " font=14.00 fg=text bg=- ui=fc-
      "double `tick` code" font=13.00 mono fg=text bg=code ui=fcb
      ", a " font=14.00 fg=text bg=- ui=fc-
      "link" font=14.00 fg=link bg=- u link=https://example.com ui=fc-
      ", a " font=14.00 fg=text bg=- ui=fc-
      "titled link" font=14.00 fg=link bg=- u link=https://example.com/a ui=fc-
      " and a " font=14.00 fg=text bg=- ui=fc-
      "reference link" font=14.00 fg=link bg=- u link=https://docs.example.com ui=fc-
      " plus " font=14.00 fg=text bg=- ui=fc-
      "docs" font=14.00 fg=link bg=- u link=https://docs.example.com ui=fc-
      " as a shortcut. Snake_case_names and 2" font=14.00 fg=text bg=- ui=fc-
      "3" font=14.00 italic fg=text bg=- ui=fc-
      "4 stay plain. Escapes: *not italic*, _not_, [not a link], 50% and AT&T © 2026. A bare " font=14.00 fg=text bg=- ui=fc-
      "https://example.com/page" font=14.00 fg=link bg=- u link=https://example.com/page ui=fc-
      " link, an image " font=14.00 fg=text bg=- ui=fc-
      "[Image: logo]" font=14.00 italic fg=secondary bg=- link=logo.png ui=fc-
      " and a footnote" font=14.00 fg=text bg=- ui=fc-
      "¹" font=11.00 bold fg=link bg=- link=#fn:1 fn=1 ui=fc-
      "." font=14.00 fg=text bg=- ui=fc-
    h2
      "Lists" font=26.00 bold fg=text bg=- ui=fc-
    text
      "• First item with " font=14.00 fg=text bg=- ui=fc-
      "bold" font=14.00 bold fg=text bg=- ui=fc-
      " and a " font=14.00 fg=text bg=- ui=fc-
      "link" font=14.00 fg=link bg=- u link=https://x.example/b ui=fc-
      "
    " font=- fg=- bg=- ui=---
      "• Second item with " font=14.00 fg=text bg=- ui=fc-
      "code" font=13.00 mono fg=text bg=code ui=fcb
      " and " font=14.00 fg=text bg=- ui=fc-
      "emphasis" font=14.00 italic fg=text bg=- ui=fc-
      "
    " font=- fg=- bg=- ui=---
      "    • Nested item with " font=14.00 fg=text bg=- ui=fc-
      "old" font=14.00 fg=text bg=- s ui=fc-
      " text" font=14.00 fg=text bg=- ui=fc-
      "
    " font=- fg=- bg=- ui=---
      "1. Ordered " font=14.00 fg=text bg=- ui=fc-
      "one" font=14.00 bold fg=text bg=- ui=fc-
      "
    " font=- fg=- bg=- ui=---
      "2. Ordered " font=14.00 fg=text bg=- ui=fc-
      "two" font=14.00 italic fg=text bg=- ui=fc-
      "
    " font=- fg=- bg=- ui=---
      "☐ Task with " font=14.00 fg=text bg=- ui=fc-
      "code" font=13.00 mono fg=text bg=code ui=fcb
      "
    " font=- fg=- bg=- ui=---
      "☑ " font=14.00 fg=checkbox bg=- ui=fc-
      "Done task with " font=14.00 fg=secondary bg=- s ui=fc-
      "link" font=14.00 fg=secondary bg=- u s link=https://x.example/c ui=fc-
    quote
      "A quote with " font=14.00 fg=text bg=- ui=fc-
      "bold" font=14.00 bold fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "italic" font=14.00 italic fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "code" font=13.00 mono fg=text bg=code ui=fcb
      " and a " font=14.00 fg=text bg=- ui=fc-
      "reference" font=14.00 fg=link bg=- u link=https://docs.example.com ui=fc-
      ". Second line of the quote." font=14.00 fg=text bg=- ui=fc-
    alert
      "An alert with " font=14.00 fg=text bg=- ui=fc-
      "bold" font=14.00 bold fg=text bg=- ui=fc-
      " and a " font=14.00 fg=text bg=- ui=fc-
      "link" font=14.00 fg=link bg=- u link=https://x.example/d ui=fc-
      "." font=14.00 fg=text bg=- ui=fc-
    cell
      "Column " font=14.00 fg=text bg=- ui=fc-
      "A" font=14.00 bold fg=text bg=- ui=fc-
    cell
      "Column " font=14.00 fg=text bg=- ui=fc-
      "B" font=13.00 mono fg=text bg=code ui=fcb
    cell
      "Link" font=14.00 fg=text bg=- ui=fc-
    cell
      "one" font=14.00 italic fg=text bg=- ui=fc-
    cell
      "two" font=13.00 mono fg=text bg=code ui=fcb
    cell
      "three" font=14.00 fg=link bg=- u link=https://x.example/e ui=fc-
    cell
      "four" font=14.00 fg=text bg=- s ui=fc-
    cell
      "five_six" font=14.00 fg=text bg=- ui=fc-
    cell
      "https://x.example/f" font=14.00 fg=link bg=- u link=https://x.example/f ui=fc-
    text
      "Term" font=14.00 bold fg=text bg=- ui=fc-
      "
    " font=- fg=- bg=- ui=---
      "    Definition with " font=14.00 fg=text bg=- ui=fc-
      "bold" font=14.00 bold fg=text bg=- ui=fc-
      " and " font=14.00 fg=text bg=- ui=fc-
      "code" font=13.00 mono fg=text bg=code ui=fcb
      "." font=14.00 fg=text bg=- ui=fc-
    text
      "Last paragraph: " font=14.00 fg=text bg=- ui=fc-
      "bold with spaces inside" font=14.00 bold fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "a phrase in italics" font=14.00 italic fg=text bg=- ui=fc-
      ", and " font=14.00 fg=text bg=- ui=fc-
      "x * y" font=13.00 mono fg=text bg=code ui=fcb
      " code." font=14.00 fg=text bg=- ui=fc-
    text
      "────────────────────────────────
    " font=12.00 fg=secondary bg=- ui=fc-
      "1. " font=12.00 bold fg=secondary bg=- ui=fc-
      "The footnote with " font=12.00 fg=secondary bg=- ui=fc-
      "emphasis" font=12.00 italic fg=secondary bg=- ui=fc-
      "." font=12.00 fg=secondary bg=- ui=fc-
      "⁠ ↩" font=12.00 fg=link bg=- link=#fnref:1 ui=fc-
    """#

    func testOrdinaryDocumentRendersExactlyAsBefore() {
        XCTAssertEqual(Self.runDump(Self.ordinaryDocument), Self.ordinaryDocumentDump)
    }
}

// MARK: - The 1.15 inline rules, pinned as decided

extension RendererTests {

    /// What 1.15 changed on purpose (review S1; owner's board): nested
    /// emphasis combines, `~` strikethrough, emphasis keeps code / links /
    /// footnotes (policy B, headings too), CJK-friendly flanking, `www.`,
    /// e-mail and `<…>` autolinks, escaped pipes in cells. Dumped from the
    /// branch once the board was accepted; a later change to any of these
    /// shows up here.
    static let decidedDocument = #"""
    Nested: **a *b* c**, ***x***, *a **b** c*, ~~**s**~~ and ~one~ and ~~two~~.
    CJK: **「テスト」**と、**テスト。**次、これは**強調**です、**加粗（括号）**文字、**굵게**는.
    Links: see www.example.org, mail a.b@c.example, <https://x.example/?a=1&amp;b=2>, https://x.example/p_(q).
    Code: **run `make`**, *run `make`*, a footnote **a[^1]**, **see [docs](https://x.example)**.

    ## Heading with **`code`**, *it* and [link](https://x.example)

    | A \| B | `c \| d` | **[l](https://x.example)** |
    |---|---|---|
    | x \| y | *i* `c` | ~~s~~ www.x.example |

    > Quote with **`code`**, a@b.example and [ref][docs].

    [docs]: https://docs.example.com
    [^1]: Note.
    """#
}

extension RendererTests {
    /// `decidedDocument` as the branch renders it after the owner accepted
    /// the board (policy B, CJK-friendly flanking, 2026-11-11); since v1.17
    /// with the footnote links (as in `ordinaryDocumentDump`).
    static let decidedDocumentDump = #"""
    text
      "Nested: " font=14.00 fg=text bg=- ui=fc-
      "a " font=14.00 bold fg=text bg=- ui=fc-
      "b" font=14.00 bold italic fg=text bg=- ui=fc-
      " c" font=14.00 bold fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "x" font=14.00 bold italic fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "a " font=14.00 italic fg=text bg=- ui=fc-
      "b" font=14.00 bold italic fg=text bg=- ui=fc-
      " c" font=14.00 italic fg=text bg=- ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "s" font=14.00 bold fg=text bg=- s ui=fc-
      " and " font=14.00 fg=text bg=- ui=fc-
      "one" font=14.00 fg=text bg=- s ui=fc-
      " and " font=14.00 fg=text bg=- ui=fc-
      "two" font=14.00 fg=text bg=- s ui=fc-
      ". CJK: " font=14.00 fg=text bg=- ui=fc-
      "「テスト」" font=14.00 bold fg=text bg=- ui=fc-
      "と、" font=14.00 fg=text bg=- ui=fc-
      "テスト。" font=14.00 bold fg=text bg=- ui=fc-
      "次、これは" font=14.00 fg=text bg=- ui=fc-
      "強調" font=14.00 bold fg=text bg=- ui=fc-
      "です、" font=14.00 fg=text bg=- ui=fc-
      "加粗（括号）" font=14.00 bold fg=text bg=- ui=fc-
      "文字、" font=14.00 fg=text bg=- ui=fc-
      "굵게" font=14.00 bold fg=text bg=- ui=fc-
      "는. Links: see " font=14.00 fg=text bg=- ui=fc-
      "www.example.org" font=14.00 fg=link bg=- u link=http://www.example.org ui=fc-
      ", mail " font=14.00 fg=text bg=- ui=fc-
      "a.b@c.example" font=14.00 fg=link bg=- u link=mailto:a.b@c.example ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "https://x.example/?a=1&b=2" font=14.00 fg=link bg=- u link=https://x.example/?a=1&b=2 ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "https://x.example/p_(q)" font=14.00 fg=link bg=- u link=https://x.example/p_(q) ui=fc-
      ". Code: " font=14.00 fg=text bg=- ui=fc-
      "run " font=14.00 bold fg=text bg=- ui=fc-
      "make" font=13.00 bold mono fg=text bg=code ui=fcb
      ", " font=14.00 fg=text bg=- ui=fc-
      "run " font=14.00 italic fg=text bg=- ui=fc-
      "make" font=13.00 italic mono fg=text bg=code ui=fcb
      ", a footnote " font=14.00 fg=text bg=- ui=fc-
      "a" font=14.00 bold fg=text bg=- ui=fc-
      "¹" font=11.00 bold fg=link bg=- link=#fn:1 fn=1 ui=fc-
      ", " font=14.00 fg=text bg=- ui=fc-
      "see " font=14.00 bold fg=text bg=- ui=fc-
      "docs" font=14.00 bold fg=link bg=- u link=https://x.example ui=fc-
      "." font=14.00 fg=text bg=- ui=fc-
    h2
      "Heading with " font=26.00 bold fg=text bg=- ui=fc-
      "code" font=24.14 bold mono fg=text bg=code ui=fcb
      ", " font=26.00 bold fg=text bg=- ui=fc-
      "it" font=26.00 bold italic fg=text bg=- ui=fc-
      " and " font=26.00 bold fg=text bg=- ui=fc-
      "link" font=26.00 bold fg=link bg=- u link=https://x.example ui=fc-
    cell
      "A | B" font=14.00 fg=text bg=- ui=fc-
    cell
      "c | d" font=13.00 mono fg=text bg=code ui=fcb
    cell
      "l" font=14.00 bold fg=link bg=- u link=https://x.example ui=fc-
    cell
      "x | y" font=14.00 fg=text bg=- ui=fc-
    cell
      "i" font=14.00 italic fg=text bg=- ui=fc-
      " " font=14.00 fg=text bg=- ui=fc-
      "c" font=13.00 mono fg=text bg=code ui=fcb
    cell
      "s" font=14.00 fg=text bg=- s ui=fc-
      " " font=14.00 fg=text bg=- ui=fc-
      "www.x.example" font=14.00 fg=link bg=- u link=http://www.x.example ui=fc-
    quote
      "Quote with " font=14.00 fg=text bg=- ui=fc-
      "code" font=13.00 bold mono fg=text bg=code ui=fcb
      ", " font=14.00 fg=text bg=- ui=fc-
      "a@b.example" font=14.00 fg=link bg=- u link=mailto:a@b.example ui=fc-
      " and " font=14.00 fg=text bg=- ui=fc-
      "ref" font=14.00 fg=link bg=- u link=https://docs.example.com ui=fc-
      "." font=14.00 fg=text bg=- ui=fc-
    text
      "────────────────────────────────
    " font=12.00 fg=secondary bg=- ui=fc-
      "1. " font=12.00 bold fg=secondary bg=- ui=fc-
      "Note." font=12.00 fg=secondary bg=- ui=fc-
      "⁠ ↩" font=12.00 fg=link bg=- link=#fnref:1 ui=fc-
    """#

    func testDecidedInlineRulesRenderAsPinned() {
        XCTAssertEqual(Self.runDump(Self.decidedDocument), Self.decidedDocumentDump)
    }
}
