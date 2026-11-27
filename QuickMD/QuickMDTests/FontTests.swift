import XCTest
import SwiftUI
import AppKit

/// Document font families (issue #18): resolution + fallback in
/// `DocumentFonts`, theme/Settings merging, and — the part that matters —
/// that every styled run the renderer and parser produce carries the chosen
/// family in the AppKit scope (the NSTextView pipeline), with the SwiftUI
/// scope populated alongside.
///
/// Uses families every macOS ships with (Menlo, Georgia) so the assertions
/// hold on CI runners too.
final class FontTests: XCTestCase {

    private static let body = "Georgia"
    private static let code = "Menlo"

    private var customTheme: MarkdownTheme {
        MarkdownTheme.cached(for: .light)
            .resolvingFonts(defaults: DocumentFonts(body: Self.body, code: Self.code))
    }

    // MARK: - DocumentFonts resolution

    func testSystemFontsMatchPreFeatureDefaults() {
        let fonts = DocumentFonts.system
        XCTAssertEqual(fonts.appKit(size: 14).fontName, NSFont.systemFont(ofSize: 14).fontName)
        XCTAssertEqual(fonts.appKit(size: 14, weight: .bold).fontName,
                       NSFont.systemFont(ofSize: 14, weight: .bold).fontName)
        XCTAssertEqual(fonts.appKit(size: 13, monospaced: true).fontName,
                       NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName)
    }

