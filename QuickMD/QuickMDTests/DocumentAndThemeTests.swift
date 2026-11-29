import AppKit
import SwiftUI
import XCTest

/// Document decoding/normalization + custom-theme validation tests.
final class DocumentAndThemeTests: XCTestCase {

    // MARK: - Line ending normalization (single point: MarkdownDocument)

    func testCRLFNormalizedToLF() {
        XCTAssertEqual(MarkdownDocument.normalizeLineEndings("a\r\nb\r\n"), "a\nb\n")
    }

    func testLoneCRNormalizedToLF() {
        XCTAssertEqual(MarkdownDocument.normalizeLineEndings("a\rb"), "a\nb")
    }

    func testLFOnlyInputUntouched() {
        let input = "a\nb\nc"
        XCTAssertEqual(MarkdownDocument.normalizeLineEndings(input), input)
    }

    func testMixedLineEndings() {
        XCTAssertEqual(MarkdownDocument.normalizeLineEndings("a\r\nb\rc\nd"), "a\nb\nc\nd")
    }

    // MARK: - Encoding fallbacks

    func testDecodeUTF8() {
        let data = "zażółć # heading".data(using: .utf8)!
        XCTAssertEqual(MarkdownDocument.decode(data), "zażółć # heading")
    }

    func testDecodeUTF16LittleEndianWithBOM() {
        var data = Data([0xFF, 0xFE])  // UTF-16 LE BOM
        data.append("hello".data(using: .utf16LittleEndian)!)
        XCTAssertEqual(MarkdownDocument.decode(data), "hello")
    }

    func testDecodeUTF16BigEndianWithBOM() {
        var data = Data([0xFE, 0xFF])  // UTF-16 BE BOM
        data.append("hello".data(using: .utf16BigEndian)!)
        XCTAssertEqual(MarkdownDocument.decode(data), "hello")
    }

    func testDecodeLatin1Fallback() {
        // 0xE9 = "é" in Latin-1; invalid as standalone UTF-8
        let data = Data([0x63, 0x61, 0x66, 0xE9])  // "café" in Latin-1
        XCTAssertEqual(MarkdownDocument.decode(data), "café")
    }

    // MARK: - Custom theme hex validation

    func testValidHexFormats() {
        XCTAssertTrue(CustomThemeDTO.isValidHexColor("AABBCC"))
        XCTAssertTrue(CustomThemeDTO.isValidHexColor("#AABBCC"))
        XCTAssertTrue(CustomThemeDTO.isValidHexColor("aabbccdd"))
        XCTAssertTrue(CustomThemeDTO.isValidHexColor(" #AABBCC "))
    }

    func testInvalidHexFormats() {
        XCTAssertFalse(CustomThemeDTO.isValidHexColor("AABBC"))      // 5 digits
        XCTAssertFalse(CustomThemeDTO.isValidHexColor("AABBCCD"))    // 7 digits
        XCTAssertFalse(CustomThemeDTO.isValidHexColor("GGHHII"))     // non-hex chars
        XCTAssertFalse(CustomThemeDTO.isValidHexColor(""))
    }

    // MARK: - Custom theme DTO validation

    private func dto(name: String, background: String = "FFFFFF") throws -> CustomThemeDTO {
        let json = """
        {
            "name": "\(name)", "isDark": false,
            "textColor": "000000", "secondaryTextColor": "666666",
            "linkColor": "0000FF", "blockquoteColor": "888888",
            "backgroundColor": "\(background)", "codeBackgroundColor": "F0F0F0",
            "headerBackgroundColor": "E0E0E0", "borderColor": "CCCCCC",
            "keywordColor": "990099", "stringColor": "996600",
            "commentColor": "666666", "numberColor": "229922",
            "typeColor": "116699", "checkboxColor": "00AA00"
        }
        """
        return try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
    }

    func testValidThemePassesValidation() throws {
        XCTAssertNil(try dto(name: "My Theme").validationError)
    }

