import XCTest
import SwiftUI
import AppKit
import PDFKit

/// v1.15 roadmap items 2 + 3: formulas in quotes, alerts, table cells and
/// headings, typeset as in paragraphs — one string for the view, the
/// measurer, selection, copy and search.
///
/// Expected values come from GitHub's renderer (`gh api markdown -f mode=gfm`,
/// 2026-11-11); the HTML GitHub gave is quoted next to each case. SwiftMath is
/// not compiled into this target, so a recording stub engine stands in: it
/// tells what was typeset, at which size, and draws a box of a known size
/// (`tallSize` for `\frac` / `\sum`, which have limits, else `smallSize`).
///
/// Most tests use only APIs that existed before v1.15 (parse, `measure`,
/// `measureMathRows`, search, copy), so they compile and FAIL on the base —
/// the negative control.
final class MathInTextKindsTests: XCTestCase {

    /// Every formula's ink reading forgotten before and after each test:
    /// the tests here draw made-up pictures under a formula's source (the
    /// stub engine), which the readings are kept by
    /// (`FittingMathAttachment.EmInk`).
    override func setUp() {
        super.setUp()
        FittingMathAttachment.EmInk.forgetAllForTesting()
    }

    override func tearDown() {
        FittingMathAttachment.EmInk.forgetAllForTesting()
        super.tearDown()
    }

    private var theme: MarkdownTheme { MarkdownTheme.cached(for: .light) }

    static let smallSize = NSSize(width: 20, height: 12)
    static let tallSize = NSSize(width: 30, height: 44)
    /// Wider than any column or quote used here: a long matrix.
    static let wideSize = NSSize(width: 900, height: 60)
    /// Wider than a ~370 pt line, but not twice as wide.
    static let longSize = NSSize(width: 500, height: 40)

    /// What the stub engine was asked for.
    final class Recorder {
        var calls: [(latex: String, size: CGFloat, isDark: Bool)] = []
        var latex: [String] { calls.map(\.latex) }
    }

    private func engine(_ recorder: Recorder = Recorder(), typesets: Bool = true) -> MathRendering {
        MathRendering(inlineImage: { latex, theme, size in
            recorder.calls.append((latex, size, theme.isDark))
            guard typesets else { return nil }
            if latex.contains("matrix") { return NSImage(size: Self.wideSize) }
            if latex.contains("long") { return NSImage(size: Self.longSize) }
            let tall = latex.contains("\\frac") || latex.contains("\\sum")
            return NSImage(size: tall ? Self.tallSize : Self.smallSize)
        }, displayHeight: { _, _, _ in 40 })
    }

