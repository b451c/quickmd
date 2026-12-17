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
                       SystemMonospacedFonts.shared.font(size: 13, weight: .regular).fontName)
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
                       SystemMonospacedFonts.shared.font(size: 13, weight: .regular).fontName)
        XCTAssertFalse(DocumentFonts.isInstalled("NoSuchFamily-QuickMD-Test"))
        XCTAssertTrue(DocumentFonts.isInstalled(Self.body))
    }

    // MARK: - System monospaced face (item D)

    /// A factory that fails as AppKit's does on macOS 27.2: nil for the
    /// first `nils` calls of each size, then AppKit's face. Counts its calls
    /// by size.
    private final class FailingFactory: @unchecked Sendable {
        private let lock = NSLock()
        private var calls: [CGFloat: Int] = [:]
        let nils: Int
        init(nils: Int) { self.nils = nils }

        func callCount(size: CGFloat) -> Int { lock.lock(); defer { lock.unlock() }; return calls[size, default: 0] }

        var factory: SystemMonospacedFonts.Factory {
            { size, weight in
                self.lock.lock()
                self.calls[size, default: 0] += 1
                let failing = self.calls[size, default: 0] <= self.nils
                self.lock.unlock()
                return failing ? nil : SystemMonospacedFonts.appKitFactory(size: size, weight: weight)
            }
        }
    }

    private func assertMonospaced(_ font: NSFont, size: CGFloat, _ label: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(font.pointSize, size, "\(label): a font of its size", file: file, line: line)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.monoSpace), "\(label): monospaced",
                      file: file, line: line)
        XCTAssertEqual(font.fontName, DocumentFonts.system.appKit(size: size, monospaced: true).fontName,
                       "\(label): the system monospaced face", file: file, line: line)
    }

    /// The face is asked for once per size and weight and kept: handed out
    /// again, never asked for again — a freed instance is what makes AppKit's
    /// factory hand back nil. A nil from the factory is asked again; its own
    /// instances, not the process's kept faces.
    func testTheSystemMonospacedFaceIsAskedForOnceAndKept() {
        let failing = FailingFactory(nils: SystemMonospacedFonts.attempts - 1)
        let fonts = SystemMonospacedFonts(factory: failing.factory)
        let first = fonts.font(size: 13, weight: .regular)
        assertMonospaced(first, size: 13, "after the nils")
        XCTAssertEqual(failing.callCount(size: 13), SystemMonospacedFonts.attempts, "asked until it gave a face")
        for _ in 0..<5 {
            XCTAssertTrue(fonts.font(size: 13, weight: .regular) === first, "the kept face")
        }
        XCTAssertEqual(failing.callCount(size: 13), SystemMonospacedFonts.attempts, "never asked again")
        XCTAssertFalse(fonts.font(size: 13, weight: .bold) === first, "a weight is a face of its own")
        XCTAssertTrue(fonts.font(size: 13, weight: .bold).fontDescriptor.symbolicTraits.contains(.bold))
    }

    /// A factory that keeps failing still gives a font: the same face
    /// through its descriptor, never nil (a nil font throws when the text is
    /// laid out — `PrintPagesTests` crashed so once).
    func testTheSystemMonospacedFaceIsAFontWhenTheFactoryKeepsFailing() {
        let failing = FailingFactory(nils: .max)
        let fonts = SystemMonospacedFonts(factory: failing.factory)
        for size: CGFloat in [9, 13, 14.5, 26] {
            let font = fonts.font(size: size, weight: .regular)
            assertMonospaced(font, size: size, "\(size) pt")
            XCTAssertEqual(failing.callCount(size: size), SystemMonospacedFonts.attempts)
            let drawn = NSAttributedString(string: "let x = 1", attributes: [.font: font])
            XCTAssertGreaterThan(drawn.size().height, 0, "\(size) pt: lays out")
        }
    }

    /// Every place that draws in the system monospaced face takes the kept
    /// one: the code font when no family is chosen (upright and italic) and
    /// the code block's language label.
    func testTheCodeFontAndTheLanguageLabelTakeTheKeptFace() {
        let shared = SystemMonospacedFonts.shared
        var before = shared.handedOutForTesting
        _ = DocumentFonts.system.appKit(size: 13, monospaced: true)
        XCTAssertGreaterThan(shared.handedOutForTesting, before, "the code font")
        before = shared.handedOutForTesting
        _ = DocumentFonts.system.appKit(size: 13, italic: true, monospaced: true)
        XCTAssertGreaterThan(shared.handedOutForTesting, before, "the italic code font")
        before = shared.handedOutForTesting
        _ = BlockLayout.Code.languageLabelFont(fontScale: 1)
        XCTAssertGreaterThan(shared.handedOutForTesting, before, "the language label")
        XCTAssertTrue(BlockLayout.Code.languageLabelFont(fontScale: 1)
            === shared.font(size: BlockLayout.Code.languageLabelFontSize, weight: .medium))
    }

    /// No code of the project — app or tests — asks AppKit for the system
    /// monospaced face or the label font by their factories: both can hand
    /// back nil (macOS 27.2) where Swift sees a font. Every such face comes
    /// from `SystemMonospacedFonts`, whose `appKitFactory` is the one call
    /// (through `#selector`). Comments may name them.
    func testNothingElseAsksAppKitForTheMonospacedFace() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
        let factories = ["monospacedSystem" + "Font(", "label" + "Font(ofSize"]
        var found: [String] = []
        for folder in ["QuickMD", "QuickMDTests"] {
            let base = root.appendingPathComponent(folder)
            let files = try XCTUnwrap(FileManager.default.enumerator(at: base, includingPropertiesForKeys: nil))
            for case let file as URL in files where file.pathExtension == "swift" {
                let lines = try String(contentsOf: file, encoding: .utf8).components(separatedBy: "\n")
                for (index, line) in lines.enumerated() {
                    let code = line.trimmingCharacters(in: .whitespaces)
                    guard !code.hasPrefix("//"), factories.contains(where: { code.contains($0) }),
                          !code.contains("#selector(NSFont.monospacedSystem" + "Font(ofSize:weight:))") else { continue }
                    found.append("\(folder)/\(file.lastPathComponent):\(index + 1)")
                }
            }
        }
        XCTAssertGreaterThan(try String(contentsOf: root.appendingPathComponent("QuickMD/DocumentFonts.swift"),
                                        encoding: .utf8).components(separatedBy: "#selector(NSFont.monospacedSystem").count,
                             1, "the one call is where this test looks")
        XCTAssertEqual(found, [], "a bare factory call")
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
                XCTAssertEqual(font.fontName, SystemMonospacedFonts.shared.font(size: 13, weight: .regular).fontName)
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

    // MARK: - Scripts keep the paragraph's pitch

    /// #68 T2: a line holding scripts (`<sup>`, `<sub>`, two steps deep,
    /// code in a script) is exactly as tall as the paragraph's plain lines,
    /// with the baseline in the same place, as a well-set book keeps its
    /// pitch: in a paragraph broken by hand with the scripts on its middle
    /// line, on a line they start and on a line they end (where the line's
    /// first or last glyph is a script: `NSLayoutManager.lineBaseline`), in
    /// both Spacing looks, with the system font, a serif
    /// and a CJK family at 50 % and at every zoom step, with every other
    /// shipped family at 100 %. In Comfortable a script's place adds to the
    /// line's raise (`raiseLines`), never replaces it.
    func testAScriptLineKeepsTheParagraphsPitch() throws {
        var cases: [(String?, CGFloat)] = []
        for family in Self.installedShippedFamilies {
            let everyStep = family == nil || family == Self.body || family == "Hiragino Sans"
            cases += (everyStep ? [0.5] + MarkdownZoom.steps : [1]).map { (family, CGFloat($0)) }
        }
        let markdown = ["Plain words on the first line", "Plain words on the second line",
                        "E = mc<sup>2</sup>, H<sub>2</sub>O, 2<sup>2<sup>n</sup></sup>, x<sub>i<sub>j</sub></sub>, T<sup>`c`</sup>",
                        "<sup>*</sup> A line a script starts", "A line a script ends<sup>2</sup>",
                        "<sub>i</sub> and a lowered end x<sub>j</sub>",
                        "Plain words on the seventh line", "Plain words on the eighth line"].joined(separator: "  \n")
        var failures: [String] = []
        for (family, scale) in cases {
            for spacing in [BodySpacing.compact, .comfortable] {
                let lines = lineBoxes(documentView(markdown, theme: theme(body: family).withSpacing(spacing),
                                                   fontScale: scale, width: 600 * scale))
                if lines.count != 8 || lines.contains(where: { !$0.matches(lines[0]) }) {
                    failures.append("\(label(family)) @\(scale) \(spacing): \(lines)")
                }
            }
        }
        XCTAssertGreaterThan(cases.count, MarkdownZoom.steps.count, "the system font at least")
        XCTAssertEqual(failures, [], "\(failures.count) failures in \(cases.count * 2) cases")

        let theme = theme(body: nil).withSpacing(.comfortable)
        let attributed = MarkdownRenderer(theme: theme, fontScale: 1).render("x<sup>2</sup>")
        let text = BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false, theme: theme,
                                                             fontScale: 1, math: Self.noMath)
        let raise = try XCTUnwrap((text.attribute(.baselineOffset, at: 0, effectiveRange: nil) as? NSNumber)?.doubleValue)
        XCTAssertGreaterThan(raise, 0, "Comfortable raises the line")
        XCTAssertEqual((text.attribute(.baselineOffset, at: 1, effectiveRange: nil) as? NSNumber)?.doubleValue, raise + 5)
    }

    /// A paragraph whose first or last glyph is a script keeps the gaps
    /// around it (the rhythm reads its first and last baselines,
    /// `BlockHeightMeasurer.textInk`): the same as with a plain glyph there,
    /// in both Spacing looks. (Before `lineBaseline`, a raised first glyph
    /// moved the next heading 5 pt down and its own line with it.)
    func testAScriptAtAParagraphsEdgeMovesNoGap() {
        func gaps(_ middle: String, _ spacing: BodySpacing) -> [CGFloat] {
            let theme = theme(body: nil).withSpacing(spacing)
            let blocks = MarkdownBlockParser(theme: theme).parse("Text above.\n\n" + middle + "\n\n### Braces\n\nText below.")
            let table = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                    math: Self.noMath).table
            return blocks.indices.map { table.spacing($0) } + blocks.indices.map { table.rowHeight($0) }
        }
        for spacing in [BodySpacing.compact, .comfortable] {
            let plain = gaps("A note that x, then 2.", spacing)
            XCTAssertEqual(gaps("<sup>*</sup> note that x, then 2<sup>10</sup>", spacing), plain, "\(spacing) raised")
            XCTAssertEqual(gaps("<sub>A</sub> note that x, then H<sub>2</sub>", spacing), plain, "\(spacing) lowered")
        }
    }

    /// A table cell with a script keeps its row's height: the measurer's
    /// table stack (`TableTextBuilder.height`) lays the cells out with the
    /// line rule as `TableTextView` does (the micromatch README's
    /// "`(pattern)` <sup>*</sup>" cell measured 1 pt taller than drawn).
    func testATableCellWithAScriptKeepsItsRowHeight() {
        func heights(_ cell: String, _ spacing: BodySpacing) -> [CGFloat] {
            let theme = theme(body: nil).withSpacing(spacing)
            let blocks = MarkdownBlockParser(theme: theme)
                .parse("| pattern | regex |\n| --- | --- |\n| `@(pattern)` | " + cell + " |\n| x | y |")
            return [600, 900, 1400].map { width in
                let table = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                                        math: Self.noMath).table
                return blocks.indices.reduce(0) { $0 + table.rowHeight($1) }
            }
        }
        for spacing in [BodySpacing.compact, .comfortable] {
            XCTAssertEqual(heights("`(pattern)` <sup>*</sup>", spacing), heights("`(pattern)` *", spacing), "\(spacing)")
            XCTAssertEqual(heights("<sub>i</sub> and H<sub>2</sub>", spacing), heights("i and H2", spacing), "\(spacing)")
        }
    }

    /// Every other kind the window draws text in keeps its rows' heights
    /// with scripts (#68 T2): a quote, an alert, footnote definitions, a
    /// `<details>` summary, a quoted table, an HTML table, a captioned
    /// picture of a layout table, a heading of two lines, a list item — row
    /// by row and gap by gap the same as with the plain text, in both
    /// Spacing looks and at three widths.
    func testEveryKindWithAScriptKeepsItsRowHeights() {
        func rows(_ a: String, _ b: String, _ spacing: BodySpacing) -> [CGFloat] {
            let markdown = [
                "> A quote with \(a) in it", "> [!NOTE]\n> An alert with \(b) in it",
                "<details>\n<summary>A summary with \(a)</summary>\n\nInside.\n\n</details>",
                "> | Formula | Value |\n> |---|---|\n> | \(a) | \(b) |",
                "<table><tr><th>F</th><th>V</th></tr><tr><td>\(a)</td><td>\(b)</td></tr></table>",
                "<table><tr><td align=\"center\"><img src=\"none.png\" width=\"64\" alt=\"\"/><br />\(a)</td></tr></table>",
                "## A heading with \(a)<br>and \(b)", "- An item with \(a)\n- An item with \(b)",
                "Text with a note[^n].", "[^n]: A note with \(a) and \(b) in it.",
            ].joined(separator: "\n\n")
            let theme = theme(body: nil).withSpacing(spacing)
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            return [600, 900, 1400].flatMap { width -> [CGFloat] in
                let table = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                                        math: Self.noMath).table
                return blocks.indices.flatMap { [table.spacing($0), table.rowHeight($0)] }
            }
        }
        for spacing in [BodySpacing.compact, .comfortable] {
            let plain = rows("H2O and x2", "the 1st one", spacing)
            XCTAssertGreaterThan(plain.count, 30, "every kind is a row")
            XCTAssertEqual(rows("H<sub>2</sub>O and x<sup>2</sup>", "the 1<sup>st</sup> one", spacing), plain,
                           "\(spacing)")
        }
    }

    // MARK: - A script's ink stays inside its text

    /// A sub- or superscript at a text's edge keeps its ink inside the text
    /// view, which is as tall as the measurer says (`TaskBoxLine.scriptInkAbove`,
    /// `scriptInkBelow`, 1.18): a subscript's g, j and brackets, two steps deep, on a block's
    /// last line, a superscript's accent and brackets on its first, in every
    /// kind the window draws text in, both Spacing looks, at 100 and 200 %:
    /// the text's glyphs drawn unclipped on a 1× and a 2× bitmap leave no
    /// ink above the view's top or below its bottom. (In Compact a
    /// paragraph's x<sub>j</sub> lost the foot of its j at the row's edge.)
    /// The control is the same strings laid out without the room (print's
    /// rule, `TaskBoxLine.printRule`): in Compact every one has ink past its
    /// height, and is that much shorter than the window's. Plain words carry
    /// no descender or accent, so only a script's ink is counted; no pixel of
    /// a face is pinned, only "none" against "some".
    func testAScriptsInkAtATextsEdgeStaysInsideItsText() throws {
        let content = "x<sup>(Á)</sup> Å<sup>Ż</sup> note a<sub>g</sub> x<sub>j</sub> c<sub>(x)</sub> n<sub>x<sub>gj</sub></sub>"
        let kinds: [(name: String, markdown: String)] = [
            ("paragraph", content), ("quote", "> " + content), ("alert", "> [!NOTE]\n> " + content),
            ("item", "- " + content), ("ordered", "1. " + content), ("task", "- [ ] " + content),
            ("summary", "<details open><summary>" + content + "</summary>\n\nInside.\n\n</details>"),
            ("h1", "# " + content), ("h2", "## " + content), ("h3", "### " + content),
            ("footnote", "A note[^n].\n\n[^n]: " + content), ("definition", "Term\n: " + content),
            ("centred", "<p align=\"center\">" + content + "</p>"),
        ]
        let width: CGFloat = 700
        var failures: [String] = []
        var checked = 0
        for spacing in [BodySpacing.compact, .comfortable] {
            let theme = theme(body: nil).withSpacing(spacing)
            for zoom in [CGFloat(1), 2] {
                for kind in kinds {
                    // The parser sets a text kind's fonts: at the zoom, as the window's does.
                    let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(kind.markdown)
                    let converted = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom,
                                                                contentWidth: width, math: Self.noMath).converted
                    let strings = blocks.compactMap { converted[$0.id] }.filter(Self.holdsScript)
                    if strings.isEmpty { failures.append("\(kind.name): no text with a script") }
                    for ns in strings {
                        checked += 1
                        let label = "\(kind.name) \(spacing) @\(zoom)"
                        let view = documentView(text: ns, width: width)
                        let (layoutManager, container) = (view.layoutManager!, view.textContainer!)
                        let height = TableTextBuilder.textHeight(layoutManager: layoutManager, container: container)
                        if height != BlockHeightMeasurer.exactHeight(text: ns, width: width) {
                            failures.append("\(label): drawn \(height), measured otherwise")
                        }
                        for scale in [CGFloat(1), 2] {
                            let outside = try inkOutside(layoutManager, container, height: height, width: width,
                                                         scale: scale)
                            if outside.count > 0 { failures.append("\(label) \(scale)x: \(outside) past the view") }
                        }
                        guard spacing == .compact else { continue }
                        // The control: the same string with print's rule.
                        let storage = NSTextStorage(attributedString: ns)
                        let printed = NSLayoutManager()
                        printed.delegate = TaskBoxLine.printRule(for: ns)
                        let printedContainer = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
                        printedContainer.lineFragmentPadding = 0
                        printed.addTextContainer(printedContainer)
                        storage.addLayoutManager(printed)
                        printed.ensureLayout(for: printedContainer)
                        let printedHeight = TableTextBuilder.textHeight(layoutManager: printed,
                                                                        container: printedContainer)
                        if printedHeight >= height { failures.append("\(label): no room added (\(height))") }
                        for scale in [CGFloat(1), 2] {
                            let outside = try withExtendedLifetime(storage) {
                                try inkOutside(printed, printedContainer, height: printedHeight, width: width,
                                               scale: scale)
                            }
                            if outside.count == 0 { failures.append("\(label) \(scale)x: the control lost no ink") }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(checked, kinds.count * 4, "every kind, both looks, both zooms")
        XCTAssertEqual(failures, [], "\(failures.count) failures in \(checked) texts")
    }

    private static func holdsScript(_ string: NSAttributedString) -> Bool {
        var found = false
        string.enumerateAttribute(.script, in: NSRange(location: 0, length: string.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    /// Ink outside a text `height` tall: what a view that tall clips.
    private struct InkOutside: CustomStringConvertible {
        /// Pixels of ink (alpha over a quarter) above the top and below the bottom.
        var above = 0, below = 0
        /// The strongest of them (0 … 255).
        var alpha = 0

        var count: Int { above + below }
        var description: String { "\(above) px above, \(below) below, alpha up to \(alpha)" }
    }

    /// The ink `layoutManager`'s glyphs, drawn unclipped `scale`× on a
    /// transparent bitmap `width` wide, leave above the text's top or below
    /// `height`.
    private func inkOutside(_ layoutManager: NSLayoutManager, _ container: NSTextContainer, height: CGFloat,
                            width: CGFloat, scale: CGFloat) throws -> InkOutside {
        let margin: CGFloat = 16
        let size = NSSize(width: width, height: height + 2 * margin)
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: Int(width * scale), pixelsHigh: Int(size.height * scale),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
            bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.size = size
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap)).cgContext
        context.setShouldSmoothFonts(false)
        context.translateBy(x: 0, y: size.height)
        context.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        layoutManager.drawGlyphs(forGlyphRange: layoutManager.glyphRange(for: container),
                                 at: NSPoint(x: 0, y: margin))
        NSGraphicsContext.restoreGraphicsState()
        let pixels = try XCTUnwrap(bitmap.bitmapData)
        let top = Int(margin * scale), bottom = Int((margin + height) * scale)
        var outside = InkOutside()
        for y in 0..<bitmap.pixelsHigh where y < top || y >= bottom {
            for x in 0..<bitmap.pixelsWide where pixels[y * bitmap.bytesPerRow + x * 4 + 3] > 64 {
                if y < top { outside.above += 1 } else { outside.below += 1 }
                outside.alpha = max(outside.alpha, Int(pixels[y * bitmap.bytesPerRow + x * 4 + 3]))
            }
        }
        return outside
    }

    /// A heading's copy button and fold chevron sit on the title's first
    /// baseline, read from its fonts (`titleFirstBaseline(of:headerFont:shown:)`).
    /// A superscript whose ink reaches above the title moves that line down
    /// (`TaskBoxLine.scriptInkAbove`); the baseline read follows it, so the
    /// button stays on the line. Control: the fonts alone (the read without
    /// the script's room) are higher than the laid-out line in an H1 and H2.
    func testAHeadingsFirstBaselineFollowsAScriptsRoom() {
        let theme = MarkdownTheme.cached(for: .light)
        var checked = 0
        for scale in [1.0, 2.0] as [CGFloat] {
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            for level in 1...6 {
                let attributed = renderer.renderHeader("x<sup>(Á)</sup> Title", level: level)
                let ns = BlockTextConverter.headingTitle(attributed, level: level, renderer: renderer, math: .none)
                XCTAssertTrue(Self.holdsScript(ns), "H\(level): the title holds its superscript")
                let storage = NSTextStorage(attributedString: ns)
                let layoutManager = NSLayoutManager()
                layoutManager.delegate = TaskBoxLine.rule(for: ns)
                storage.addLayoutManager(layoutManager)
                let container = NSTextContainer(size: NSSize(width: 2000, height: CGFloat.greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                layoutManager.ensureLayout(for: container)
                // The baseline of the line's plain text (a script glyph's own
                // location is moved by its offset).
                let text = layoutManager.glyphIndexForCharacter(at: (ns.string as NSString).range(of: "Title").location)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: text, effectiveRange: nil)
                let laidOut = fragment.minY + layoutManager.location(forGlyphAt: text).y
                let headerFont = renderer.headerAppKitFont(level: level)
                let computed = BlockLayout.Heading.titleFirstBaseline(of: attributed, headerFont: headerFont,
                                                                      shown: { ns })
                XCTAssertEqual(computed, laidOut, accuracy: 0.01, "H\(level) @\(scale)")
                if level <= 2 {
                    XCTAssertGreaterThan(laidOut, BlockLayout.Heading.titleFirstBaseline(of: attributed,
                                                                                         headerFont: headerFont),
                                         "H\(level) @\(scale): the superscript's ink moves the line down")
                }
                checked += 1
            }
        }
        XCTAssertEqual(checked, 12)
    }

    /// The same when the title wraps and its superscript is on a LATER line
    /// (`TitleScriptRoomAttribute`): the first line takes the whole title's
    /// room, so the laid-out first baseline is still the one the copy button,
    /// the fold chevron and the title's inset read. Control: the same string
    /// without the mark lays its first line out higher (its own line holds
    /// no script), by the room the button would be off.
    func testAWrappedHeadingsFirstBaselineFollowsALaterLinesScript() throws {
        let theme = MarkdownTheme.cached(for: .light)
        var checked = 0
        for scale in [1.0, 2.0] as [CGFloat] {
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            for level in 1...6 {
                let attributed = renderer.renderHeader(
                    "A heading long enough to wrap onto its second line, ending in x<sup>(Á)</sup>", level: level)
                let ns = BlockTextConverter.headingTitle(attributed, level: level, renderer: renderer, math: .none)
                let plain = NSMutableAttributedString(attributedString: ns)
                plain.removeAttribute(.titleScriptRoom, range: NSRange(location: 0, length: plain.length))
                func firstLine(_ string: NSAttributedString) -> (baseline: CGFloat, holdsScript: Bool, lines: Int) {
                    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 260 * scale, height: 10))
                    view.configureForSelfSizing()
                    view.textStorage?.setAttributedString(string)
                    let (layoutManager, container) = (view.layoutManager!, view.textContainer!)
                    layoutManager.ensureLayout(for: container)
                    var first = NSRange()
                    let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &first)
                    var lines = 0
                    layoutManager.enumerateLineFragments(
                        forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) { _, _, _, _, _ in
                        lines += 1
                    }
                    let characters = layoutManager.characterRange(forGlyphRange: first, actualGlyphRange: nil)
                    return (fragment.minY + layoutManager.lineBaseline(atGlyph: 0),
                            TaskBoxLine.holdsScript(string, line: characters), lines)
                }
                let marked = firstLine(ns)
                let label = "H\(level) @\(scale)"
                XCTAssertGreaterThan(marked.lines, 1, "\(label): the title wraps")
                XCTAssertFalse(marked.holdsScript, "\(label): the superscript is on a later line")
                let computed = BlockLayout.Heading.titleFirstBaseline(of: attributed,
                                                                      headerFont: renderer.headerAppKitFont(level: level),
                                                                      shown: { ns })
                XCTAssertEqual(marked.baseline, computed, accuracy: 0.01, "\(label): the button's baseline")
                XCTAssertLessThan(firstLine(plain).baseline, computed - 0.5, "\(label): without the mark it is higher")
                checked += 1
            }
        }
        XCTAssertEqual(checked, 12)
    }

    // MARK: - Task boxes keep the plain item's line

    private static let boxes: [Character] = ["☐", "☑"]

    private func theme(body family: String?) -> MarkdownTheme {
        MarkdownTheme.cached(for: .light).resolvingFonts(defaults: DocumentFonts(body: family))
    }

    /// One laid-out line: its fragment's height and its baseline's distance
    /// from the fragment's top, unrounded (a fraction of a point counts).
    private struct LineBox: CustomStringConvertible {
        let height: CGFloat
        let baseline: CGFloat

        func matches(_ other: LineBox) -> Bool {
            abs(height - other.height) < 0.001 && abs(baseline - other.baseline) < 0.001
        }

        var description: String { String(format: "%.2f/%.2f", height, baseline) }
    }

    /// The converter's math engine for strings without formulas (never
    /// called).
    private static let noMath = MathRendering(inlineImage: { _, _, _ in nil }, displayHeight: { _, _, _ in 0 })

    /// `markdown` (one item) as the document shows it: the renderer's string
    /// through the text views' converter (`BlockTextConverter`), in a text
    /// view set up as every document text row is (`configureForSelfSizing`,
    /// the document's layout manager), `width` wide.
    private func documentView(_ markdown: String, theme: MarkdownTheme, fontScale: CGFloat = 1,
                              width: CGFloat = 600) -> NSTextView {
        let attributed = MarkdownRenderer(theme: theme, fontScale: fontScale).render(markdown)
        let text = BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false, theme: theme,
                                                             fontScale: fontScale, math: Self.noMath)
        return documentView(text: text, width: width)
    }

    private func documentView(text: NSAttributedString, width: CGFloat) -> NSTextView {
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        view.configureForSelfSizing()
        view.installDocumentSelectionLayoutManager()
        view.textStorage?.setAttributedString(text)
        view.layoutManager?.ensureLayout(for: view.textContainer!)
        return view
    }

    private func lineBoxes(_ view: NSTextView) -> [LineBox] {
        let layoutManager = view.layoutManager!
        var lines: [LineBox] = []
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
            rect, _, _, glyphs, _ in
            lines.append(LineBox(height: rect.height, baseline: layoutManager.lineBaseline(atGlyph: glyphs.location)))
        }
        return lines
    }

    private func label(_ family: String?) -> String { family ?? "system" }

    /// An unchecked and a checked item's line are exactly as tall as a plain
    /// item's, with the baseline in the same place, as the document lays
    /// them out: with the system font, a serif and a CJK family at 50 % and
    /// at every zoom step, with every other shipped family at 100 %. (Until
    /// 1.17 "☐" fell back to a font with a deeper descender and a leading:
    /// +2.17 pt with the system font; with most other families both boxes
    /// fell back.)
    func testTaskBoxesKeepThePlainItemsLineHeight() throws {
        var cases: [(String?, CGFloat)] = []
        for family in Self.installedShippedFamilies {
            let everyStep = family == nil || family == Self.body || family == "Hiragino Sans"
            cases += (everyStep ? [0.5] + MarkdownZoom.steps : [1]).map { (family, CGFloat($0)) }
        }
        var failures: [String] = []
        for (family, scale) in cases {
            let theme = theme(body: family)
            let plain = lineBoxes(documentView("- plain item", theme: theme, fontScale: scale))
            XCTAssertEqual(plain.count, 1)
            for markdown in ["- [ ] open task", "- [x] done task"] {
                let task = lineBoxes(documentView(markdown, theme: theme, fontScale: scale))
                if task.count != 1 || !task[0].matches(plain[0]) {
                    failures.append("\(label(family)) @\(scale) \(markdown): plain \(plain) task \(task)")
                }
            }
        }
        XCTAssertGreaterThan(cases.count, MarkdownZoom.steps.count, "the system font at least")
        XCTAssertEqual(failures, [], "\(failures.count) failures in \(cases.count) cases")
    }

    /// A box line that also holds code, an emoji or CJK (each raises a
    /// plain item's line by its own font in some families) is exactly as
    /// tall as the plain item with the same text; and the lines a task's text
    /// wraps onto keep a plain item's pitch.
    func testATaskLineWithOtherFontsOrWrappedTextKeepsThePlainItemsLines() throws {
        for family in [nil, Self.body, "Hiragino Sans"] where family.map(DocumentFonts.isInstalled) ?? true {
            let theme = theme(body: family)
            for content in ["with `code` inside", "with an emoji \u{1F680} inside", "with \u{65E5}\u{672C}\u{8A9E} inside"] {
                let plain = lineBoxes(documentView("- " + content, theme: theme))
                for box in ["[ ] ", "[x] "] {
                    let task = lineBoxes(documentView("- " + box + content, theme: theme))
                    XCTAssertEqual(task.count, 1)
                    XCTAssertTrue(task.first?.matches(plain[0]) ?? false,
                                  "\(label(family)) \(box)\(content): plain \(plain) task \(task)")
                }
            }
            let plainLine = lineBoxes(documentView("- plain item", theme: theme))[0]
            for box in ["[ ] ", "[x] "] {
                let task = lineBoxes(documentView("- " + box + String(repeating: "wrapping task words ", count: 14),
                                                  theme: theme, width: 300))
                XCTAssertGreaterThan(task.count, 2, "the task wraps")
                for (index, line) in task.enumerated() {
                    XCTAssertTrue(line.matches(plainLine), "\(label(family)) \(box) line \(index): \(line) vs \(plainLine)")
                }
            }
        }
    }

    /// The rule's other path: a box line that also holds a raised run (as a
    /// footnote mark is) or an attachment (as a formula is) is exactly as
    /// tall as the plain line with the same run, its baseline in the same
    /// place.
    func testABoxLineWithARaisedRunOrAnAttachmentKeepsThePlainLine() {
        let body = NSFont.systemFont(ofSize: 14)
        func line(_ marker: String, _ extra: NSAttributedString) -> NSAttributedString {
            let text = NSMutableAttributedString(string: marker + " task ", attributes: [.font: body])
            if marker != "•" { text.addAttribute(.taskBox, value: true, range: NSRange(location: 0, length: 1)) }
            text.append(extra)
            text.append(NSAttributedString(string: " end\n", attributes: [.font: body]))
            return text
        }
        func laidOut(_ text: NSAttributedString, rule: Bool) -> [LineBox] {
            let storage = NSTextStorage(attributedString: text)
            let layoutManager = NSLayoutManager()
            if rule { layoutManager.delegate = TaskBoxLine.rule }
            let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            var lines: [LineBox] = []
            layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
                rect, _, _, glyphs, _ in
                lines.append(LineBox(height: rect.height, baseline: layoutManager.location(forGlyphAt: glyphs.location).y))
            }
            return lines
        }
        let attachment = NSTextAttachment()
        attachment.image = NSImage(size: NSSize(width: 20, height: 12))
        attachment.bounds = CGRect(x: 0, y: -3, width: 20, height: 12)
        let raised = NSAttributedString(string: "1", attributes: [.font: NSFont.systemFont(ofSize: 10), .baselineOffset: 5])
        for (name, extra) in [("raised", raised), ("attachment", NSAttributedString(attachment: attachment))] {
            let plain = laidOut(line("•", extra), rule: false)
            for box in Self.boxes {
                let task = laidOut(line(String(box), extra), rule: true)
                XCTAssertEqual(task.count, 1, name)
                XCTAssertTrue(task.first?.matches(plain[0]) ?? false, "\(name) \(box): plain \(plain) task \(task)")
            }
            XCTAssertFalse(laidOut(line("☐", extra), rule: false)[0].matches(plain[0]),
                           "\(name): without the rule the box raises the line (the test sees it)")
        }
    }

    /// A formula on a box line (`FittingMathAttachment`) at its natural
    /// size, taller than the text, or scaled down to fit: the line is
    /// exactly as tall as with a plain marker in the box's place (same
    /// indents, so the same fit), its baseline in the same place. And such
    /// lines are cached like any other: 1000 identical formula tasks lay out
    /// a bounded number of probes, not two TextKit stacks per line.
    func testFormulaTaskLinesKeepThePlainLineAndAreCached() {
        let theme = theme(body: nil)
        func converted(_ markdown: String, _ math: MathRendering) -> NSAttributedString {
            let attributed = MarkdownRenderer(theme: theme).render(markdown)
            XCTAssertTrue(BlockTextConverter.containsInlineMath(attributed))
            return BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: true, theme: theme,
                                                             fontScale: 1, math: math)
        }
        /// `task` with every box a plain bullet in its place, untagged.
        func twin(_ task: NSAttributedString) -> NSAttributedString {
            let twin = NSMutableAttributedString(attributedString: task)
            while case let index = (twin.string as NSString).range(of: "☐").location, index != NSNotFound {
                twin.replaceCharacters(in: NSRange(location: index, length: 1), with: "•")
            }
            twin.removeAttribute(.taskBox, range: NSRange(location: 0, length: twin.length))
            return twin
        }
        func formulas(width: CGFloat, height: CGFloat) -> MathRendering {
            MathRendering(inlineImage: { _, _, size in NSImage(size: NSSize(width: size * width, height: size * height)) },
                          displayHeight: { _, _, _ in 0 })
        }
        for (name, math) in [("natural", formulas(width: 2, height: 1)), ("taller", formulas(width: 2, height: 2.4)),
                             ("scaled to fit", formulas(width: 36, height: 1.4))] {
            let task = converted("- [ ] $x^2$ opens a task line", math)
            XCTAssertNotNil(task.attribute(.attachment, at: (task.string as NSString).range(of: "\u{FFFC}").location,
                                           effectiveRange: nil) as? FittingMathAttachment, name)
            let laidOut = lineBoxes(documentView(text: task, width: 400))
            let plain = lineBoxes(documentView(text: twin(task), width: 400))
            XCTAssertEqual(laidOut.count, plain.count, name)
            for (line, expected) in zip(laidOut, plain) {
                XCTAssertTrue(line.matches(expected), "\(name): task \(laidOut) plain \(plain)")
            }
        }
        let math = formulas(width: 2, height: 1)
        let list = converted(String(repeating: "- [ ] $x^2$ opens a task line\n", count: 1000), math)
        let before = TaskBoxLine.probesLaidOutForTesting
        let height = BlockHeightMeasurer.exactHeight(text: list, width: 400)
        XCTAssertLessThanOrEqual(TaskBoxLine.probesLaidOutForTesting - before, 4, "probes for 1000 formula tasks")
        XCTAssertEqual(height, BlockHeightMeasurer.exactHeight(text: twin(list), width: 400))
    }

    /// A line of nothing but a box (no item makes one: its markers put a
    /// space after the box) has no line to compare with: the rule leaves it
    /// as TextKit lays it out, its paragraph end included, whatever font
    /// that end has. On both of the rule's paths: plain text, and a line
    /// with a baseline offset (as a footnote mark has).
    func testALineOfNothingButTheBoxIsLeftAsTextKitLaysItOut() {
        let box = NSFont.systemFont(ofSize: 14)
        let ends: [NSFont?] = [nil, NSFont.systemFont(ofSize: 2), NSFont.systemFont(ofSize: 40)]
        for (end, offset) in ends.flatMap({ end in [(end, nil), (end, 0)] as [(NSFont?, CGFloat?)] }) {
            let text = NSMutableAttributedString(string: "☐", attributes: [.font: box, .taskBox: true])
            if let end { text.append(NSAttributedString(string: "\n", attributes: [.font: end])) }
            if let offset {
                text.addAttribute(.baselineOffset, value: offset, range: NSRange(location: 0, length: text.length))
            }
            func height(rule: Bool) -> CGFloat {
                let storage = NSTextStorage(attributedString: text)
                let layoutManager = NSLayoutManager()
                if rule { layoutManager.delegate = TaskBoxLine.rule }
                let container = NSTextContainer(size: NSSize(width: 600, height: CGFloat.greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                storage.addLayoutManager(layoutManager)
                layoutManager.ensureLayout(for: container)
                return layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
            }
            XCTAssertGreaterThan(height(rule: false), 0)
            XCTAssertEqual(height(rule: true), height(rule: false), "end \(end?.pointSize ?? 0), offset \(offset ?? -1)")
        }
    }

    /// The document path: the parser's task list is measured exactly as tall
    /// as the same list without boxes, the view lays it out at that height
    /// and the row's own measuring stack reports it (constraint 1: the row
    /// is `.exact`).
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
            XCTAssertEqual(tasks, plain, label(family))
            let text = try XCTUnwrap(converted)
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 10))
            view.configureForSelfSizing()
            view.textStorage?.setAttributedString(text)
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            XCTAssertEqual(ceil(view.layoutManager!.usedRect(for: view.textContainer!).height),
                           BlockHeightMeasurer.exactHeight(text: text, width: 500), label(family))
            // A row's own measuring stack, what its `sizeThatFits` reports
            // (`SelfSizingTextView.measuredHeight`).
            let row = NSTextView(frame: NSRect(x: 0, y: 0, width: 500, height: 10))
            row.configureForSelfSizing()
            row.installDocumentSelectionLayoutManager()
            row.textStorage?.setAttributedString(text)
            let (layoutManager, container) = row.addMeasuringStack()
            container.containerSize = NSSize(width: 500, height: CGFloat.greatestFiniteMagnitude)
            layoutManager.ensureLayout(for: container)
            XCTAssertEqual(ceil(layoutManager.usedRect(for: container).height),
                           BlockHeightMeasurer.exactHeight(text: text, width: 500), "\(label(family)): row's measure")
        }
    }

    /// The boxes are TextKit's own, as before 1.17: a box carries its item
    /// line's font and no kern (TextKit picks the font that draws it), and
    /// every glyph of a box line, the box included, sits exactly where TextKit
    /// puts it without the document's layout manager: only the line's height
    /// changes. The text after the box starts on the item's hang, where its
    /// wrapped lines start.
    func testTheTaskBoxesKeepTheirGlyphsAndPlaces() throws {
        for family in [nil, Self.body, "Hiragino Sans"] as [String?] {
            let theme = theme(body: family)
            for box in Self.boxes {
                let markdown = "- [\(box == "☐" ? " " : "x")] " + String(repeating: "wrapping task words ", count: 12)
                let rendered = try NSAttributedString(MarkdownRenderer(theme: theme).render(markdown), including: \.appKit)
                let index = (rendered.string as NSString).range(of: String(box)).location
                XCTAssertNotEqual(index, NSNotFound)
                XCTAssertEqual(rendered.attribute(.font, at: index, effectiveRange: nil) as? NSFont,
                               theme.fonts.appKit(size: 14), "\(label(family)) \(box): the line's own font")
                XCTAssertNil(rendered.attribute(.kern, at: index, effectiveRange: nil), "\(label(family)) \(box)")

                let view = documentView(markdown, theme: theme, width: 360)
                let layoutManager = view.layoutManager!
                let storage = NSTextStorage(attributedString: view.textStorage!)
                let bare = NSLayoutManager()
                let container = NSTextContainer(size: NSSize(width: 360, height: CGFloat.greatestFiniteMagnitude))
                container.lineFragmentPadding = 0
                bare.addTextContainer(container)
                storage.addLayoutManager(bare)
                bare.ensureLayout(for: container)
                var firstLine = NSRange()
                let first = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLine)
                XCTAssertEqual(first.minX, bare.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minX)
                for glyph in firstLine.location..<NSMaxRange(firstLine) {
                    let placed = layoutManager.location(forGlyphAt: glyph), alone = bare.location(forGlyphAt: glyph)
                    XCTAssertEqual(placed.x, alone.x, accuracy: 0.001, "\(label(family)) \(box) glyph \(glyph)")
                    XCTAssertEqual(placed.y, alone.y, accuracy: 0.001, "\(label(family)) \(box) glyph \(glyph)")
                }
                XCTAssertEqual(layoutManager.cgGlyph(at: layoutManager.glyphIndexForCharacter(at: index)),
                               bare.cgGlyph(at: bare.glyphIndexForCharacter(at: index)), "\(label(family)) \(box)")

                let text = view.textStorage!.string as NSString
                let textStart = text.range(of: "wrapping").location
                let secondStart = NSMaxRange(firstLine)
                XCTAssertLessThan(secondStart, layoutManager.numberOfGlyphs, "the item wraps")
                let x1 = first.minX + layoutManager.location(forGlyphAt: layoutManager.glyphIndexForCharacter(at: textStart)).x
                let second = layoutManager.lineFragmentRect(forGlyphAt: secondStart, effectiveRange: nil)
                let x2 = second.minX + layoutManager.location(forGlyphAt: secondStart).x
                XCTAssertEqual(x1, x2, accuracy: 0.01, "\(label(family)) \(box): text on the hang")
            }
        }
    }

    /// The box's ink stays inside its line from 50 % to 300 % with every
    /// shipped family: not clipped at the top, nor at the bottom (a row's
    /// last line ends at its view's bottom edge).
    func testTheTaskBoxInkStaysInsideItsLine() throws {
        var failures: [String] = []
        var checked = 0
        for family in Self.installedShippedFamilies {
            let theme = theme(body: family)
            for scale in [0.5] + MarkdownZoom.steps {
                for box in Self.boxes {
                    let view = documentView("- [\(box == "☐" ? " " : "x")] task", theme: theme, fontScale: scale)
                    let layoutManager = view.layoutManager!, storage = view.textStorage!
                    let index = (storage.string as NSString).range(of: String(box)).location
                    let glyph = layoutManager.glyphIndexForCharacter(at: index)
                    let font = try XCTUnwrap(storage.attribute(.font, at: index, effectiveRange: nil) as? NSFont)
                    var cgGlyph = layoutManager.cgGlyph(at: glyph)
                    var ink = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(font as CTFont, .horizontal, &cgGlyph, &ink, 1)
                    let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let baseline = line.minY + layoutManager.location(forGlyphAt: glyph).y
                    let bottomEdge = min(line.maxY, ceil(layoutManager.usedRect(for: view.textContainer!).height))
                    if baseline - ink.maxY < line.minY - 0.01 || baseline - ink.minY > bottomEdge + 0.01 {
                        failures.append(String(format: "%@ @%.2f %@: ink %.2f…%.2f, line %.2f…%.2f",
                                               label(family), scale, String(box), baseline - ink.maxY,
                                               baseline - ink.minY, line.minY, bottomEdge))
                    }
                    checked += 1
                }
            }
        }
        XCTAssertGreaterThan(checked, 0)
        XCTAssertEqual(failures, [])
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

    /// The renderer tags exactly the box of a task line (an unchecked, a
    /// checked and a nested one) for the line rule, and nothing else: no
    /// plain item, no text.
    func testOnlyTheTaskBoxIsTagged() throws {
        let renderer = MarkdownRenderer(theme: theme(body: nil))
        for (markdown, box) in [("- [ ] open task", "☐"), ("- [x] done task", "☑"), ("- - [ ] nested open task", "☐"),
                                ("- plain item ☐ with a box in its text", nil)] as [(String, String?)] {
            let line = renderer.render(markdown)
            let tagged = line.runs.filter { $0[TaskBoxAttribute.self] == true }
                .map { String(line[$0.range].characters) }
            XCTAssertEqual(tagged, box.map { [$0] } ?? [], markdown)
            let installed = BlockTextConverter.makeNSAttributedString(from: line, hasInlineMath: false,
                                                                      theme: theme(body: nil), fontScale: 1,
                                                                      math: Self.noMath)
            let index = (installed.string as NSString).range(of: box ?? "☐").location
            XCTAssertEqual(installed.attribute(.taskBox, at: index, effectiveRange: nil) as? Bool, box.map { _ in true },
                           "\(markdown): the text views get the tag")
        }
    }

    /// Print / PDF draw a task line exactly as before: the tag is the text
    /// views' alone (SwiftUI `Text` ignores it), so a printed task line is the
    /// same picture with it and without it.
    @MainActor
    func testThePrintedTaskLineIsUntouchedByTheTag() throws {
        for family in [nil, Self.body, "Hiragino Sans"] as [String?] {
            let renderer = MarkdownRenderer(theme: theme(body: family))
            for markdown in ["- [ ] open task", "- [x] done task", "- - [ ] nested open task"] {
                let line = renderer.render(markdown)
                var untagged = line
                untagged[untagged.startIndex..<untagged.endIndex][TaskBoxAttribute.self] = nil
                XCTAssertNotEqual(line, untagged, "\(label(family)) \(markdown): tagged")
                func printed(_ text: AttributedString) throws -> (CGSize, Data) {
                    let image = ImageRenderer(content: Text(text).padding(4).background(Color.white))
                    image.scale = 2
                    let cgImage = try XCTUnwrap(image.cgImage)
                    let data = try XCTUnwrap(cgImage.dataProvider?.data) as Data
                    return (CGSize(width: cgImage.width, height: cgImage.height), data)
                }
                let (taggedSize, taggedPixels) = try printed(line), (plainSize, plainPixels) = try printed(untagged)
                XCTAssertEqual(taggedSize, plainSize, "\(label(family)) \(markdown)")
                XCTAssertEqual(taggedPixels, plainPixels, "\(label(family)) \(markdown)")
            }
        }
    }

    // MARK: - Emphasis in a family without an italic face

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
        // footnote list (whose runs keep their faces since 1.17).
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
