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
/// `MarkdownExport.swift` is not in this target: the printed code text is
/// built here (`PrintedCode`, ExportOptions.swift) and the export's call
/// sites are read (`testEachCodeBlockIsColouredOncePerExport`).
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

    /// The highlighter as it was before its tokens got roles (1.16 to
    /// 34686c7), frozen here as the reference: the same regexes in the same
    /// priority, each match coloured unless it overlaps an earlier one.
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
        apply(#"\"[^\"]*\"|'[^']*'"#, theme.stringColor)
        apply(#"(//.*|#.*|--.*)"#, theme.commentColor)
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
    /// window's string is the frozen highlighter's — the same characters,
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

    // MARK: Once per block, before the passes

    /// The export colours each code block ONCE, before its two passes and
    /// every page slice: `colours(for:options:)` keys the coloured strings
    /// by block, only for code blocks with tokens. The export file is read:
    /// it calls it once, hands the result to both passes, and no printable
    /// view highlights by itself; a diagram's fallback code prints as before
    /// (the window never shows it as a coloured code block).
    func testEachCodeBlockIsColouredOncePerExport() throws {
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
        let colours = PrintedCode.colours(for: blocks, options: options)
        let swift = try XCTUnwrap(blocks.first { if case .codeBlock(_, "swift") = $0.content { return true }; return false })
        XCTAssertEqual(Array(colours.keys), [swift.id], "only the coloured code block")
        XCTAssertEqual(colours[swift.id], PrintedCode.text("let high = 6.2", language: "swift", theme: options.theme))

        let export = try Self.exportSource()
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: export, range: NSRange(export.startIndex..., in: export)) ?? -1
        }
        XCTAssertEqual(count(#"let codeColours = PrintedCode\.colours\(for: blocks, options: options\)"#), 1,
                       "once per export, from the blocks both passes draw")
        XCTAssertEqual(count(#"MarkdownPrintableBlockView\([^;]*?codeColours: codeColours"#), 2,
                       "both passes draw the same colours")
        XCTAssertEqual(count(#"PrintableCodeBlockView\(code: code, language: language, options: options,\s*colours: codeColours\[block\.id\]\)"#), 1,
                       "a code block takes its precomputed colours")
        XCTAssertEqual(count(#"PrintableCodeBlockView\(code: source, language: "(mermaid|svg)", options: options\)"#), 2,
                       "a diagram's fallback prints as before")
        XCTAssertEqual(count(#"PrintedCode\.codeText\("#), 1, "the code box draws the printed code text")
        XCTAssertEqual(count(#"PrintedCode\.text\(|highlightedCode\(|codeTokens\("#), 0,
                       "no view highlights while it is drawn (once per block, never per slice)")
    }

    /// A block taller than a page is laid out ONCE per export: its
    /// measuring renderer is kept and draws every one of its slices (a new
    /// renderer per slice lays the view out again — a coloured 3 000-line
    /// code block cost 19× release that way, measured; kept, 0.78×). The
    /// export file is read: tall renderers are kept by block id from the
    /// measuring pass, taken by the drawing pass, and a block's consecutive
    /// slices share the one renderer.
    func testATallBlockIsLaidOutOncePerExport() throws {
        let export = try Self.exportSource()
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: export, range: NSRange(export.startIndex..., in: export)) ?? -1
        }
        XCTAssertEqual(count(#"if size\.height > contentHeight \{ tallRenderers\[block\.id\] = renderer \}"#), 1,
                       "the measuring pass keeps a tall block's renderer")
        XCTAssertEqual(count(#"else if let measured = tallRenderers\.removeValue\(forKey: segment\.block\.id\)"#), 1,
                       "the drawing pass takes it")
        XCTAssertEqual(count(#"if let current = sliced, current\.id == segment\.block\.id \{\s*renderer = current\.renderer"#), 1,
                       "the block's next slices reuse it")
        XCTAssertEqual(count(#"ImageRenderer\(content: AnyView\(blockView\)\)"#), 2,
                       "one renderer type for both passes")
        XCTAssertEqual(count(#"ImageRenderer\("#), 2, "no other renderer of a block")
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
    /// readable than the window, for the standard look and every bundled
    /// theme. (Contrast is reported per theme in the board's notes; no
    /// colour is invented for paper.)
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
            }
        }
    }
}