    func testInvalidColorFieldIsNamedInError() throws {
        let error = try dto(name: "My Theme", background: "ZZZ").validationError
        XCTAssertNotNil(error)
        XCTAssertTrue(error?.contains("backgroundColor") == true)
    }

    func testBuiltInNameCollisionRejected() throws {
        XCTAssertNotNil(try dto(name: "Dracula").validationError,
            "custom theme shadowed by a built-in name must be rejected, not silently unselectable")
        XCTAssertNotNil(try dto(name: "Auto").validationError)
    }

    // MARK: - Built-in theme resolution

    func testBuiltInThemeResolution() {
        XCTAssertEqual(MarkdownTheme.theme(named: "Dracula", colorScheme: .light).name, "Dracula")
        XCTAssertTrue(MarkdownTheme.theme(named: "Dracula", colorScheme: .light).isDark)
        XCTAssertEqual(MarkdownTheme.theme(named: "Auto", colorScheme: .dark).isDark, true)
        XCTAssertEqual(MarkdownTheme.theme(named: "Auto", colorScheme: .light).isDark, false)
    }

    /// The window takes the theme's side (light theme on a dark Mac drew a white
    /// title and dark window buttons on a light background); Auto and names
    /// that no longer resolve follow the system, as `theme(named:)` does.
    func testWindowAppearanceFollowsTheTheme() {
        XCTAssertNil(MarkdownTheme.windowColorScheme(forThemeNamed: ThemeName.auto))
        XCTAssertNil(MarkdownTheme.windowColorScheme(forThemeNamed: "No Such Theme 4f2a"))
        XCTAssertEqual(MarkdownTheme.windowColorScheme(forThemeNamed: ThemeName.github), .light)
        XCTAssertEqual(MarkdownTheme.windowColorScheme(forThemeNamed: ThemeName.solarizedLight), .light)
        XCTAssertEqual(MarkdownTheme.windowColorScheme(forThemeNamed: ThemeName.dracula), .dark)
        for name in ThemeName.allBuiltIn where name != ThemeName.auto {
            let theme = MarkdownTheme.theme(named: name, colorScheme: .light)
            XCTAssertEqual(MarkdownTheme.windowColorScheme(forThemeNamed: name),
                           theme.isDark ? .dark : .light, name)
        }
    }
}

/// A theme's colour roles as they must be drawn to read (`ReadableRoles`,
/// audit of 2026-11-27): text at 4.5 : 1 on each ground it is drawn on, the
/// checked box at 3 : 1; the formula colours' rule (lightness only, hue
/// kept). Roles and ratios only, each palette on its own side.
final class ReadableRolesTests: XCTestCase {

    func builtInThemes() -> [MarkdownTheme] {
        ThemeName.allBuiltIn.flatMap { name in
            name == ThemeName.auto
                ? [MarkdownTheme.theme(named: name, colorScheme: .light), MarkdownTheme.theme(named: name, colorScheme: .dark)]
                : [MarkdownTheme.theme(named: name, colorScheme: .light)]
        }
    }