    private func parse(_ markdown: String, theme: MarkdownTheme? = nil, fontScale: CGFloat = 1) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme ?? self.theme, fontScale: fontScale).parse(markdown)
    }

    /// The app's two-step measurement: off-main without the engine, then the
    /// deferred rows on the main actor with it.
    @MainActor
    private func measure(_ blocks: [MarkdownBlock], math: MathRendering, width: CGFloat = 600,
                         theme: MarkdownTheme? = nil, fontScale: CGFloat = 1) -> MeasuredBlocks {
        let theme = theme ?? self.theme
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                              contentWidth: width, math: nil)
        return BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks, theme: theme,
                                                   fontScale: fontScale, contentWidth: width, math: math)
    }

    private func attachments(in string: NSAttributedString) -> Int {
        var count = 0
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if value != nil { count += 1 }
        }
        return count
    }

    // MARK: - Quotes and alerts

    /// GitHub: `<blockquote><p>Quote with <math-renderer class="js-inline-math">$x^2$</math-renderer> inline.</p>`
    @MainActor
    func testQuoteInlineFormulaIsTypesetAndCopiesAsItsSource() {
        let recorder = Recorder()
        let blocks = parse("> Quote with $x^2$ inline.")
        let measured = measure(blocks, math: engine(recorder))
        let shown = measured.converted[blocks[0].id]
        XCTAssertEqual(shown?.string, "Quote with \u{FFFC} inline.")
        XCTAssertEqual(recorder.latex, ["x^2"])
        XCTAssertEqual(recorder.calls.first?.size, 14, "body size")
        // Copy: the formula is its source, `$` delimiters included — as a paragraph copies.
        XCTAssertEqual(DocumentCopyBuilder.build([.text(shown ?? NSAttributedString())]).plain,
                       "Quote with $x^2$ inline.")
    }

    /// GitHub: `<blockquote><p><math-renderer class="js-display-math">$$\n\frac{a}{b}\n$$</math-renderer></p>`
    /// and `$$a+b$$` alone in a quote paragraph is display math too.
    @MainActor
    func testQuoteDisplayFormulaIsItsOwnCentredLine() {
        let recorder = Recorder()
        let blocks = parse("""
        > Before
        >
        > $$
        > \\frac{a}{b}
        > $$
        >
        > $$a+b$$
        """)
        let measured = measure(blocks, math: engine(recorder))
        let shown = measured.converted[blocks[0].id] ?? NSAttributedString()
        XCTAssertEqual(shown.string, "Before\n \n\u{FFFC}\n \n\u{FFFC}")
        XCTAssertEqual(recorder.latex, ["\\frac{a}{b}", "a+b"])
        XCTAssertEqual(recorder.calls.map(\.size), [20, 20], "display size, as a $$ block")
        let formula = (shown.string as NSString).range(of: "\u{FFFC}")
        let style = shown.attribute(.paragraphStyle, at: formula.location, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.alignment, .center)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(shown)]).plain,
                       "Before\n\n$$\n\\frac{a}{b}\n$$\n\n$$\na+b\n$$")
    }

    /// A `$$` line written one to three spaces in is still a display formula
    /// wherever a paragraph's leading white space is dropped (1.17, T5k:
    /// `MarkdownRenderer.paragraphLine`): a top-level paragraph, under a list
    /// item, in a quote and an alert, under an item in a quote (in the
    /// item's column, `displayMathLine(_:under:)`), and in a note's
    /// continuation — at the note's own four columns and one to three past
    /// them. The formula's source is untouched: the block's or the line's
    /// LaTeX is `x^2 + 1`, and a copy of the row writes it between `$$`.
    @MainActor
    func testADisplayFormulaWrittenWithLeadingSpacesStaysOne() {
        let formula = "$$x^2 + 1$$"
        /// Every display formula of the document: its LaTeX, the copy of its
        /// row (nil for a `$$` block, which is its own row) and its line's indent.
        func formulas(_ markdown: String) -> [(latex: String, copy: String?, indent: CGFloat)] {
            let blocks = parse(markdown)
            let measured = measure(blocks, math: engine())
            var found: [(latex: String, copy: String?, indent: CGFloat)] = []
            for block in blocks {
                if case .mathBlock(let latex) = block.content {
                    found.append((latex, nil, 0))
                    continue
                }
                guard let shown = measured.converted[block.id] else { continue }
                shown.enumerateAttribute(.qmdDisplayMathSource, in: NSRange(location: 0, length: shown.length)) {
                    value, range, _ in
                    guard let latex = value as? String else { return }
                    let style = shown.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                        as? NSParagraphStyle
                    found.append((latex, DocumentCopyBuilder.build([.text(shown)]).plain, style?.headIndent ?? 0))
                }
            }
            return found
        }
        var checked = 0
        for pad in ["", " ", "  ", "   "] {
            let cases: [(String, String)] = [
                ("paragraph", "Intro.\n\n\(pad)\(formula)\n\nAfter.\n"),
                ("under an item", "- item\n\n  \(pad)\(formula)\n"),
                ("quote", "> Intro.\n>\n> \(pad)\(formula)\n"),
                ("alert", "> [!NOTE]\n> Intro.\n>\n> \(pad)\(formula)\n"),
                ("under an item in a quote", "> - item\n>\n>   \(pad)\(formula)\n"),
                ("note", "T[^1]\n\n[^1]: Intro.\n\n    \(pad)\(formula)\n"),
            ]
            for (kind, markdown) in cases {
                let label = "\(kind), \(pad.count) spaces in"
                let shown = formulas(markdown)
                XCTAssertEqual(shown.map(\.latex), ["x^2 + 1"], "\(label): one display formula")
                if let copy = shown.first?.copy {
                    XCTAssertTrue(copy.contains("$$\nx^2 + 1\n$$"), "\(label): copied as its source: \(copy)")
                }
                if kind == "under an item in a quote" {
                    XCTAssertGreaterThan(shown.first?.indent ?? 0, 8, "\(label): in the item's column")
                }
                checked += 1
            }
        }
        XCTAssertEqual(checked, 24)
    }

    /// Prices, an escaped `$` and a code span's stay text in a quote, as on
    /// GitHub. (A `$$` block that shares its paragraph with text was text
    /// too until the 1.17 review, GitHub's reading; a quote draws what the
    /// page draws since, a display formula: the two blocks at the end, and
    /// `testADisplayFormulaInAQuoteIsThePages`.)
    @MainActor
    func testDollarsThatAreNoFormulaStayTextInAQuote() {
        let recorder = Recorder()
        let cases: [(String, String)] = [
            ("> price $5 and $10", "price $5 and $10"),
            ("> cost \\$y\\$ here", "cost $y$ here"),
            ("> code `$x$` span", "code $x$ span"),
        ]
        for (markdown, expected) in cases {
            let blocks = parse(markdown)
            let shown = measure(blocks, math: engine(recorder)).converted[blocks[0].id]
            XCTAssertEqual(shown?.string, expected, markdown)
            XCTAssertEqual(attachments(in: shown ?? NSAttributedString()), 0, markdown)
        }
        XCTAssertEqual(recorder.latex, [], "nothing was typeset")
        // A `$$` block after a line of text and a `$$` block before one were
        // text here until the 1.17 review (GitHub's one paragraph); a quote
        // draws what the page draws since: the text, then a display formula
        // (`testADisplayFormulaInAQuoteIsThePages`).
        let blocks: [(String, String, String)] = [
            ("> Text line\n> $$\n> \\sum_{i=1}^n i\n> $$", "Text line\n\u{FFFC}", "\\sum_{i=1}^n i"),
            ("> $$\n> x\n> $$\n> after", "\u{FFFC}\nafter", "x"),
        ]
        for (markdown, expected, latex) in blocks {
            let display = Recorder()
            let parsed = parse(markdown)
            XCTAssertEqual(parsed.count, 1, markdown)
            XCTAssertEqual(measure(parsed, math: engine(display)).converted[parsed[0].id]?.string, expected, markdown)
            XCTAssertEqual(display.latex, [latex], markdown)
            XCTAssertEqual(display.calls.map(\.size), [20], "\(markdown): typeset as a display formula")
        }
    }

    /// GitHub: `<p>code <code>$x$</code> span and <math-renderer class="js-inline-math">$y$</math-renderer></p>`
    /// — the same in a quote. A code span's `$` was typeset as a formula in
    /// paragraphs before v1.15 (the segmenter read the rendered text).
    @MainActor
    func testCodeSpanDollarsAreNoFormulaInParagraphsAndQuotes() {
        let recorder = Recorder()
        let blocks = parse("code `$x$` span and $y$\n\n> quote `$x$` and $y$")
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(measured.converted[blocks[0].id]?.string, "code $x$ span and \u{FFFC}")
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "quote $x$ and \u{FFFC}")
        XCTAssertEqual(recorder.latex, ["y", "y"])
    }

    /// Inline math typeset, and the `$$` lines after the text a display
    /// formula, as the page draws them (1.17 review; GitHub: `<p>Alert
    /// <math-renderer class="js-inline-math">$\alpha$</math-renderer>
    /// and<br>$$<br>\sum…$$</p>`, the `$$` lines text, as here until then).
    @MainActor
    func testAlertBodyTypesetsItsFormulas() {
        let recorder = Recorder()
        let blocks = parse("""
        > [!NOTE]
        > Alert $\\alpha$ and
        > $$
        > \\sum_{i=1}^n i
        > $$
        >
        > $$\\frac{1}{2}$$
        """)
        guard case .alert = blocks[0].content else { return XCTFail("not an alert") }
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(measured.converted[blocks[0].id]?.string, "Alert \u{FFFC} and\n\u{FFFC}\n \n\u{FFFC}")
        XCTAssertEqual(recorder.latex, ["\\alpha", "\\sum_{i=1}^n i", "\\frac{1}{2}"])
    }

    /// A `$` closing a paragraph must not pair with one opening the next.
    @MainActor
    func testQuoteFormulaNeverSpansTwoParagraphs() {
        let recorder = Recorder()
        let blocks = parse("> a $b\n>\n> c$ d and $e$")
        let shown = measure(blocks, math: engine(recorder)).converted[blocks[0].id]
        XCTAssertEqual(shown?.string, "a $b\n \nc$ d and \u{FFFC}")
        XCTAssertEqual(recorder.latex, ["e"])
    }

    /// The quote row is `.exact`: its height is the converted string laid
    /// out at the body width, the tall formula included.
    @MainActor
    func testQuoteHeightIncludesTheFormula() {
        let blocks = parse("> $$\\sum_{i=1}^n i$$")
        let measured = measure(blocks, math: engine())
        let shown = measured.converted[blocks[0].id] ?? NSAttributedString()
        let width = BlockLayout.Quote.bodyWidth(contentWidth: 600, level: 1)
        XCTAssertEqual(measured.table.kinds, [.exact])
        XCTAssertEqual(measured.table.heights[0],
                       BlockHeightMeasurer.textInk(text: shown, width: width).height
                        + 2 * BlockLayout.Quote.verticalPadding, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(BlockHeightMeasurer.exactHeight(text: shown, width: width), Self.tallSize.height)
    }

    // MARK: - Headings

    /// GitHub: `<h1>Heading <math-renderer class="js-inline-math">$x^2$</math-renderer> here</h1>`,
    /// Setext too. Formulas at the heading's size.
    @MainActor
    func testHeadingFormulasAreTypesetAtTheHeadingSize() {
        let recorder = Recorder()
        let blocks = parse("""
        # Heading $x^2$ here

        Setext $\\alpha$ title
        ===

        ### Price $5 and $10
        """)
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(measured.converted[blocks[0].id]?.string, "Heading \u{FFFC} here")
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "Setext \u{FFFC} title")
        XCTAssertEqual(measured.converted[blocks[2].id]?.string, "Price $5 and $10")
        XCTAssertEqual(recorder.calls.map(\.latex), ["x^2", "\\alpha"])
        XCTAssertEqual(recorder.calls.map(\.size), [32, 32], "the H1 size")
    }

    /// Ids are GitHub's (`gh api markdown -f mode=markdown`):
    /// `id="user-content-heading-x2-here"`, `fracab-sum`, `ab-and--end`,
    /// `mixed-alpha_1-bold-end`, `price-5-and-10` — taken from the formula's
    /// SOURCE, which the Contents sidebar shows too.
    func testHeadingIdsAndContentsReadTheFormulaSource() {
        let blocks = parse("""
        # Heading $x^2$ here

        ## $\\frac{a}{b}$ sum

        #### $a\\,b$ and \\% end

        #### Mixed $\\alpha_1$ **bold** end

        ### Price $5 and $10
        """)
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        XCTAssertEqual(HeadingAnchors.ids(for: headings.map(\.text)),
                       ["heading-x2-here", "fracab-sum", "ab-and--end", "mixed-alpha_1-bold-end", "price-5-and-10"])
        let contents = ToCEntry.entries(of: blocks).map { $0.shownTitle(renderer: renderer) }
        XCTAssertEqual(contents.first, "Heading $x^2$ here", "the sidebar lists the source")
    }

    // MARK: - Tables

    /// GitHub: `<td><math-renderer class="js-inline-math">$a | b$</math-renderer></td>` for `$a \| b$`
    /// (the escaped pipe stays in the cell), and `$|x|$` SPLITS the cell
    /// (`<td>$</td>`, the rest beyond the column count dropped).
    @MainActor
    func testTableCellFormulasFollowGitHubsPipes() {
        let recorder = Recorder()
        let blocks = parse("""
        | A | B |
        |---|---|
        | $a \\| b$ | $|x|$ |
        | $\\frac{1}{2}$ | price $5 and $10 |
        | `$x$` | \\$y\\$ |
        """)
        let measured = measure(blocks, math: engine(recorder))
        let table = measured.tables[blocks[0].id]
        XCTAssertEqual(table?.string.string, "A\nB\n\u{FFFC}\n$\n\u{FFFC}\nprice $5 and $10\n$x$\n$y$\n")
        XCTAssertEqual(recorder.latex, ["a | b", "\\frac{1}{2}"])
        XCTAssertEqual(recorder.calls.first?.size, 14)
    }

    /// The table row is `.exact` and built on the main actor once it has a
    /// formula: measured height == the height the table takes laid out in a
    /// text view configured as `TableTextView` — and its drawn bottom — with a
    /// TALL formula (limits) making its band taller than a text line.
    @MainActor
    func testTableWithTallFormulaMeasuredHeightEqualsDrawnHeight() {
        let markdown = """
        | Name | Value |
        |---|---|
        | half | $\\frac{1}{2}$ |
        | sum | $\\sum_{i=1}^{n} i$ |
        | plain | text |
        """
        for scale in [CGFloat(1), 1.5] {
            let blocks = parse(markdown, fontScale: scale)
            for width in [CGFloat(300), 700] {
                let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: scale,
                                                      contentWidth: width, math: nil)
                XCTAssertEqual(raw.mathPendingRows, [0], "a table with formulas is built on main")
                XCTAssertNil(raw.tables[blocks[0].id])
                let measured = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks,
                                                                   theme: theme, fontScale: scale,
                                                                   contentWidth: width, math: engine())
                guard let table = measured.tables[blocks[0].id] else { return XCTFail("no table") }
                XCTAssertEqual(measured.table.kinds, [.exact])
                let row = measured.table.heights[0] - 2 * BlockLayout.Document.tableOuterVerticalPadding

                let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
                textView.configureForSelfSizing()
                textView.installDocumentSelectionLayoutManager()
                textView.textStorage?.setAttributedString(table.string)
                textView.layoutManager?.ensureLayout(for: textView.textContainer!)
                let live = TableTextBuilder.tableHeight(layoutManager: textView.layoutManager!,
                                                        container: textView.textContainer!)
                let tag = "@\(Int(width)) ×\(scale)"
                XCTAssertEqual(row, live, tag)
                let last = textView.tableCellBounds(band: table.layout.bandCount - 1, column: 0, layout: table.layout)
                XCTAssertEqual(live, ceil(last?.maxY ?? 0), tag)
                // The sum's band holds the 44 pt formula plus the cell padding.
                let sumBand = textView.tableCellBounds(band: 2, column: 1, layout: table.layout)
                XCTAssertGreaterThanOrEqual(sumBand?.height ?? 0,
                                            Self.tallSize.height + 2 * BlockLayout.Table.cellVerticalPadding, tag)
            }
        }
    }

    /// Whole-table and cross-cell copy: a formula is its source (`$…$`), as
    /// in a paragraph; the drawn string holds its attachment.
    @MainActor
    func testTableCopyWritesFormulaSources() {
        let blocks = parse("""
        | A | B |
        |---|---|
        | $\\frac{1}{2}$ | x $y$ z |
        """)
        guard let table = measure(blocks, math: engine()).tables[blocks[0].id] else { return XCTFail("no table") }
        XCTAssertEqual(attachments(in: table.string), 2)
        let whole = SelectionRows.tablePiece(table, covered: NSRange(location: 0, length: table.string.length))
        XCTAssertEqual(whole.map { DocumentCopyBuilder.build([$0]).plain }, "A\tB\n$\\frac{1}{2}$\tx $y$ z")
        let cells = table.layout.cellRanges
        let across = NSRange(location: cells[1][0].location, length: NSMaxRange(cells[1][1]) - cells[1][0].location)
        XCTAssertEqual(SelectionRows.tablePiece(table, covered: across).map { DocumentCopyBuilder.build([$0]).plain },
                       "$\\frac{1}{2}$\tx $y$ z")
        let inOne = NSRange(location: cells[1][1].location, length: cells[1][1].length)
        XCTAssertEqual(SelectionRows.tablePiece(table, covered: inOne).map { DocumentCopyBuilder.build([$0]).plain },
                       "x $y$ z")
    }

    // MARK: - Search

    /// The paragraphs' rule everywhere (constraints.md "Search counts what
    /// the views SHOW"): a typeset formula is one attachment character — its
    /// LaTeX is neither counted nor highlighted; the text around it is. The
    /// count is the same on the measured strings and on search's own
    /// fallback construction.
    @MainActor
    func testSearchCountsWhatTheViewsShowAroundFormulas() {
        let blocks = parse("""
        > quote $x^2$ word

        > [!TIP]
        > alert $x^2$ word

        # heading $x^2$ word

        | a |
        |---|
        | cell $x^2$ word |
        """)
        let measured = measure(blocks, math: engine())
        for term in ["x^2", "word", "$"] {
            let onMeasured = DocumentSearch.computeMatches(in: blocks, term: term, converted: measured.converted,
                                                           tables: measured.tables, theme: theme)
            let fallback = DocumentSearch.computeMatches(in: blocks, term: term)
            XCTAssertEqual(onMeasured.matchBlockIds, fallback.matchBlockIds, term)
            XCTAssertEqual(onMeasured.matchBlockIds.count, term == "word" ? 4 : 0, term)
        }
    }

    // MARK: - Fallback, zoom, theme

    /// A formula the engine cannot typeset shows its source (1.14.3): inline
    /// as the italic literal, as in a paragraph; a display formula as its
    /// LaTeX in the code font, as a `$$` block becomes a ```latex block.
    @MainActor
    func testUntypesettableFormulasShowTheirSource() {
        let blocks = parse("> inline $\\not\\le$ here\n>\n> $$\\not\\le$$\n\n# H $\\not\\le$\n\n| a |\n|---|\n| $\\not\\le$ |")
        let measured = measure(blocks, math: engine(typesets: false))
        let quote = measured.converted[blocks[0].id] ?? NSAttributedString()
        XCTAssertEqual(quote.string, "inline \\not\\le here\n \n\\not\\le")
        let display = (quote.string as NSString).range(of: "\\not\\le", options: .backwards)
        let font = quote.attribute(.font, at: display.location, effectiveRange: nil) as? NSFont
        XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.monoSpace) ?? false, "code font")
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "H \\not\\le")
        XCTAssertEqual(measured.tables[blocks[2].id]?.string.string, "a\n\\not\\le\n")
    }

    /// Zoom scales the formulas with the text; a dark theme reaches the
    /// engine (it draws in the theme's text colour).
    @MainActor
    func testZoomAndThemeReachTheEngine() {
        let recorder = Recorder()
        let dark = MarkdownTheme.cached(for: .dark)
        let markdown = "> q $a$\n\n## h $b$\n\n| c |\n|---|\n| $d$ |"
        let blocks = parse(markdown, theme: dark, fontScale: 1.5)
        _ = measure(blocks, math: engine(recorder), theme: dark, fontScale: 1.5)
        XCTAssertEqual(recorder.calls.map(\.latex), ["a", "b", "d"])
        XCTAssertEqual(recorder.calls.map(\.size), [21, 39, 21], "14 × 1.5, H2 26 × 1.5, 14 × 1.5")
        XCTAssertEqual(recorder.calls.map(\.isDark), [true, true, true])
    }

    // MARK: - Review fixes (2026-11-11)

    /// The one segmenter (v1.15, the owner's rule set): the OPENING side as
    /// in 1.14.4 (any unescaped `$` may open), the CLOSING side as GitHub
    /// (the next `$`; a letter, digit or `_` right after it in the source
    /// means no formula). GitHub's output from `gh api markdown -f mode=gfm`
    /// (scratch gh/case6-13.html).
    ///
    /// TEXT (GitHub agrees): `<p>u1 US$5 and US$6</p>`, `<p>u2 cost:$5, tax:$2</p>`,
    /// `<p>u3 "$FOO" "$BAR"</p>`, `<p>u4 '$1' '$2'</p>`, `<p>u5 echo "$a" "$b"</p>`,
    /// `<p>u6 :$PATH:$HOME:</p>`, `<p>u7 =$A$1</p>`, `<p>u8 ($5)($6)</p>`,
    /// `<p>u9 $5/$6</p>`, `<p>u10 $5–$6</p>`, `<p>u11 |$5|$6|</p>`,
    /// `<p>u12 a$b$c</p>`, `<p>u13 Prices: $5; $6.</p>`,
    /// `<p>u14 PS1="$USER@$HOST"</p>`, `<p>u16 $1 $2 $3</p>`,
    /// `<p>u17 price is $5.</p>`, `<p>p1 $HOME/$USER end</p>`, `<p>p2 $5-$10 end</p>`,
    /// `<p>m9 a $x$s and $n$th</p>`, `<p>t1 $a$b c$ end</p>`, `<p>n8 $$a$</p>`.
    /// `${VAR} and $(cmd) $(cmd2)` is text here; GitHub typesets
    /// `<M>${VAR} and $</M>` — its own false positive, not followed.
    ///
    /// MATH as in 1.14.4, TEXT on GitHub (its opener must follow white space
    /// or `(`; the owner keeps 1.14.4's opener): `<p>m1 中文$x$中文</p>`,
    /// `<p>m2 —$x$</p>`, `<p>m3 :$x$</p>`, `<p>m4 =$x$</p>`, `<p>m5 "$x$"</p>`,
    /// `<p>m6 '$x$'</p>`, `<p>m7 [$x$]</p>`, `<p>m8 |$x$|</p>`, NBSP / U+3000
    /// before the `$`.
    ///
    /// MATH (GitHub agrees): `<M>$a$</M>é`, `(<M>$a$</M>)`, `<M>$a$</M>.`,
    /// `<M>$5$</M>`, `<M>$1.5$</M>`, `text <M>$$x$$</M> more`,
    /// `$a <M>$b$</M>`, `$HOME/$USER and <M>$x$</M>`.
    func testSegmenterKeeps1144OpenersAndGitHubsClosers() {
        func formulas(_ text: String) -> [String] {
            InlineMathSegmenter.split(text).compactMap { if case .math(let latex) = $0 { return latex } else { return nil } }
        }
        let text = ["$HOME/$USER", "$5-$10", "$5 and $10", "US$5 and US$6", "cost:$5, tax:$2",
                    "\"$FOO\" \"$BAR\"", "'$1' '$2'", "echo \"$a\" \"$b\"", ":$PATH:$HOME:", "=$A$1",
                    "($5)($6)", "$5/$6", "$5–$6", "|$5|$6|", "a$b$c", "Prices: $5; $6.", "PS1=\"$USER@$HOST\"",
                    "${VAR}", "$(cmd) $(cmd2)", "${VAR} and $(cmd) $(cmd2)", "$1 $2 $3", "price is $5.",
                    "$a$1 end", "$a$_ end", "$a$b c$ end", "a $x$s and $n$th", "$ a$ end",
                    "$a $ end", "$$a$ end", "$$ x $$ mid", "$x\ny$ end", "$$x$$1 end",
                    "x $$a$b$$ y", "$$$x$$$", "and $$$x$$$ end"]
        for case_ in text { XCTAssertEqual(formulas(case_), [], case_) }
        let math: [(String, [String])] = [
            // 1.14.4's openers.
            ("中文$x$中文", ["x"]), ("—$x$", ["x"]), (":$x$", ["x"]), ("=$x$", ["x"]), ("\"$x$\"", ["x"]),
            ("'$x$'", ["x"]), ("[$x$]", ["x"]), ("|$x$|", ["x"]), ("a\u{00A0}$x$", ["x"]),
            ("a\u{3000}$x$", ["x"]), ("x$a$ end", ["a"]), ("é$a$ end", ["a"]),
            // GitHub and 1.14.4 agree.
            ("$a$é end", ["a"]), ("($a$) end", ["a"]), ("$a$. end", ["a"]), ("$a$, end", ["a"]),
            ("$a$) end", ["a"]), ("$a$-b end", ["a"]), ("$a$'s end", ["a"]), ("$a$$ end", ["a"]),
            ("$a$$b$ end", ["a", "b"]), ("$a $b$ end", ["b"]), ("$HOME/$USER and $x$ end", ["x"]),
            ("$5-$10 and $y$", ["y"]), ("$5 or $x$ end", ["x"]), ("$5$ end", ["5"]), ("$1.5$ end", ["1.5"]),
            ("text $$x$$ more", ["x"]), ("$$x$$ more", ["x"]), ("tab\t$a$ end", ["a"]),
        ]
        for (case_, expected) in math { XCTAssertEqual(formulas(case_), expected, case_) }
        // Scientific notation glued to words (the owner's call): a formula
        // that can only be LaTeX closes before a letter or digit — 1.14.4
        // typeset these; GitHub shows them as text (case17.html). Shell and
        // Makefile variables stay text.
        let scientific: [(String, [String])] = [
            ("H$_2$O", ["_2"]), ("CO$_2$", ["_2"]), ("x$^2$y", ["^2"]), ("10$^{-3}$m", ["^{-3}"]),
            ("2$\\times$3", ["\\times"]), ("$\\alpha$1", ["\\alpha"]), ("$\\alpha$x", ["\\alpha"]),
            ("echo $_ and $x", []), ("$^ $@", []), ("$_FOO$BAR", []), ("$^FOO$BAR", []), ("$_$x", []),
            ("$_{a}b$c", []), ("$\\$x", []), ("$5$th", []),
        ]
        for (case_, expected) in scientific { XCTAssertEqual(formulas(case_), expected, case_) }
        // The same through the renderer (run boundaries from real rendering):
        // plain text renders as ONE run, so nothing above changes.
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        func rendered(_ text: String) -> [String] {
            InlineMathSegmenter.pieces(of: renderer.renderInline(text)).compactMap {
                if case .math(let latex) = $0.segment { return latex } else { return nil }
            }
        }
        for case_ in text where !case_.contains("\\") && !case_.contains("\n") {
            XCTAssertEqual(rendered(case_), [], "rendered: " + case_)
        }
        for (case_, expected) in math { XCTAssertEqual(rendered(case_), expected, "rendered: " + case_) }
        // The "needs the engine" test is the segmenter's own answer.
        XCTAssertFalse(BlockTextConverter.containsInlineMath("$5 and $10"))
        XCTAssertFalse(BlockTextConverter.containsInlineMath("$HOME/$USER"))
        XCTAssertTrue(BlockTextConverter.containsInlineMath("a $x$ b"))
    }

    /// Markup after a closer is no letter (formulas are found on the
    /// source, where the markup still is): GitHub
    /// (`gh api`, case12) `<M>$x$</M><strong>bold</strong>`,
    /// `<M>$x$</M><a href="https://e.com">l</a>`, `<M>$x$</M><sup>2</sup>`,
    /// `<M>$x$</M><code>c</code>` — all formulas (and in 1.14.4). A formula
    /// never spans a link's edge: `<a>$a</a> b$`, `$q <a>b$</a>` are text.
    /// Emphasis around a formula: GitHub `<strong><M>$b$</M></strong>`,
    /// `<strong><M>$d$</M></strong>` (math), `<em>$a$</em>`, `<em>$c$</em>`
    /// (TEXT: GitHub's opener rule sees the `*`/`_`); QuickMD keeps all four
    /// as formulas (1.14.4's opener).
    @MainActor
    func testMarkupBoundariesAndLinkEdges() {
        let recorder = Recorder()
        let blocks = parse("""
        $x$**bold** $y$[l](https://e.com) $z$<sup>2</sup> $w$`c`

        [$a](https://e.com) b$ and $q [b$](https://e.com)

        *$e$* and **$f$** and _$g$_ and __$h$__ and [$i$](https://e.com)
        """)
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(recorder.latex, ["x", "y", "z", "w", "e", "f", "g", "h", "i"])
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "$a b$ and $q b$")
    }

    /// Prices and shell variables in a cell, quote, alert or heading are no
    /// formula on GitHub (`<td>$HOME/$USER</td><td>$5-$10</td>`,
    /// `<h1>Env $HOME/$USER and $5-$10</h1>`,
    /// `<blockquote><p>Path $HOME/$USER costs $5-$10</p>`): shown as text,
    /// and their rows are measured — tables built — off the main actor,
    /// exactly as in 1.14.4.
    @MainActor
    func testPricesAndShellVariablesAreTextAndNotDeferred() {
        let recorder = Recorder()
        let blocks = parse("""
        | A | B |
        |---|---|
        | $HOME/$USER | $5-$10 |
        | $5 and $10 | $a$1 |

        # Env $HOME/$USER and $5-$10

        > Path $HOME/$USER costs $5-$10

        > [!TIP]
        > $5 and $10
        """)
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600, math: nil)
        XCTAssertEqual(raw.mathPendingRows, [], "nothing to typeset, nothing deferred")
        XCTAssertEqual(raw.tables[blocks[0].id]?.string.string, "A\nB\n$HOME/$USER\n$5-$10\n$5 and $10\n$a$1\n")
        XCTAssertEqual(raw.converted[blocks[1].id]?.string, "Env $HOME/$USER and $5-$10")
        XCTAssertEqual(raw.converted[blocks[2].id]?.string, "Path $HOME/$USER costs $5-$10")
        XCTAssertEqual(raw.converted[blocks[3].id]?.string, "$5 and $10")
        _ = measure(blocks, math: engine(recorder))
        XCTAssertEqual(recorder.latex, [])
        // Paragraphs follow the same rule (they shared the defect before).
        let paragraph = parse("Set $HOME/$USER, pay $5-$10.")
        XCTAssertEqual(BlockHeightMeasurer.measure(blocks: paragraph, theme: theme, fontScale: 1,
                                                   contentWidth: 600, math: nil).mathPendingRows, [])
    }

    /// `$$…$$` that shares its LINE with text is an INLINE formula on
    /// GitHub, in every kind: `<p>para <M>$$v$$</M> inline</p>`,
    /// `<blockquote><p>Text <M>$$x$$</M> more</p>`, `<td><M>$$z$$</M></td>`,
    /// `<td>in <M>$$w$$</M> cell</td>`. It copies back with `$$`. A quote's
    /// `$$y$$` line before a line of text is a display formula, as the page
    /// draws it (1.17 review; GitHub: `<blockquote><p><M>$$y$$</M><br>after`,
    /// inline, as here until then).
    @MainActor
    func testInTextDoubleDollarIsInlineMathEverywhere() {
        let recorder = Recorder()
        let blocks = parse("""
        para $$v$$ inline

        > Text $$x$$ more

        > $$y$$
        > after

        > $$p$$ $$q$$

        $$r$$ $$s$$

        | A | B |
        |---|---|
        | $$z$$ | in $$w$$ cell |
        """)
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(measured.converted[blocks[0].id]?.string, "para \u{FFFC} inline")
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "Text \u{FFFC} more")
        XCTAssertEqual(measured.converted[blocks[2].id]?.string, "\u{FFFC}\nafter")
        // Two `$$…$$` on one line are two INLINE formulas in a quote, as the
        // page draws the same line (`mathOpening`: `.text`; rev-h5).
        XCTAssertEqual(measured.converted[blocks[3].id]?.string, "\u{FFFC} \u{FFFC}")
        XCTAssertEqual(measured.converted[blocks[4].id]?.string, "\u{FFFC} \u{FFFC}")
        XCTAssertEqual(measured.tables[blocks[5].id]?.string.string, "A\nB\n\u{FFFC}\nin \u{FFFC} cell\n")
        XCTAssertEqual(recorder.latex, ["v", "x", "y", "p", "q", "r", "s", "z", "w"])
        XCTAssertEqual(recorder.calls.map(\.size), [14, 14, 20, 14, 14, 14, 14, 14, 14],
                       "inline size; the quote's display one")
        XCTAssertEqual(DocumentCopyBuilder.build([.text(measured.converted[blocks[1].id]!)]).plain, "Text $$x$$ more")
    }

    /// A display formula in a quote keeps the quote's paragraph break
    /// (D59, `Spacing.quoteParagraphBreak`) from its text as paragraph
    /// spacing of its own line, so the measured height includes it; a blank
    /// line beside it takes no height (its share comes off the formula's
    /// air). Until 1.17 the `$$` block's 8 pt, at every zoom, on top of the
    /// blank lines' breaks.
    @MainActor
    func testQuoteDisplayFormulaHasTheParagraphBreaksAir() {
        let blocks = parse("> above\n>\n> $$\\sum_{i=1}^n i$$\n>\n> below")
        let shown = measure(blocks, math: engine()).converted[blocks[0].id] ?? NSAttributedString()
        let at = (shown.string as NSString).range(of: "\u{FFFC}").location
        let style = shown.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
        let air = BlockLayout.Spacing.quoteParagraphBreak(fontScale: 1) - BlockLayout.QuotedHeading.collapsedLine
        XCTAssertEqual(style?.paragraphSpacingBefore, air)
        XCTAssertEqual(style?.paragraphSpacing, air)
        let width = BlockLayout.Quote.bodyWidth(contentWidth: 600, level: 1)
        let tight = NSMutableAttributedString(attributedString: shown)
        let plain = NSMutableParagraphStyle()
        plain.alignment = .center
        tight.addAttribute(.paragraphStyle, value: plain, range: NSRange(location: at, length: 1))
        XCTAssertEqual(BlockHeightMeasurer.exactHeight(text: shown, width: width)
                        - BlockHeightMeasurer.exactHeight(text: tight, width: width),
                       2 * air, accuracy: 0.5, "the air is laid out, so measured")
    }

    /// A quote's display formula keeps its source as written: `[^b]` in it
    /// is LaTeX, never the footnote number marker, and `[a][r]` never a link
    /// (v1.17, T5c; QuickMD's rule, as for a `$$` block and an inline
    /// formula: a formula cites nothing. GitHub instead stops reading the
    /// `$$` as math: `$$<br>x<sup>1</sup><br>$$`). Before, the quote's
    /// `$$` lines were joined and rewritten, so the drawn LaTeX held the
    /// marker. The quote's text around it is still inlined.
    func testAQuotesDisplayFormulaKeepsItsSourceAsWritten() {
        let blocks = parse("T[^b]\n\n> See [a][r] and[^b]\n>\n> $$\n> x[^b] + [a][r]\n> $$\n\n[r]: https://example.com\n[^b]: note\n")
        guard blocks.count > 1, case .blockquote(let content, _) = blocks[1].content else {
            return XCTFail("no quote: \(blocks.map(\.content))")
        }
        let lines = MarkdownRenderer.quotedBodyLines(content, definitions: .none)
        XCTAssertEqual(lines.last, .displayMath(latex: "x[^b] + [a][r]"))
        guard case .text(let text)? = lines.first else { return XCTFail("\(lines)") }
        XCTAssertTrue(text.contains("[a](<https://example.com>)"), text)
        XCTAssertFalse(text.contains("[^b]"), text)
        // The same in one line, and in an alert.
        let one = parse("T[^b]\n\n> [!NOTE]\n> $$x[^b]$$\n\n[^b]: note\n")
        guard one.count > 1, case .alert(_, let alert) = one[1].content else { return XCTFail("no alert") }
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(alert, definitions: .none), [.displayMath(latex: "x[^b]")])
    }

    // MARK: - A note's display formula (v1.17, T5c)

    /// The footnote list with a display formula in a note (`$$` paragraphs,
    /// `FootnoteDefinitionBody.shownLines`) needs the engine: its row waits
    /// for the main actor like a paragraph's formula, each display formula
    /// becomes its own centred line with the `$$` block's air, typeset at
    /// the note's size (20 x 12/14: the notes are 12 pt where the body is
    /// 14), its inline formula at the note's 12 pt; a copy writes the display
    /// formula back as a `$$` block and search sees one character for it.
    /// Before 1.17 both formulas were inline at the body's 14 pt.
    @MainActor
    func testANotesDisplayFormulaIsItsOwnLineAtTheNotesSize() {
        let recorder = Recorder()
        let blocks = parse("T[^1]\n\n[^1]: Note with $y$ and\n\n    $$\n    \\frac{a}{b}\n    $$\n")
        guard let list = blocks.last, case .text(let attributed) = list.content else { return XCTFail("no list") }
        XCTAssertTrue(BlockTextConverter.containsInlineMath(attributed), "the list's row needs the engine")
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600, math: nil)
        XCTAssertTrue(raw.mathPendingRows.contains(blocks.count - 1), "measured on the main actor")
        let measured = measure(blocks, math: engine(recorder))
        let shown = measured.converted[list.id] ?? NSAttributedString()
        // The note's ↩ stays after its formula, on its line (T2d + T5c).
        XCTAssertEqual(shown.string, "────────────────────────────────\n1. Note with \u{FFFC} and\n\u{FFFC}"
                       + FootnoteLinks.backLinkText)
        XCTAssertEqual(recorder.latex, ["y", "\\frac{a}{b}"])
        // Inline: the note's 12 pt; display: the `$$` size at the note's ratio.
        XCTAssertEqual(recorder.calls.map { ($0.size * 1000).rounded() / 1000 }, [12, (20 * 12 / 14 * 1000).rounded() / 1000])
        let at = (shown.string as NSString).range(of: "\u{FFFC}", options: .backwards).location
        let style = shown.attribute(.paragraphStyle, at: at, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(style?.alignment, .center)
        XCTAssertEqual(style?.paragraphSpacingBefore, BlockLayout.Math.verticalPadding)
        XCTAssertEqual(style?.paragraphSpacing, BlockLayout.Math.verticalPadding)
        XCTAssertEqual(DocumentCopyBuilder.build([.text(shown)]).plain,
                       "────────────────────────────────\n1. Note with $y$ and\n$$\n\\frac{a}{b}\n$$")
        let searched = DocumentSearch.displayedString(of: list, converted: [:],
                                                      renderer: MarkdownRenderer(theme: theme, fontScale: 1))
        XCTAssertEqual(searched, shown.string, "search, before the first layout, sees the same characters")
        // At another zoom the sizes follow it; a quote's are the body's and the `$$` block's, exactly.
        let zoomed = Recorder()
        let big = parse("T[^1]\n\n[^1]: $$x$$ and $w$\n\n    $$v$$\n\n> $$z$$\n>\n> and $u$\n", fontScale: 1.5)
        _ = measure(big, math: engine(zoomed), fontScale: 1.5)
        XCTAssertEqual(zoomed.latex.sorted(), ["u", "v", "w", "x", "z"])
        let expected: [String: CGFloat] = ["x": 18, "w": 18, "v": 30 * 12 / 14, "z": 30, "u": 21]
        for call in zoomed.calls {
            XCTAssertEqual(call.size, expected[call.latex] ?? 0, accuracy: 0.0001, call.latex)
        }
        XCTAssertEqual(zoomed.calls.first { $0.latex == "z" }?.size, 30, "exactly the `$$` size")
        XCTAssertEqual(zoomed.calls.first { $0.latex == "u" }?.size, 21, "exactly the body's size")
    }

    /// Lays `string` out in a TextKit 1 stack `width` wide, as the views do.
    private func layout(_ string: NSAttributedString,
                        width: CGFloat) -> (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer) {
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return (storage, layoutManager, container)
    }

    private func glyphRect(of character: String, in string: NSAttributedString,
                           _ stack: (storage: NSTextStorage, manager: NSLayoutManager, container: NSTextContainer)) -> CGRect {
        let range = (string.string as NSString).range(of: character)
        let glyphs = stack.manager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        return withExtendedLifetime(stack.storage) { stack.manager.boundingRect(forGlyphRange: glyphs, in: stack.container) }
    }

    /// A formula wider than its line (an attachment cannot wrap) is scaled
    /// down to the line — the line minus the paragraph's indents — but never
    /// below 50 %: then it shows its SOURCE (as an untypesettable formula of
    /// its kind does), wrapped to the line, as one box. Never past the line,
    /// never into the neighbouring cell; measured height == drawn height.
    @MainActor
    func testWideFormulaFitsItsLineOrShowsItsSource() {
        let width: CGFloat = 400
        let blocks = parse("""
        | A | B | C |
        |---|---|---|
        | x | $\\begin{matrix} a & b \\end{matrix}$ | y |

        > $\\long\\sum_{i=1}^n i$

        - item
          - nested $\\long x$ here
        """)
        let measured = measure(blocks, math: engine(), width: width)

        // Table: 900 pt in a ~130 pt cell is under 50 % → the source, in the cell.
        guard let table = measured.tables[blocks[0].id] else { return XCTFail("no table") }
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(table.string)
        let layoutManager = textView.layoutManager!
        layoutManager.ensureLayout(for: textView.textContainer!)
        let cell = table.layout.cellRanges[1][1]
        let cellBounds = textView.tableCellBounds(band: 1, column: 1, layout: table.layout) ?? .zero
        let drawn = layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: cell,
                                                                                      actualCharacterRange: nil),
                                               in: textView.textContainer!)
        XCTAssertGreaterThan(drawn.width, 0)
        XCTAssertLessThanOrEqual(drawn.maxX, cellBounds.maxX + 0.5, "inside its cell: \(drawn) in \(cellBounds)")
        XCTAssertGreaterThanOrEqual(drawn.minX, cellBounds.minX - 0.5)
        XCTAssertGreaterThanOrEqual(drawn.height, 2 * 17, "the source wraps onto several lines in a narrow cell")
        XCTAssertEqual(measured.table.heights[0] - 2 * BlockLayout.Document.tableOuterVerticalPadding,
                       TableTextBuilder.tableHeight(layoutManager: layoutManager, container: textView.textContainer!))

        // Quote: 500 pt on a ~373 pt line is ≥ 50 % → scaled to the line exactly.
        let quote = measured.converted[blocks[1].id] ?? NSAttributedString()
        let quoteWidth = BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
        let formula = glyphRect(of: "\u{FFFC}", in: quote, layout(quote, width: quoteWidth))
        XCTAssertEqual(formula.width, floor(quoteWidth), accuracy: 0.5)
        XCTAssertEqual(formula.height, 40 * floor(quoteWidth) / 500, accuracy: 0.5, "aspect kept")

        // Nested list item: the line is the column minus the item's indent.
        guard case .text(let attributed) = blocks[2].content else { return XCTFail("list") }
        let list = measured.converted[blocks[2].id] ?? NSAttributedString()
        XCTAssertNotNil(attributed)
        let inList = glyphRect(of: "\u{FFFC}", in: list, layout(list, width: width))
        XCTAssertGreaterThan(inList.minX, 0, "indented")
        XCTAssertLessThanOrEqual(inList.maxX, width + 0.5, "ends at the right edge: \(inList)")
        XCTAssertGreaterThan(inList.width, 0.5 * Self.longSize.width - 1, "scaled, not replaced")
    }

    /// The 50 % floor itself.
    func testFittingFloorIsHalfTheNaturalSize() {
        XCTAssertFalse(FittingMathAttachment.showsSource(width: 300, availableWidth: 300))
        XCTAssertFalse(FittingMathAttachment.showsSource(width: 600, availableWidth: 300))
        XCTAssertTrue(FittingMathAttachment.showsSource(width: 601, availableWidth: 300))
        XCTAssertEqual(FittingMathAttachment.bounds(for: NSSize(width: 600, height: 40), capHeight: 10,
                                                    availableWidth: 300).size, NSSize(width: 300, height: 20))
    }

    /// Two display formulas in a row inside a quote are ONE paragraph break
    /// apart (the first's spacing after), not two; at the body's start and
    /// end they keep none (the quote's padding is there).
    @MainActor
    func testConsecutiveDisplayFormulasShareTheirAir() {
        let blocks = parse("> $$a$$\n> $$b$$")
        let shown = measure(blocks, math: engine()).converted[blocks[0].id] ?? NSAttributedString()
        XCTAssertEqual(shown.string, "\u{FFFC}\n\u{FFFC}")
        let first = shown.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        let second = shown.attribute(.paragraphStyle, at: 2, effectiveRange: nil) as? NSParagraphStyle
        XCTAssertEqual(first?.paragraphSpacingBefore, 0)
        XCTAssertEqual(first?.paragraphSpacing, BlockLayout.Spacing.quoteParagraphBreak(fontScale: 1))
        XCTAssertEqual(second?.paragraphSpacingBefore, 0)
        XCTAssertEqual(second?.paragraphSpacing, 0)
    }

    // MARK: - A quote's display formula is one paragraph break from its neighbours (D59)

    /// A quote's or an alert's body (the document's first block) laid out
    /// as the measurer lays it out (`TaskBoxLine`'s rule at the body's
    /// width): each line's used box, top to bottom, with its characters,
    /// and the measured row height.
    @MainActor
    private func laidOutBody(_ markdown: String, spacing: BodySpacing,
                             fontScale: CGFloat) -> (lines: [(box: NSRect, text: String)], height: CGFloat) {
        let theme = self.theme.withSpacing(spacing)
        let blocks = parse(markdown, theme: theme, fontScale: fontScale)
        let measured = measure(blocks, math: engine(), theme: theme, fontScale: fontScale)
        guard let block = blocks.first, let shown = measured.converted[block.id] else {
            XCTFail("no body: \(markdown.debugDescription)")
            return ([], 0)
        }
        let width: CGFloat
        switch block.content {
        case .blockquote(_, let level): width = BlockLayout.Quote.bodyWidth(contentWidth: 600, level: level)
        case .alert: width = BlockLayout.Alert.bodyWidth(contentWidth: 600)
        default:
            XCTFail("not a quote: \(block.content)")
            return ([], 0)
        }
        let storage = NSTextStorage(attributedString: shown)
        let manager = NSLayoutManager()
        manager.delegate = TaskBoxLine.rule(for: shown)
        let container = NSTextContainer(size: NSSize(width: width, height: .greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        manager.addTextContainer(container)
        storage.addLayoutManager(manager)
        manager.ensureLayout(for: container)
        var lines: [(box: NSRect, text: String)] = []
        var glyph = 0
        while glyph < manager.numberOfGlyphs {
            var range = NSRange()
            let used = manager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: &range)
            let characters = manager.characterRange(forGlyphRange: range, actualGlyphRange: nil)
            lines.append((used, (shown.string as NSString).substring(with: characters)))
            glyph = NSMaxRange(range)
        }
        return (lines, measured.table.heights[0])
    }

    /// D59 (the owner's decision): a display formula in a quote or an alert
    /// sits ONE paragraph break (`Spacing.quoteParagraphBreak`: 14 pt x
    /// zoom, whole points) from the text above and below it — box to box,
    /// in both spacings, at every zoom, written tight (`a / $$x$$ / b`) or
    /// between blank lines (`a / blank / $$x$$ / blank / b`), which draw
    /// alike: a blank line beside a formula takes no height, as beside a
    /// quoted heading. Until then 8 pt at every zoom tight, and the blank
    /// lines' breaks on top of the 8 pt (22 pt at 100 %).
    @MainActor
    func testAQuotesDisplayFormulaIsOneParagraphBreakFromItsText() {
        for spacing in [BodySpacing.compact, .comfortable] {
            for fontScale in [1, 1.5, 2] as [CGFloat] {
                let paragraphBreak = BlockLayout.Spacing.quoteParagraphBreak(fontScale: fontScale)
                for head in ["", "[!NOTE]\n> "] {
                    for formula in ["x", "\\frac{a}{b}"] {
                        let label = "\(spacing) @\(fontScale) \(head.isEmpty ? "quote" : "alert") \(formula)"
                        let tight = laidOutBody("> \(head)Above\n> $$\(formula)$$\n> Below", spacing: spacing,
                                                fontScale: fontScale)
                        let loose = laidOutBody("> \(head)Above\n>\n> $$\(formula)$$\n>\n> Below", spacing: spacing,
                                                fontScale: fontScale)
                        for body in [tight, loose] {
                            guard let above = body.lines.firstIndex(where: { $0.text.hasPrefix("Above") }),
                                  let at = body.lines.firstIndex(where: { $0.text.contains("\u{FFFC}") }),
                                  let below = body.lines.firstIndex(where: { $0.text.hasPrefix("Below") }) else {
                                XCTFail("\(label): \(body.lines.map(\.text))")
                                continue
                            }
                            XCTAssertEqual(body.lines[at].box.minY - body.lines[above].box.maxY, paragraphBreak,
                                           accuracy: 0.01, label)
                            XCTAssertEqual(body.lines[below].box.minY - body.lines[at].box.maxY, paragraphBreak,
                                           accuracy: 0.01, label)
                        }
                        XCTAssertEqual(tight.height, loose.height, "\(label): a blank line beside it takes no height")
                    }
                }
            }
        }
    }

    /// Two display formulas in a row are one paragraph break apart, tight
    /// or with a blank line between them, in a quote and an alert, and the
    /// two forms are the same height.
    @MainActor
    func testTwoQuotedFormulasInARowAreOneParagraphBreakApart() {
        for spacing in [BodySpacing.compact, .comfortable] {
            for fontScale in [1, 2] as [CGFloat] {
                let paragraphBreak = BlockLayout.Spacing.quoteParagraphBreak(fontScale: fontScale)
                for head in ["", "[!WARNING]\n> "] {
                    let label = "\(spacing) @\(fontScale) \(head.isEmpty ? "quote" : "alert")"
                    let tight = laidOutBody("> \(head)Above\n> $$x$$\n> $$\\frac{a}{b}$$\n> Below", spacing: spacing,
                                            fontScale: fontScale)
                    let loose = laidOutBody("> \(head)Above\n>\n> $$x$$\n>\n> $$\\frac{a}{b}$$\n>\n> Below",
                                            spacing: spacing, fontScale: fontScale)
                    for body in [tight, loose] {
                        let formulas = body.lines.indices.filter { body.lines[$0].text.contains("\u{FFFC}") }
                        guard formulas.count == 2 else {
                            XCTFail("\(label): \(body.lines.map(\.text))")
                            continue
                        }
                        XCTAssertEqual(body.lines[formulas[1]].box.minY - body.lines[formulas[0]].box.maxY,
                                       paragraphBreak, accuracy: 0.01, label)
                    }
                    XCTAssertEqual(tight.height, loose.height, label)
                }
            }
        }
    }

    /// On paper a quote's formula is as far from its text as two printed
    /// paragraphs are from each other across a blank line (the window's
    /// break at print's size, D57 + D59), from a heading as the window's
    /// air says (the heading's printed air takes the stack's gap), from the
    /// formula above it once; at the body's start and end it keeps none,
    /// as in the window (until 1.17 print added the `$$` block's 8 pt
    /// there). The blank lines beside it print as nothing.
    func testPrintGivesAQuotesFormulaTheWindowsAir() {
        let renderer = MarkdownRenderer(theme: theme)
        let heading = BlockLayout.QuotedHeading.self
        let paragraphBreak = BlockLayout.Spacing.quoteParagraphBreak(fontScale: 1)
        let air = heading.printedAir(paragraphBreak)
        XCTAssertEqual(air + heading.printedRunGap, heading.printedParagraphBreak + 2 * heading.printedRunGap,
                       "the formula's printed gap is the printed break's")
        func printed(_ content: String) -> [String] {
            renderer.printedQuotedBody(content).map { line in
                switch line {
                case .blank: return "<blank>"
                case .text(let text): return String(text.characters)
                case .formula(let latex, let top, let bottom, _): return "<$$\(latex)$$ \(top)/\(bottom)>"
                case .code(let code, _, _): return "<code \(code)>"
                case .heading(let text, let level): return "<h\(level) \(String(text.characters))>"
                }
            }
        }
        for content in ["Above\n$$x$$\nBelow", "Above\n\n$$x$$\n\nBelow"] {
            XCTAssertEqual(printed(content), ["Above", "<$$x$$ \(air)/\(air)>", "Below"], content)
        }
        for content in ["$$x$$\n$$y$$", "$$x$$\n\n$$y$$"] {
            XCTAssertEqual(printed(content), ["<$$x$$ 0.0/\(air)>", "<$$y$$ 0.0/0.0>"], content)
        }
        XCTAssertEqual(printed("Above\n\nmore\n$$x$$"), ["Above", "<blank>", "more", "<$$x$$ \(air)/0.0>"])
        // Beside a heading the PAIR keeps the window's distance at print's
        // size: the heading's printed air (which gives the collapsed blank
        // lines between back), the stack's gap and the formula's share add up
        // to the window's two airs and those lines, times 12/14, whatever
        // the level and the side (rev-h6, N1: `# H⏎$$x$$` printed 0 + 4 + 12 =
        // 16 for the window's 3 + 14 = 17, 14.6 at print's size; `## H⏎⏎$$x$$`
        // 16 for 20). The air on the formula's other side stays its own.
        func pair(_ content: String) -> (printed: CGFloat, window: CGFloat, other: CGFloat)? {
            let lines = renderer.printedQuotedBody(content)
            guard let f = lines.firstIndex(where: { if case .formula = $0 { return true }; return false }),
                  let h = lines.firstIndex(where: { if case .heading = $0 { return true }; return false }),
                  abs(f - h) == 1,
                  case .formula(_, let top, let bottom, _) = lines[f], case .heading(let text, _) = lines[h],
                  let formulaAir = renderer.renderQuotedBody(content).runs
                    .compactMap({ $0[QuotedFormulaAirAttribute.self] }).first else { return nil }
            let style = heading.paragraphStyle(of: text)
            let padding = heading.printedPadding(of: text)
            return h < f
                ? (padding.bottom + heading.printedRunGap + top, (style?.paragraphSpacing ?? 0) + formulaAir.above, bottom)
                : (bottom + heading.printedRunGap + padding.top, (style?.paragraphSpacingBefore ?? 0) + formulaAir.below,
                   top)
        }
        let pairs: [(String, other: CGFloat)] = [
            ("# H\n$$x$$\nBelow", air), ("# H\n\n$$x$$\nBelow", air), ("## H\n\n$$x$$", 0), ("### H\n$$x$$\nb", air),
            ("###### H\n\n\n$$x$$\nb", air), ("$$x$$\n# H", 0), ("a\n$$x$$\n\n## H\nb", air), ("a\n$$x$$\n###### H", air),
        ]
        for (content, other) in pairs {
            guard let measured = pair(content) else { XCTFail("no pair in \(content.debugDescription)"); continue }
            XCTAssertEqual(measured.printed, (measured.window * heading.printedScale).rounded(), content.debugDescription)
            XCTAssertEqual(measured.other, other, content.debugDescription)
        }
    }

    /// The same on a real page: the step from a line of text to the next
    /// across a display formula, tight or between blank lines, in a quote
    /// or an alert, is the formula's printed box and twice the printed
    /// break's gap (12 pt each: as across a blank line); a second formula
    /// adds its box and one gap.
    @MainActor
    func testAPrintedQuotesFormulaIsABreakFromItsText() async throws {
        // The math fonts from the source tree: the formulas are printed.
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        let markdown = "> Pa1x one\n>\n> Pb1x two\n\n> Pa2x one\n> $$x$$\n> Pb2x two\n\n"
            + "> Pa3x one\n>\n> $$x$$\n>\n> Pb3x two\n\n> [!NOTE]\n> Pa4x one\n> $$x$$\n> Pb4x two\n\n"
            + "> Pa5x one\n> $$x$$\n> $$x$$\n> Pb5x two\n"
        let options = ExportOptions.standard()
        let document = await PDFExportManager.prepare(documentText: markdown, options: options)
        let pdf = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(document).flatMap(PDFDocument.init(data:)))
        func step(_ pair: Int) throws -> CGFloat {
            let above = try XCTUnwrap(pdf.findString("Pa\(pair)x", withOptions: []).first)
            let below = try XCTUnwrap(pdf.findString("Pb\(pair)x", withOptions: []).first)
            let page = try XCTUnwrap(above.pages.first)
            XCTAssertEqual(below.pages.first, page, "pair \(pair) on one page")
            return above.bounds(for: page).minY - below.bounds(for: page).minY
        }
        let box = try XCTUnwrap(options.palette.displayFormula(
            "x", column: PrintableQuotedFormula.bodyWidth(level: 1))?.box.height)
        let gap = BlockLayout.Spacing.quoteParagraphBreak(fontScale: 1) * BlockLayout.QuotedHeading.printedScale
        let acrossBlank = try step(1)
        for pair in 2...4 {
            XCTAssertEqual(try step(pair) - acrossBlank, box + gap, accuracy: 0.6, "pair \(pair)")
        }
        XCTAssertEqual(try step(5) - step(2), box + gap, accuracy: 0.6, "two formulas: one gap between them")
    }

    /// `# H $a\$b$`: an escaped dollar inside a heading formula stays in its
    /// LaTeX (as in a paragraph) — the title is split twice (renderHeader,
    /// then the view), so the escape must survive the first split.
    @MainActor
    func testHeadingFormulaKeepsAnEscapedDollar() {
        let recorder = Recorder()
        let blocks = parse("# H $a\\$b$ end\n\nPara $a\\$b$ end")
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(measured.converted[blocks[0].id]?.string, "H \u{FFFC} end")
        XCTAssertEqual(recorder.latex, ["a\\$b", "a\\$b"])
    }

    /// The parser: a line that STARTS with `$$x$$` and goes on with text is a
    /// paragraph with an inline formula (GitHub, case12:
    /// `<p><M>$$x$$</M> text after</p>`) — until v1.15 it opened a `$$`
    /// block that swallowed every line up to the next lone `$$`. Neighbours
    /// unchanged: `$$y$$` alone is a display block (`<D>$$y$$</D>`), `$$` ⏎
    /// `z` ⏎ `$$` too; an opening `$$u` closed by `v$$ more` is text
    /// (`<p>$$u<br>v$$ more</p>`); `text $$w$$` is a paragraph
    /// (`<p>text <M>$$w$$</M></p>`); an unclosed `$$` no longer swallows the
    /// rest of the document.
    func testDoubleDollarLineWithTextAfterIsAParagraph() {
        let blocks = parse("""
        Intro.

        $$x$$ text after

        Next para.

        $$y$$

        $$
        z
        $$

        $$u
        v$$ more

        Last.

        text $$w$$

        $$p
        q$$

        $$
        never closed

        End.
        """)
        func describe(_ block: MarkdownBlock) -> String {
            switch block.content {
            case .text(let attributed): return "text:" + String(attributed.characters)
            case .mathBlock(let latex): return "math:" + latex
            default: return "other"
            }
        }
        XCTAssertEqual(blocks.map(describe), [
            "text:Intro.", "text:$$x$$ text after", "text:Next para.", "math:y", "math:z",
            "text:$$u v$$ more", "text:Last.", "text:text $$w$$", "math:p\nq", "text:$$ never closed",
            "text:End.",
        ])
        XCTAssertEqual(blocks.map(\.sourceLine), [0, 2, 4, 6, 8, 12, 15, 17, 19, 22, 25])
    }

    // MARK: - Final review (2026-11-11)

    /// An unclosed `$$` above a fence whose code holds `$$` (`kill $$`): the
    /// look-ahead stops at the fence. GitHub (case15):
    /// `<p>$$<br>x</p><pre><code>code $$</code></pre><p>rest</p>`.
    func testUnclosedDoubleDollarStopsAtAFence() {
        for fence in ["```", "~~~"] {
            let blocks = parse("$$\nx\n\(fence)\ncode $$\n\(fence)\n\nrest")
            let shape = blocks.map { block -> String in
                switch block.content {
                case .text(let attributed): return "text:" + String(attributed.characters)
                case .codeBlock(let code, _): return "code:" + code
                case .mathBlock(let latex): return "math:" + latex
                default: return "other"
                }
            }
            XCTAssertEqual(shape, ["text:$$ x", "code:code $$", "text:rest"], fence)
        }
    }

    /// `# T $x$**b**`: the heading look gives the formula and the bold run
    /// the same font, yet the boundary after the closer is kept — the title
    /// typesets `x` as the paragraph does (GitHub: `<M>$x$</M><strong>b</strong>`).
    @MainActor
    func testHeadingFormulaBeforeMarkupStaysAFormula() {
        let recorder = Recorder()
        let blocks = parse("# T $x$**b** and $y$[l](https://e.com)\n\nT $x$**b** and $y$[l](https://e.com)")
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(measured.converted[blocks[0].id]?.string, "T \u{FFFC}b and \u{FFFC}l")
        XCTAssertEqual(recorder.latex, ["x", "y", "x", "y"])
    }

    /// The source box is at most `maximumSourceLines` lines tall: a long
    /// matrix in a narrow cell no longer makes a row of dozens of lines.
    @MainActor
    func testSourceFallbackIsCappedAtEightLines() {
        let blocks = parse("""
        | A | B | C | D | E |
        |---|---|---|---|---|
        | x | $\\begin{matrix} \(String(repeating: "a_{1} & ", count: 40)) z \\end{matrix}$ | y | z | w |
        """)
        let measured = measure(blocks, math: engine(), width: 400)
        guard let table = measured.tables[blocks[0].id] else { return XCTFail("no table") }
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: 400, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(table.string)
        textView.layoutManager?.ensureLayout(for: textView.textContainer!)
        let cell = textView.tableCellBounds(band: 1, column: 1, layout: table.layout) ?? .zero
        let font = NSFont.systemFont(ofSize: 14)
        let line = ceil(font.ascender - font.descender + font.leading) + 1
        XCTAssertGreaterThan(cell.height, 4 * line, "wraps")
        XCTAssertLessThanOrEqual(cell.height, CGFloat(FittingMathAttachment.maximumSourceLines) * line
                                    + 2 * BlockLayout.Table.cellVerticalPadding + 4, "capped")
        // The whole source still copies.
        let whole = SelectionRows.tablePiece(table, covered: NSRange(location: 0, length: table.string.length))
        XCTAssertTrue(whole.map { DocumentCopyBuilder.build([$0]).plain }?.contains("a_{1} & a_{1}") ?? false)
    }

    // MARK: - Formulas before the inline pass (seam review S2)

    /// The cases, as written, with the LaTeX each formula must reach the
    /// engine with and the text shown (U+FFFC per formula).
    private static let atomCases: [(source: String, latex: [String], shown: String)] = [
        ("$f^*$ and $g^*$", ["f^*", "g^*"], "\u{FFFC} and \u{FFFC}"),
        ("$a*b$ and $c*d$", ["a*b", "c*d"], "\u{FFFC} and \u{FFFC}"),
        ("$(a)_n + x_{i}$", ["(a)_n + x_{i}"], "\u{FFFC}"),
        ("$x_1$ and $y_2$", ["x_1", "y_2"], "\u{FFFC} and \u{FFFC}"),
        ("$\\mathbf{A}^* \\cdot \\mathbf{B}^*$", ["\\mathbf{A}^* \\cdot \\mathbf{B}^*"], "\u{FFFC}"),
        ("$a < b$ and $c > d$", ["a < b", "c > d"], "\u{FFFC} and \u{FFFC}"),
        ("$[a,b]$ and $[c,d](u)$", ["[a,b]", "[c,d](u)"], "\u{FFFC} and \u{FFFC}"),
        ("$a ~ b$ and $c ~ d$", ["a ~ b", "c ~ d"], "\u{FFFC} and \u{FFFC}"),
    ]

    /// A formula is decided on the SOURCE line and drawn as one atom, before
    /// emphasis, strikethrough, brackets and autolinks can take its
    /// characters — in a paragraph, a quote, a table cell and a heading.
    ///
    /// GitHub (`gh api markdown -f mode=gfm`, 2026-11-11; `<M>` is
    /// `<math-renderer class="js-inline-math">`), the same in `<p>`,
    /// `<blockquote><p>`, `<td>` and `<h1>`:
    /// - `$f^<em>$ and $g^</em>$`, `$a<em>b$ and $c</em>d$`,
    ///   `$(a)<em>n + x</em>{i}$`, `<M>$[a,b]$</M> and $<a href="u">c,d</a>$`
    ///   — GitHub finds math AFTER its inline pass, so emphasis and the link
    ///   break these; QuickMD typesets them (a formula beats emphasis and
    ///   links — the owner's rule: no defect kept for GitHub's sake);
    /// - `<M>$x_1$</M> and <M>$y_2$</M>`,
    ///   `<M>$\mathbf{A}^* \cdot \mathbf{B}^*$</M>`,
    ///   `<M>$a &lt; b$</M> and <M>$c &gt; d$</M>`,
    ///   `<M>$a ~ b$</M> and <M>$c ~ d$</M>` — formulas, as here.
    /// Before the fix the first case was "f^" + italic + "g^" in every kind.
    @MainActor
    func testFormulasAreAtomsBeforeEmphasisLinksAndAutolinks() {
        for kind in ["paragraph", "quote", "cell", "heading"] {
            for (source, latex, shown) in Self.atomCases {
                let markdown: String
                switch kind {
                case "quote": markdown = "> " + source
                case "cell": markdown = "| A |\n|---|\n| \(source) |"
                case "heading": markdown = "# " + source
                default: markdown = source
                }
                let recorder = Recorder()
                let blocks = parse(markdown)
                let measured = measure(blocks, math: engine(recorder))
                XCTAssertEqual(recorder.latex, latex, "\(kind): \(source)")
                let string = kind == "cell" ? measured.tables[blocks[0].id]?.string.string
                                            : measured.converted[blocks[0].id]?.string
                XCTAssertEqual(string, kind == "cell" ? "A\n\(shown)\n" : shown, "\(kind): \(source)")
            }
        }
    }

    /// What stays as before around the atoms — the negative control: text
    /// with dollars that are no formula keeps its emphasis and links
    /// (`*a* $5 and $10 **b**`), a code span beats a formula (GitHub:
    /// `<code>$x$</code>`, `$a <code>x</code> b$`), a formula never cuts a
    /// link in two (GitHub: `<a href="u">a $b</a>$ and $q <a href="u">r$</a>`),
    /// brackets inside one are LaTeX (`<M>$(a,b]$</M> and <M>$[a,b)$</M>`),
    /// a closer glued to `_` closes only an emphasis opened before the
    /// formula (GitHub: `$x$_ end`, `$a$_b` text; `_$g$_` is
    /// `<em>$g$</em>` there, a formula here as in 1.14.4).
    @MainActor
    func testWhatIsNoFormulaKeepsItsMarkup() {
        let recorder = Recorder()
        let blocks = parse("""
        *a* $5 and $10 **b** [l](https://e.com)

        `$x$` and $a `x` b$

        [a $b](https://e.com)$ and $q [r$](https://e.com) and $(a,b]$ and $[a,b)$

        $x$_ end and _$g$_ and $a$_b
        """)
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(recorder.latex, ["(a,b]", "[a,b)", "g"])
        guard case .text(let first) = blocks[0].content else { return XCTFail("paragraph") }
        XCTAssertEqual(String(first.characters), "a $5 and $10 b l")
        let looks = first.runs.map { run -> String in
            let traits = run[AttributeScopes.AppKitAttributes.FontAttribute.self]?.fontDescriptor.symbolicTraits ?? []
            return (traits.contains(.italic) ? "i" : "") + (traits.contains(.bold) ? "b" : "")
                + (run.link != nil ? "l" : "")
        }
        XCTAssertEqual(looks.filter { !$0.isEmpty }, ["i", "b", "l"])
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "$x$ and $a x b$")
        XCTAssertEqual(measured.converted[blocks[2].id]?.string,
                       "a $b$ and $q r$ and \u{FFFC} and \u{FFFC}")
        XCTAssertEqual(measured.converted[blocks[3].id]?.string, "$x$_ end and \u{FFFC} and $a$_b")
        XCTAssertFalse(BlockTextConverter.containsInlineMath(first))
    }

    /// The formula atom's characters are its source: LaTeX escapes and
    /// character references inside reach the engine as written
    /// (GitHub: `<M>$a &amp;amp; b$</M>` — the reference is not decoded), a
    /// `&#36;` delimiter is a dollar (`<M>$x^2$</M>`), and an escaped dollar
    /// stays in the LaTeX.
    @MainActor
    func testFormulaCharactersAreItsSource() {
        let recorder = Recorder()
        let blocks = parse("$50\\%$ and $a\\,b$ and $a &amp; b$ and &#36;x^2&#36; and $a\\$b$ and \\$5")
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(recorder.latex, ["50\\%", "a\\,b", "a &amp; b", "x^2", "a\\$b"])
        XCTAssertEqual(measured.converted[blocks[0].id]?.string,
                       "\u{FFFC} and \u{FFFC} and \u{FFFC} and \u{FFFC} and \u{FFFC} and $5")
        guard case .text(let attributed) = blocks[0].content else { return XCTFail("paragraph") }
        XCTAssertEqual(InlineMathSegmenter.pieces(of: attributed).compactMap { piece -> String? in
            if case .math = piece.segment { return String(repeating: "x", count: piece.length) } else { return nil }
        }.map(\.count), [6, 6, 11, 5, 6], "the rendered atoms: the source, a `&#36;` delimiter as `$`")
    }

    /// A heading's id is GitHub's, which reads the title after its inline
    /// pass, with no math (`gh api markdown -f mode=markdown`):
    /// `# $f^*$ and $g^*$` → `f-and-g`, `# $(a)_n + x_{i}$` → `an--xi`,
    /// `# $x_1$ and $y_2$` → `x_1-and-y_2`. Contents lists the source.
    func testHeadingIdsStayGitHubsWhenFormulasAreAtoms() {
        let blocks = parse("# $f^*$ and $g^*$\n\n# $(a)_n + x_{i}$\n\n# $x_1$ and $y_2$")
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        let headings = HeadingAnchors.headings(of: blocks, renderer: renderer)
        XCTAssertEqual(HeadingAnchors.ids(for: headings.map(\.text)), ["f-and-g", "an--xi", "x_1-and-y_2"])
        XCTAssertEqual(ToCEntry.entries(of: blocks).map { $0.shownTitle(renderer: renderer) },
                       ["$f^*$ and $g^*$", "$(a)_n + x_{i}$", "$x_1$ and $y_2$"])
    }

    // MARK: - Scanners that read a line before it is rendered (final review S1)

    /// The footnote numbering and the reference inliner skip a formula as the
    /// renderer does (`InlineMathSegmenter.Cursor`): a `[^a]` or `[a][r]`
    /// inside one is LaTeX. GitHub (`gh api markdown -f mode=gfm`,
    /// 2026-11-11) numbers `Area $x^{<sup>1</sup>}$ and see<sup>2</sup>` and
    /// `<h1>T $x<sup>1</sup>$</h1>` — its footnote pass breaks those
    /// formulas, as its emphasis does (see `atomCases`); QuickMD typesets
    /// them, so the first VISIBLE citation is 1 and no number marker lands in
    /// the LaTeX. `<td><M>$[a][r]$</M></td>`, `<p><M>$[a][r]$</M> …</p>`.
    @MainActor
    func testFootnoteAndReferenceScansSkipFormulas() {
        let recorder = Recorder()
        let blocks = parse("""
        Area $x^{[^a]}$ and see[^b]

        > Quote $x[^a]$ here

        # T $x[^a]$

        | A |
        |---|
        | $[a][r]$ |

        $[a][r]$ in a paragraph

        [^a]: alpha
        [^b]: beta

        [r]: http://x.example
        """)
        let measured = measure(blocks, math: engine(recorder))
        XCTAssertEqual(recorder.latex, ["x^{[^a]}", "x[^a]", "x[^a]", "[a][r]", "[a][r]"],
                       "the LaTeX as written: no number marker, no inlined link")
        guard case .text(let first) = blocks[0].content else { return XCTFail("paragraph") }
        XCTAssertEqual(first.runs.compactMap { $0[FootnoteNumberAttribute.self] }, [1], "see¹: b is footnote 1")
        guard case .text(let list) = blocks.last?.content else { return XCTFail("footnote list") }
        let listed = String(list.characters)
        XCTAssertTrue(listed.contains("1. beta"), listed)
        XCTAssertFalse(listed.contains("alpha"), "a is cited only inside formulas: not listed")
        XCTAssertEqual(measured.converted[blocks[1].id]?.string, "Quote \u{FFFC} here")
        XCTAssertEqual(measured.converted[blocks[2].id]?.string, "T \u{FFFC}")
    }

    /// An `_` after a closer closes only an emphasis an earlier `_` run may
    /// OPEN (final review N2): GitHub `snake_case $x$_ end` is text, as
    /// `$x$_ end`; `_$g$_` stays a formula here (1.14.4).
    func testUnderscoreAfterACloserNeedsAnOpeningUnderscore() {
        func formulas(_ text: String) -> [String] {
            InlineMathSegmenter.split(text).compactMap { if case .math(let latex) = $0 { return latex } else { return nil } }
        }
        XCTAssertEqual(formulas("snake_case $x$_ end"), [])
        XCTAssertEqual(formulas("$x$_ end"), [])
        XCTAssertEqual(formulas("_$g$_ end"), ["g"])
        XCTAssertEqual(formulas("a _b_ and _$g$_"), ["g"])
        XCTAssertEqual(formulas("var_name and $x$_ end"), [])
    }

    /// A line starting with three backticks and holding another backtick is
    /// no fence (CommonMark: a backtick fence's info string has none; GitHub
    /// `<p><code>js</code> is code<br>next line</p>`), so it no longer cuts
    /// the `$$` look-ahead either (final review N4).
    func testBacktickInfoStringIsNoFenceAndKeepsTheMathLookAhead() {
        let paragraph = parse("```js``` is code\nnext line")
        XCTAssertEqual(paragraph.count, 1)
        guard case .text(let text) = paragraph.first?.content else { return XCTFail("a paragraph, not code") }
        XCTAssertEqual(String(text.characters), "js is code next line")
        XCTAssertNil(MarkdownBlockParser.fenceOpening("```js``` is code"))
        XCTAssertNotNil(MarkdownBlockParser.fenceOpening("~~~ a`b"))
        XCTAssertNotNil(MarkdownBlockParser.fenceOpening("```swift"))
        XCTAssertEqual(MarkdownBlockParser.nextMathLines(["$$", "```js``` is code", "$$"]), [2, 2, nil])
    }

    // MARK: - A formula in link text (seam review N2)

    /// GitHub: `See <a href="https://e.com">$x$</a> here` in `<p>`, `<h1>`,
    /// `<blockquote><p>` and `<td>` (GitHub does not typeset it; QuickMD
    /// does, as 1.14.4 did in paragraphs): the attachment is part of the
    /// link — clickable and underlined — and so is the source shown when
    /// the formula does not typeset, in the link colour.
    @MainActor
    func testFormulaInLinkTextKeepsTheLink() {
        let markdown = """
        See [$x$](https://e.com) here

        # See [$x$](https://e.com) here

        > See [$x$](https://e.com) here

        | A |
        |---|
        | See [$x$](https://e.com) here |
        """
        let linkColor = NSColor(theme.linkColor).usingColorSpace(.sRGB)
        for typesets in [true, false] {
            let blocks = parse(markdown)
            let measured = measure(blocks, math: engine(typesets: typesets))
            let strings = [measured.converted[blocks[0].id], measured.converted[blocks[1].id],
                           measured.converted[blocks[2].id], measured.tables[blocks[3].id]?.string]
            for (kind, string) in zip(["paragraph", "heading", "quote", "cell"], strings) {
                guard let string else { XCTFail(kind); continue }
                let formula = (string.string as NSString).range(of: typesets ? "\u{FFFC}" : " x ")
                XCTAssertNotEqual(formula.location, NSNotFound, kind)
                let at = typesets ? formula.location : formula.location + 1
                XCTAssertEqual((string.attribute(.link, at: at, effectiveRange: nil) as? URL)?.absoluteString,
                               "https://e.com", "\(kind) typesets=\(typesets)")
                XCTAssertNotNil(string.attribute(.underlineStyle, at: at, effectiveRange: nil), kind)
                if !typesets {
                    let color = (string.attribute(.foregroundColor, at: at, effectiveRange: nil) as? NSColor)?
                        .usingColorSpace(.sRGB)
                    XCTAssertEqual(color, linkColor, "\(kind): the fallback in the link colour")
                }
            }
        }
    }

    // MARK: - A formula in link text looks like the link (v1.16)

    /// The theme role a colour equals (`text`, `link`), resolved in the
    /// light appearance — never an sRGB value (constraints "Tests (v1.15)").
    private func role(_ color: NSColor?) -> String {
        guard let color else { return "-" }
        var name = "other"
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            guard let value = color.usingColorSpace(.sRGB) else { return }
            for (role, themeColor) in [("text", theme.textColor), ("link", theme.linkColor)] {
                guard let expected = NSColor(themeColor).usingColorSpace(.sRGB) else { continue }
                if abs(value.redComponent - expected.redComponent) < 0.02,
                   abs(value.greenComponent - expected.greenComponent) < 0.02,
                   abs(value.blueComponent - expected.blueComponent) < 0.02,
                   abs(value.alphaComponent - expected.alphaComponent) < 0.02 { name = role }
            }
        }
        return name
    }

    /// The stub engine with the colour entry: a box of `size` filled with the
    /// colour the formula was asked in (the theme's text colour through
    /// `inlineImage`), only its top `filled` part — so a line drawn under
    /// the box is told apart from the box itself. Its size scales with the
    /// size asked, as a real engine's does (at the body's 14 pt: 20 × 6, a
    /// fraction 20 × 30): a linked formula's look is read once, from its
    /// picture at a reference size (`FittingMathAttachment.EmFormula`).
    private func paintingEngine(_ asked: ((String, String) -> Void)? = nil, filled: CGFloat = 1,
                                tallFilled: CGFloat? = nil) -> MathRendering {
        func box(_ latex: String, _ color: NSColor, _ fontSize: CGFloat) -> NSImage {
            let tall = latex.contains("\\frac")
            let scale = fontSize / 14
            let size = tall ? NSSize(width: 20 * scale, height: 30 * scale) : NSSize(width: 20 * scale, height: 6 * scale)
            return NSImage(size: size, flipped: true) { rect in
                color.setFill()
                NSRect(x: 0, y: 0, width: rect.width, height: rect.height * (tall ? tallFilled ?? filled : filled)).fill()
                return true
            }
        }
        return MathRendering(inlineImage: { latex, theme, fontSize in
            asked?(latex, "theme.text")
            return box(latex, NSColor(theme.textColor), fontSize)
        }, displayHeight: { _, _, _ in 40 }, inlineImageInColor: { latex, _, fontSize, color, _ in
            asked?(latex, self.role(color))
            return box(latex, color, fontSize)
        })
    }

    /// Every formula attachment of `string`, in order.
    private func formulas(in string: NSAttributedString) -> [FittingMathAttachment] {
        var found: [FittingMathAttachment] = []
        string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
            if let formula = value as? FittingMathAttachment { found.append(formula) }
        }
        return found
    }

    /// `[$x$](u)` in every text kind is typeset in the LINK's colour and
    /// carries the link's underline; `$x$` beside it in the same block stays
    /// in the text colour with none — two images, never one shared (M1, M3).
    @MainActor
    func testFormulaInLinkTextIsTypesetInTheLinkColour() {
        let markdown = """
        See $x$ and [$x$](https://e.com) here

        # See $x$ and [$x$](https://e.com) here

        > See $x$ and [$x$](https://e.com) here

        - See $x$ and [$x$](https://e.com) here

        > [!NOTE]
        > See $x$ and [$x$](https://e.com) here

        | A |
        |---|
        | See $x$ and [$x$](https://e.com) here |
        """
        var asked: [String] = []
        let blocks = parse(markdown)
        let measured = measure(blocks, math: paintingEngine { _, role in asked.append(role) })
        XCTAssertEqual(blocks.count, 6)
        // Every formula asked in its own colour: the text's or the link's.
        // An alert's unlinked formula asks for the text colour through the
        // colour entry ("text"): it is drawn on the alert's tint (v1.17,
        // `MathGround`), which only that entry takes.
        XCTAssertEqual(Set(asked), ["theme.text", "text", "link"])
        XCTAssertEqual(asked.filter { $0 == "text" }.count, 1, "the alert's")
        XCTAssertEqual(asked.filter { $0 == "link" }.count, asked.filter { $0 == "theme.text" || $0 == "text" }.count)
        for block in blocks {
            guard let string = measured.converted[block.id] ?? measured.tables[block.id]?.string else {
                XCTFail("\(block.content)"); continue
            }
            let found = formulas(in: string)
            XCTAssertEqual(found.count, 2, "\(block.content)")
            guard found.count == 2 else { continue }
            XCTAssertNil(found[0].linkUnderline, "\(block.content): an unlinked formula draws no underline")
            XCTAssertEqual(role(found[1].linkUnderline?.color), "link", "\(block.content)")
            XCTAssertFalse(found[0].image === found[1].image, "\(block.content): one image per colour")
        }
    }

    /// A linked formula's measured height is the unlinked one's in every
    /// kind and every fit state — natural, tall, scaled down to fit, shown as
    /// its source (M2: drawing only, no layout change).
    @MainActor
    func testLinkedFormulaKeepsTheMeasuredHeight() {
        for (formula, width) in [("x", 600.0), ("\\frac{a}{b}", 600), ("long", 400), ("matrix", 300)] {
            func document(_ linked: Bool) -> String {
                let atom = linked ? "[$\(formula)$](https://e.com)" : "$\(formula)$"
                return "See \(atom) here\n\n# See \(atom) here\n\n> See \(atom) here\n\n"
                    + "| A |\n|---|\n| See \(atom) here |\n\n\(atom)"
            }
            let plainBlocks = parse(document(false)), linkedBlocks = parse(document(true))
            // The sizes `engine()` gives, through the colour entry too.
            let base = engine()
            let math = MathRendering(inlineImage: base.inlineImage, displayHeight: base.displayHeight,
                                     inlineImageInColor: { latex, theme, size, _, _ in base.inlineImage(latex, theme, size) })
            let plain = measure(plainBlocks, math: math, width: width)
            let linked = measure(linkedBlocks, math: math, width: width)
            XCTAssertEqual(plainBlocks.count, linkedBlocks.count, formula)
            XCTAssertEqual(plain.table.heights, linked.table.heights, "\(formula) at \(width)")
        }
    }

    /// The drawn result (M1, M2, M4): a linked formula is underlined at the
    /// rows AppKit underlines the link text beside it, in the link colour, at
    /// 1× and 2×; a formula whose ink reaches well below the text is
    /// underlined just under its own ink (one or two rows of air: the air is
    /// two units of 64 an em under the unit row its ink ends in, round 5,
    /// placed on the device's rows), inside its line —
    /// which one is decided from its INK, not its box (v1.17): the tall box
    /// here is inked to 90 % of its height; a formula scaled down to fit
    /// keeps both; an unlinked formula has nothing under it.
    @MainActor
    func testLinkedFormulaIsDrawnUnderlinedLikeTheLinkText() {
        let theme = self.theme
        let cases: [(markdown: String, width: CGFloat, atTextRows: Bool)] = [
            ("See [$x$](https://e.com) and [a text link](https://e.com).", 600, true),
            ("See [$\\frac{a}{b}$](https://e.com) and [a text link](https://e.com).", 600, false),
            ("# See [$x$](https://e.com) and [a text link](https://e.com)", 600, true),
        ]
        for scale in [1, 2] {
            for (markdown, width, atTextRows) in cases {
                let blocks = parse(markdown)
                let measured = measure(blocks, math: paintingEngine(filled: 0.5, tallFilled: 0.9), width: width)
                guard let string = measured.converted[blocks[0].id] else { XCTFail(markdown); continue }
                let drawn = DrawnText(string, width: width, scale: CGFloat(scale), theme: theme)
                let label = "\(markdown) @\(scale)x"
                let link = drawn.rect(of: "a text link")
                let underline = drawn.rows(in: link.minX...link.maxX, below: link.midY) { self.role($0) == "link" }
                XCTAssertFalse(underline.isEmpty, "\(label): the text link is underlined")
                let formula = drawn.formulaRects()[0]
                let columns = (formula.minX + 1)...(formula.maxX - 1)
                let under = drawn.rows(in: columns, below: formula.midY) { self.role($0) == "link" }
                if atTextRows {
                    XCTAssertEqual(under, underline, "\(label): the formula's underline is the text's")
                } else {
                    // Its ink runs down from the box's top; its underline is
                    // the next run of link-coloured rows, after a row or two
                    // of air.
                    let rows = drawn.rows(in: columns, below: formula.minY) { self.role($0) == "link" }
                    let lastInk = rows.first.map { first in
                        rows.enumerated().prefix { $0.element == first + $0.offset }.last!.element
                    }
                    let line = rows.filter { $0 > (lastInk ?? .max) }
                    XCTAssertFalse(line.isEmpty, "\(label): underlined")
                    if let first = line.min(), let lastInk {
                        XCTAssertTrue((2...3).contains(first - lastInk), "\(label): just under its own ink (\(first - lastInk))")
                    }
                    XCTAssertLessThanOrEqual(under.max() ?? .max, drawn.lineBottomRow(of: formula), "\(label): inside its line")
                }
            }
        }
        // Unlinked: nothing under the formula; scaled down to fit: still
        // link-coloured and underlined, inside its row.
        for (markdown, width, expectsLine) in [("See $x$ here and $x$.", CGFloat(600), false),
                                                ("See [$long$](https://e.com) here", 400, true)] {
            let blocks = parse(markdown)
            let measured = measure(blocks, math: MathRendering(
                inlineImage: { latex, theme, _ in
                    NSImage(size: latex == "long" ? NSSize(width: 500, height: 6) : NSSize(width: 20, height: 6),
                            flipped: true) { NSColor(theme.textColor).setFill(); $0.fill(); return true }
                }, displayHeight: { _, _, _ in 40 },
                inlineImageInColor: { _, _, _, color, _ in
                    NSImage(size: NSSize(width: 500, height: 6), flipped: true) { color.setFill(); $0.fill(); return true }
                }), width: width)
            guard let string = measured.converted[blocks[0].id] else { XCTFail(markdown); continue }
            let drawn = DrawnText(string, width: width, scale: 2, theme: theme)
            for formula in drawn.formulaRects() {
                XCTAssertLessThanOrEqual(formula.width, width, markdown)
                let below = drawn.rows(in: (formula.minX + 1)...(formula.maxX - 1), below: formula.maxY - 0.5) {
                    self.role($0) == "link"
                }
                XCTAssertEqual(!below.isEmpty, expectsLine, markdown)
                XCTAssertTrue(below.allSatisfy { $0 <= drawn.lineBottomRow(of: formula) }, "\(markdown): inside its line")
                if expectsLine {
                    XCTAssertEqual(role(drawn.color(atPoint: NSPoint(x: formula.midX, y: formula.minY + 1))), "link",
                                   "\(markdown): the scaled formula keeps the link colour")
                }
            }
        }
    }

    /// The underline's cost does not grow with the formulas drawn: a
    /// 40-row table with a linked formula in every cell, drawn twice, builds
    /// at most ONE scratch stack (one font, style and colour) — never one
    /// per formula or per draw. And every formula is still underlined.
    @MainActor
    func testLinkedFormulaUnderlinesCostOneMeasurementPerFont() {
        // Text beside each formula: its underline is AppKit's (the scratch).
        let rows = (1...40).map { _ in "| see [$x$](https://e.com) here |" }.joined(separator: "\n")
        let blocks = parse("| A |\n|---|\n" + rows)
        let measured = measure(blocks, math: paintingEngine(filled: 0.5))
        guard let string = measured.tables[blocks[0].id]?.string else { return XCTFail("no table") }
        let before = FittingMathAttachment.underlineScratchesBuiltForTesting
        let first = DrawnText(string, width: 600, scale: 2, theme: theme)
        _ = DrawnText(string, width: 600, scale: 1, theme: theme)
        XCTAssertLessThanOrEqual(FittingMathAttachment.underlineScratchesBuiltForTesting - before, 1)
        XCTAssertGreaterThanOrEqual(FittingMathAttachment.underlineScratchesBuiltForTesting, 1,
                                    "the text underline path was taken")
        let formulas = first.formulaRects()
        XCTAssertEqual(formulas.count, 40)
        for formula in formulas {
            let under = first.rows(in: (formula.minX + 1)...(formula.maxX - 1), below: formula.midY) {
                self.role($0) == "link"
            }
            XCTAssertFalse(under.isEmpty, "every formula is underlined")
        }
    }

    /// `string` laid out and drawn as a document row draws it: a text view
    /// with `DocumentSelectionLayoutManager`, the light appearance, into a
    /// bitmap at `scale` pixels per point.
    @MainActor
    private struct DrawnText {
        let string: NSAttributedString
        let textView: NSTextView
        let bitmap: NSBitmapImageRep
        let scale: CGFloat
        let height: CGFloat

        init(_ string: NSAttributedString, width: CGFloat, scale: CGFloat, theme: MarkdownTheme) {
            self.string = string
            self.scale = scale
            textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
            textView.configureForSelfSizing()
            textView.installDocumentSelectionLayoutManager()
            // As `TextBlockView`: the renderer's link look, not NSTextView's.
            textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
            textView.appearance = NSAppearance(named: .aqua)
            textView.drawsBackground = true
            textView.backgroundColor = NSColor(theme.backgroundColor)
            textView.textStorage?.setAttributedString(string)
            let layoutManager = textView.layoutManager!, container = textView.textContainer!
            layoutManager.ensureLayout(for: container)
            height = ceil(layoutManager.usedRect(for: container).height)
            textView.frame = NSRect(x: 0, y: 0, width: width, height: height)
            bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(width * scale),
                                      pixelsHigh: Int(height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: 0, bitsPerPixel: 0)!
            bitmap.size = NSSize(width: width, height: height)
            let (view, target) = (textView, bitmap)
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
                view.cacheDisplay(in: view.bounds, to: target)
            }
        }

        func rect(of text: String) -> NSRect {
            let range = (string.string as NSString).range(of: text)
            let layoutManager = textView.layoutManager!
            return layoutManager.boundingRect(forGlyphRange: layoutManager.glyphRange(forCharacterRange: range,
                                                                                      actualCharacterRange: nil),
                                              in: textView.textContainer!)
        }

        /// The laid-out box of every formula (an attachment glyph's location
        /// is its box's bottom-left corner).
        func formulaRects() -> [NSRect] {
            let layoutManager = textView.layoutManager!
            var rects: [NSRect] = []
            string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, range, _ in
                guard value != nil else { return }
                let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let location = layoutManager.location(forGlyphAt: glyph)
                let size = layoutManager.attachmentSize(forGlyphAt: glyph)
                rects.append(NSRect(x: fragment.minX + location.x, y: fragment.minY + location.y - size.height,
                                    width: size.width, height: size.height))
            }
            return rects
        }

        /// The last pixel row of the used line `formula` sits on.
        func lineBottomRow(of formula: NSRect) -> Int {
            let layoutManager = textView.layoutManager!
            let glyph = layoutManager.glyphIndex(for: NSPoint(x: formula.midX, y: formula.midY),
                                                 in: textView.textContainer!)
            let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
            return Int((used.maxY * scale).rounded()) - 1
        }

        func color(atPoint point: NSPoint) -> NSColor? {
            bitmap.colorAt(x: Int(point.x * scale), y: Int(point.y * scale))
        }

        /// Pixel rows below `y` (points) where at least 80 % of the pixels
        /// in `columns` (points) pass `test`.
        func rows(in columns: ClosedRange<CGFloat>, below y: CGFloat, where test: (NSColor?) -> Bool) -> [Int] {
            let x0 = Int((columns.lowerBound * scale).rounded(.up)), x1 = Int((columns.upperBound * scale).rounded(.down))
            guard x1 > x0 else { return [] }
            return (Int(y * scale)..<bitmap.pixelsHigh).filter { row in
                let hits = (x0..<x1).filter { test(bitmap.colorAt(x: $0, y: row)) }.count
                return Double(hits) >= 0.8 * Double(x1 - x0)
            }
        }
    }

    // MARK: - Heading baseline with a tall formula (seam review N1)

    /// `# $\frac{a}{b}$ Title`: the formula is taller than the heading's
    /// text, so TextKit sets the first baseline at its top — the copy button
    /// follows (`titleFirstBaseline(of:headerFont:shown:)`, the view's and
    /// the measurer's one call), equal to the laid-out baseline; the row's
    /// title inset uses it.
    @MainActor
    func testHeadingBaselineIncludesATallFormula() {
        for level in [1, 3, 6] {
            let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
            let attributed = renderer.renderHeader("$\\frac{a}{b}$ Title", level: level)
            let ns = BlockTextConverter.headingTitle(attributed, level: level, renderer: renderer, math: engine())
            let storage = NSTextStorage(attributedString: ns)
            let layoutManager = NSLayoutManager()
            storage.addLayoutManager(layoutManager)
            let container = NSTextContainer(size: NSSize(width: 2000, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            layoutManager.ensureLayout(for: container)
            // The baseline of the line's TEXT (an attachment glyph's own
            // location is its image's bottom, not the baseline).
            let text = layoutManager.glyphIndexForCharacter(at: (ns.string as NSString).range(of: "Title").location)
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: text, effectiveRange: nil)
            let laidOut = fragment.minY + layoutManager.location(forGlyphAt: text).y
            let headerFont = renderer.headerAppKitFont(level: level)
            let computed = BlockLayout.Heading.titleFirstBaseline(of: attributed, headerFont: headerFont,
                                                                  shown: { ns })
            XCTAssertEqual(computed, laidOut, accuracy: 0.01, "H\(level)")
            XCTAssertGreaterThan(computed, BlockLayout.Heading.titleFirstBaseline(of: attributed,
                                                                                  headerFont: headerFont),
                                 "H\(level): the formula is taller than the text")
            // A title without a formula never builds the shown string.
            let plain = renderer.renderHeader("Title", level: level)
            XCTAssertEqual(BlockLayout.Heading.titleFirstBaseline(of: plain, headerFont: headerFont,
                                                                  shown: { XCTFail("built"); return ns }),
                           BlockLayout.Heading.titleFirstBaseline(of: plain, headerFont: headerFont))
        }
    }

    // MARK: - What a quote body is made of (new API)

    /// `quotedBodyLines` — the screen and print share it. Without `$$` it is
    /// exactly the soft-break join.
    func testQuotedBodyLines() {
        typealias Line = MarkdownRenderer.QuotedBodyLine
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("$$\n\\frac{a}{b}\n$$", definitions: .none), [.displayMath(latex: "\\frac{a}{b}")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("$$ a + b $$", definitions: .none), [.displayMath(latex: "a + b")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("$$a$$\n$$b$$", definitions: .none),
                       [.displayMath(latex: "a"), .displayMath(latex: "b")], "GitHub: two display formulas")
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("$$\n\\begin{matrix} a \\\\\nb \\end{matrix}\n$$", definitions: .none),
                       [.displayMath(latex: "\\begin{matrix} a \\\\\nb \\end{matrix}")], "a LaTeX \\\\ is no hard break")
        // As the page draws the lines (1.17 review; GitHub: one paragraph
        // with an inline formula, as here until then; an empty `$$$$`
        // draws nothing).
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("Before\n$$E=mc^2$$\nafter", definitions: .none),
                       [.text("Before"), .displayMath(latex: "E=mc^2"), .text("after")])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("$$$$", definitions: .none), [])
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines("text\n\n$$\nz\n$$\n\nmore", definitions: .none),
                       [.text("text"), .blank, .displayMath(latex: "z"), .blank, .text("more")])
        let plain = "one\ntwo  \nthree\n\n- item\nlazy"
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(plain, definitions: .none),
                       MarkdownRenderer.joinSoftBreaks(plain.components(separatedBy: "\n"), definitions: .none)
                           .map { MarkdownRenderer.isBlankLine($0) ? Line.blank : Line.text($0) })
    }
}
