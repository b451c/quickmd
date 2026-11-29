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

    /// The grounds are the ones the views paint, the PRIMARY one first (the
    /// page for the text roles, the code box for the token colours): text,
    /// the secondary colour and links on the page, the code box (a code
    /// block, the code label, a linked `code` chip), the header band (a
    /// header cell, an image placeholder in one) and every alert tint (since
    /// 1.17 lists in alerts: done items, placeholders); the token colours on
    /// the code box only (Source Edit floors its own heading tint); the
    /// checked box on the page and the alert tints (task lists in alerts).
    func testTheGroundsAreThePageTheCodeBoxTheHeaderBandAndTheAlertTints() {
        let theme = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .light)
        let page = MathGround.page(theme)
        let code = MathGround.composite(NSColor(theme.codeBackgroundColor), over: page)
        let alerts = AlertKind.allCases.map { MathGround.alert($0, theme: theme) }
        for role in [ReadableRoles.Role.text, .secondaryText, .link] {
            XCTAssertEqual(ReadableRoles.grounds(of: role, in: theme), [page, code, MathGround.tableHeader(theme)] + alerts,
                           "\(role)")
        }
        for role in [ReadableRoles.Role.keyword, .string, .comment, .number, .type] {
            XCTAssertEqual(ReadableRoles.grounds(of: role, in: theme), [code], "\(role)")
        }
        XCTAssertEqual(ReadableRoles.grounds(of: .checkbox, in: theme), [page] + alerts)
    }

    /// THE rule over a grid: colours of both sides and mid tones (one of
    /// them translucent) against a primary ground and two other grounds,
    /// each dark, mid or light. Whatever the mix, after the floor (1) the
    /// primary ground reads; (2) a colour that read on its primary ground
    /// as written still reads on every ground it read on as written —
    /// a move for one ground never pushes another below the floor; (3) a
    /// colour that read everywhere comes back as the very object.
    func testThePrimaryGroundWinsAndNoGroundThatReadIsPushedBelowTheFloor() {
        let grounds = ["0D1117", "1E1E1E", "3B4252", "777777", "9A9A9A", "EEE8D5", "FFFFFF"]
            .map { NSColor(Color(hex: $0)) }
        let colours = ["000000", "24292F", "57606A", "777777", "8B949E", "B58900", "FF7B72", "88C0D0", "D8DEE9",
                       "FFFFFF", "FFFFFF61", "0969DA"].map { NSColor(Color(hex: $0)) }
        var cases = 0, moved = 0
        for minimum in [MathColorRule.minimumContrast, 3] {
            for colour in colours {
                for primary in grounds {
                    for second in grounds {
                        for third in grounds {
                            let all = [primary, second, third]
                            let drawn = ReadableRoles.floored(colour, on: all, minimum: minimum)
                            cases += 1
                            let label = "\(colour) on \(all), minimum \(minimum)"
                            XCTAssertGreaterThanOrEqual(contrast(drawn, primary), minimum, "the primary reads: \(label)")
                            if contrast(colour, primary) >= minimum {
                                for ground in all where contrast(colour, ground) >= minimum {
                                    XCTAssertGreaterThanOrEqual(contrast(drawn, ground), minimum,
                                                                "a ground that read still reads: \(label)")
                                }
                            }
                            if all.allSatisfy({ contrast(colour, $0) >= minimum }) {
                                XCTAssertTrue(drawn === colour, "read everywhere: as written, \(label)")
                            } else if !(drawn === colour) {
                                moved += 1
                            }
                        }
                    }
                }
            }
        }
        XCTAssertEqual(cases, 2 * 12 * 7 * 7 * 7)
        XCTAssertGreaterThan(moved, 1000, "the grid exercises the moves")
    }

    /// The four cases of the review (custom light theme, white page, a DARK
    /// code box): GitHub's body text and muted grey read on the page and
    /// cannot read on the black box without failing the page, so they stay
    /// as written; the keyword colour reads on the code box, its only
    /// ground, so it stays too (before the fix: #6B7178, #7C8690 at 3.70 on
    /// the page, #CB4C47 at 3.70 on the box). A mid-grey page with text of
    /// its own grey: the page wins, the text ends readable there (before:
    /// #FBFBFB at 4.33).
    func testAColourThatReadsOnItsPrimaryGroundIsNeverDraggedOffIt() throws {
        let darkBox = """
        {"name": "Floor Dark Box", "isDark": false, "textColor": "#24292F", "secondaryTextColor": "#57606A",
         "linkColor": "#0969DA", "blockquoteColor": "#D0D7DE", "backgroundColor": "#FFFFFF",
         "codeBackgroundColor": "#1E1E1E", "headerBackgroundColor": "#F6F8FA", "borderColor": "#D0D7DE",
         "keywordColor": "#FF7B72", "stringColor": "#A5D6FF", "commentColor": "#8B949E", "numberColor": "#79C0FF",
         "typeColor": "#D2A8FF", "checkboxColor": "#1A7F37"}
        """
        let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(darkBox.utf8))
        let theme = dto.toTheme()
        let page = MathGround.page(theme)
        let box = MathGround.composite(NSColor(theme.codeBackgroundColor), over: page)
        for (role, hex) in [(ReadableRoles.Role.text, dto.textColor), (.secondaryText, dto.secondaryTextColor),
                            (.keyword, dto.keywordColor)] {
            XCTAssertEqual(ReadableRoles.color(of: role, in: theme), Color(hex: hex), "\(role): as written")
        }
        XCTAssertEqual(contrast(NSColor(theme.textColor), page), 14.65, accuracy: 0.01)
        XCTAssertLessThan(contrast(NSColor(theme.textColor), box), 1.2, "the box cannot be served without the page")
        XCTAssertEqual(contrast(NSColor(theme.secondaryTextColor), page), 6.39, accuracy: 0.01)
        XCTAssertEqual(contrast(NSColor(theme.keywordColor), box), 6.61, accuracy: 0.01)

        let midGrey = """
        {"name": "Floor Mid Grey", "isDark": false, "textColor": "#777777", "secondaryTextColor": "#777777",
         "linkColor": "#777777", "blockquoteColor": "#777777", "backgroundColor": "#777777",
         "codeBackgroundColor": "#1E1E1E", "headerBackgroundColor": "#F6F8FA", "borderColor": "#777777",
         "keywordColor": "#FF7B72", "stringColor": "#A5D6FF", "commentColor": "#8B949E", "numberColor": "#79C0FF",
         "typeColor": "#D2A8FF", "checkboxColor": "#777777"}
        """
        let grey = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(midGrey.utf8)).toTheme()
        let greyPage = MathGround.page(grey)
        for role in [ReadableRoles.Role.text, .secondaryText, .link, .checkbox] {
            XCTAssertGreaterThanOrEqual(contrast(NSColor(ReadableRoles.color(of: role, in: grey)), greyPage),
                                        ReadableRoles.minimumContrast(of: role), "\(role): the page wins")
        }
    }

    /// A translucent colour (`#RRGGBBAA`) is moved by its COMPOSITED colour:
    /// it keeps its own sRGB and gains only the alpha it needs, so a muted
    /// 38 % white on a near-black page reads at the floor instead of
    /// becoming opaque white (18.73 : 1, brighter than the 87 % body text),
    /// and the same in black on white. Muted text that started below the
    /// body text never ends above it, on any ground.
    func testATranslucentColourGainsOnlyTheAlphaItNeeds() throws {
        let dark = """
        {"name": "Floor Translucent Dark", "isDark": true, "textColor": "#FFFFFFDE", "secondaryTextColor": "#FFFFFF61",
         "linkColor": "#8AB4F8", "blockquoteColor": "#FFFFFF61", "backgroundColor": "#121212",
         "codeBackgroundColor": "#1E1E1E", "headerBackgroundColor": "#1E1E1E", "borderColor": "#FFFFFF1F",
         "keywordColor": "#FF7B72", "stringColor": "#A5D6FF", "commentColor": "#8B949E", "numberColor": "#79C0FF",
         "typeColor": "#D2A8FF", "checkboxColor": "#81C995"}
        """
        let light = """
        {"name": "Floor Translucent Light", "isDark": false, "textColor": "#000000DE", "secondaryTextColor": "#00000061",
         "linkColor": "#0B57D0", "blockquoteColor": "#00000061", "backgroundColor": "#FFFFFF",
         "codeBackgroundColor": "#F6F8FA", "headerBackgroundColor": "#F6F8FA", "borderColor": "#0000001F",
         "keywordColor": "#A40E26", "stringColor": "#0A3069", "commentColor": "#57606A", "numberColor": "#0550AE",
         "typeColor": "#6639BA", "checkboxColor": "#1A7F37"}
        """
        for json in [dark, light] {
            let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
            XCTAssertNil(dto.validationError)
            let theme = dto.toTheme()
            let grounds = ReadableRoles.grounds(of: .secondaryText, in: theme)
            let written = try XCTUnwrap(NSColor(Color(hex: dto.secondaryTextColor)).usingColorSpace(.sRGB))
            let drawn = try XCTUnwrap(NSColor(theme.secondaryTextColor).usingColorSpace(.sRGB))
            let body = NSColor(theme.textColor)
            XCTAssertLessThan(contrast(written, grounds[0]), 4, "precondition: \(dto.name)")
            XCTAssertEqual(theme.textColor, Color(hex: dto.textColor), "\(dto.name): the body reads, as written")
            XCTAssertEqual([drawn.redComponent, drawn.greenComponent, drawn.blueComponent],
                           [written.redComponent, written.greenComponent, written.blueComponent], "\(dto.name): its own sRGB")
            XCTAssertGreaterThan(drawn.alphaComponent, written.alphaComponent, "\(dto.name): more alpha")
            XCTAssertLessThan(drawn.alphaComponent, 0.9, "\(dto.name): never opaque for it")
            XCTAssertEqual(worst(drawn, grounds), MathColorRule.minimumContrast, accuracy: 0.02,
                           "\(dto.name): just far enough on its worst ground")
            for (index, ground) in grounds.enumerated() {
                XCTAssertLessThan(contrast(drawn, ground), contrast(body, ground),
                                  "\(dto.name): muted text stays below the body on ground \(index)")
            }
        }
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
    /// The count is read from a cache of the test's OWN (a fresh
    /// `AlertTitleColors` per run), so it holds after any earlier draw of
    /// the tint and under `-test-iterations`.
    func testAnAlertTitleIsResolvedOncePerTintNeverPerDraw() throws {
        let titles = AlertTitleColors()
        let tint = MathGround.alert(.note, theme: MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark))
        let first = titles.color(of: NSColor(AlertKind.note.accentColor(isDark: true)), on: tint)
        XCTAssertEqual(titles.resolutionsForTesting, 1, "the first draw resolves")
        for _ in 0..<100 {
            XCTAssertTrue(titles.color(of: NSColor(AlertKind.note.accentColor(isDark: true)), on: tint) === first,
                          "the kept colour, never a new one")
        }
        XCTAssertEqual(titles.resolutionsForTesting, 1, "no draw after it resolves again")
        _ = titles.color(of: NSColor(AlertKind.caution.accentColor(isDark: true)), on: tint)
        XCTAssertEqual(titles.resolutionsForTesting, 2, "another accent is another title")
        XCTAssertGreaterThanOrEqual(contrast(first, tint), MathColorRule.minimumContrast)
    }
    #endif

    /// The views and print ask through the shared cache: whatever drew a
    /// tint before (any test, any run), every later draw gets the very
    /// colour object the first one got — nothing resolved again — and it is
    /// the colour a cache of its own resolves.
    func testTheViewsAskTheSharedCacheForAnAlertTitle() {
        let theme = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
        for kind in AlertKind.allCases {
            let tint = MathGround.alert(kind, theme: theme)
            let first = kind.titleColor(isDark: true, on: tint)
            for _ in 0..<20 {
                XCTAssertTrue(kind.titleColor(isDark: true, on: tint) === first, "\(kind): the kept colour")
            }
            XCTAssertTrue(same(first, AlertTitleColors().color(of: NSColor(kind.accentColor(isDark: true)), on: tint)),
                          "\(kind)")
        }
    }

    // MARK: The standard print

    /// The standard look (Print, and Export as PDF by default) reads on its
    /// paper: the code label, placeholder and caption (the palette's
    /// secondary text) on the page and on the code box, every text role of
    /// its theme on each ground it prints on (the page, the code box, the
    /// header band, the alert tints), the checked box at 3 : 1.
    func testTheStandardPrintReadsOnItsPaper() {
        let options = ExportOptions.standard()
        let palette = options.palette, theme = options.theme
        NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance {
            let page = palette.nsColor(palette.page), box = palette.nsColor(palette.codeBackground)
            let secondary = palette.nsColor(palette.secondaryText)
            XCTAssertGreaterThanOrEqual(contrast(secondary, page), MathColorRule.minimumContrast, "label on the page")
            XCTAssertGreaterThanOrEqual(contrast(secondary, box), MathColorRule.minimumContrast, "label on the code box")
            let band = palette.formulaTableHeader, alerts = AlertKind.allCases.map(palette.formulaAlert)
            let grounds: [ReadableRoles.Role: [NSColor]] = [
                .text: [page, box, band] + alerts, .secondaryText: [page, box, band] + alerts,
                .link: [page, box, band] + alerts, .keyword: [box], .string: [box], .comment: [box], .number: [box],
                .type: [box], .checkbox: [page] + alerts,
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

    /// The starter palettes we publish in docs/themes/ ("download and
    /// modify") are drawn exactly as their files say: every role reads on
    /// each of its grounds as written, so the floor returns each one by
    /// identity (read from the repository's own files).
    func testEveryStarterPaletteIsDrawnAsItsFileSays() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("docs/themes")
        let files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertEqual(files.map(\.lastPathComponent), ["artificer-dark.json", "artificer-paper.json"])
        for file in files {
            let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(contentsOf: file))
            XCTAssertNil(dto.validationError, file.lastPathComponent)
            let theme = dto.toTheme()
            onItsSide(theme) { assertReads(theme) }
            let written: [ReadableRoles.Role: String] = [
                .text: dto.textColor, .secondaryText: dto.secondaryTextColor, .link: dto.linkColor,
                .keyword: dto.keywordColor, .string: dto.stringColor, .comment: dto.commentColor,
                .number: dto.numberColor, .type: dto.typeColor, .checkbox: dto.checkboxColor,
            ]
            for role in ReadableRoles.Role.allCases {
                let hex = try XCTUnwrap(written[role])
                XCTAssertEqual(ReadableRoles.color(of: role, in: theme), Color(hex: hex),
                               "\(file.lastPathComponent): \(role) as written")
            }
        }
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
        // Counted per thread: a load elsewhere (`CustomThemeStore` from a
        // background `theme(named:)`) is that thread's, never this test's.
        final class Count: @unchecked Sendable { var value = -1 }
        let elsewhere = DispatchSemaphore(value: 0), there = Count()
        Thread.detachNewThread {
            let before = ReadableRoles.resolutionsForTesting
            _ = dto.toTheme()
            there.value = ReadableRoles.resolutionsForTesting - before
            elsewhere.signal()
        }
        elsewhere.wait()
        XCTAssertEqual(there.value, 1, "the other thread counts its own load")
        XCTAssertEqual(ReadableRoles.resolutionsForTesting, start + 1, "and this thread's count is untouched")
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