    func onItsSide(_ theme: MarkdownTheme, _ body: () -> Void) {
        NSAppearance(named: theme.isDark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance(body)
    }

    func label(_ theme: MarkdownTheme) -> String { "\(theme.name)\(theme.isDark ? " dark" : " light")" }

    func contrast(_ color: NSColor, _ ground: NSColor) -> CGFloat { MathColorRule.contrast(color, on: ground) ?? 0 }

    func worst(_ color: NSColor, _ grounds: [NSColor]) -> CGFloat { grounds.map { contrast(color, $0) }.min() ?? 0 }

    /// The same sRGB colour (components within a 16-bit step).
    func same(_ a: NSColor, _ b: NSColor) -> Bool {
        guard let x = a.usingColorSpace(.sRGB), let y = b.usingColorSpace(.sRGB) else { return false }
        return zip([x.redComponent, x.greenComponent, x.blueComponent, x.alphaComponent],
                   [y.redComponent, y.greenComponent, y.blueComponent, y.alphaComponent]).allSatisfy { abs($0 - $1) < 1e-5 }
    }

    /// Every role at its minimum on every ground of `theme`.
    func assertReads(_ theme: MarkdownTheme, file: StaticString = #filePath, line: UInt = #line) {
        for role in ReadableRoles.Role.allCases {
            let color = NSColor(ReadableRoles.color(of: role, in: theme))
            for (index, ground) in ReadableRoles.grounds(of: role, in: theme).enumerated() {
                XCTAssertGreaterThanOrEqual(contrast(color, ground), ReadableRoles.minimumContrast(of: role),
                                            "\(label(theme)): \(role) on ground \(index)", file: file, line: line)
            }
        }
    }

    // MARK: The rule

    /// A colour that reads on all its grounds comes back as the very
    /// object: nothing is computed into what the author wrote.
    func testAColourThatReadsIsDrawnAsWritten() {
        let theme = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .light)
        let grounds = ReadableRoles.grounds(of: .text, in: theme)
        let text = NSColor(theme.textColor)
        XCTAssertGreaterThanOrEqual(worst(text, grounds), 4.5, "precondition")
        XCTAssertTrue(ReadableRoles.floored(text, on: grounds) === text)
    }

    /// A colour that does not read keeps its hue, and only its lightness
    /// moves, until its WORST ground reaches the minimum, exactly: a
    /// lighter colour on a dark ground, a darker one on a light ground.
    func testAColourThatDoesNotReadMovesOnlyItsLightnessUntilTheWorstGroundReads() throws {
        for name in [ThemeName.nord, ThemeName.solarizedLight] {
            let theme = MarkdownTheme.theme(named: name, colorScheme: .light)
            let grounds = ReadableRoles.grounds(of: .secondaryText, in: theme)
            let page = try XCTUnwrap(grounds.first?.usingColorSpace(.sRGB))
            // A tone close to the page's own: the page shifted a fifth of the way to the far end.
            let faint = try XCTUnwrap(page.blended(withFraction: 0.2, of: theme.isDark ? .white : .black))
            XCTAssertLessThan(worst(faint, grounds), 2, "precondition: \(name)")
            let drawn = ReadableRoles.floored(faint, on: grounds)
            XCTAssertEqual(worst(drawn, grounds), 4.5, accuracy: 0.02, "\(name): exactly as far as 4.5 on the worst ground")
            XCTAssertEqual(MathColorRule.OKLCH(drawn).hue, MathColorRule.OKLCH(faint).hue, accuracy: 0.05, "\(name): hue")
            XCTAssertEqual(MathColorRule.OKLCH(drawn).lightness > MathColorRule.OKLCH(faint).lightness, theme.isDark,
                           "\(name): lighter on a dark page, darker on a light one")
        }
    }

    /// The checked box shows a state, not text: WCAG's 3 : 1 for non-text,
    /// and the same rule reaches it exactly.
    func testTheCheckedBoxNeedsThreeToOne() throws {
        XCTAssertEqual(ReadableRoles.minimumContrast(of: .checkbox), 3)
        for role in ReadableRoles.Role.allCases where role != .checkbox {
            XCTAssertEqual(ReadableRoles.minimumContrast(of: role), MathColorRule.minimumContrast, "\(role)")
        }
        let theme = MarkdownTheme.theme(named: ThemeName.github, colorScheme: .light)
        let page = try XCTUnwrap(MathGround.page(theme).usingColorSpace(.sRGB))
        let faint = try XCTUnwrap(page.blended(withFraction: 0.15, of: .black))
        let drawn = ReadableRoles.floored(faint, on: [page], minimum: 3)
        XCTAssertEqual(contrast(drawn, page), 3, accuracy: 0.02)
    }

