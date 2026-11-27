import XCTest
import AppKit
import SwiftUI

/// Export as PDF's save panel (v1.17, owner's question 21, variant A): ONE
/// box, "Use the current theme (<name>)", remembered when the reader saves;
/// the pages prepared while the panel is up are written only when the
/// choices at Save draw the same, else prepared again (`EarlyExportPreparation`).
///
/// Negative controls (each made by hand once, each fails a test here):
/// `exportPreparation` ignoring the options → `testABoxClickedInThePanelIsPreparedAgainNeverTheEarlyLook`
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

    // MARK: - The choices

    /// The box names the theme the window shows; off by default; as the
    /// reader last saved it; no box without a theme to offer.
    func testTheBoxNamesTheWindowsThemeAndStartsAsRemembered() throws {
        let suite = try TemporaryDefaults("ExportPanel")
        defer { suite.remove() }
        let fresh = ExportPanelChoices.atCommand(windowTheme: theme("Nord"), defaults: suite.defaults)
        XCTAssertEqual(fresh.boxes, [ExportPanelChoices.Box(id: .currentTheme, title: "Use the current theme (Nord)",
                                                            isOn: false, name: "Nord")])
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: theme(ThemeName.auto, .dark),
                                                    defaults: suite.defaults).boxes.first?.title,
                       "Use the current theme (Auto)", "Auto is Auto, on either side")
        suite.defaults.set(true, forKey: ExportOptions.usesCurrentThemeKey)
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: theme("Nord"), defaults: suite.defaults)
            .boxes.first?.isOn, true, "as last saved")
        XCTAssertEqual(ExportPanelChoices.atCommand(windowTheme: nil, defaults: suite.defaults).boxes, [],
                       "a window that cannot say its theme offers no box")
    }

    /// Off: the standard look; on: the window's theme, as the window shows it
    /// when the panel closes.
    func testTheBoxDecidesTheLook() {
        var choices = ExportPanelChoices(themeName: "Dracula", usesCurrentTheme: false)
        let dracula = theme("Dracula")
        XCTAssertTrue(choices.options(windowTheme: dracula).drawsLike(.standard()))
        choices.set(.currentTheme, true)
        XCTAssertTrue(choices.options(windowTheme: dracula).drawsLike(.documentTheme(dracula)))
        XCTAssertTrue(choices.options(windowTheme: nil).drawsLike(.standard()), "no theme to draw: standard")
        let none = ExportPanelChoices(themeName: nil, usesCurrentTheme: true)
        XCTAssertTrue(none.options(windowTheme: dracula).drawsLike(.standard()), "no box, no theme")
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
        XCTAssertNil(ExportPanelAccessory(choices: ExportPanelChoices(themeName: nil, usesCurrentTheme: true)),
                     "no box, no accessory")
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

    /// `drawsLike` compares every stored value of the options and of the
    /// theme: a new one must be added there (or this count changes).
    func testDrawsLikeComparesEveryStoredValue() {
        XCTAssertEqual(Mirror(reflecting: theme("Nord")).children.count, 17,
                       "MarkdownTheme gained a stored value: compare it in drawsLike")
        XCTAssertEqual(Mirror(reflecting: ExportOptions.standard()).children.count, 4,
                       "ExportOptions gained a stored value: compare it in drawsLike")
        XCTAssertTrue(ExportOptions.standard(fonts: .system).drawsLike(.standard(fonts: .system)))
        XCTAssertFalse(ExportOptions.standard(fonts: .system).drawsLike(.standard(fonts: DocumentFonts(body: "Another family"))),
                       "other fonts")
        XCTAssertFalse(ExportOptions.documentTheme(theme("Nord")).drawsLike(.documentTheme(theme("Dracula"))))
        XCTAssertFalse(ExportOptions.documentTheme(theme(ThemeName.auto, .light))
            .drawsLike(.documentTheme(theme(ThemeName.auto, .dark))), "Auto's two sides")
        XCTAssertFalse(ExportOptions.standard(fonts: .system).drawsLike(.documentTheme(theme(ThemeName.auto))),
                       "the standard look is not Auto's theme")
        var numbered = ExportOptions.standard(fonts: .system)
        numbered.pageNumbers = true
        XCTAssertFalse(numbered.drawsLike(.standard(fonts: .system)))
    }

    /// The same text in options that draw the same: the early pages; a
    /// changed text OR changed options: prepared again.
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
    /// and Cancel. The pages written are always in the look chosen at Save;
    /// a choice back where it started reuses the early pages.
    func testABoxClickedInThePanelIsPreparedAgainNeverTheEarlyLook() async throws {
        let text = "# Title\n\nBody.\n", nord = theme("Nord")
        for (start, clicks) in [(false, 1), (true, 1), (false, 2), (true, 2)] {
            var choices = ExportPanelChoices(themeName: nord.name, usesCurrentTheme: start)
            let log = Preparations()
            let preparation = early(text, choices.options(windowTheme: nord), log)
            for _ in 0..<clicks { choices.set(.currentTheme, !choices.usesCurrentTheme) }
            let atSave = choices.options(windowTheme: nord)
            let written = await preparation.pages(afterPanelSaving: text, options: atSave)
            let pages = try XCTUnwrap(written)
            let label = "start \(start), \(clicks) click(s)"
            XCTAssertTrue(pages.options.drawsLike(atSave), "\(label): the look chosen at Save is written")
            XCTAssertEqual(log.looks.count, clicks == 2 ? 1 : 2,
                           "\(label): \(clicks == 2 ? "back where it started: reused" : "prepared again")")
        }
        let log = Preparations()
        var choices = ExportPanelChoices(themeName: nord.name, usesCurrentTheme: false)
        let preparation = early(text, choices.options(windowTheme: nord), log)
        choices.set(.currentTheme, true)
        let cancelled = await preparation.pages(afterPanelSaving: nil, options: choices.options(windowTheme: nord))
        XCTAssertNil(cancelled, "Cancel after a click writes nothing")
        _ = await preparation.earlyPagesForTesting()
        XCTAssertEqual(log.looks.count, 1, "and prepares nothing more")
    }

    /// The window's theme changing while the panel is up (box on): Save
    /// prepares in the theme the window shows then.
    func testAThemeChangeWhileThePanelIsUpIsPreparedAgain() async throws {
        let text = "# Title\n", choices = ExportPanelChoices(themeName: "Nord", usesCurrentTheme: true)
        let log = Preparations()
        let preparation = early(text, choices.options(windowTheme: theme("Nord")), log)
        let atSave = choices.options(windowTheme: theme("Dracula"))
        let written = await preparation.pages(afterPanelSaving: text, options: atSave)
        let pages = try XCTUnwrap(written)
        XCTAssertTrue(pages.options.drawsLike(.documentTheme(theme("Dracula"))))
        XCTAssertEqual(log.looks.count, 2)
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
        XCTAssertEqual(count(#"accessoryView"#, in: export), 1, "Print shows no accessory")
        XCTAssertEqual(count(#"options: choicesAtCommand\.options\(windowTheme: themeAtCommand\)\)"#, in: export), 1,
                       "the early pages from the choices at the command")
        XCTAssertEqual(count(#"let choices = accessory\?\.choices \?\? choicesAtCommand"#, in: export), 1)
        XCTAssertEqual(count(#"choices\.panelEnded\(saving: url != nil\)"#, in: export), 1)
        XCTAssertEqual(count(#"let options = choices\.options\(windowTheme: target\.context\?\.theme\(\) \?\? themeAtCommand\)"#,
                             in: export), 1, "the choices at Save, the window's theme then")
        XCTAssertEqual(count(#"early\.pages\(afterPanelSaving: text, options: options\)"#, in: export), 1)
        XCTAssertEqual(count(#"MermaidPDFRenderer\.renderAll\(sources: sources, width: contentWidth, isDark: options\.isDark\)"#,
                             in: export), 1, "the export's dark side reaches the diagrams")
        let renderer = try code("MermaidPDFRenderer.swift")
        XCTAssertEqual(count(#"OffscreenDiagramSession\(width: width, isDark: isDark\)"#, in: renderer), 1)
        XCTAssertEqual(count(#"DiagramPictures\.collect\(sources: sources, isDark: isDark,"#, in: renderer), 1)
    }
}