    func testCustomFamilyResolvesWithTraits() {
        let fonts = DocumentFonts(body: Self.body, code: Self.code)
        let regular = fonts.appKit(size: 14)
        XCTAssertEqual(regular.familyName, Self.body)
        XCTAssertEqual(regular.pointSize, 14)

        let bold = fonts.appKit(size: 14, weight: .bold)
        XCTAssertEqual(bold.familyName, Self.body)
        XCTAssertTrue(bold.fontDescriptor.symbolicTraits.contains(.bold))

        let italic = fonts.appKit(size: 14, italic: true)
        XCTAssertEqual(italic.familyName, Self.body)
        XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.italic))

        let mono = fonts.appKit(size: 13, monospaced: true)
        XCTAssertEqual(mono.familyName, Self.code)
    }

    func testUnknownFamilyFallsBackToSystem() {
        let fonts = DocumentFonts(body: "NoSuchFamily-QuickMD-Test", code: "AlsoNotAFont-QuickMD")
        XCTAssertEqual(fonts.appKit(size: 14).fontName, NSFont.systemFont(ofSize: 14).fontName)
        XCTAssertEqual(fonts.appKit(size: 13, monospaced: true).fontName,
                       NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName)
        XCTAssertFalse(DocumentFonts.isInstalled("NoSuchFamily-QuickMD-Test"))
        XCTAssertTrue(DocumentFonts.isInstalled(Self.body))
    }

    func testEmptyAndWhitespaceMeanSystem() {
        XCTAssertNil(DocumentFonts(body: "", code: "   ").body)
        XCTAssertNil(DocumentFonts(body: "", code: "   ").code)
        XCTAssertEqual(DocumentFonts(body: "", code: ""), .system)
        XCTAssertEqual(DocumentFonts(body: "  Georgia  ").body, "Georgia")
    }

    func testThemeFontsWinOverSettingsDefaults() {
        let theme = DocumentFonts(body: Self.body)                       // theme sets body only
        let settings = DocumentFonts(body: "Helvetica", code: Self.code)  // user picked both
        let merged = theme.resolving(defaults: settings)
        XCTAssertEqual(merged.body, Self.body, "theme's explicit family must win")
        XCTAssertEqual(merged.code, Self.code, "unset theme family falls back to Settings")
        XCTAssertEqual(DocumentFonts.system.resolving(defaults: settings), settings)
    }

    func testUserDefaultsRoundTrip() throws {
        let suite = try TemporaryDefaults("FontTests")
        defer { suite.remove() }
        let defaults = suite.defaults

        XCTAssertEqual(DocumentFonts.fromUserDefaults(defaults), .system)
        defaults.set(Self.body, forKey: DocumentFonts.bodyDefaultsKey)
        defaults.set("", forKey: DocumentFonts.codeDefaultsKey)
        XCTAssertEqual(DocumentFonts.fromUserDefaults(defaults), DocumentFonts(body: Self.body))
    }

    // MARK: - Renderer: every run carries the family in BOTH scopes

    /// Walks every run of the rendered string and asserts the AppKit font's
    /// family. `expected` maps run text → family (nil = don't care).
    private func assertFamilies(_ attributed: AttributedString, body: String, code: String,
                                file: StaticString = #filePath, line: UInt = #line) {
        var checked = 0
        for run in attributed.runs {
            let text = String(attributed[run.range].characters)
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let nsFont = run[AttributeScopes.AppKitAttributes.FontAttribute.self]
            XCTAssertNotNil(nsFont, "run \u{201C}\(text)\u{201D} has no AppKit font", file: file, line: line)
            XCTAssertNotNil(run.font, "run \u{201C}\(text)\u{201D} has no SwiftUI font", file: file, line: line)
            let family = nsFont?.familyName ?? "-"
            XCTAssertTrue(family == body || family == code,
                          "run \u{201C}\(text)\u{201D} rendered in \(family)", file: file, line: line)
            checked += 1
        }
        XCTAssertGreaterThan(checked, 0, "nothing was rendered", file: file, line: line)
    }

    func testParagraphAndInlineStylesUseBodyFamily() {
        let renderer = MarkdownRenderer(theme: customTheme)
        let out = renderer.render("Plain **bold** *italic* ~~struck~~ [link](https://x.y) plain")
        assertFamilies(out, body: Self.body, code: Self.body)  // no code here
        for run in out.runs {
            let text = String(out[run.range].characters)
            if text == "bold" {
                XCTAssertTrue(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?
                    .fontDescriptor.symbolicTraits.contains(.bold) ?? false)
            }
            if text == "italic" {
                XCTAssertTrue(run[AttributeScopes.AppKitAttributes.FontAttribute.self]?
                    .fontDescriptor.symbolicTraits.contains(.italic) ?? false)
            }
        }
    }

    func testInlineCodeUsesCodeFamilyAndProseUsesBodyFamily() {
        let renderer = MarkdownRenderer(theme: customTheme)
        let out = renderer.render("prose `code()` prose")
        var sawCode = false, sawBody = false
        for run in out.runs {
            let text = String(out[run.range].characters)
            let family = run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.familyName
            if text == "code()" { XCTAssertEqual(family, Self.code); sawCode = true }
            if text.contains("prose") { XCTAssertEqual(family, Self.body); sawBody = true }
        }
        XCTAssertTrue(sawCode && sawBody)
    }

    func testHeadingsListsTasksAndRulesUseBodyFamily() {
        let renderer = MarkdownRenderer(theme: customTheme)
        let doc = """
        # Heading
        - bullet item
        1. numbered item
        - [x] done task
        ***
        Footnote ref[^1]
        """
        assertFamilies(renderer.render(doc), body: Self.body, code: Self.code)
        let heading = renderer.renderHeader("Title", level: 2)
        assertFamilies(heading, body: Self.body, code: Self.code)
        XCTAssertTrue(heading.runs.allSatisfy {
            $0[AttributeScopes.AppKitAttributes.FontAttribute.self]?.fontDescriptor.symbolicTraits.contains(.bold) ?? false
        })
    }

    func testFootnoteBlockFromParserUsesBodyFamily() {
        let blocks = MarkdownBlockParser(theme: customTheme).parse("Text[^1]\n\n[^1]: The note")
        guard case .text(let footnotes)? = blocks.last?.content else {
            return XCTFail("expected trailing footnote text block")
        }
        assertFamilies(footnotes, body: Self.body, code: Self.code)
    }

    func testSystemThemeIsUnchangedByTheFeature() {
        // Regression guard: default themes must still render in the system font.
        let out = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light)).render("plain **bold** `code`")
        for run in out.runs {
            let text = String(out[run.range].characters)
            guard let font = run[AttributeScopes.AppKitAttributes.FontAttribute.self] else { continue }
            if text == "code" {
                XCTAssertEqual(font.fontName, NSFont.monospacedSystemFont(ofSize: 13, weight: .regular).fontName)
            } else if text == "bold" {
                XCTAssertEqual(font.fontName, NSFont.systemFont(ofSize: 14, weight: .bold).fontName)
            } else if text.hasPrefix("plain") {
                XCTAssertEqual(font.fontName, NSFont.systemFont(ofSize: 14).fontName)
            }
        }
    }

    // MARK: - Hanging indent measured with the body font

    func testListHangingIndentUsesBodyFontMetrics() {
        // "• " is wider in a serif face than in San Francisco; the hang must
        // follow the family actually used for the marker.
        func headIndent(_ theme: MarkdownTheme) -> CGFloat? {
            let out = MarkdownRenderer(theme: theme).render("- item")
            return out.runs.first?[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self]?.headIndent
        }
        let system = try? XCTUnwrap(headIndent(MarkdownTheme.cached(for: .light)))
        let serif = try? XCTUnwrap(headIndent(customTheme))
        let expectedSerif = 16 + ("• " as NSString)
            .size(withAttributes: [.font: DocumentFonts(body: Self.body).appKit(size: 14)]).width
        XCTAssertEqual(serif ?? -1, expectedSerif, accuracy: 0.01)
        XCTAssertNotEqual(system ?? -1, serif ?? -1, "hang should track the marker's real width")
    }

    // MARK: - Families the sweeps below run on

    /// Families every macOS since 13 ships with (nil: the system font): a
    /// fixed list, never the installed set, which differs from one Mac (or
    /// CI image) to another (constraint 28). A missing one is skipped and
    /// named in the log. (A sweep of every installed family is a script in
    /// the 1.17 notes, not a test.)
    private static let shippedFamilies: [String?] = [
        nil, "Georgia", "Hiragino Sans", "Helvetica", "Palatino", "Courier New", "Times New Roman", "Menlo",
        "Avenir Next", "Optima", "Gill Sans", "PingFang SC", "American Typewriter", "Arial Unicode MS", "Monaco",
    ]

    /// The `shippedFamilies` installed here, in order; each missing one is
    /// named.
    private static let installedShippedFamilies: [String?] = shippedFamilies.filter { family in
        guard let family, !DocumentFonts.isInstalled(family) else { return true }
        print("FontTests: \(family) is not installed here; skipped")
        return false
    }

    // MARK: - Task boxes keep the plain item's line (T5h)

    private static let boxes: [Character] = ["☐", "☑"]

    private func theme(body family: String?) -> MarkdownTheme {
        MarkdownTheme.cached(for: .light).resolvingFonts(defaults: DocumentFonts(body: family))
    }

    /// The heights of the line fragments TextKit 1 lays `text` out in at
    /// `width`, unrounded (a fraction of a point counts).
    private func lineHeights(_ text: NSAttributedString, width: CGFloat = 600) -> [CGFloat] {
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        var heights: [CGFloat] = []
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
            rect, _, _, _, _ in heights.append(rect.height)
        }
        return heights
    }

    private func appKitString(_ markdown: String, theme: MarkdownTheme, fontScale: CGFloat = 1) throws -> NSAttributedString {
        try NSAttributedString(MarkdownRenderer(theme: theme, fontScale: fontScale).render(markdown), including: \.appKit)
    }

    /// An unchecked and a checked item's line are exactly as tall as a plain
    /// item's: with the system font, a serif and a CJK family at every zoom
    /// step, with every other shipped family at 100 %. (Until 1.17 "☐" fell
    /// back to a font with a deeper descender and a leading: +2.17 pt with
    /// the system font; with most other families both boxes fell back.)
    func testTaskBoxesKeepThePlainItemsLineHeight() throws {
        var cases: [(String?, CGFloat)] = []
        for family in Self.installedShippedFamilies {
            let everyStep = family == nil || family == Self.body || family == "Hiragino Sans"
            cases += (everyStep ? MarkdownZoom.steps : [1]).map { (family, CGFloat($0)) }
        }
        var failures: [String] = []
        for (family, scale) in cases {
            let theme = theme(body: family)
            let plain = lineHeights(try appKitString("- plain item", theme: theme, fontScale: scale))
            let open = lineHeights(try appKitString("- [ ] open task", theme: theme, fontScale: scale))
            let done = lineHeights(try appKitString("- [x] done task", theme: theme, fontScale: scale))
            XCTAssertEqual(plain.count, 1)
            if abs(open[0] - plain[0]) > 0.001 || abs(done[0] - plain[0]) > 0.001 {
                failures.append("\(family ?? "system") @\(scale): plain \(plain[0]) ☐ \(open[0]) ☑ \(done[0])")
            }
        }
        XCTAssertGreaterThanOrEqual(cases.count, MarkdownZoom.steps.count, "the system font at least")
        XCTAssertEqual(failures, [], "\(failures.count) of \(cases.count) cases")
    }

    /// The document path: the parser's task list is measured exactly as tall
    /// as the same list without boxes, and the view lays it out at that
    /// height (constraint 1: the row is `.exact`).
    func testATaskListIsMeasuredAsTallAsAPlainList() throws {
        for family in [nil, Self.body] as [String?] {
            let theme = theme(body: family)
            func measured(_ markdown: String) -> (CGFloat, NSAttributedString?) {
                let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                           contentWidth: 500, heightSeeds: [:], math: nil)
                return (measured.table.heights.reduce(0, +), blocks.first.flatMap { measured.converted[$0.id] })
            }
            let (tasks, converted) = measured("- [ ] one\n- [x] two\n- [ ] three\n- four")
            let (plain, _) = measured("- one\n- two\n- three\n- four")
            XCTAssertEqual(tasks, plain, "\(family ?? "system")")
            let text = try XCTUnwrap(converted)
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 10))
            view.configureForSelfSizing()
            view.textStorage?.setAttributedString(text)
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            XCTAssertEqual(ceil(view.layoutManager!.usedRect(for: view.textContainer!).height),
                           BlockHeightMeasurer.exactHeight(text: text, width: 500), "\(family ?? "system")")
        }
    }

    /// Each box is drawn by a font that has its glyph (TextKit substitutes
    /// nothing, so no other font's metrics reach the line), and the box takes
    /// the room it always took: the text after it starts on the item's hang,
    /// where its wrapped lines start.
    func testEveryTaskBoxIsDrawnByAFontThatHasItAndKeepsItsRoom() throws {
        for family in [nil, Self.body, "Hiragino Sans"] as [String?] {
            let theme = theme(body: family)
            for box in Self.boxes {
                let markdown = "- [\(box == "☐" ? " " : "x")] " + String(repeating: "wrapping task words ", count: 12)
                let text = try appKitString(markdown, theme: theme)
                let index = (text.string as NSString).range(of: String(box)).location
                XCTAssertNotEqual(index, NSNotFound)
                let font = try XCTUnwrap(text.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
                let utf16 = Array(String(box).utf16)
                var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
                XCTAssertTrue(CTFontGetGlyphsForCharacters(font as CTFont, utf16, &glyphs, utf16.count),
                              "\(family ?? "system") \(box): its font has it")

                let storage = NSTextStorage(attributedString: text)
                let layoutManager = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                storage.addLayoutManager(layoutManager)
                layoutManager.ensureLayout(for: container)
                let textStart = (text.string as NSString).range(of: "wrapping").location
                var firstLine = NSRange()
                let first = layoutManager.lineFragmentRect(forGlyphAt: textStart, effectiveRange: &firstLine)
                let secondStart = NSMaxRange(firstLine)
                XCTAssertLessThan(secondStart, layoutManager.numberOfGlyphs, "the item wraps")
                let x1 = first.minX + layoutManager.location(forGlyphAt: layoutManager.glyphIndexForCharacter(at: textStart)).x
                let second = layoutManager.lineFragmentRect(forGlyphAt: secondStart, effectiveRange: nil)
                let x2 = second.minX + layoutManager.location(forGlyphAt: secondStart).x
                XCTAssertEqual(x1, x2, accuracy: 0.01, "\(family ?? "system") \(box): text on the hang")
            }
        }
    }

    /// Print / PDF (SwiftUI `Text`, which never counted a fallback font's
    /// metrics): a task list prints as tall as a plain one.
    func testAPrintedTaskListIsAsTallAsAPlainList() throws {
        for family in [nil, Self.body, "Hiragino Sans"] as [String?] {
            let renderer = MarkdownRenderer(theme: theme(body: family))
            func printed(_ markdown: String) -> CGFloat {
                NSHostingView(rootView: Text(renderer.render(markdown)).frame(width: 500, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)).fittingSize.height
            }
            XCTAssertEqual(printed("- [ ] one\n- [x] two\n- [ ] three\n- four"),
                           printed("- one\n- two\n- three\n- four"), "\(family ?? "system")")
        }
    }

    /// The box's screen look (AppKit font and kern) never reaches print: a
    /// printed task line is exactly as wide as it was without it.
    func testThePrintedBoxKeepsItsOldRoom() {
        for family in [nil, Self.body, "Hiragino Sans"] as [String?] {
            let renderer = MarkdownRenderer(theme: theme(body: family))
            for markdown in ["- [ ] open task", "- [x] done task", "- - [ ] nested open task"] {
                let line = renderer.render(markdown)
                var before = line
                for run in line.runs where "☐☑".contains(String(line[run.range].characters)) {
                    before[run.range][AttributeScopes.AppKitAttributes.FontAttribute.self] = theme(body: family).fonts.appKit(size: 14)
                    before[run.range][AttributeScopes.AppKitAttributes.KernAttribute.self] = nil
                    before[run.range][AttributeScopes.SwiftUIAttributes.KerningAttribute.self] = nil
                }
                func width(_ text: AttributedString) -> CGFloat {
                    NSHostingView(rootView: Text(text).fixedSize()).fittingSize.width
                }
                XCTAssertEqual(width(line), width(before), "\(family ?? "system"): \(markdown)")
            }
        }
    }

    // MARK: - Emphasis in a family without an italic face (T5e)

    /// Whether `font` draws slanted: an italic or oblique face, or a face
    /// with a skewing text matrix. (A role: never a font name.)
    private func isSlanted(_ font: NSFont) -> Bool {
        font.fontDescriptor.symbolicTraits.contains(.italic) || font.textTransform.m21 != 0
    }

    /// Shipped families with no italic or oblique member (Hiragino Sans,
    /// PingFang SC, American Typewriter, Arial Unicode MS, Monaco on every
    /// macOS QuickMD runs on).
    private static let familiesWithoutItalic: [String] = installedShippedFamilies.compactMap { $0 }.filter { family in
        guard let members = NSFontManager.shared.availableMembers(ofFontFamily: family) else { return false }
        return !members.contains { member in
            (member.count > 3 ? member[3] as? UInt : nil).map { NSFontTraitMask(rawValue: $0).contains(.italicFontMask) } ?? false
        }
    }

    /// Every family without an italic face gets a slanted one for emphasis
    /// and for bold emphasis: its own upright face (regular, bold) under a
    /// skew, with the same size, line metrics and glyph advances. Until 1.17
    /// emphasis came out upright — invisible.
    func testEmphasisInAFamilyWithoutAnItalicFaceIsSlanted() {
        XCTAssertFalse(Self.familiesWithoutItalic.isEmpty)
        for family in Self.familiesWithoutItalic {
            let fonts = DocumentFonts(body: family, code: family)
            for weight in [NSFont.Weight.regular, .bold] {
                for monospaced in [false, true] {
                    let upright = fonts.appKit(size: 14, weight: weight, monospaced: monospaced)
                    let italic = fonts.appKit(size: 14, weight: weight, italic: true, monospaced: monospaced)
                    let label = "\(family) \(weight == .bold ? "bold" : "regular")\(monospaced ? " (code)" : "")"
                    guard !isSlanted(upright) else { continue }   // an upright face that is italic itself
                    XCTAssertTrue(isSlanted(italic), "\(label): emphasis is slanted")
                    XCTAssertEqual(italic.fontName, upright.fontName, "\(label): its own face")
                    XCTAssertEqual(italic.pointSize, upright.pointSize, "\(label)")
                    XCTAssertEqual(italic.ascender, upright.ascender, accuracy: 0.001, "\(label)")
                    XCTAssertEqual(italic.descender, upright.descender, accuracy: 0.001, "\(label)")
                    // Each glyph keeps its advance (CoreText kerns a pair
                    // under a text matrix a little tighter: not pinned).
                    for glyph in ["m", "i", "W", "強"] {
                        XCTAssertEqual((glyph as NSString).size(withAttributes: [.font: italic]).width,
                                       (glyph as NSString).size(withAttributes: [.font: upright]).width,
                                       accuracy: 0.001, "\(label): advance of \(glyph)")
                    }
                }
            }
        }
    }

    /// A family that HAS an italic face, and the system fonts, keep it as it
    /// was: the italic face, no extra matrix.
    func testAFamilyWithAnItalicFaceKeepsIt() {
        for fonts in [DocumentFonts.system, DocumentFonts(body: Self.body)] {
            for weight in [NSFont.Weight.regular, .bold] {
                let italic = fonts.appKit(size: 14, weight: weight, italic: true)
                XCTAssertTrue(italic.fontDescriptor.symbolicTraits.contains(.italic), "\(fonts.body ?? "system")")
                XCTAssertEqual(italic.textTransform.m21, 0, "\(fonts.body ?? "system"): no synthesized slant")
            }
        }
        let systemItalic = DocumentFonts.system.appKit(size: 14, italic: true)
        let base = NSFont.systemFont(ofSize: 14)
        XCTAssertEqual(systemItalic.fontName,
                       NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(.italic), size: 14)?.fontName)
    }

    /// Emphasis stays slanted in every text kind (headings and table header
    /// cells re-derive their fonts: bold title, semibold header band) and in
    /// both attribute scopes.
    func testEmphasisIsSlantedInEveryTextKind() throws {
        let family = try XCTUnwrap(["Hiragino Sans"].first(where: Self.familiesWithoutItalic.contains)
                                   ?? Self.familiesWithoutItalic.first)
        let theme = theme(body: family)
        let renderer = MarkdownRenderer(theme: theme)
        var kinds: [(String, AttributedString)] = [
            ("paragraph", renderer.render("Plain *emphasis* and ***both*** here.")),
            ("item", renderer.render("- An item with *emphasis* and ***both***.")),
            ("quote", renderer.renderQuotedBody("A quote with *emphasis* and ***both***.")),
            ("heading", renderer.renderHeader("A heading with *emphasis* and ***both***", level: 2)),
            ("print header cell", TableTextBuilder.printableCell("Head *emphasis* and ***both***", isHeader: true,
                                                                 renderer: renderer)),
        ]
        // Two kinds the parser sets itself: a definition term and the
        // footnote list (whose runs keep their faces since 1.17, S2).
        let parsed = "*Term emphasis* and ***both***\n: def\n\nCited[^1].\n\n[^1]: A note with *emphasis* and ***both***.\n"
        var parsedKinds = 0
        for block in MarkdownBlockParser(theme: theme).parse(parsed) {
            if case .text(let text) = block.content, String(text.characters).contains("emphasis") {
                kinds.append(("parsed \(block.id)", text))
                parsedKinds += 1
            }
        }
        XCTAssertEqual(parsedKinds, 2, "the term and the footnote list")
        for (name, attributed) in kinds {
            var checked = 0
            for run in attributed.runs {
                let text = String(attributed[run.range].characters)
                guard text.contains("emphasis") || text.contains("both") else { continue }
                let font = try XCTUnwrap(run[AttributeScopes.AppKitAttributes.FontAttribute.self], name)
                XCTAssertTrue(isSlanted(font), "\(name): \u{201C}\(text)\u{201D} is slanted")
                XCTAssertNotNil(run.font, "\(name): SwiftUI scope too")
                checked += 1
            }
            XCTAssertGreaterThan(checked, 0, "\(name): found the emphasis")
        }
        // The screen table: header cells are raised to semibold run by run.
        var table: TableText?
        for block in MarkdownBlockParser(theme: theme).parse("| Head *emphasis* | B |\n|---|---|\n| *cell emphasis* | x |\n") {
            if case .table(let headers, let rows, let alignments, let style) = block.content {
                table = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                               theme: theme, fontScale: 1)
            }
        }
        let string = try XCTUnwrap(table).string
        for word in ["emphasis", "cell emphasis"] {
            let range = (string.string as NSString).range(of: word)
            let font = try XCTUnwrap(string.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont)
            XCTAssertTrue(isSlanted(font), "table: \(word)")
        }
    }

    /// The slant is DRAWN by both engines: TextKit (screen) and SwiftUI
    /// `Text` (print, PDF) — the same width, different ink.
    @MainActor
    func testASynthesizedSlantIsDrawnOnScreenAndInPrint() throws {
        let family = try XCTUnwrap(Self.familiesWithoutItalic.first(where: { $0 == "Hiragino Sans" })
                                   ?? Self.familiesWithoutItalic.first)
        let renderer = MarkdownRenderer(theme: theme(body: family))
        let emphasis = renderer.render("*Slanted words*"), plain = renderer.render("Slanted words")

        func screen(_ attributed: AttributedString) throws -> Data {
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 200, height: 30))
            view.configureForSelfSizing()
            view.textStorage?.setAttributedString(try NSAttributedString(attributed, including: \.appKit))
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
            view.cacheDisplay(in: view.bounds, to: rep)
            return Data(bytes: rep.bitmapData!, count: rep.bytesPerRow * rep.pixelsHigh)
        }
        XCTAssertNotEqual(try screen(emphasis), try screen(plain), "screen")

        func printed(_ attributed: AttributedString) throws -> (CGSize, Data) {
            let renderer = ImageRenderer(content: Text(attributed).padding(4).background(Color.white))
            renderer.scale = 2
            let image = try XCTUnwrap(renderer.cgImage)
            let data = try XCTUnwrap(image.dataProvider?.data) as Data
            return (CGSize(width: image.width, height: image.height), data)
        }
        let (slantedSize, slanted) = try printed(emphasis), (uprightSize, upright) = try printed(plain)
        XCTAssertEqual(slantedSize, uprightSize, "print: same width")
        XCTAssertNotEqual(slanted, upright, "print: slanted ink")
    }

    // MARK: - Custom theme JSON

    private func decodeTheme(_ extraFields: String) throws -> CustomThemeDTO {
        let json = """
        {"name": "Font Test", "isDark": false,
         "textColor": "000000", "secondaryTextColor": "666666", "linkColor": "0000FF",
         "blockquoteColor": "666666", "backgroundColor": "FFFFFF", "codeBackgroundColor": "EEEEEE",
         "headerBackgroundColor": "DDDDDD", "borderColor": "CCCCCC", "keywordColor": "AA00AA",
         "stringColor": "AA5500", "commentColor": "666666", "numberColor": "22AA22",
         "typeColor": "1166AA", "checkboxColor": "00AA00"\(extraFields)}
        """
        return try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
    }

    func testThemeWithoutFontKeysStaysSystem() throws {
        let dto = try decodeTheme("")
        XCTAssertNil(dto.validationError)
        XCTAssertNil(dto.fontWarning)
        XCTAssertEqual(dto.toTheme().fonts, .system)
    }

    func testThemeFontKeysAreCarriedIntoTheme() throws {
        let dto = try decodeTheme(", \"bodyFontFamily\": \"\(Self.body)\", \"codeFontFamily\": \"\(Self.code)\"")
        XCTAssertNil(dto.validationError)
        XCTAssertNil(dto.fontWarning)
        XCTAssertEqual(dto.toTheme().fonts, DocumentFonts(body: Self.body, code: Self.code))
    }

    func testUninstalledThemeFontWarnsButLoadsWithoutIt() throws {
        let dto = try decodeTheme(", \"bodyFontFamily\": \"NoSuchFamily-QuickMD-Test\", \"codeFontFamily\": \"\(Self.code)\"")
        XCTAssertNil(dto.validationError, "a missing font must not reject the theme")
        let warning = try XCTUnwrap(dto.fontWarning)
        XCTAssertTrue(warning.contains("bodyFontFamily"))
        XCTAssertTrue(warning.contains("NoSuchFamily-QuickMD-Test"))
        // Dropped, so it can't shadow the user's Settings font in resolvingFonts.
        XCTAssertNil(dto.toTheme().fonts.body)
        XCTAssertEqual(dto.toTheme().fonts.code, Self.code)
    }
}
