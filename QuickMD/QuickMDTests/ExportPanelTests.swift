import XCTest
import AppKit
import SwiftUI

/// Export as PDF's save panel (v1.17, owner's question 21, variant A): ONE
/// box, "Use the current theme (<name>)", remembered when the reader saves;
/// the pages prepared while the panel is up are written only when the
/// choices at Save draw the same, else prepared again (`EarlyExportPreparation`).
///
/// Negative controls (each made by hand once, each fails a test here):
/// `exportPreparation` ignoring the theme, or the early document written in
/// its own look → `testABoxClickedInThePanelIsPreparedAgainNeverTheEarlyLook`
/// and `testAnOptionsChangeIsPreparedAgain`; `panelEnded` storing on Cancel →
/// `testOnlyASaveRemembersTheChoice`; the accessory's middle shortening
/// dropped → `testALongThemeNameNeverWidensThePanel`; the export's choices
/// read at the command only (`choicesAtCommand.options` at Save) →
/// `testExportAsPDFTakesItsLookFromThePanel`.
@MainActor
final class ExportPanelTests: XCTestCase {

    private func theme(_ name: String, _ scheme: ColorScheme = .light) -> MarkdownTheme {
        MarkdownTheme.theme(named: name, colorScheme: scheme).resolvingFonts(defaults: .system)
    }

    /// The written look is the one asked for: the theme, the palette and the
    /// page furniture.
    private func same(_ a: ExportOptions, _ b: ExportOptions) -> Bool {
        a.theme.drawsLike(b.theme) && a.palette == b.palette && a.pageNumbers == b.pageNumbers
            && a.outline == b.outline
    }

    // MARK: - The choices