    /// The grounds are the ones the views paint, the page first: the
    /// secondary colour also on the code background (the code label), the
    /// text colour on the header band and every alert tint, the keyword
    /// colour on the page too (Source Edit's heading tint).
    func testTheGroundsAreThePageTheCodeBoxTheHeaderBandAndTheAlertTints() {
        let theme = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .light)
        let page = MathGround.page(theme)
        let code = MathGround.composite(NSColor(theme.codeBackgroundColor), over: page)
        let alerts = AlertKind.allCases.map { MathGround.alert($0, theme: theme) }
        XCTAssertEqual(ReadableRoles.grounds(of: .text, in: theme), [page, code, MathGround.tableHeader(theme)] + alerts)
        XCTAssertEqual(ReadableRoles.grounds(of: .secondaryText, in: theme), [page, code])
        XCTAssertEqual(ReadableRoles.grounds(of: .link, in: theme), [page, MathGround.tableHeader(theme)] + alerts)
        XCTAssertEqual(ReadableRoles.grounds(of: .keyword, in: theme), [code, page])
        for role in [ReadableRoles.Role.string, .comment, .number, .type] {
            XCTAssertEqual(ReadableRoles.grounds(of: role, in: theme), [code], "\(role)")
        }
        XCTAssertEqual(ReadableRoles.grounds(of: .checkbox, in: theme), [page])
    }

    // MARK: The built-in palettes

    /// Every text role of every built-in palette reads on each ground it is
    /// drawn on, as written (the checked box at 3 : 1) — one rule for all
    /// eight, Solarized's token colours included, no exception (D51).
    func testEveryRoleOfABuiltInThemeReadsOnEachOfItsGrounds() {
        let themes = builtInThemes()
        XCTAssertEqual(themes.count, ThemeName.allBuiltIn.count + 1, "Auto counts twice: light and dark")
        for theme in themes {
            onItsSide(theme) { assertReads(theme) }
        }
    }

    /// So the floor never fires for a built-in palette: what it draws is
    /// what its values (and the picker's swatches) say.
    func testNoBuiltInThemeNeedsTheFloor() {
        for theme in builtInThemes() {
            onItsSide(theme) {
                let made = ReadableRoles.readable(theme)
                for role in ReadableRoles.Role.allCases {
                    XCTAssertEqual(ReadableRoles.color(of: role, in: made), ReadableRoles.color(of: role, in: theme),
                                   "\(label(theme)): \(role)")
                }
            }
        }
    }

    // MARK: Alert titles

    /// An alert's title reads on its tint in every built-in look; where
    /// GitHub's accent already does it is the accent, else the accent's hue
    /// moved only as far as 4.5 : 1. The window and print ask the same
    /// function (`AlertKind.titleColor`; print through its palette).
    func testAnAlertTitleReadsOnItsTint() {
        var moved = 0
        for theme in builtInThemes() {
            onItsSide(theme) {
                for kind in AlertKind.allCases {
                    let tint = MathGround.alert(kind, theme: theme)
                    let accent = NSColor(kind.accentColor(isDark: theme.isDark))
                    let title = kind.titleColor(isDark: theme.isDark, on: tint)
                    let ratio = contrast(title, tint)
                    XCTAssertGreaterThanOrEqual(ratio, MathColorRule.minimumContrast, "\(label(theme)) \(kind)")
                    if contrast(accent, tint) >= MathColorRule.minimumContrast {
                        XCTAssertTrue(same(title, accent), "\(label(theme)) \(kind): the accent as it is")
                    } else {
                        moved += 1
                        XCTAssertEqual(MathColorRule.OKLCH(title).hue, MathColorRule.OKLCH(accent).hue, accuracy: 0.05)
                        XCTAssertEqual(ratio, MathColorRule.minimumContrast, accuracy: 0.02)
                    }
                }
            }
        }
        XCTAssertGreaterThan(moved, 0, "some built-in pages need it (Nord's note)")
        for theme in builtInThemes() {
            let palette = ExportOptions.documentTheme(theme).palette
            for kind in AlertKind.allCases {
                XCTAssertGreaterThanOrEqual(contrast(palette.nsColor(palette.alertTitle(kind)), palette.formulaAlert(kind)),
                                            MathColorRule.minimumContrast, "printed \(label(theme)) \(kind)")
            }
        }
        let standard = ExportOptions.standard().palette
        for kind in AlertKind.allCases {
            XCTAssertGreaterThanOrEqual(contrast(standard.nsColor(standard.alertTitle(kind)), standard.formulaAlert(kind)),
                                        MathColorRule.minimumContrast, "printed, standard look: \(kind)")
        }
    }

    #if DEBUG
    /// An alert title's floor is paid once per accent and tint, never per
    /// draw: a hundred draws of one kind on one tint resolve it once, and
    /// the colour is the same every time (a work counter, never the clock).
    /// The tint is one no theme paints, so this test's first draw resolves.
    func testAnAlertTitleIsResolvedOncePerTintNeverPerDraw() throws {
        let tint = NSColor(srgbRed: 0.137, green: 0.161, blue: 0.209, alpha: 1)
        let start = AlertTitleColors.shared.resolutionsForTesting
        let first = AlertKind.note.titleColor(isDark: true, on: tint)
        XCTAssertEqual(AlertTitleColors.shared.resolutionsForTesting, start + 1, "the first draw resolves")
        for _ in 0..<100 {
            XCTAssertTrue(same(AlertKind.note.titleColor(isDark: true, on: tint), first))
        }
        XCTAssertEqual(AlertTitleColors.shared.resolutionsForTesting, start + 1, "no draw after it resolves again")
        _ = AlertKind.caution.titleColor(isDark: true, on: tint)
        XCTAssertEqual(AlertTitleColors.shared.resolutionsForTesting, start + 2, "another accent is another title")
        XCTAssertGreaterThanOrEqual(contrast(first, tint), MathColorRule.minimumContrast)
    }
    #endif

    // MARK: The standard print

    /// The standard look (Print, and Export as PDF by default) reads on its
    /// paper: the code label, placeholder and caption (the palette's
    /// secondary text) on the page and on the code box, every text role of
    /// its theme on the page or the code box it prints on, the checked box
    /// at 3 : 1.
    func testTheStandardPrintReadsOnItsPaper() {
        let options = ExportOptions.standard()
        let palette = options.palette, theme = options.theme
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            let page = palette.nsColor(palette.page), box = palette.nsColor(palette.codeBackground)
            let secondary = palette.nsColor(palette.secondaryText)
            XCTAssertGreaterThanOrEqual(contrast(secondary, page), MathColorRule.minimumContrast, "label on the page")
            XCTAssertGreaterThanOrEqual(contrast(secondary, box), MathColorRule.minimumContrast, "label on the code box")
            let grounds: [ReadableRoles.Role: [NSColor]] = [
                .text: [page, box], .secondaryText: [page, box], .link: [page],
                .keyword: [box], .string: [box], .comment: [box], .number: [box], .type: [box], .checkbox: [page],
            ]
            for role in ReadableRoles.Role.allCases {
                let color = palette.nsColor(ReadableRoles.color(of: role, in: theme))
                for ground in grounds[role] ?? [] {
                    XCTAssertGreaterThanOrEqual(contrast(color, ground), ReadableRoles.minimumContrast(of: role),
                                                "printed \(role)")
                }
            }
        }
    }

    // MARK: Source Edit's tint

    /// Source Edit tints headings, verbatim text and quotes in three theme
    /// colours; each reads on the editor's page in every built-in look (it
    /// is the text the reader edits), the hue of the theme's colour kept.
    func testSourceEditsTintReadsOnTheEditorsPage() {
        for theme in builtInThemes() {
            onItsSide(theme) {
                let style = SourceEditorController.Style.overDocument(theme: theme, fontScale: 1, shownFontScale: 1,
                                                                      isReadingMode: false)
                let page = MathGround.page(theme)
                let written: [SourceTint.Kind: Color] = [.heading: theme.keywordColor, .verbatim: theme.secondaryTextColor,
                                                         .quote: theme.blockquoteColor]
                XCTAssertEqual(Set(style.tintColors.keys), Set(written.keys))
                for (kind, color) in style.tintColors {
                    XCTAssertGreaterThanOrEqual(contrast(color, page), MathColorRule.minimumContrast, "\(label(theme)) \(kind)")
                    let before = NSColor(written[kind]!)
                    if contrast(before, page) < MathColorRule.minimumContrast, MathColorRule.OKLCH(before).chroma > 0.02 {
                        XCTAssertEqual(MathColorRule.OKLCH(color).hue, MathColorRule.OKLCH(before).hue, accuracy: 0.05)
                    }
                }
            }
        }
    }

    // MARK: Custom themes

    /// A custom dark theme whose secondary, comment and keyword colours do
    /// not read (a muted grey meant for chrome, as Nord's was) and a light
    /// one with pale token colours: once loaded, every role reads; a moved
    /// role keeps its hue and moves only as far as its worst ground needs;
    /// a role that read, the grounds, the border, the quote colour and the
    /// name are as written.
    func testACustomThemeThatDoesNotReadIsMadeReadableWhenItLoads() throws {
        let dark = """
        {"name": "Floor Test Dark", "isDark": true, "textColor": "#D8DEE9", "secondaryTextColor": "#4C566A",
         "linkColor": "#88C0D0", "blockquoteColor": "#4C566A", "backgroundColor": "#2E3440",
         "codeBackgroundColor": "#3B4252", "headerBackgroundColor": "#3B4252", "borderColor": "#4C566A80",
         "keywordColor": "#5E81AC", "stringColor": "#A3BE8C", "commentColor": "#434C5E", "numberColor": "#B48EAD",
         "typeColor": "#8FBCBB", "checkboxColor": "#3B4252"}
        """
        let light = """
        {"name": "Floor Test Light", "isDark": false, "textColor": "#657B83", "secondaryTextColor": "#93A1A1",
         "linkColor": "#268BD2", "blockquoteColor": "#93A1A1", "backgroundColor": "#FDF6E3",
         "codeBackgroundColor": "#EEE8D5", "headerBackgroundColor": "#EEE8D5", "borderColor": "#93A1A1",
         "keywordColor": "#859900", "stringColor": "#2AA198", "commentColor": "#93A1A1", "numberColor": "#D33682",
         "typeColor": "#B58900", "checkboxColor": "#EEE8D5"}
        """
        for json in [dark, light] {
            let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
            XCTAssertNil(dto.validationError)
            let theme = dto.toTheme()
            assertReads(theme)
            let written: [ReadableRoles.Role: String] = [
                .text: dto.textColor, .secondaryText: dto.secondaryTextColor, .link: dto.linkColor,
                .keyword: dto.keywordColor, .string: dto.stringColor, .comment: dto.commentColor,
                .number: dto.numberColor, .type: dto.typeColor, .checkbox: dto.checkboxColor,
            ]
            var moved = 0
            for role in ReadableRoles.Role.allCases {
                let hex = try XCTUnwrap(written[role])
                let before = NSColor(Color(hex: hex)), after = NSColor(ReadableRoles.color(of: role, in: theme))
                let grounds = ReadableRoles.grounds(of: role, in: theme)
                let minimum = ReadableRoles.minimumContrast(of: role)
                if worst(before, grounds) >= minimum {
                    XCTAssertEqual(ReadableRoles.color(of: role, in: theme), Color(hex: hex), "\(dto.name): \(role) kept")
                    continue
                }
                moved += 1
                if MathColorRule.OKLCH(before).chroma > 0.02 {
                    XCTAssertEqual(MathColorRule.OKLCH(after).hue, MathColorRule.OKLCH(before).hue, accuracy: 0.05,
                                   "\(dto.name): \(role) keeps its hue")
                }
                XCTAssertEqual(worst(after, grounds), minimum, accuracy: 0.02,
                               "\(dto.name): \(role) moves only as far as its worst ground needs")
            }
            XCTAssertGreaterThanOrEqual(moved, 3, "\(dto.name): the case has roles that do not read")
            XCTAssertEqual(theme.backgroundColor, Color(hex: dto.backgroundColor))
            XCTAssertEqual(theme.codeBackgroundColor, Color(hex: dto.codeBackgroundColor))
            XCTAssertEqual(theme.headerBackgroundColor, Color(hex: dto.headerBackgroundColor))
            XCTAssertEqual(theme.borderColor, Color(hex: dto.borderColor))
            XCTAssertEqual(theme.blockquoteColor, Color(hex: dto.blockquoteColor), "the bars: as written")
            XCTAssertEqual(theme.name, dto.name)
            XCTAssertEqual(theme.isDark, dto.isDark)
        }
    }

    /// A custom theme whose every role reads is drawn exactly as its file
    /// says: every one of its fourteen colours, component for component
    /// (nothing passes through the floor and back), its name, side and fonts.
    func testACustomThemeThatReadsIsDrawnExactlyAsWritten() throws {
        let json = """
        {"name": "Floor Test Reads", "isDark": false, "textColor": "#1F2328", "secondaryTextColor": "#57606A",
         "linkColor": "#0550AE", "blockquoteColor": "#D0D7DE", "backgroundColor": "#FFFFFF",
         "codeBackgroundColor": "#F6F8FA", "headerBackgroundColor": "#F6F8FA", "borderColor": "#D0D7DE",
         "keywordColor": "#A40E26", "stringColor": "#0A3069", "commentColor": "#57606A", "numberColor": "#0550AE",
         "typeColor": "#6639BA", "checkboxColor": "#1A7F37"}
        """
        let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
        XCTAssertNil(dto.validationError)
        let theme = dto.toTheme()
        let written: [ReadableRoles.Role: String] = [
            .text: dto.textColor, .secondaryText: dto.secondaryTextColor, .link: dto.linkColor,
            .keyword: dto.keywordColor, .string: dto.stringColor, .comment: dto.commentColor,
            .number: dto.numberColor, .type: dto.typeColor, .checkbox: dto.checkboxColor,
        ]
        for role in ReadableRoles.Role.allCases {
            let color = NSColor(Color(hex: try XCTUnwrap(written[role])))
            XCTAssertGreaterThanOrEqual(worst(color, ReadableRoles.grounds(of: role, in: theme)),
                                        ReadableRoles.minimumContrast(of: role), "precondition: \(role) reads")
        }
        let fields: [(Color, String, String)] = [
            (theme.textColor, dto.textColor, "text"), (theme.secondaryTextColor, dto.secondaryTextColor, "secondary"),
            (theme.linkColor, dto.linkColor, "link"), (theme.blockquoteColor, dto.blockquoteColor, "quote"),
            (theme.backgroundColor, dto.backgroundColor, "page"),
            (theme.codeBackgroundColor, dto.codeBackgroundColor, "code box"),
            (theme.headerBackgroundColor, dto.headerBackgroundColor, "header band"),
            (theme.borderColor, dto.borderColor, "border"), (theme.keywordColor, dto.keywordColor, "keyword"),
            (theme.stringColor, dto.stringColor, "string"), (theme.commentColor, dto.commentColor, "comment"),
            (theme.numberColor, dto.numberColor, "number"), (theme.typeColor, dto.typeColor, "type"),
            (theme.checkboxColor, dto.checkboxColor, "checked box"),
        ]
        XCTAssertEqual(fields.count, 14)
        for (drawn, hex, name) in fields {
            XCTAssertEqual(drawn, Color(hex: hex), "\(name): the file's colour")
            let a = try XCTUnwrap(NSColor(drawn).usingColorSpace(.sRGB))
            let b = try XCTUnwrap(NSColor(Color(hex: hex)).usingColorSpace(.sRGB))
            XCTAssertEqual([a.redComponent, a.greenComponent, a.blueComponent, a.alphaComponent],
                           [b.redComponent, b.greenComponent, b.blueComponent, b.alphaComponent],
                           "\(name): component for component")
        }
        XCTAssertEqual(theme.name, dto.name)
        XCTAssertEqual(theme.isDark, dto.isDark)
        XCTAssertNil(theme.fonts.body)
        XCTAssertNil(theme.fonts.code)
    }

    #if DEBUG
    /// The floor runs once per theme load, never per block, per row or per
    /// draw: parsing, measuring and rendering a document in a loaded custom
    /// theme resolve nothing more (a work counter, never the clock).
    func testAThemeIsResolvedOncePerLoadNeverPerBlock() throws {
        let json = """
        {"name": "Floor Count", "isDark": true, "textColor": "#D8DEE9", "secondaryTextColor": "#4C566A",
         "linkColor": "#88C0D0", "blockquoteColor": "#4C566A", "backgroundColor": "#2E3440",
         "codeBackgroundColor": "#3B4252", "headerBackgroundColor": "#3B4252", "borderColor": "#4C566A",
         "keywordColor": "#5E81AC", "stringColor": "#A3BE8C", "commentColor": "#434C5E", "numberColor": "#B48EAD",
         "typeColor": "#8FBCBB", "checkboxColor": "#A3BE8C"}
        """
        let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
        let start = ReadableRoles.resolutionsForTesting
        let theme = dto.toTheme()
        XCTAssertEqual(ReadableRoles.resolutionsForTesting, start + 1, "one resolve per load")
        let document = (0..<40).map { "## Part \($0)\n\nText with [a link](https://example.com)[^\($0)] and `code`.\n\n"
            + "- [x] done\n\n> [!NOTE]\n> note\n\n```swift\nlet x = \($0) // c\n```\n\n[^\($0)]: a note\n" }
            .joined(separator: "\n")
        let blocks = MarkdownBlockParser(theme: theme).parse(document)
        XCTAssertGreaterThan(blocks.count, 200)
        _ = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 700, math: nil)
        XCTAssertEqual(ReadableRoles.resolutionsForTesting, start + 1, "nothing more per block")
    }
    #endif

    /// `readable` moves only the roles that do not read; the grounds, the
    /// border, the quote colour, the name and the fonts are the theme's.
    func testReadableMovesOnlyTheRolesThatDoNotRead() {
        let theme = MarkdownTheme.theme(named: ThemeName.github, colorScheme: .light)
        let made = ReadableRoles.readable(theme)
        assertReads(made)
        for role in ReadableRoles.Role.allCases {
            let written = NSColor(ReadableRoles.color(of: role, in: theme))
            if worst(written, ReadableRoles.grounds(of: role, in: theme)) >= ReadableRoles.minimumContrast(of: role) {
                XCTAssertEqual(ReadableRoles.color(of: role, in: made), ReadableRoles.color(of: role, in: theme), "\(role)")
            }
        }
        XCTAssertEqual(made.backgroundColor, theme.backgroundColor)
        XCTAssertEqual(made.codeBackgroundColor, theme.codeBackgroundColor)
        XCTAssertEqual(made.headerBackgroundColor, theme.headerBackgroundColor)
        XCTAssertEqual(made.borderColor, theme.borderColor)
        XCTAssertEqual(made.blockquoteColor, theme.blockquoteColor)
        XCTAssertEqual(made.name, theme.name)
        XCTAssertEqual(made.isDark, theme.isDark)
        XCTAssertEqual(made.fonts, theme.fonts)
    }
}
