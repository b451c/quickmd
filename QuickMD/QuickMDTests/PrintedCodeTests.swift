import XCTest
import SwiftUI
import AppKit
import PDFKit

/// Code blocks in Print and Export as PDF are syntax-coloured as on screen
/// (v1.17, T3e; the owner's O10 c): the window's ONE highlighter decides the
/// tokens (`BlockTextConverter.codeTokens`), print colours them in the roles
/// of the theme the export uses — the light syntax palette in the standard
/// look (Print, and Export as PDF by default), the theme's own in a themed
/// export — and changes nothing but ink: the same characters, font, lines
/// and line boxes, so pagination is what it was. What the window draws
/// plain (a bare fence, the plain-text words) prints as before.
///
/// The printed code text is built in ExportOptions.swift (`PrintedCode`);
/// the export itself (`PDFExportManager`) runs here too: a coloured export
/// is compared with the same document whose code is plain, line by line and
/// by the page generator's own layout counters.
@MainActor
final class PrintedCodeTests: XCTestCase {

    private let nord = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
    private let solarizedLight = MarkdownTheme.theme(named: ThemeName.solarizedLight, colorScheme: .light)
    private let autoDark = MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .dark)

    /// The board's languages, each with every token role the generic
    /// highlighter knows, plus an unknown word (coloured on screen too).
    static let samples: [(language: String, code: String)] = [
        ("swift", """
            import Foundation
            // A tide table, read once.
            struct Tide { let height: Double }
            func high(_ tides: [Tide]) -> Double? {
                return tides.map { $0.height }.max() ?? nil  // 2 per day
            }
            let name = "Brest", count = 42
            """),
        ("python", """
            def tide(day: int) -> float:
                # twice a day
                return 2.0 * day if day > 0 else None
            print('high', tide(3), True)
            """),
        ("json", """
            {"port": "Brest", "high": [6.2, 6.8], "spring": true, "note": null}
            """),
        ("bash", """
            #!/bin/bash
            for port in Brest Calais; do
              echo "tide at $port" > /tmp/t.txt  # 2 runs
            done
            """),
        ("diff", """
            --- a/tide.swift
            +++ b/tide.swift
            @@ -1,3 +1,3 @@
            -let high = 6.2
            +let high = "6.8"
            """),
        ("foo", """
            const Port = "Brest"; return 12
            """),
    ]

    private var themes: [(String, ExportOptions)] {
        [("standard", .standard()), ("Nord", .documentTheme(nord)),
         ("Solarized Light", .documentTheme(solarizedLight)), ("Auto dark", .documentTheme(autoDark))]
    }

    /// Every token the window colours prints in the same ROLE, from the
    /// export's theme: the window's string and the printed one are compared
    /// range by range (the window's NSColor of the role, the printed
    /// SwiftUI colour of the role), and nothing else is coloured on paper —
    /// the rest takes the palette's code colour, as before.
    func testAPrintedCodeBlockHasTheWindowsTokensInTheExportsRoles() throws {
        for (label, options) in themes {
            let theme = options.theme
            for sample in Self.samples {
                let context = "\(label), \(sample.language)"
                let printed = try XCTUnwrap(PrintedCode.text(sample.code, language: sample.language, theme: theme),
                                            context)
                XCTAssertEqual(String(printed.characters), sample.code, context)
                let window = BlockTextConverter.highlightedCode(sample.code, language: sample.language,
                                                                theme: theme, fontScale: 1)
                let tokens = BlockTextConverter.codeTokens(sample.code, language: sample.language)
                XCTAssertFalse(tokens.isEmpty, context)
                XCTAssertEqual(Set(tokens.map(\.role)).count > 2, true, "\(context): several roles")
                var coloured = IndexSet()
                for token in tokens {
                    let tokenContext = "\(context): \((sample.code as NSString).substring(with: token.range))"
                    var effective = NSRange()
                    let windowColour = window.attribute(.foregroundColor, at: token.range.location,
                                                        effectiveRange: &effective) as? NSColor
                    XCTAssertEqual(windowColour, NSColor(token.role.color(in: theme)), "window " + tokenContext)
                    XCTAssertTrue(NSIntersectionRange(effective, token.range) == token.range, "window " + tokenContext)
                    let range = try XCTUnwrap(Range(token.range, in: printed), tokenContext)
                    let runs = printed[range].runs
                    XCTAssertEqual(runs.count, 1, "one run per token: " + tokenContext)
                    XCTAssertEqual(runs.first?[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self],
                                   token.role.color(in: theme), "print " + tokenContext)
                    coloured.insert(integersIn: Range(token.range)!)
                }
                // Outside the tokens: no colour of its own (the palette's).
                for run in printed.runs where run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self] != nil {
                    let range = NSRange(run.range, in: printed)
                    XCTAssertTrue(coloured.contains(integersIn: Range(range)!), "\(context): only tokens are coloured")
                }
            }
        }
    }

    /// Each role is its theme slot, by name (constraint 28: roles, never
    /// sRGB values).
    func testEachRoleIsItsThemeSlot() {
        for theme in MarkdownTheme.allBuiltInThemes + [autoDark] {
            XCTAssertEqual(CodeTokenRole.string.color(in: theme), theme.stringColor, theme.name)
            XCTAssertEqual(CodeTokenRole.comment.color(in: theme), theme.commentColor, theme.name)
            XCTAssertEqual(CodeTokenRole.number.color(in: theme), theme.numberColor, theme.name)
            XCTAssertEqual(CodeTokenRole.keyword.color(in: theme), theme.keywordColor, theme.name)
            XCTAssertEqual(CodeTokenRole.type.color(in: theme), theme.typeColor, theme.name)
        }
    }

    /// What the window draws plain prints exactly as before (`Text(code)`):
    /// a bare fence, the plain-text words, and a block with no token at all.
    func testWhatTheWindowDrawsPlainPrintsAsBefore() {
        let code = "let tide = \"high\" // 42"
        for language in ["", "text", "plaintext title=x", "TXT", "output", "log", "nohighlight"] {
            XCTAssertNil(PrintedCode.text(code, language: language, theme: MarkdownTheme.cached(for: .light)),
                         "``` \(language)")
            XCTAssertTrue(BlockTextConverter.codeTokens(code, language: language).isEmpty, language)
        }
        XCTAssertNil(PrintedCode.text("   \n  ", language: "swift", theme: MarkdownTheme.cached(for: .light)),
                     "nothing to colour")
        XCTAssertNotNil(PrintedCode.text(code, language: "swift", theme: MarkdownTheme.cached(for: .light)))
    }

    // MARK: The window is unchanged

    /// The window's highlighter as release/1.17 has it, colouring straight
    /// from its parts, frozen here as the reference for the split into
    /// token roles: strings and comments from `CodeStringsAndComments`
    /// (whichever starts first wins, fix/comment-with-string; its own pins
    /// are in RendererTests), then the same regexes in the same priority,
    /// each match coloured unless it overlaps an earlier one.
    private static func windowBeforeTheSplit(_ code: String, language: String, theme: MarkdownTheme,
                                             fontScale: CGFloat) -> NSAttributedString {
        let plain = BlockTextConverter.plainCode(code, theme: theme, fontScale: fontScale)
        guard BlockTextConverter.colorsCodeTokens(language: language) else { return plain }
        let result = NSMutableAttributedString(attributedString: plain)
        let fullRange = NSRange(location: 0, length: (code as NSString).length)
        var colored = IndexSet()
        func apply(_ pattern: String, _ color: Color) {
            let nsColor = NSColor(color)
            for match in try! NSRegularExpression(pattern: pattern).matches(in: code, range: fullRange) {
                guard let range = Range(match.range), !range.isEmpty, !colored.intersects(integersIn: range) else { continue }
                result.addAttribute(.foregroundColor, value: nsColor, range: match.range)
                colored.insert(integersIn: range)
            }
        }
        let spans = CodeStringsAndComments.scan(code, language: language)
        for (ranges, color) in [(spans.strings, theme.stringColor), (spans.comments, theme.commentColor)] {
            for range in ranges {
                result.addAttribute(.foregroundColor, value: NSColor(color), range: range)
                colored.insert(integersIn: Range(range)!)
            }
        }
        apply(#"\b\d+\.?\d*\b"#, theme.numberColor)
        apply(#"\b(func|function|def|class|struct|enum|let|var|const|if|else|for|while|return|import|from|pub|fn|async|await|try|catch|throw|new|self|this|nil|null|true|false|None|True|False)\b"#, theme.keywordColor)
        apply(#"\b[A-Z][a-zA-Z0-9]*\b"#, theme.typeColor)
        return result
    }

    /// `color` as drawn on each side (a dynamic system colour resolves per
    /// appearance), so two colours compare by what they paint.
    private static func painted(_ color: NSColor?) -> [CGFloat] {
        guard let color else { return [] }
        var result: [CGFloat] = []
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: name)!.performAsCurrentDrawingAppearance {
                let c = color.usingColorSpace(.sRGB) ?? color
                result += [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent]
            }
        }
        return result
    }

    /// Splitting the highlighter into token roles changed no colour on
    /// screen: for every bundled theme (light and dark), the board's
    /// languages, the plain words and an unknown word, at two zooms, the
    /// window's string is the release highlighter's — the same characters,
    /// the same font and the same painted colour on every character, so the
    /// same pixels. (The window's pixels before / after are also compared by
    /// the board's probe.)
    func testTheWindowsColoursAreThoseOfBeforeTheSplit() throws {
        let board = Self.samples.map(\.code).joined(separator: "\n")
        let codes = Self.samples.map { ($0.language, $0.code) } + [
            ("", board), ("text", board), ("plaintext", board), ("foo", board),
            ("swift", "let długość = \"żółw 🐢 潮汐\" // 1234 'x'\n\tvar Tide = nil -- end"),
            ("swift", (0..<300).map { "let height\($0) = \"Port \($0)\" // \($0 % 7) Tide" }.joined(separator: "\n")),
        ]
        var compared = 0
        for theme in MarkdownTheme.allBuiltInThemes + [autoDark] {
            for (language, code) in codes {
                for fontScale: CGFloat in [1, 1.5] {
                    let now = BlockTextConverter.highlightedCode(code, language: language, theme: theme, fontScale: fontScale)
                    let before = Self.windowBeforeTheSplit(code, language: language, theme: theme, fontScale: fontScale)
                    let context = "\(theme.name)\(theme.isDark ? " dark" : ""), ``` \(language), zoom \(fontScale)"
                    XCTAssertEqual(now.string, before.string, context)
                    var index = 0
                    while index < now.length {
                        var nowRange = NSRange(), beforeRange = NSRange()
                        let nowAttributes = now.attributes(at: index, effectiveRange: &nowRange)
                        let beforeAttributes = before.attributes(at: index, effectiveRange: &beforeRange)
                        XCTAssertEqual(nowAttributes[.font] as? NSFont, beforeAttributes[.font] as? NSFont, context)
                        XCTAssertEqual(Self.painted(nowAttributes[.foregroundColor] as? NSColor),
                                       Self.painted(beforeAttributes[.foregroundColor] as? NSColor),
                                       "\(context) at \(index): \((now.string as NSString).substring(with: nowRange))")
                        XCTAssertEqual(Set(nowAttributes.keys), Set(beforeAttributes.keys), context)
                        index = min(NSMaxRange(nowRange), NSMaxRange(beforeRange))
                        compared += 1
                    }
                }
            }
        }
        XCTAssertGreaterThan(compared, 10_000)
    }

    // MARK: Only the ink changes

    /// The printed code text as the printed block lays it out
    /// (`PrintedCode.codeText` in `printedBlock`, at the code box's text
    /// width), drawn into a PDF: its size, every line's box, its text layer.
    private func laidOut(_ code: String, colours: AttributedString?, options: ExportOptions,
                         width: CGFloat) throws -> (size: CGSize, lines: [CGRect], text: String) {
        let renderer = ImageRenderer(content: options.printedBlock(
            PrintedCode.codeText(code, colours: colours, options: options)
                .frame(maxWidth: .infinity, alignment: .leading),
            width: width))
        let data = NSMutableData()
        var box = CGRect.zero
        renderer.render { size, draw in
            box = CGRect(origin: .zero, size: size)
            guard let consumer = CGDataConsumer(data: data as CFMutableData),
                  let context = CGContext(consumer: consumer, mediaBox: &box, nil) else { return }
            context.beginPDFPage(nil)
            draw(context)
            context.endPDFPage()
            context.closePDF()
        }
        let pdf = try XCTUnwrap(PDFDocument(data: data as Data))
        let page = try XCTUnwrap(pdf.page(at: 0))
        let lines = page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine()
            .map { $0.bounds(for: page) } ?? []
        return (box.size, lines, page.string ?? "")
    }

    /// Colours only: the printed string carries no attribute but its token
    /// colours (no font, no paragraph style), and laid out as the printed
    /// block lays it out it is exactly as tall, wraps into the same lines at
    /// exactly the same y and height, and its text layer is the plain code's
    /// — the code box, and so every page, is what it was. A line's x and
    /// width may move by a few hundredths of a point (measured ≤ 0.07): each
    /// colour is its own text run in the PDF, positioned on its own; 0.1 pt
    /// is the bound. Wrapped lines, tabs, CJK, an emoji and Polish letters
    /// included, at the column's width and a narrow one.
    func testOnlyTheInkChanges() throws {
        let code = Self.samples.map(\.code).joined(separator: "\n") + """

            \tlet długość = "żółw 🐢 潮汐" // a long line that wraps in the narrow column, with 1234 and "a string" in it
            """
        for (label, options) in [themes[0], themes[1]] {
            let colours = try XCTUnwrap(PrintedCode.text(code, language: "swift", theme: options.theme), label)
            for run in colours.runs {
                XCTAssertNil(run[AttributeScopes.SwiftUIAttributes.FontAttribute.self], label)
                XCTAssertNil(run[AttributeScopes.AppKitAttributes.FontAttribute.self], label)
                XCTAssertNil(run.link, label)
            }
            for width: CGFloat in [512, 200] {
                let plain = try laidOut(code, colours: nil, options: options, width: width)
                let ink = try laidOut(code, colours: colours, options: options, width: width)
                XCTAssertEqual(ink.size, plain.size, "\(label) at \(width)")
                XCTAssertGreaterThan(plain.lines.count, 20, "\(label) at \(width): lines read")
                XCTAssertEqual(ink.lines.count, plain.lines.count, "\(label) at \(width): the same lines")
                for (index, (inked, plainLine)) in zip(ink.lines, plain.lines).enumerated() {
                    let line = "\(label) at \(width), line \(index)"
                    XCTAssertEqual(inked.minY, plainLine.minY, line + ": y")
                    XCTAssertEqual(inked.height, plainLine.height, line + ": height")
                    XCTAssertEqual(inked.minX, plainLine.minX, accuracy: 0.1, line + ": x")
                    XCTAssertEqual(inked.width, plainLine.width, accuracy: 0.1, line + ": width")
                }
                XCTAssertEqual(ink.text, plain.text, "\(label) at \(width): the text layer")
            }
        }
    }

    /// The tokens are inked on paper: drawn as the printed block draws its
    /// code, every role the sample has leaves pixels of its own hue — on the
    /// line from the code box to the role's colour, off the line from the
    /// box to the code colour, where every pixel of the plain code lies
    /// (antialiasing blends ink with the ground). A role whose colour is on
    /// that line (a grey comment over black code) cannot be told apart this
    /// way and is skipped.
    func testTheTokensAreInkedOnPaper() throws {
        let code = Self.samples[0].code
        for (label, options) in [themes[0], themes[1]] {
            let colours = try XCTUnwrap(PrintedCode.text(code, language: "swift", theme: options.theme))
            func pixels(_ colours: AttributedString?) throws -> NSBitmapImageRep {
                let renderer = ImageRenderer(content: options.printedBlock(
                    PrintedCode.codeText(code, colours: colours, options: options)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(options.palette.codeBackground),
                    width: 512))
                renderer.scale = 2
                let bitmap = NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage))
                return try XCTUnwrap(bitmap.converting(to: .sRGB, renderingIntent: .default))
            }
            let (inked, plain) = (try pixels(colours), try pixels(nil))
            let ground = Self.rgb(Self.resolved(options.palette.codeBackground, dark: options.isDark))
            let base = Self.rgb(Self.resolved(options.palette.codeText, dark: options.isDark))
            var checked = 0
            for role in Set(BlockTextConverter.codeTokens(code, language: "swift").map(\.role)) {
                let ink = Self.rgb(Self.resolved(role.color(in: options.theme), dark: options.isDark))
                guard Self.offLine(ink, ground, base) > 0.15 else { continue }
                XCTAssertGreaterThan(Self.count(ink, ground, base, in: inked), 3, "\(label): \(role) is inked")
                XCTAssertEqual(Self.count(ink, ground, base, in: plain), 0, "\(label): \(role) is not in the plain code")
                checked += 1
            }
            XCTAssertGreaterThanOrEqual(checked, 1, "\(label): a role told apart")
        }
    }

    private static func rgb(_ colour: NSColor) -> [CGFloat] {
        let c = colour.usingColorSpace(.sRGB) ?? colour
        return [c.redComponent, c.greenComponent, c.blueComponent]
    }

    /// How far `point` is from the segment `a`–`b` (RGB, each channel 0…1).
    private static func offLine(_ point: [CGFloat], _ a: [CGFloat], _ b: [CGFloat]) -> CGFloat {
        let ab = zip(b, a).map { $0 - $1 }, ap = zip(point, a).map { $0 - $1 }
        let length = ab.reduce(0) { $0 + $1 * $1 }
        let t = length > 0 ? max(0, min(1, zip(ap, ab).reduce(0) { $0 + $1.0 * $1.1 } / length)) : 0
        return sqrt(zip(ap, ab).reduce(0) { $0 + pow($1.0 - t * $1.1, 2) })
    }

    /// Pixels of `bitmap` that are ink of `colour` over `ground`: nearer the
    /// segment ground–colour than the segment ground–base, and off the
    /// latter by more than antialiasing puts there.
    private static func count(_ colour: [CGFloat], _ ground: [CGFloat], _ base: [CGFloat],
                              in bitmap: NSBitmapImageRep) -> Int {
        var found = 0
        for y in 0..<bitmap.pixelsHigh {
            for x in 0..<bitmap.pixelsWide {
                guard let pixel = bitmap.colorAt(x: x, y: y) else { continue }
                let p = [pixel.redComponent, pixel.greenComponent, pixel.blueComponent]
                let fromBase = offLine(p, ground, base)
                guard fromBase > 0.1, offLine(p, ground, colour) < fromBase / 2 else { continue }
                found += 1
            }
        }
        return found
    }

    // MARK: Once per block, in the one-pass export

    /// The export colours each code block ONCE, just before it is measured:
    /// `PrintedCode.ink(for:options:)` makes the block's ink only for a code
    /// block with tokens, the measuring call hands it to that block's view
    /// alone, and the renderer that measures the block draws it
    /// (`PrintedLayout.measureKeepingRenderer`, the one-pass generator). An
    /// export counts its inks (one per coloured code block); the export file
    /// is read: no printable view highlights by itself, and a diagram's
    /// fallback code prints as before (the window never shows it as a
    /// coloured code block).
    func testEachCodeBlockIsColouredOncePerExport() async throws {
        let markdown = """
            # Tides

            ```swift
            let high = 6.2
            ```

            ```text
            let plain = 1
            ```

            ```
            bare fence
            ```

            ```mermaid
            graph TD; A-->B
            ```
            """
        let options = ExportOptions.standard()
        let blocks = MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown)
        let inked = blocks.filter { PrintedCode.ink(for: $0, options: options) != nil }
        XCTAssertEqual(inked.count, 1, "only the coloured code block")
        guard case .codeBlock(_, "swift") = inked.first?.content else { return XCTFail("the swift block") }
        XCTAssertEqual(PrintedCode.ink(for: inked[0], options: options)?.text,
                       PrintedCode.text("let high = 6.2", language: "swift", theme: options.theme))

        let prepared = await PDFExportManager.prepare(documentText: markdown + "\n\n" + markdown, options: options)
        PrintedCodeInk.made.reset()
        XCTAssertNotNil(PDFExportManager.generateMultiPagePDF(prepared))
        XCTAssertEqual(PrintedCodeInk.made.count, 2, "one ink per coloured code block, never per slice")

        let export = try Self.exportSource()
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: export, range: NSRange(export.startIndex..., in: export)) ?? -1
        }
        XCTAssertEqual(count(#"PrintedCode\.ink\(for: block, options: options\)"#), 1, "one place makes an ink")
        XCTAssertEqual(count(#"MarkdownPrintableBlockView\([^;]*?codeInk: PrintedCode\.ink\(for: block, options: options\)\)[^;]*?measureKeepingRenderer"#), 1,
                       "made for the measuring call; its renderer draws the block")
        XCTAssertEqual(count(#"PrintableCodeBlockView\(code: code, language: language, options: options, ink: codeInk\)"#), 1,
                       "a code block takes its own ink")
        XCTAssertEqual(count(#"PrintableCodeBlockView\(code: source, language: "(mermaid|svg)", options: options\)"#), 2,
                       "a diagram's fallback prints as before")
        XCTAssertEqual(count(#"PrintedCode\.codeText\("#), 1, "the code box draws the printed code text")
        XCTAssertEqual(count(#"PrintedCode\.text\(|highlightedCode\(|codeTokens\("#), 0,
                       "no view highlights while it is drawn (once per block, never per slice)")
    }

    /// The export holds the inks of a page's blocks, not the document's
    /// (review rev-pc: every block's coloured string was built before page 1
    /// and kept to the end, 7.8 MB per 3 000-line Swift block): with 40
    /// coloured code blocks over many pages, the most inks alive at once is
    /// never more than the renderers the generator holds
    /// (`PrintedLayout.keptRenderers`, a page's blocks) and a fraction of the
    /// 40, and every ink is gone when the export returns.
    func testTheExportHoldsAPagesInksNotTheDocuments() async throws {
        let block = (0..<12).map { "let tide\($0) = \"Port \($0)\" // \($0) metres" }.joined(separator: "\n")
        let markdown = (0..<40).map { "Listing \($0):\n\n```swift\n\(block)\n```\n" }.joined(separator: "\n")
        let prepared = await PDFExportManager.prepare(documentText: markdown, options: .standard())
        let aliveBefore = PrintedCodeInk.alive.count
        PrintedCodeInk.made.reset()
        PrintedCodeInk.alive.reset()
        PrintedLayout.keptRenderers.reset()
        let pages = try autoreleasepool { () throws -> Int in
            let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(prepared))
            return try XCTUnwrap(PDFDocument(data: data)).pageCount
        }
        let mostInks = PrintedCodeInk.alive.most - aliveBefore
        XCTAssertGreaterThan(pages, 8, "the listings run over many pages")
        XCTAssertEqual(PrintedCodeInk.made.count, 40)
        XCTAssertLessThanOrEqual(mostInks, PrintedLayout.keptRenderers.most, "no more inks than kept renderers")
        XCTAssertLessThanOrEqual(mostInks * 4, 40, "a page's inks, not the document's: \(mostInks)")
        XCTAssertEqual(PrintedCodeInk.alive.count, aliveBefore, "every ink goes with its renderer")
    }

    /// The printed ink's walk stays linear in the tokens: one index walks
    /// forward over the string (8x the tokens costs about 8x; CostScaling,
    /// no clock).
    func testThePrintedInkWalkIsLinear() {
        let theme = MarkdownTheme.cached(for: .light)
        let cost = CostScaling.compare(small: 500, limit: 24) { lines in
            let code = (0..<lines).map { "let a\($0) = \"s\" + 42 // \($0) Tide" }.joined(separator: "\n")
            return { _ = PrintedCode.text(code, language: "swift", theme: theme) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 24, cost.description)
    }

    /// Every line of a PDF: its page, its box and its text (PDFKit).
    private static func lines(of data: Data) throws -> [(page: Int, box: CGRect, text: String)] {
        let pdf = try XCTUnwrap(PDFDocument(data: data))
        var result: [(Int, CGRect, String)] = []
        for index in 0..<pdf.pageCount {
            let page = try XCTUnwrap(pdf.page(at: index))
            for line in page.selection(for: page.bounds(for: .mediaBox))?.selectionsByLine() ?? [] {
                result.append((index, line.bounds(for: page), line.string ?? ""))
            }
        }
        return result
    }

    /// For each of `inks`, how many pixels of page `index` of a PDF (rastered
    /// at 1.5x over white) are that ink over `ground`: off the line from the
    /// ground to the code colour `base`, and nearer the line from the ground
    /// to the ink (`count(_:_:_:in:)`'s rule, on the page's raw bytes).
    private static func inkPixels(of inks: [NSColor], ground: NSColor, base: NSColor, pdf data: Data,
                                  page index: Int) throws -> [Int] {
        let page = try XCTUnwrap(PDFDocument(data: data)?.page(at: index))
        let box = page.bounds(for: .mediaBox)
        let scale: CGFloat = 1.5
        let (width, height) = (Int(box.width * scale), Int(box.height * scale))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -box.minX, y: -box.minY)
            page.draw(with: .mediaBox, to: context)
            return true
        }
        XCTAssertTrue(drawn)
        return inkCounts(in: bytes, of: inks, ground: ground, base: base)
    }

    /// For each of `inks`, how many pixels of `image` (drawn over white)
    /// are that ink over `ground` (`inkPixels(of:ground:base:pdf:page:)`'s
    /// rule, on the image's raw bytes).
    private static func inkPixels(of inks: [NSColor], ground: NSColor, base: NSColor, image: CGImage) throws -> [Int] {
        let (width, height) = (image.width, image.height)
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let space = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
        let drawn = bytes.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(data: raw.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.setFillColor(CGColor(srgbRed: 1, green: 1, blue: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        XCTAssertTrue(drawn)
        return inkCounts(in: bytes, of: inks, ground: ground, base: base)
    }

    /// The counting rule of `inkPixels`: off the line from the ground to the
    /// code colour `base`, and nearer the line from the ground to the ink.
    private static func inkCounts(in bytes: [UInt8], of inks: [NSColor], ground: NSColor, base: NSColor) -> [Int] {
        func vector(_ colour: NSColor) -> SIMD3<Double> {
            let c = rgb(colour)
            return SIMD3(Double(c[0]), Double(c[1]), Double(c[2]))
        }
        /// How far `p` is from the segment `a`–`b`.
        func distance(_ p: SIMD3<Double>, _ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double {
            let ab = b - a, ap = p - a
            let length = (ab * ab).sum()
            let t = length > 0 ? max(0, min(1, (ap * ab).sum() / length)) : 0
            let d = ap - t * ab
            return (d * d).sum().squareRoot()
        }
        let (g, b) = (vector(ground), vector(base))
        let targets = inks.map(vector)
        var found = [Int](repeating: 0, count: inks.count)
        for i in stride(from: 0, to: bytes.count, by: 4) {
            let p = SIMD3(Double(bytes[i]), Double(bytes[i + 1]), Double(bytes[i + 2])) / 255
            let fromBase = distance(p, g, b)
            guard fromBase > 0.1 else { continue }
            for (index, ink) in targets.enumerated() where distance(p, g, ink) < fromBase / 2 {
                found[index] += 1
            }
        }
        return found
    }

    /// A tall code block exported with colours is the same PDF as with none
    /// but for the ink: the same pages, cut at the same lines, every line at
    /// the same y and height with the same text (a line's x within 0.1 pt:
    /// each colour is its own text run), and it costs the page generator no
    /// more layouts — one measure per block (`PrintedLayout.measured`), no
    /// renderer made to draw (`drawingRenderers`), the same renders
    /// (`pool.renders`). "Without colours" is the same code under ```text,
    /// which the window and print draw plain: only the language label
    /// differs. And the colours reach the paper through the export itself:
    /// on a page of the listing every role told apart from the code colour
    /// leaves its own ink, which the plain export never has. Standard look
    /// and a themed one.
    func testATallColouredCodeBlockIsCutAndLaidOutAsAPlainOne() async throws {
        let code = (0..<160).map { index -> String in
            switch index % 4 {
            case 0: return "// line \(index): the tide table for \"Port \(index)\""
            case 1: return "let height\(index) = \(index % 97).\(index % 10)  // metres, a line long enough to wrap in the printed column once"
            case 2: return "func tide\(index)(day: Int) -> Double { return Double(day) * 0.5 }"
            default: return "struct Port\(index) { let name = \"Brest\"; var open = true }"
            }
        }.joined(separator: "\n")
        func document(_ language: String) -> String {
            "# Tides\n\nA paragraph before the listing.\n\n```\(language)\n\(code)\n```\n\nA paragraph after it.\n"
        }
        for options in [ExportOptions.standard(), .documentTheme(nord)] {
            var exports: [(data: Data, lines: [(page: Int, box: CGRect, text: String)], measured: Int, drawing: Int,
                           renders: Int)] = []
            for language in ["swift", "text"] {
                let prepared = await PDFExportManager.prepare(documentText: document(language), options: options)
                PrintedLayout.measured.reset()
                PrintedLayout.drawingRenderers.reset()
                PrintedLayout.pool.reset()
                let data = try XCTUnwrap(PDFExportManager.generateMultiPagePDF(prepared))
                exports.append((data, try Self.lines(of: data), PrintedLayout.measured.count,
                                PrintedLayout.drawingRenderers.count, PrintedLayout.pool.renders))
            }
            let (coloured, plain) = (exports[0], exports[1])
            let label = options.theme.name
            // The ink: page 2 is the listing's alone.
            let dark = options.isDark
            let ground = Self.over(Self.resolved(options.palette.codeBackground, dark: dark),
                                   Self.resolved(options.palette.page, dark: dark))
            let base = Self.resolved(options.palette.codeText, dark: dark)
            let roles = Set(BlockTextConverter.codeTokens(code, language: "swift").map(\.role)).filter {
                Self.offLine(Self.rgb(Self.resolved($0.color(in: options.theme), dark: dark)),
                             Self.rgb(ground), Self.rgb(base)) > 0.15
            }
            XCTAssertFalse(roles.isEmpty, "\(label): a role told apart")
            let inks = roles.map { Self.resolved($0.color(in: options.theme), dark: dark) }
            let colouredInk = try Self.inkPixels(of: inks, ground: ground, base: base, pdf: coloured.data, page: 1)
            let plainInk = try Self.inkPixels(of: inks, ground: ground, base: base, pdf: plain.data, page: 1)
            for (role, (inked, none)) in zip(roles, zip(colouredInk, plainInk)) {
                XCTAssertGreaterThan(inked, 3, "\(label): \(role) is inked in the export")
                XCTAssertEqual(none, 0, "\(label): \(role) is not in the plain export")
            }
            XCTAssertEqual(coloured.measured, plain.measured, "\(label): one measure per block")
            XCTAssertEqual(coloured.drawing, plain.drawing, "\(label): no renderer made to draw")
            XCTAssertEqual(coloured.renders, plain.renders, "\(label): the same renders")
            XCTAssertEqual(coloured.lines.count, plain.lines.count, "\(label): the same lines")
            XCTAssertGreaterThan(Set(plain.lines.map(\.page)).count, 2, "\(label): the listing is cut over pages")
            for (index, (a, b)) in zip(coloured.lines, plain.lines).enumerated() {
                let line = "\(label), line \(index): \(b.text.prefix(30))"
                XCTAssertEqual(a.page, b.page, line + ": page (the same cuts)")
                XCTAssertEqual(a.box.minY, b.box.minY, accuracy: 0.001, line + ": y")
                XCTAssertEqual(a.box.height, b.box.height, accuracy: 0.001, line + ": height")
                if a.text == "swift" && b.text == "text" { continue }   // the language label
                XCTAssertEqual(a.text, b.text, line + ": text")
                XCTAssertEqual(a.box.minX, b.box.minX, accuracy: 0.1, line + ": x")
            }
        }
    }

    private static func exportSource() throws -> String {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let text = try String(contentsOf: app.appendingPathComponent("MarkdownExport.swift"), encoding: .utf8)
        // Comments left out: a pattern named in prose is not a call.
        return text.components(separatedBy: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
            .joined(separator: "\n")
    }

    // MARK: Readable on paper

    /// WCAG relative luminance of an sRGB colour.
    private static func luminance(_ color: NSColor) -> CGFloat {
        guard let c = color.usingColorSpace(.sRGB) else { return 0 }
        func channel(_ v: CGFloat) -> CGFloat { v <= 0.03928 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * channel(c.redComponent) + 0.7152 * channel(c.greenComponent) + 0.0722 * channel(c.blueComponent)
    }

    static func contrast(_ a: NSColor, _ b: NSColor) -> CGFloat {
        let (la, lb) = (luminance(a), luminance(b))
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// `color` resolved on a side (dynamic system colours), in sRGB.
    static func resolved(_ color: Color, dark: Bool) -> NSColor {
        var result = NSColor(color)
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            result = NSColor(color).usingColorSpace(.sRGB) ?? NSColor(color)
        }
        return result
    }

    /// `top` over `bottom` (alpha compositing), opaque.
    static func over(_ top: NSColor, _ bottom: NSColor) -> NSColor {
        guard let t = top.usingColorSpace(.sRGB), let b = bottom.usingColorSpace(.sRGB) else { return top }
        let a = t.alphaComponent
        return NSColor(srgbRed: t.redComponent * a + b.redComponent * (1 - a),
                       green: t.greenComponent * a + b.greenComponent * (1 - a),
                       blue: t.blueComponent * a + b.blueComponent * (1 - a), alpha: 1)
    }

    /// The printed ground of code (the palette's code box over its page)
    /// and the window's (the theme's code background over its document
    /// background), and each role's contrast on both: paper is never less
    /// readable than the window, and every token role reads on paper at the
    /// floor the window's palettes keep (`ReadableRoles`, theme-contrast),
    /// for the standard look and a themed export in every bundled theme. No
    /// colour is invented for paper: the corrected theme slots print as the
    /// window draws them.
    func testEveryTokenIsAsReadableOnPaperAsInTheWindow() {
        var looks: [(String, ExportOptions, MarkdownTheme)] = [("standard", .standard(), MarkdownTheme.cached(for: .light))]
        for theme in MarkdownTheme.allBuiltInThemes + [autoDark] {
            looks.append((theme.name + (theme.isDark ? " dark" : ""), .documentTheme(theme), theme))
        }
        for (label, options, window) in looks {
            let dark = options.isDark
            let paper = Self.over(Self.resolved(options.palette.codeBackground, dark: dark),
                                  Self.resolved(options.palette.page, dark: dark))
            let screen = Self.over(Self.resolved(window.codeBackgroundColor, dark: window.isDark),
                                   Self.resolved(window.backgroundColor, dark: window.isDark))
            for role in CodeTokenRole.allCases {
                let ink = Self.resolved(role.color(in: options.theme), dark: dark)
                let windowInk = Self.resolved(role.color(in: window), dark: window.isDark)
                XCTAssertGreaterThanOrEqual(Self.contrast(ink, paper) + 0.005, Self.contrast(windowInk, screen),
                                            "\(label): \(role)")
                XCTAssertGreaterThanOrEqual(Self.contrast(ink, paper) + 0.005, MathColorRule.minimumContrast,
                                            "\(label): \(role) reads on its printed code ground")
            }
        }
    }


    // MARK: A quote's or an alert's code (1.17, D52)

    /// A quote's body: a fenced block per sample, then a plain-text block
    /// and a bare fence, a line of text between each two.
    private static var quotedSamples: String {
        let fences = samples.map { "```\($0.language)\n\($0.code)\n```" }
            + ["```text\nlet plain = \"text\" // 1\n```", "```\nlet bare = \"fence\" // 2\n```"]
        return fences.joined(separator: "\ntext between\n").components(separatedBy: "\n")
            .map { "> " + $0 }.joined(separator: "\n")
    }

    /// The quote's or alert's body of `block`.
    private static func content(_ block: MarkdownBlock) -> String? {
        switch block.content {
        case .blockquote(let content, _), .alert(_, let content): return content
        default: return nil
        }
    }

    /// A fenced block in a quote or an alert prints in the window's token
    /// colours (D52: "code in Print and every exported PDF has the window's
    /// syntax colours"), in the export's roles: the block's printed ink
    /// (`PrintedCode.ink`, made by the page generator) holds one entry per
    /// fenced block of the body, in order — the window's tokens
    /// (`codeTokens`, the ones `paintingQuotedCode` paints in the window) in
    /// the roles of the export's theme, on exactly the characters the
    /// printed box draws (`printedQuotedBody`'s `.code`, numbered by `box`);
    /// a plain-text block and a bare fence none (printed as before, as the
    /// window draws them plain). A body with no fence, or only plain ones,
    /// has no ink. Until the merge with the release (a76afa3) a quote's code
    /// printed without token colours (950401d: the box only).
    func testAQuotesCodePrintsTheWindowsTokensInTheExportsRoles() throws {
        for head in ["", "> [!TIP]\n"] {
            let markdown = head + Self.quotedSamples
            for (label, options) in themes {
                let context = "\(label)\(head.isEmpty ? "" : ", alert")"
                let blocks = MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown)
                XCTAssertEqual(blocks.count, 1, context)
                let block = try XCTUnwrap(blocks.first, context)
                let content = try XCTUnwrap(Self.content(block), context)
                let ink = try XCTUnwrap(PrintedCode.ink(for: block, options: options), context)
                let boxes = MarkdownRenderer(theme: options.theme).printedQuotedBody(content)
                    .compactMap { line -> (code: String, box: Int)? in
                        guard case .code(let code, _, let box) = line else { return nil }
                        return (code, box)
                    }
                XCTAssertEqual(boxes.map(\.box), Array(0..<(Self.samples.count + 2)), context)
                XCTAssertEqual(ink.boxes.count, boxes.count, context)
                for (index, printed) in boxes.enumerated() where index < Self.samples.count {
                    let sample = Self.samples[index]
                    XCTAssertEqual(printed.code, sample.code, "\(context), \(sample.language)")
                    let colours = try XCTUnwrap(ink.colours(ofBox: printed.box), "\(context), \(sample.language)")
                    XCTAssertEqual(String(colours.characters), printed.code, "\(context), \(sample.language)")
                    XCTAssertEqual(colours, PrintedCode.text(sample.code, language: sample.language, theme: options.theme),
                                   "\(context), \(sample.language): the window's tokens in the export's roles")
                }
                XCTAssertNil(ink.colours(ofBox: Self.samples.count), "\(context): ```text prints plain")
                XCTAssertNil(ink.colours(ofBox: Self.samples.count + 1), "\(context): a bare fence prints plain")
                XCTAssertNil(ink.colours(ofBox: Self.samples.count + 2), "\(context): no such box")
            }
        }
        let options = ExportOptions.standard()
        for markdown in ["> a quote with `code`", "> ```text\n> let plain = 1\n> ```", "> [!NOTE]\n> ```\n> let bare = 1\n> ```",
                         "> ~~~\n> let bare = 1\n> ~~~"] {
            let block = try XCTUnwrap(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(markdown).first)
            XCTAssertNil(PrintedCode.ink(for: block, options: options), markdown.debugDescription)
        }
    }

    /// Every token role reads on a quoted code box's printed ground, at the
    /// floor the window's palettes keep (`MathColorRule.minimumContrast`,
    /// 4.5 : 1), as a code block's tokens do on theirs
    /// (`testEveryTokenIsAsReadableOnPaperAsInTheWindow`): in the standard
    /// look and a themed export in every bundled theme, in a quote and in
    /// each alert. The box's ground is the palette's code background over
    /// what the box stands on: the quote's own box (`quoteBackground`, the
    /// standard look only) or an alert's tint (`formulaAlert`), over the
    /// page — the page alone for a code block. With an opaque code
    /// background the two grounds are the same colour.
    func testEveryTokenReadsOnAQuotesPrintedCodeGround() {
        var looks: [(String, ExportOptions)] = [("standard", .standard())]
        for theme in MarkdownTheme.allBuiltInThemes + [autoDark] {
            looks.append((theme.name + (theme.isDark ? " dark" : ""), .documentTheme(theme)))
        }
        for (label, options) in looks {
            let dark = options.isDark
            let page = Self.resolved(options.palette.page, dark: dark)
            let code = Self.resolved(options.palette.codeBackground, dark: dark)
            var grounds: [(String, NSColor)] = [
                ("quote", Self.over(code, options.palette.quoteBox
                    ? Self.over(Self.resolved(options.palette.quoteBackground, dark: dark), page) : page)),
            ]
            for kind in AlertKind.allCases {
                grounds.append(("\(kind) alert", Self.over(code, options.palette.formulaAlert(kind))))
            }
            for (where_, ground) in grounds {
                for role in CodeTokenRole.allCases {
                    let ink = Self.resolved(role.color(in: options.theme), dark: dark)
                    XCTAssertGreaterThanOrEqual(Self.contrast(ink, ground) + 0.005, MathColorRule.minimumContrast,
                                                "\(label), \(where_): \(role) on the quoted code's printed ground")
                }
            }
        }
    }

    /// The colours reach the quote's printed box: the block drawn as the
    /// page generator draws it (`MarkdownPrintableBlockView` with the
    /// block's ink, `printedBlock`) has pixels of every role the code holds
    /// that can be told apart from the code colour, which the same block
    /// drawn without an ink does not; and the ink changes nothing else —
    /// the same size, so the same pages. A quote and an alert, the
    /// standard look and Nord.
    func testAQuotesPrintedCodeIsInkedAndOnlyTheInkChanges() throws {
        let code = Self.samples[0].code
        let fence = "> Run:\n> ```swift\n" + code.components(separatedBy: "\n").map { "> " + $0 }.joined(separator: "\n")
            + "\n> ```\n> after"
        for head in ["", "> [!TIP]\n"] {
            for (label, options) in [themes[0], themes[1]] {
                let context = "\(label)\(head.isEmpty ? "" : ", alert")"
                let block = try XCTUnwrap(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(head + fence).first)
                let ink = try XCTUnwrap(PrintedCode.ink(for: block, options: options), context)
                func pixels(_ ink: PrintedCodeInk?) throws -> CGImage {
                    let renderer = ImageRenderer(content: options.printedBlock(
                        MarkdownPrintableBlockView(block: block, options: options, codeInk: ink)
                            .background(options.palette.page), width: 512))
                    renderer.scale = 2
                    return try XCTUnwrap(renderer.cgImage)
                }
                let (inked, plain) = (try pixels(ink), try pixels(nil))
                XCTAssertEqual(inked.width, plain.width, "\(context): only the ink changes")
                XCTAssertEqual(inked.height, plain.height, "\(context): only the ink changes")
                let dark = options.isDark
                let ground = Self.over(Self.resolved(options.palette.codeBackground, dark: dark),
                                       Self.resolved(options.palette.page, dark: dark))
                let base = Self.resolved(options.palette.codeText, dark: dark)
                let roles = Array(Set(BlockTextConverter.codeTokens(code, language: "swift").map(\.role)).filter {
                    Self.offLine(Self.rgb(Self.resolved($0.color(in: options.theme), dark: dark)), Self.rgb(ground),
                                 Self.rgb(base)) > 0.15
                })
                XCTAssertFalse(roles.isEmpty, "\(context): a role told apart")
                let inks = roles.map { Self.resolved($0.color(in: options.theme), dark: dark) }
                let withInk = try Self.inkPixels(of: inks, ground: ground, base: base, image: inked)
                let without = try Self.inkPixels(of: inks, ground: ground, base: base, image: plain)
                for (role, (inkedCount, plainCount)) in zip(roles, zip(withInk, without)) {
                    XCTAssertGreaterThan(inkedCount, plainCount + 3, "\(context): \(role) is inked in the quote's box")
                }
            }
        }
    }

    /// The export colours a quote's code ONCE, as a code block's: one ink
    /// per block with coloured code — a quote holding two coloured boxes,
    /// an alert, a code block — never per box or per slice, none for a
    /// quote whose only code is plain; and the colours reach the PDF (every
    /// role the quotes' code holds that can be told apart leaves its ink on
    /// the page, which the same document with plain code never has).
    func testAQuotesCodeIsColouredOncePerExport() async throws {
        func document(_ language: String) -> String {
            """
            > Run:
            > ```\(language)
            > let tide = "high" // 6.2 metres
            > ```
            > then
            > ```\(language)
            > struct Port { var name = "Brest" }
            > ```

            > [!NOTE]
            > ```\(language)
            > func high() -> Double { return 6.8 }
            > ```

            > ```text
            > let plain = "text"
            > ```

            ```\(language)
            let count = 42
            ```
            """
        }
        let options = ExportOptions.standard()
        var datas: [Data] = []
        for language in ["swift", "text"] {
            let prepared = await PDFExportManager.prepare(documentText: document(language), options: options)
            PrintedCodeInk.made.reset()
            datas.append(try XCTUnwrap(PDFExportManager.generateMultiPagePDF(prepared)))
            XCTAssertEqual(PrintedCodeInk.made.count, language == "swift" ? 3 : 0,
                           "\(language): one ink per block with coloured code")
        }
        let code = "let tide = \"high\" // 6.2 metres\nstruct Port { var name = \"Brest\" }\nfunc high() -> Double { return 6.8 }"
        let ground = Self.over(Self.resolved(options.palette.codeBackground, dark: false),
                               Self.resolved(options.palette.page, dark: false))
        let base = Self.resolved(options.palette.codeText, dark: false)
        let roles = Set(BlockTextConverter.codeTokens(code, language: "swift").map(\.role)).filter {
            Self.offLine(Self.rgb(Self.resolved($0.color(in: options.theme), dark: false)), Self.rgb(ground),
                         Self.rgb(base)) > 0.15
        }
        XCTAssertFalse(roles.isEmpty, "a role told apart")
        let inks = roles.map { Self.resolved($0.color(in: options.theme), dark: false) }
        let coloured = try Self.inkPixels(of: inks, ground: ground, base: base, pdf: datas[0], page: 0)
        let plain = try Self.inkPixels(of: inks, ground: ground, base: base, pdf: datas[1], page: 0)
        for (role, (inked, none)) in zip(roles, zip(coloured, plain)) {
            XCTAssertGreaterThan(inked, none + 3, "\(role) is inked in the export")
        }
    }
}