    /// The box names the theme the window shows; off by default; as the
    /// reader last saved it; no box without a theme to offer.
    func testTheBoxNamesTheWindowsThemeAndStartsAsRemembered() throws {
        let suite = try TemporaryDefaults("ExportPanel")
        defer { suite.remove() }
        let fresh = ExportPanelChoices.atCommand(windowTheme: theme("Nord"), defaults: suite.defaults)
        XCTAssertEqual(fresh.boxes, [ExportPanelChoices.Box(id: .currentTheme, title: "Use the current theme (Nord)",
                                                            isOn: false, name: "Nord"),
                                     ExportPanelChoices.Box(id: .pageNumbers, title: "Page numbers", isOn: false)])
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: theme(ThemeName.auto, .dark),
                                                    defaults: suite.defaults).boxes.first?.title,
                       "Use the current theme (Auto)", "Auto is Auto, on either side")
        suite.defaults.set(true, forKey: ExportOptions.usesCurrentThemeKey)
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: theme("Nord"), defaults: suite.defaults)
            .boxes.first?.isOn, true, "as last saved")
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: nil, defaults: suite.defaults).boxes.map(\.id),
                       [.pageNumbers], "a window that cannot say its theme offers no theme box")
        suite.defaults.set(true, forKey: ExportOptions.pageNumbersKey)
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: theme("Nord"), defaults: suite.defaults)
            .boxes.last?.isOn, true, "page numbers as last saved")
    }

    /// Off: the standard look; on: the window's theme, as the window shows it
    /// when the panel closes.
    func testTheBoxDecidesTheLook() {
        var choices = ExportPanelChoices(themeName: "Dracula", usesCurrentTheme: false)
        let dracula = theme("Dracula")
        XCTAssertTrue(same(choices.options(windowTheme: dracula), .forExport(usesCurrentTheme: false, windowTheme: nil)))
        choices.set(.currentTheme, true)
        XCTAssertTrue(same(choices.options(windowTheme: dracula), .forExport(usesCurrentTheme: true, windowTheme: dracula)))
        XCTAssertTrue(same(choices.options(windowTheme: nil), .forExport(usesCurrentTheme: false, windowTheme: nil)), "no theme to draw: standard")
        let none = ExportPanelChoices(themeName: nil, usesCurrentTheme: true)
        XCTAssertTrue(same(none.options(windowTheme: dracula), .forExport(usesCurrentTheme: false, windowTheme: nil)), "no box, no theme")
    }

    /// The choice is remembered on Save only: a Cancel after a click leaves
    /// the stored choice as it was.
    func testOnlyASaveRemembersTheChoice() throws {
        let suite = try TemporaryDefaults("ExportPanel")
        defer { suite.remove() }
        var choices = ExportPanelChoices.atCommand(windowTheme: theme("Nord"), defaults: suite.defaults)
        choices.set(.currentTheme, true)
        choices.panelEnded(saving: false, defaults: suite.defaults)
        XCTAssertNil(suite.defaults.object(forKey: ExportOptions.usesCurrentThemeKey), "Cancel stores nothing")
        choices.panelEnded(saving: true, defaults: suite.defaults)
        XCTAssertTrue(ExportOptions.usesCurrentTheme(in: suite.defaults), "Save remembers it")
        choices.set(.currentTheme, false)
        choices.panelEnded(saving: true, defaults: suite.defaults)
        XCTAssertFalse(ExportOptions.usesCurrentTheme(in: suite.defaults), "and remembers it off")

        choices.set(.pageNumbers, true)
        choices.panelEnded(saving: false, defaults: suite.defaults)
        XCTAssertFalse(ExportOptions.pageNumbers(in: suite.defaults), "page numbers: Cancel stores nothing")
        choices.panelEnded(saving: true, defaults: suite.defaults)
        XCTAssertTrue(ExportOptions.pageNumbers(in: suite.defaults), "page numbers: Save remembers them")
    }

    /// The page-number box numbers the export's pages; it never needs a new
    /// preparation (the numbers are drawn, not prepared).
    func testThePageNumberBoxNumbersThePages() async throws {
        var choices = ExportPanelChoices(themeName: "Nord", usesCurrentTheme: false)
        XCTAssertFalse(choices.options(windowTheme: theme("Nord")).pageNumbers)
        let log = Preparations()
        let preparation = early("# Title\n", choices.options(windowTheme: theme("Nord")), log)
        choices.set(.pageNumbers, true)
        let atSave = choices.options(windowTheme: theme("Nord"), title: "Plan")
        XCTAssertTrue(atSave.pageNumbers)
        let written = await preparation.pages(afterPanelSaving: "# Title\n", options: atSave)
        let pages = try XCTUnwrap(written)
        XCTAssertTrue(pages.options.pageNumbers, "numbered as chosen at Save")
        XCTAssertEqual(pages.options.title, "Plan")
        XCTAssertEqual(log.looks.count, 1, "no second preparation")
    }

    // MARK: - The accessory

    /// The checkbox shows the box, says its title to VoiceOver and reports
    /// the reader's click into the choices.
    func testTheCheckboxShowsAndChangesTheChoice() throws {
        let accessory = try XCTUnwrap(ExportPanelAccessory(choices: ExportPanelChoices(themeName: "Nord",
                                                                                       usesCurrentTheme: false)))
        let box = try XCTUnwrap(accessory.button(.currentTheme))
        XCTAssertEqual(box.title, "Use the current theme (Nord)")
        XCTAssertEqual(box.state, .off)
        XCTAssertEqual(box.accessibilityTitle(), "Use the current theme (Nord)", "its title for VoiceOver")
        XCTAssertFalse(box.refusesFirstResponder, "reachable by keyboard (with Full Keyboard Access: a system setting)")
        box.performClick(nil)
        XCTAssertEqual(accessory.choices.usesCurrentTheme, true)
        box.performClick(nil)
        XCTAssertEqual(accessory.choices.usesCurrentTheme, false)
        let numbers = try XCTUnwrap(accessory.button(.pageNumbers))
        XCTAssertEqual(numbers.title, "Page numbers")
        XCTAssertGreaterThan(box.frame.minY, numbers.frame.maxY, "the theme's box above the page numbers'")
        numbers.performClick(nil)
        XCTAssertEqual(accessory.choices.pageNumbers, true)
        let noTheme = try XCTUnwrap(ExportPanelAccessory(choices: ExportPanelChoices(themeName: nil,
                                                                                     usesCurrentTheme: true)))
        XCTAssertNil(noTheme.button(.currentTheme), "no theme to name: no theme box")
        XCTAssertNotNil(noTheme.button(.pageNumbers))
    }

    /// A long custom theme name is shortened in the middle (its end and the
    /// closing parenthesis stay); the accessory keeps its width, so the
    /// panel never widens for it; VoiceOver and the tooltip get it whole.
    func testALongThemeNameNeverWidensThePanel() throws {
        let name = "A custom theme with a very long name " + String(repeating: "and more words ", count: 12) + "end"
        let whole = "Use the current theme (\(name))"
        let accessory = try XCTUnwrap(ExportPanelAccessory(choices: ExportPanelChoices(themeName: name,
                                                                                       usesCurrentTheme: true)))
        let box = try XCTUnwrap(accessory.button(.currentTheme))
        XCTAssertLessThanOrEqual(accessory.view.frame.width, ExportPanelAccessory.maximumWidth)
        XCTAssertLessThanOrEqual(box.frame.maxX, accessory.view.frame.width)
        XCTAssertTrue(box.title.hasPrefix("Use the current theme (A custom"), "the name's start: \(box.title)")
        XCTAssertTrue(box.title.hasSuffix("words end)"), "the name's end: \(box.title)")
        XCTAssertTrue(box.title.contains("\u{2026}"), box.title)
        let font = try XCTUnwrap(box.font)
        XCTAssertLessThanOrEqual(box.cell?.cellSize.width ?? .infinity, box.frame.width + 0.5,
                                 "the shortened title fits its box: nothing cut at the end")
        XCTAssertGreaterThan(ExportPanelAccessory.width(of: box.title, font: font),
                             box.frame.width * 0.6, "as much of the name as fits")
        XCTAssertEqual(box.accessibilityTitle(), whole)
        XCTAssertEqual(box.toolTip, whole)
        XCTAssertEqual(box.state, .on)
        let short = try XCTUnwrap(ExportPanelAccessory(choices: ExportPanelChoices(themeName: "Nord",
                                                                                   usesCurrentTheme: false)))
        XCTAssertEqual(short.button(.currentTheme)?.title, "Use the current theme (Nord)", "a short name whole")
        XCTAssertLessThan(short.view.frame.width, accessory.view.frame.width, "a short name, a narrow accessory")
    }

    /// The middle shortening itself: whole when it fits; else the words
    /// around the name whole, the name's start + "…" + its end within the
    /// width, the end one character longer when odd.
    func testATitleIsShortenedInTheMiddleOfTheName() throws {
        let font = NSFont.systemFont(ofSize: 13)
        let nord = try XCTUnwrap(ExportPanelChoices(themeName: "Nord", usesCurrentTheme: false).boxes.first)
        XCTAssertEqual(ExportPanelAccessory.fittedTitle(nord, font: font, width: 500), "Use the current theme (Nord)")
        let name = String(repeating: "abcdefghij", count: 20)
        let long = try XCTUnwrap(ExportPanelChoices(themeName: name, usesCurrentTheme: false).boxes.first)
        let fitted = ExportPanelAccessory.fittedTitle(long, font: font, width: 260)
        XCTAssertLessThanOrEqual(ExportPanelAccessory.width(of: fitted, font: font), 260)
        XCTAssertTrue(fitted.hasPrefix("Use the current theme (") && fitted.hasSuffix(")"), fitted)
        let shown = String(fitted.dropFirst("Use the current theme (".count).dropLast())
        let parts = shown.components(separatedBy: "\u{2026}")
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(name.hasPrefix(parts[0]) && name.hasSuffix(parts[1]))
        XCTAssertGreaterThan(parts[0].count, 3, "some of the name's start")
        XCTAssertTrue(parts[1].count - parts[0].count == 0 || parts[1].count - parts[0].count == 1)
    }

    // MARK: - Same look

    /// A preparation depends on the theme only, every stored value of it (a
    /// test counts them: a new one must be compared in `drawsLike`); the
    /// standard look and Auto's light theme prepare alike, page numbers
    /// never need a new preparation.
    func testPreparesLikeComparesTheWholeTheme() {
        XCTAssertEqual(Mirror(reflecting: theme("Nord")).children.count, 17,
                       "MarkdownTheme gained a stored value: compare it in drawsLike")
        XCTAssertTrue(ExportOptions.standard(fonts: .system).preparesLike(.standard(fonts: .system)))
        XCTAssertFalse(ExportOptions.standard(fonts: .system)
            .preparesLike(.standard(fonts: DocumentFonts(body: "Another family"))), "other fonts")
        XCTAssertFalse(ExportOptions.documentTheme(theme("Nord")).preparesLike(.documentTheme(theme("Dracula"))))
        XCTAssertFalse(ExportOptions.documentTheme(theme(ThemeName.auto, .light))
            .preparesLike(.documentTheme(theme(ThemeName.auto, .dark))), "Auto's two sides")
        XCTAssertTrue(ExportOptions.standard(fonts: .system).preparesLike(.documentTheme(theme(ThemeName.auto))),
                      "the standard look parses in Auto's light theme: one preparation for both")
        var numbered = ExportOptions.standard(fonts: .system)
        numbered.pageNumbers = true
        XCTAssertTrue(numbered.preparesLike(.standard(fonts: .system)), "page numbers are drawn, not prepared")
    }

    /// The same text in a theme that prepares alike: the early document; a
    /// changed text OR theme: prepared again.
    func testAnOptionsChangeIsPreparedAgain() {
        let standard = ExportOptions.standard(fonts: .system), nord = ExportOptions.documentTheme(theme("Nord"))
        XCTAssertEqual(PrintPreparation.exportPreparation(captured: "# A\n", capturedOptions: standard,
                                                          starting: "# A\n", options: .standard(fonts: .system)),
                       .early)
        XCTAssertEqual(PrintPreparation.exportPreparation(captured: "# A\n", capturedOptions: standard,
                                                          starting: "# A\n", options: nord), .again("# A\n"))
        XCTAssertEqual(PrintPreparation.exportPreparation(captured: "# A\n", capturedOptions: nord,
                                                          starting: "# B\n", options: nord), .again("# B\n"))
    }

    // MARK: - The early preparation and the box

    /// The preparation a test can count: every `prepare` call's look.
    private final class Preparations {
        var looks: [ExportOptions] = []
    }

    private func early(_ text: String, _ options: ExportOptions, _ log: Preparations) -> EarlyExportPreparation {
        EarlyExportPreparation(text: text, options: options) { text, options in
            log.looks.append(options)
            return await PrintPreparation.prepare(documentText: text, options: options) { _ in
                DiagramPictures.Collected()
            }
        }
    }

    /// S2: the box clicked while the panel is up — on, off, twice back —
    /// and Cancel. The document written is always drawn in the look chosen
    /// at Save; a theme that prepares alike (back where it started, or
    /// Auto's light side against the standard look) reuses the early
    /// preparation, another theme prepares again.
    func testABoxClickedInThePanelIsPreparedAgainNeverTheEarlyLook() async throws {
        let text = "# Title\n\nBody.\n"
        for (window, start, clicks, preparations) in [(theme("Nord"), false, 1, 2), (theme("Nord"), true, 1, 2),
                                                      (theme("Nord"), false, 2, 1), (theme("Nord"), true, 2, 1),
                                                      (theme(ThemeName.auto), false, 1, 1),
                                                      (theme(ThemeName.auto), true, 1, 1)] {
            var choices = ExportPanelChoices(themeName: window.name, usesCurrentTheme: start)
            let log = Preparations()
            let preparation = early(text, choices.options(windowTheme: window), log)
            let atCommand = choices.options(windowTheme: window)
            for _ in 0..<clicks { choices.set(.currentTheme, !choices.usesCurrentTheme) }
            let atSave = choices.options(windowTheme: window)
            let written = await preparation.pages(afterPanelSaving: text, options: atSave)
            let pages = try XCTUnwrap(written)
            let label = "\(window.name), start \(start), \(clicks) click(s)"
            XCTAssertTrue(same(pages.options, atSave), "\(label): the look chosen at Save is written")
            if clicks == 1 {
                XCTAssertFalse(same(pages.options, atCommand), "\(label): never the early look")
            }
            XCTAssertEqual(log.looks.count, preparations, "\(label): preparations")
        }
        let log = Preparations()
        var choices = ExportPanelChoices(themeName: "Nord", usesCurrentTheme: false)
        let preparation = early(text, choices.options(windowTheme: theme("Nord")), log)
        choices.set(.currentTheme, true)
        let cancelled = await preparation.pages(afterPanelSaving: nil, options: choices.options(windowTheme: theme("Nord")))
        XCTAssertNil(cancelled, "Cancel after a click writes nothing")
        _ = await preparation.earlyPagesForTesting()
        XCTAssertEqual(log.looks.count, 1, "and prepares nothing more")
    }

    /// The window's theme changing while the panel is up (box on): Save
    /// prepares in the theme the window shows then.
    /// A theme switched while the panel is up (T1 of the delta review): the
    /// box names the theme the window shows, and Save draws in that theme —
    /// prepared again, never the early look. The box's name and the written
    /// theme are the same.
    func testAThemeChangeWhileThePanelIsUpIsPreparedAgain() async throws {
        let text = "# Title\n"
        var choices = ExportPanelChoices(themeName: "Nord", usesCurrentTheme: true)
        let log = Preparations()
        let preparation = early(text, choices.options(windowTheme: theme("Nord")), log)
        choices.windowShows(themeName: theme("Dracula").name)
        let atSave = choices.options(windowTheme: theme("Dracula"))
        let written = await preparation.pages(afterPanelSaving: text, options: atSave)
        let pages = try XCTUnwrap(written)
        XCTAssertTrue(same(pages.options, .forExport(usesCurrentTheme: true, windowTheme: theme("Dracula"))))
        XCTAssertEqual(choices.themeName, pages.options.theme.name, "the box names the theme the PDF is drawn in")
        XCTAssertEqual(log.looks.count, 2)
    }

    /// The box follows the window's theme while the panel is up: the same
    /// fitted title, the whole one for VoiceOver and the tooltip, never wider
    /// than the panel's room; Auto keeps its name while its side changes; a
    /// closed window keeps the last name; no box never gets one.
    func testTheBoxNamesTheThemeTheWindowShows() throws {
        let accessory = try XCTUnwrap(ExportPanelAccessory(choices: ExportPanelChoices(themeName: "Nord",
                                                                                     usesCurrentTheme: true)))
        var resized = 0
        accessory.onResize = { resized += 1 }
        let box = try XCTUnwrap(accessory.button(.currentTheme))
        accessory.windowShows(theme("Dracula"))
        XCTAssertEqual(box.title, ExportPanelChoices.currentThemeTitle("Dracula"))
        XCTAssertEqual(box.accessibilityTitle(), ExportPanelChoices.currentThemeTitle("Dracula"))
        XCTAssertEqual(box.toolTip, ExportPanelChoices.currentThemeTitle("Dracula"))
        XCTAssertEqual(accessory.choices.themeName, "Dracula")
        XCTAssertEqual(box.state, .on, "the reader's click stays")
        XCTAssertEqual(accessory.choices.options(windowTheme: theme("Dracula")).theme.name, "Dracula",
                       "Save draws in the theme the box names")
        XCTAssertEqual(resized, 1, "a longer name: the panel lays the wider accessory out again")

        let long = "A custom theme with a very long name that would not fit the panel at all, really"
        let custom = MarkdownTheme(name: long, isDark: false, textColor: .black, secondaryTextColor: .gray,
                                   linkColor: .blue, blockquoteColor: .gray, backgroundColor: .white,
                                   codeBackgroundColor: .white, headerBackgroundColor: .white, borderColor: .gray,
                                   keywordColor: .purple, stringColor: .red, commentColor: .gray,
                                   numberColor: .blue, typeColor: .blue, checkboxColor: .green)
        accessory.windowShows(custom)
        XCTAssertEqual(box.accessibilityTitle(), ExportPanelChoices.currentThemeTitle(long), "VoiceOver: the whole name")
        XCTAssertTrue(box.title.contains("\u{2026}"), "shortened in the middle: \(box.title)")
        XCTAssertLessThanOrEqual(accessory.view.frame.width, ExportPanelAccessory.maximumWidth)
        XCTAssertLessThanOrEqual(box.frame.maxX, accessory.view.frame.width)
        XCTAssertEqual(resized, 2, "wider again, up to the room")

        accessory.windowShows(theme("Auto", .light))
        accessory.windowShows(theme("Auto", .dark))
        XCTAssertEqual(box.title, ExportPanelChoices.currentThemeTitle(theme("Auto", .dark).name), "Auto keeps its name")
        XCTAssertEqual(resized, 2, "a shorter name never shrinks the panel's accessory")
        accessory.windowShows(nil)
        XCTAssertEqual(accessory.choices.themeName, theme("Auto", .dark).name, "a closed window keeps the last name")

        var noBox = ExportPanelChoices(themeName: nil, usesCurrentTheme: true)
        noBox.windowShows(themeName: "Dracula")
        XCTAssertFalse(noBox.boxes.contains { $0.id == .currentTheme }, "a panel without the box never gets one")
    }

    // MARK: - Wiring (MarkdownExport.swift and the diagram renderer are not compiled here)

    private func code(_ file: String) throws -> String {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/\(file)")
        return ExportOptionsTests.code(try String(contentsOf: url, encoding: .utf8).components(separatedBy: "\n"))
    }

    private func count(_ pattern: String, in text: String) -> Int {
        (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
            in: text, range: NSRange(text.startIndex..., in: text)) ?? -1
    }

    /// Export as PDF: the panel carries the accessory; the early pages start
    /// from the choices at the command; at Save the choices as the reader
    /// left them, remembered only on Save, decide the look, and the early
    /// preparation decides whether to prepare again; the look's dark side
    /// reaches the diagram renderer. Print shows no accessory.
    func testExportAsPDFTakesItsLookFromThePanel() throws {
        let export = try code("MarkdownExport.swift")
        XCTAssertEqual(count(#"ExportOptions\.forExport\("#, in: export), 0, "the look only from the panel's choices")
        XCTAssertEqual(count(#"let choicesAtCommand = ExportPanelChoices\.atCommand\(windowTheme: themeAtCommand\)"#,
                             in: export), 1)
        XCTAssertEqual(count(#"let accessory = ExportPanelAccessory\(choices: choicesAtCommand\)"#, in: export), 1)
        XCTAssertEqual(count(#"savePanel\.accessoryView = accessory\?\.view"#, in: export), 1)
        XCTAssertEqual(count(#"accessoryView"#, in: export), 3, "Export's panel only (and its re-layout): Print shows none")
        XCTAssertEqual(count(#"savePanel\?\.accessoryView = nil\n\s*savePanel\?\.accessoryView = accessory\?\.view"#,
                             in: export), 1, "a wider box is laid out again")
        XCTAssertEqual(count(#"forName: UserDefaults\.didChangeNotification"#, in: export), 1)
        XCTAssertEqual(count(#"accessory\?\.windowShows\(target\.context\?\.theme\(\)\)"#, in: export), 1,
                       "the box follows the theme the window shows while the panel is up")
        XCTAssertEqual(count(#"NotificationCenter\.default\.removeObserver\(themeWatch\)"#, in: export), 1,
                       "and stops when the panel ends")
        XCTAssertEqual(count(#"options: choicesAtCommand\.options\(windowTheme: themeAtCommand\)\)"#, in: export), 1,
                       "the early pages from the choices at the command")
        XCTAssertEqual(count(#"let choices = accessory\?\.choices \?\? choicesAtCommand"#, in: export), 1)
        XCTAssertEqual(count(#"choices\.panelEnded\(saving: url != nil\)"#, in: export), 1)
        XCTAssertEqual(count(#"let options = choices\.options\(windowTheme: target\.context\?\.theme\(\) \?\? themeAtCommand,"#,
                             in: export), 1, "the choices at Save, the window's theme then")
        XCTAssertEqual(count(#"early\.pages\(afterPanelSaving: text, options: options\)"#, in: export), 1)
        XCTAssertEqual(count(#"MermaidPDFRenderer\.renderAll\(sources: sources, width: contentWidth, isDark: options\.isDark\)"#,
                             in: export), 1, "the export's dark side reaches the diagrams")
        let renderer = try code("MermaidPDFRenderer.swift")
        XCTAssertEqual(count(#"OffscreenDiagramSession\(width: width, isDark: isDark\)"#, in: renderer), 1)
        XCTAssertEqual(count(#"DiagramPictures\.collect\(sources: sources, isDark: isDark,"#, in: renderer), 1)
    }
}
