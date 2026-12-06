import XCTest
import SwiftUI
import AppKit

/// `ExportOptions` (v1.17, T3b): ONE value says how Print and Export as PDF
/// look. Print and the default export keep the light print look of 1.0–1.16
/// (`standard`); an export in the document's theme draws every colour from
/// the theme's roles (`themed`), renders its blocks on the theme's side and
/// fills the whole page with its background.
///
/// `MarkdownExport.swift` is not in this target (by design, see
/// `PrintableTableTests`), so what the printable views draw is guarded here in
/// three ways: the options and the palette themselves (pure); a scan of the
/// print files for any colour written at a drawing site (every colour there
/// must be a palette role or a run colour of the options' theme); and the
/// pieces that are compiled here — the parse, the diagram pictures per
/// Mermaid theme, the page fill, the window's theme in the export context.
///
/// Pins describe ROLES (constraint 28): a palette colour is compared with the
/// theme slot it must be, never with sRGB numbers — except the standard
/// palette, whose whole point is to be the old literals, value for value.
///
/// Negative controls (each made by hand once, each fails a test here):
/// a themed role mapped to the standard value → `testEveryRoleOfAThemedExportIsTheThemesOwn`;
/// `.foregroundColor(.black)` put back in a printable view →
/// `testNoColourIsWrittenAtADrawingSiteOfThePrintPath`; the `!isDark` gate put
/// back in `recordInlineSnapshot` → `testADarkWindowsSnapshotIsADarkExportsPicture`;
/// `collect` keyed light whatever `isDark` → `testDiagramPicturesAreCollectedPerMermaidTheme`;
/// the parse back on `.light` → `testAThemedExportParsesInTheThemeAtActualSize`;
/// `renderDiagram(…, false)` back in the offscreen render →
/// `testADarkExportRendersItsDiagramsInMermaidsDarkTheme`; the page fill back
/// to white → `testThePageFillCoversTheMediaBoxInThePagesColour`; `unbind`
/// not resetting `theme` → `testTheExportContextGivesTheWindowsThemeUntilUnbound`.
/// Review of T3b (the wiring in MarkdownExport.swift): a page begun without
/// `beginPage`, Print's preparation given a theme, a pass rendering its block
/// without `printedBlock` → `testThePrintPathTakesItsDecisionsFromTheOptions`;
/// `beginPage` without the fill → `testThePageFillCoversTheMediaBoxInThePagesColour`;
/// `printedBlock` without the scheme → `testBothPassesRenderABlockOnTheExportsSide`;
/// `forPrint` themed → `PrintPreparationTests.testEveryPreparationOfAPrintIsTheStandardLook`.
/// F2 (a themed quote as the window draws it): the rhythm not told how the
/// quote is drawn → `testThePrintPathTakesItsDecisionsFromTheOptions`; a
/// themed palette with the box → `testEveryRoleOfAThemedExportIsTheThemesOwn`;
/// the window quote's edges as a box →
/// `VerticalRhythmTests.testAQuoteDrawnAsInTheWindowIsReadByItsTextInPrint`.
/// The same three mutants of the export itself are checked on real PDFs by
/// the harness (`check-pdf-look.sh --mutants`, outside the repository).
@MainActor
final class ExportOptionsTests: XCTestCase {

    private var suite: TemporaryDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suite = try TemporaryDefaults("ExportOptions")
        MermaidSnapshotStore.retainSnapshotsForTesting(true)
        MermaidSnapshotStore.forgetFailedDiagramsForTesting()
    }

    override func tearDown() {
        MermaidSnapshotStore.forgetFailedDiagramsForTesting()
        MermaidSnapshotStore.retainSnapshotsForTesting(false)
        suite?.remove()
        suite = nil
        super.tearDown()
    }

    // MARK: Themes

    private let autoLight = MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .light)
    private let autoDark = MarkdownTheme.theme(named: ThemeName.auto, colorScheme: .dark)
    private let github = MarkdownTheme.theme(named: ThemeName.github, colorScheme: .dark)
    private let dracula = MarkdownTheme.theme(named: ThemeName.dracula, colorScheme: .light)

    /// A custom theme as `CustomThemeStore` loads one (docs/themes schema),
    /// with an alpha in its border, as custom themes may have.
    private func customTheme() throws -> MarkdownTheme {
        let json = """
        {
            "name": "Export Test Custom", "isDark": true,
            "textColor": "#E8E2D0", "secondaryTextColor": "#A39E8F",
            "linkColor": "#E0B558", "blockquoteColor": "#8F8A7C",
            "backgroundColor": "#1E2128", "codeBackgroundColor": "#2A2E37",
            "headerBackgroundColor": "#313540", "borderColor": "#4A4F5C80",
            "keywordColor": "#C9B5E8", "stringColor": "#B7BD73",
            "commentColor": "#9FB6C4", "numberColor": "#E5AFB7",
            "typeColor": "#9FB6C4", "checkboxColor": "#B7BD73"
        }
        """
        let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: Data(json.utf8))
        XCTAssertNil(dto.validationError)
        return dto.toTheme()
    }

    private func themes() throws -> [(MarkdownTheme, String)] {
        [(autoLight, "Auto light"), (github, "GitHub (light)"), (autoDark, "Auto dark"),
         (dracula, "Dracula (dark)"), (try customTheme(), "a custom dark theme")]
    }

    /// The colour `role` must be in an export in `theme`: the theme slot
    /// the screen draws that part with (`PrintPalette.themed`). A new role
    /// does not compile here until it is given its slot.
    private func expected(_ role: PrintPalette.Role, in theme: MarkdownTheme) -> Color {
        switch role {
        case .page: return theme.backgroundColor
        case .blockBackground: return .clear
        case .text: return theme.textColor
        case .secondaryText: return theme.secondaryTextColor
        case .codeBackground: return theme.codeBackgroundColor
        case .codeText: return theme.textColor
        case .quoteBar: return theme.blockquoteColor.opacity(0.5)
        case .quoteText: return theme.textColor
        case .quoteBackground: return .clear     // no box: the quote is the window's
        case .alertText: return theme.textColor
        case .tableBackground: return .clear
        case .tableBorder: return theme.borderColor
        case .tableHeaderBackground: return theme.headerBackgroundColor
        }
    }

    /// The print look of 1.0–1.16: what each printable view wrote before
    /// 1.17 (MarkdownExport.swift at 2d4f31a), value for value.
    private func standardValue(_ role: PrintPalette.Role, printTheme: MarkdownTheme) -> Color {
        switch role {
        case .page: return .white
        case .blockBackground: return .white
        case .text: return .black
        // 1.17: the theme's secondary colour, as the printed footnotes (the
        // 1.16 grey #808080 read at 3.56 : 1 on the code box).
        case .secondaryText: return printTheme.secondaryTextColor
        case .codeBackground: return Color(white: 0.95)
        case .codeText: return .black
        case .quoteBar: return Color.gray.opacity(0.4)
        case .quoteText: return Color(white: 0.3)
        case .quoteBackground: return Color(white: 0.96)
        case .alertText: return Color(white: 0.2)
        case .tableBackground: return .white
        case .tableBorder: return printTheme.borderColor
        case .tableHeaderBackground: return printTheme.headerBackgroundColor
        }
    }

    private func components(_ color: NSColor) -> [CGFloat] {
        guard let srgb = color.usingColorSpace(.sRGB) else { return [] }
        return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
    }

    private func resolved(_ color: Color, dark: Bool) -> [CGFloat] {
        var result: [CGFloat] = []
        NSAppearance(named: dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            result = components(NSColor(color))
        }
        return result
    }

    private func assertSameColour(_ a: [CGFloat], _ b: [CGFloat], _ message: String,
                                  file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(a.count, 4, message, file: file, line: line)
        XCTAssertEqual(a.count, b.count, message, file: file, line: line)
        for (x, y) in zip(a, b) {
            XCTAssertEqual(x, y, accuracy: 1.0 / 255.0, message + " \(a) vs \(b)", file: file, line: line)
        }
    }

    // MARK: The choice

    /// Print and the default export: the Auto light palette with the
    /// Settings fonts, the 1.16 print colours, no page numbers, no outline.
    func testPrintAndTheDefaultExportAreTheStandardLook() {
        suite.defaults.set("Georgia", forKey: DocumentFonts.bodyDefaultsKey)
        let fonts = DocumentFonts.fromUserDefaults(suite.defaults)
        let printTheme = MarkdownTheme.cached(for: .light).resolvingFonts(defaults: fonts)
        XCTAssertEqual(ExportOptions.standard().theme.fonts, MarkdownTheme.exportTheme(for: .light).fonts,
                       "by default the stored Settings fonts, as `exportTheme(for: .light)`")
        let standard = ExportOptions.standard(fonts: fonts)
        XCTAssertEqual(standard.theme.name, printTheme.name)
        XCTAssertFalse(standard.isDark)
        XCTAssertEqual(standard.colorScheme, .light)
        XCTAssertEqual(standard.theme.fonts, printTheme.fonts, "the Settings fonts, as before")
        XCTAssertEqual(standard.theme.fonts.body, "Georgia")
        XCTAssertEqual(standard.theme.textColor, printTheme.textColor)
        XCTAssertEqual(standard.theme.linkColor, printTheme.linkColor)
        XCTAssertFalse(standard.pageNumbers)
        XCTAssertFalse(standard.outline)
        for role in PrintPalette.Role.allCases {
            XCTAssertEqual(standard.palette.color(for: role), standardValue(role, printTheme: printTheme),
                           "\(role): the 1.16 print look")
        }
        for kind in AlertKind.allCases {
            XCTAssertEqual(standard.palette.alertAccent(kind), kind.accentColor(isDark: false))
        }
        XCTAssertEqual(standard.palette.mathText, NSColor.black, "formulas print black, as before")
        XCTAssertNil(standard.palette.appearanceName, "colours convert as before 1.17")
        XCTAssertTrue(standard.palette.quoteBox, "the quote keeps print's box")
    }

    /// The default is the standard look; the window's theme only when the
    /// reader asked for it AND the window could say which.
    func testTheExportTakesTheWindowsThemeOnlyWhenAsked() {
        let defaults = suite.defaults
        XCTAssertFalse(ExportOptions.usesCurrentTheme(in: defaults), "off unless the reader asks")
        let off = ExportOptions.forExport(usesCurrentTheme: ExportOptions.usesCurrentTheme(in: defaults),
                                          windowTheme: dracula)
        XCTAssertFalse(off.isDark)
        XCTAssertEqual(off.palette.page, .white)

        defaults.set(true, forKey: ExportOptions.usesCurrentThemeKey)
        XCTAssertTrue(ExportOptions.usesCurrentTheme(in: defaults))
        let on = ExportOptions.forExport(usesCurrentTheme: ExportOptions.usesCurrentTheme(in: defaults),
                                         windowTheme: dracula)
        XCTAssertEqual(on.theme.name, ThemeName.dracula)
        XCTAssertTrue(on.isDark)
        XCTAssertEqual(on.colorScheme, .dark)
        XCTAssertEqual(on.palette.page, dracula.backgroundColor)
        XCTAssertFalse(on.pageNumbers, "page numbers only when asked (PrintPagesTests)")
        XCTAssertTrue(on.outline, "Export as PDF always writes the outline (PrintPagesTests)")

        let unknown = ExportOptions.forExport(usesCurrentTheme: true, windowTheme: nil)
        XCTAssertFalse(unknown.isDark, "no window theme to take: the standard look")
        XCTAssertEqual(unknown.palette.page, .white)
    }

    /// The window's fonts come with its theme: a custom theme's family
    /// wins, the Settings family fills what it leaves unset — the window's
    /// own resolution, untouched.
    func testAThemedExportKeepsTheFontsTheWindowResolved() throws {
        let windowTheme = try customTheme().resolvingFonts(defaults: DocumentFonts(body: "Georgia", code: "Menlo"))
        let options = ExportOptions.documentTheme(windowTheme)
        XCTAssertEqual(options.theme.fonts, windowTheme.fonts)
        XCTAssertEqual(options.theme.fonts.body, "Georgia")
    }

    // MARK: The palette

    /// Every role print draws itself is the theme's own slot, for a light,
    /// a dark and a custom theme; the alert accents are GitHub's on the
    /// theme's side; formulas are the theme's text colour.
    func testEveryRoleOfAThemedExportIsTheThemesOwn() throws {
        for (theme, name) in try themes() {
            let options = ExportOptions.documentTheme(theme)
            XCTAssertEqual(options.isDark, theme.isDark, name)
            for role in PrintPalette.Role.allCases {
                XCTAssertEqual(options.palette.color(for: role), expected(role, in: theme), "\(name): \(role)")
            }
            for kind in AlertKind.allCases {
                XCTAssertEqual(options.palette.alertAccent(kind), kind.accentColor(isDark: theme.isDark),
                               "\(name): \(kind)")
            }
            assertSameColour(components(options.palette.mathText), resolved(theme.textColor, dark: theme.isDark),
                             "\(name): formulas in the text colour")
            XCTAssertEqual(options.palette.appearanceName, theme.isDark ? .darkAqua : .aqua, name)
            XCTAssertFalse(options.palette.quoteBox, "\(name): a quote as the window draws it, no box")
        }
    }

    /// A dark export never keeps a colour of the light print look: page,
    /// text, code box, quote box, table background and formulas all
    /// differ from the standard values (the white band a block would paint,
    /// the black text a modifier would force).
    func testADarkExportKeepsNoColourOfTheLightPrintLook() throws {
        let printTheme = MarkdownTheme.exportTheme(for: .light)
        for (theme, name) in try themes() where theme.isDark {
            let palette = ExportOptions.documentTheme(theme).palette
            for role in PrintPalette.Role.allCases where role != .tableBorder && role != .tableHeaderBackground {
                XCTAssertNotEqual(palette.color(for: role), standardValue(role, printTheme: printTheme),
                                  "\(name): \(role) is still the light print look")
            }
            XCTAssertNotEqual(components(palette.mathText), components(.black), "\(name): formulas")
            // Readable: the text against the page, by contrast, not by value.
            let text = resolved(palette.text, dark: true), page = resolved(palette.page, dark: true)
            func luminance(_ c: [CGFloat]) -> CGFloat {
                func linear(_ v: CGFloat) -> CGFloat { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
                return 0.2126 * linear(c[0]) + 0.7152 * linear(c[1]) + 0.0722 * linear(c[2])
            }
            XCTAssertGreaterThan((luminance(text) + 0.05) / (luminance(page) + 0.05), 4.5,
                                 "\(name): light text on a dark page")
        }
    }

    /// The Auto palettes use system colours (`.gray` quotes and borders,
    /// Auto dark's `.green` box; `.blue` here as the clearest
    /// case): AppKit resolves them under the current appearance unless
    /// told. A themed palette resolves them on ITS side; the standard one
    /// converts as before 1.17.
    func testSystemColoursResolveOnTheExportsSide() {
        let dark = ExportOptions.documentTheme(autoDark).palette
        let light = ExportOptions.documentTheme(autoLight).palette
        let linkOnDark = resolved(.blue, dark: true), linkOnLight = resolved(.blue, dark: false)
        XCTAssertNotEqual(linkOnDark, linkOnLight, "precondition: the system blue differs by side")
        for appearance in [NSAppearance.Name.aqua, .darkAqua] {
            NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
                assertSameColour(components(dark.nsColor(.blue)), linkOnDark, "dark export under \(appearance)")
                assertSameColour(components(light.nsColor(.blue)), linkOnLight, "light export under \(appearance)")
                assertSameColour(components(ExportOptions.standard().palette.nsColor(.blue)),
                                 components(NSColor(Color.blue)), "standard: as converted before")
            }
        }
    }

    /// `ImageRenderer` (every printed block) starts from the DEFAULT
    /// environment — light, whatever the app's appearance — and honours an
    /// explicit colour scheme: the generator renders each block under
    /// `options.colorScheme` (probe of 2026-11-27, kept as a canary).
    func testTheBlockRendererResolvesSystemColoursOnTheSideItIsTold() throws {
        func pixel(_ scheme: ColorScheme?) throws -> [CGFloat] {
            let swatch = Rectangle().fill(Color.gray).frame(width: 8, height: 8)
            let renderer = scheme.map { ImageRenderer(content: AnyView(swatch.environment(\.colorScheme, $0))) }
                ?? ImageRenderer(content: AnyView(swatch))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let colour = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 4, y: 4))
            return components(colour)
        }
        let byDefault = try pixel(nil), light = try pixel(.light), dark = try pixel(.dark)
        assertSameColour(byDefault, light, "the default environment is light")
        XCTAssertNotEqual(light, dark, "an explicit dark scheme reaches the colours")
        XCTAssertEqual(ExportOptions.documentTheme(autoDark).colorScheme, .dark)
        XCTAssertEqual(ExportOptions.standard().colorScheme, .light, "the standard look renders as before")
    }

    // MARK: The page

    /// Both passes of the page generator — measuring and drawing — take a
    /// block through `printedBlock`: at the column's width, on the export's
    /// side (review of T3b: a drawing pass without the scheme drew an
    /// Auto-dark export's system colours light, and no test saw it).
    func testBothPassesRenderABlockOnTheExportsSide() throws {
        func rendered(_ options: ExportOptions) throws -> (size: CGSize, colour: [CGFloat]) {
            let swatch = Rectangle().fill(Color.gray).frame(height: 8)
            let renderer = ImageRenderer(content: options.printedBlock(swatch, width: 20))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            let colour = try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 10, y: 4))
            return (CGSize(width: image.width, height: image.height), components(colour))
        }
        func reference(_ scheme: ColorScheme) throws -> [CGFloat] {
            let renderer = ImageRenderer(content: Rectangle().fill(Color.gray).frame(width: 20, height: 8)
                .environment(\.colorScheme, scheme))
            renderer.scale = 1
            let image = try XCTUnwrap(renderer.cgImage)
            return components(try XCTUnwrap(NSBitmapImageRep(cgImage: image).colorAt(x: 10, y: 4)))
        }
        let dark = try rendered(.documentTheme(autoDark))
        XCTAssertEqual(dark.size, CGSize(width: 20, height: 8), "the column's width, the block's own height")
        assertSameColour(dark.colour, try reference(.dark), "an Auto-dark export resolves on the dark side")
        assertSameColour(try rendered(.standard()).colour, try reference(.light), "the standard look on the light side")
        XCTAssertNotEqual(try reference(.dark), try reference(.light), "the swatch tells the sides apart")
    }

    /// The page fill covers the whole media box, margins included, in the
    /// palette's page colour; the standard page is white as before.
    func testThePageFillCoversTheMediaBoxInThePagesColour() throws {
        func page(_ options: ExportOptions) throws -> NSBitmapImageRep {
            let data = NSMutableData()
            var box = CGRect(x: 0, y: 0, width: 612, height: 792)
            let context = try XCTUnwrap(CGContext(consumer: XCTUnwrap(CGDataConsumer(data: data)), mediaBox: &box, nil))
            // As the page loop begins every page (`ExportOptions.beginPage`).
            options.beginPage(context, mediaBox: box)
            context.endPDFPage()
            context.closePDF()
            let document = try XCTUnwrap(CGPDFDocument(XCTUnwrap(CGDataProvider(data: data))))
            let pdf = try XCTUnwrap(document.page(at: 1))
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 612, pixelsHigh: 792,
                                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                        isPlanar: false, colorSpaceName: .calibratedRGB,
                                                        bytesPerRow: 0, bitsPerPixel: 0))
            let drawing = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            // Paper: a pixel the fill misses stays transparent.
            drawing.cgContext.clear(CGRect(x: 0, y: 0, width: 612, height: 792))
            drawing.cgContext.drawPDFPage(pdf)
            drawing.flushGraphics()
            return bitmap
        }
        for (theme, name) in try themes() + [(MarkdownTheme.exportTheme(for: .light), "standard")] {
            let options = name == "standard" ? ExportOptions.standard() : ExportOptions.documentTheme(theme)
            let bitmap = try page(options)
            let expected = name == "standard" ? [1, 1, 1, 1] : resolved(theme.backgroundColor, dark: theme.isDark)
            // Corners and the middle of each 40 pt margin, and the content area.
            for (x, y) in [(0, 0), (611, 0), (0, 791), (611, 791), (306, 20), (306, 771), (20, 396), (591, 396),
                           (306, 396)] {
                let colour = try XCTUnwrap(bitmap.colorAt(x: x, y: y))
                assertSameColour(components(colour), expected, "\(name): page pixel (\(x), \(y))")
            }
        }
    }

    // MARK: The parse and the diagrams

    /// The run colours and fonts as SwiftUI `Text` reads them — colours
    /// compared with each other, never with stored values.
    private func dump(_ blocks: [MarkdownBlock]) -> [String] {
        blocks.flatMap { block -> [String] in
            guard case .text(let attributed) = block.content else { return ["\(block.id) \(block.content)"] }
            return attributed.runs.map { run in
                let colour = run.foregroundColor.map { "\($0)" } ?? "-"
                let font = run[AttributeScopes.AppKitAttributes.FontAttribute.self].map {
                    "\($0.familyName ?? "-") \($0.pointSize)" } ?? "-"
                return "\(block.id) \"\(String(attributed[run.range].characters))\" \(font) \(colour)"
            }
        }
    }

    /// The prepared blocks of a themed export are the parse in the theme at
    /// 1.0 zoom (links, inline code, task boxes, footnotes and rules carry
    /// the theme's run colours), and the document carries the options to
    /// the generator.
    func testAThemedExportParsesInTheThemeAtActualSize() async {
        let text = "# Title\n\nBody with a [link](https://example.com), `code`[^1] and a rule.\n\n---\n\n"
            + "- [x] done\n\n[^1]: A note.\n"
        let options = ExportOptions.documentTheme(dracula)
        let prepared = await PrintPreparation.prepare(documentText: text, options: options) { _ in DiagramPictures.Collected() }
        // As paper shows it: the footnote list without its back links (T2d).
        XCTAssertEqual(dump(prepared.blocks),
                       dump(PrintPreparation.printable(MarkdownBlockParser(theme: dracula, fontScale: 1).parse(text))))
        XCTAssertNotEqual(dump(prepared.blocks), dump(MarkdownBlockParser(colorScheme: .light).parse(text)),
                          "the dump sees the theme")
        XCTAssertEqual(prepared.options.theme.name, ThemeName.dracula)
        XCTAssertTrue(prepared.options.isDark)

        let standard = await PrintPreparation.prepare(documentText: text, options: .standard()) { _ in DiagramPictures.Collected() }
        XCTAssertEqual(dump(standard.blocks),
                       dump(PrintPreparation.printable(MarkdownBlockParser(colorScheme: .light).parse(text))),
                       "Print and the default export: the light parse, as before")
        XCTAssertFalse(standard.options.isDark)
    }

    private func picture() -> NSImage { NSImage(size: NSSize(width: 8, height: 8)) }

    /// A dark window's inline snapshot at 100 % is what a dark export
    /// prints; never a picture for Print or the default export.
    func testADarkWindowsSnapshotIsADarkExportsPicture() {
        let diagram = "graph TD\n  dark-\(UUID().uuidString)"
        let shot = picture()
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: true, diagram: diagram, isDark: true,
                                                  fontScale: 1, contentWidth: 600)
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: diagram, isDark: true), .picture(shot))
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: diagram), .unknown, "print draws Mermaid light")

        let zoomed = "graph TD\n  zoomed-\(UUID().uuidString)"
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: true, diagram: zoomed, isDark: true,
                                                  fontScale: 1.5, contentWidth: 600)
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: zoomed, isDark: true), .unknown,
                       "a zoomed picture is not print's size, on either side")
        let failed = "graph TD\n  failed-\(UUID().uuidString)"
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: false, diagram: failed, isDark: true,
                                                  fontScale: 1, contentWidth: 600)
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: failed, isDark: true), .unknown,
                       "the error text is never a picture")
    }

    /// `DiagramPictures.collect` reads and writes the pictures and failure
    /// marks of ITS Mermaid theme only: a light picture or a light failure
    /// never stands in for the dark side, and a dark render leaves the light
    /// side as it was.
    func testDiagramPicturesAreCollectedPerMermaidTheme() async {
        let good = "graph TD\n  good-\(UUID().uuidString)", broken = "graph TD\n  broken-\(UUID().uuidString)"
        let lightPicture = picture()
        MermaidSnapshotStore.setPrintPicture(lightPicture, diagram: good)
        MermaidSnapshotStore.recordOutcome(rendered: false, diagram: broken, isDark: false)

        var asked: [String] = []
        let rendered = picture()
        let dark = await DiagramPictures.collect(sources: [good, broken], isDark: true, budget: 20,
                                                 now: { Date(timeIntervalSince1970: 0) }) { source, _ in
            asked.append(source)
            return source == good ? .rendered(rendered) : .failed
        }
        XCTAssertEqual(asked, [good, broken], "the dark side renders its own: no light picture, no light mark")
        XCTAssertTrue(dark.pictures[good] === rendered)
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: good, isDark: true), .picture(rendered))
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: broken, isDark: true), .failed)
        XCTAssertEqual(MermaidSnapshotStore.printPicture(diagram: good), .picture(lightPicture),
                       "the light picture is untouched")

        asked = []
        let light = await DiagramPictures.collect(sources: [good, broken], budget: 20,
                                                  now: { Date(timeIntervalSince1970: 0) }) { source, _ in
            asked.append(source)
            return .timedOut
        }
        XCTAssertEqual(asked, [], "the light side uses its picture and skips its own failure")
        XCTAssertTrue(light.pictures[good] === lightPicture)
        XCTAssertNil(light.pictures[broken])
    }

    /// The offscreen render of a dark export asks Mermaid for its dark
    /// theme: the same diagram's ink is darker overall than the light one's
    /// (compared with each other, never with stored values).
    func testADarkExportRendersItsDiagramsInMermaidsDarkTheme() async throws {
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/Resources")
        let template = resources.appendingPathComponent("mermaid-template.html")
        let source = "graph LR\n    A[Open file] --> B{Has diagrams?}\n    B -->|yes| C[Render pictures]"
        func meanLuminance(isDark: Bool) async throws -> CGFloat {
            let session = OffscreenDiagramSession(width: 532, isDark: isDark,
                                                  templateURL: template, resourcesURL: resources)
            let outcome = await session.render(source, timeout: 40)
            session.close()
            guard case .rendered(let image) = outcome else {
                XCTFail("no picture (isDark \(isDark)): needs WebKit's web content process and \(resources.path)")
                return 0
            }
            let bitmap = try XCTUnwrap(image.tiffRepresentation.flatMap(NSBitmapImageRep.init(data:)))
            var sum: CGFloat = 0, count: CGFloat = 0
            for y in stride(from: 0, to: bitmap.pixelsHigh, by: 2) {
                for x in stride(from: 0, to: bitmap.pixelsWide, by: 2) {
                    guard let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5 else {
                        continue
                    }
                    sum += 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
                    count += 1
                }
            }
            XCTAssertGreaterThan(count, 0, "the diagram drew something")
            return count > 0 ? sum / count : 0
        }
        let light = try await meanLuminance(isDark: false)
        let dark = try await meanLuminance(isDark: true)
        XCTAssertLessThan(dark, light - 0.2, "Mermaid's dark theme: dark boxes, light lines")
    }

    // MARK: The window's theme

    /// The export context hands Export as PDF the window's theme while the
    /// window is open, and nothing — holding nothing — once unbound.
    func testTheExportContextGivesTheWindowsThemeUntilUnbound() {
        let context = ExportWindowContext()
        XCTAssertNil(context.theme(), "unbound: no theme")
        final class Holder { let theme: MarkdownTheme; init(_ theme: MarkdownTheme) { self.theme = theme } }
        weak var weakHolder: Holder?
        autoreleasepool {
            let holder = Holder(dracula)
            weakHolder = holder
            context.theme = { holder.theme }
            XCTAssertEqual(context.theme()?.name, ThemeName.dracula)
            context.unbind()
        }
        XCTAssertNil(weakHolder, "an unbound export context still holds the view's state")
        XCTAssertNil(context.theme())
    }

    // MARK: No colour at a drawing site

    /// One colour written where print draws — a literal (`Color(white:)`,
    /// `.black`, a hex, an RGB fill) or a fixed scheme (`colorScheme: .light`,
    /// `exportTheme(for:)`, `isDark: false`) — and that part of the page
    /// ignores the options. Comments are not code.
    private static let forbidden: [(pattern: String, what: String)] = [
        (#"(?<![A-Za-z])(NS|CG|UI)?Color\("#, "a colour built in place"),
        (#"\.(white|black|gray|grey|red|green|blue|yellow|orange|purple|pink|brown|cyan|mint|teal|indigo)\b"#,
         "a named colour"),
        (##""#?[0-9A-Fa-f]{6}([0-9A-Fa-f]{2})?""##, "a hex colour"),
        (#"hex:"#, "a hex colour"),
        (#"setFillColor\(red|setStrokeColor\(red|setFillColor\(gray|setStrokeColor\(gray"#, "an RGB fill"),
        (#"colorScheme: \.(light|dark)"#, "a fixed colour scheme"),
        (#"exportTheme\("#, "the light export theme instead of the options' theme"),
        (#"isDark: (false|true)\b"#, "a fixed Mermaid or alert side"),
        (#"renderDiagram\(.*, (false|true)\)"#, "a fixed Mermaid theme"),
        (#"\.opacity\("#, "a tint built in place"),
    ]

    /// What may stay, each for a reason. An entry that no longer matches
    /// anything fails too, so the list cannot grow stale.
    private static let allowed: [(file: String, text: String, reason: String)] = [
        ("MarkdownExport.swift", "Rectangle().fill(accent.opacity(BlockLayout.Alert.tintOpacity))",
         "the alert's tint of its own accent, as AlertBlockView draws it on screen: a palette role (alertAccent) "
         + "at the screen's opacity (with the bar, clipped inside the ground: K1)"),
    ]

    /// The files of the print path: the printable views, the page loop and
    /// the commands; the preparation; the offscreen diagram renderer; the
    /// printed formulas (v1.17); the printed `<details>` summary (only that
    /// view of its file).
    private static func printPathSources() throws -> [(file: String, lines: [String])] {
        let app = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        var sources: [(String, [String])] = []
        for file in ["MarkdownExport.swift", "PrintPreparation.swift", "MermaidPDFRenderer.swift",
                     "OffscreenMermaidRender.swift", "PrintedFormula.swift"] {
            let text = try String(contentsOf: app.appendingPathComponent(file), encoding: .utf8)
            sources.append((file, text.components(separatedBy: "\n")))
        }
        let measurer = try String(contentsOf: app.appendingPathComponent("BlockHeightMeasurer.swift"), encoding: .utf8)
            .components(separatedBy: "\n")
        let start = try XCTUnwrap(measurer.firstIndex { $0.hasPrefix("struct PrintedContainerSummary") })
        let end = measurer[(start + 1)...].firstIndex { $0.hasPrefix("// MARK:") } ?? measurer.count
        sources.append(("BlockHeightMeasurer.swift (PrintedContainerSummary)", Array(measurer[start..<end])))
        return sources
    }

    /// Every hit of `forbidden` in `lines`, comments left out.
    static func colourWrites(in lines: [String], allowed: [String] = []) -> [String] {
        var hits: [String] = []
        for (number, line) in lines.enumerated() {
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("//") { continue }
            let uncommented = code.components(separatedBy: " //").first ?? code
            if allowed.contains(where: { uncommented.contains($0) }) { continue }
            for rule in forbidden where uncommented.range(of: rule.pattern, options: .regularExpression) != nil {
                hits.append("line \(number + 1): \(rule.what): \(uncommented)")
            }
        }
        return hits
    }

    func testNoColourIsWrittenAtADrawingSiteOfThePrintPath() throws {
        let sources = try Self.printPathSources()
        XCTAssertEqual(sources.count, 6)
        XCTAssertTrue(sources.contains { $0.file == "MarkdownExport.swift" && $0.lines.count > 1000 },
                      "the scan reads the real export file")
        for source in sources {
            let allowed = Self.allowed.filter { source.file.hasPrefix($0.file) }.map(\.text)
            let hits = Self.colourWrites(in: source.lines, allowed: allowed)
            XCTAssertEqual(hits, [], "\(source.file): every colour comes from ExportOptions (theme or palette)")
        }
        for entry in Self.allowed {
            let used = sources.contains { source in
                source.file.hasPrefix(entry.file) && source.lines.contains { $0.contains(entry.text) }
            }
            XCTAssertTrue(used, "allowed but no longer there (drop it): \(entry.text)")
        }
    }

    /// The page generator and Print take their decisions from the options
    /// (review of T3b: dropping the page fill, building Print from the
    /// window's theme or leaving the colour scheme out of one pass each
    /// passed every test). MarkdownExport.swift is not compiled here, so its
    /// call sites are read: each decision is REQUIRED where it belongs and
    /// the raw call that would bypass it is forbidden.
    func testThePrintPathTakesItsDecisionsFromTheOptions() throws {
        let sources = try Self.printPathSources()
        let export = try XCTUnwrap(sources.first { $0.file == "MarkdownExport.swift" })
        let preparation = try XCTUnwrap(sources.first { $0.file == "PrintPreparation.swift" })
        let code = Self.code(export.lines)
        func count(_ pattern: String, in text: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: text, range: NSRange(text.startIndex..., in: text)) ?? -1
        }
        // Both passes: every printable block through `printedBlock` — the
        // measuring pass, the drawing pass, a page of a long table's rows,
        // a slice inside a tall row (R3: its rows only, its header band),
        // and for a table row taller than a page its line cuts (the row
        // drawn alone, or a key-value table drawn whole).
        XCTAssertEqual(count(#"MarkdownPrintableBlockView\("#, in: code), 6,
                       "measuring, drawing, a page of rows, a slice in a tall row, a tall row's line cuts (two ways)")
        XCTAssertEqual(count(#"options\.printedBlock\(\s*MarkdownPrintableBlockView\("#, in: code), 6,
                       "each renders its block through printedBlock (width, height, colour scheme)")
        XCTAssertEqual(count(#"options\.printedBlock\(\s*MarkdownPrintableBlockView\([^;]*?\),\s*width: contentWidth\)"#,
                             in: code), 6, "all at the page's content width: measured as drawn")
        XCTAssertEqual(count(#"\.environment\(\\\.colorScheme"#, in: code), 0,
                       "the colour scheme only through printedBlock")
        // Every page begun in its colour.
        XCTAssertEqual(count(#"options\.beginPage\(pdfContext, mediaBox: mediaBox\)"#, in: code), 1)
        XCTAssertEqual(count(#"beginPDFPage"#, in: code), 0, "no page begun without its fill")
        XCTAssertEqual(count(#"fillPage\("#, in: code), 0, "the fill only through beginPage")
        // The gaps read the quote's real layout (a themed quote has no box).
        XCTAssertEqual(count(#"quoteBox: options\.palette\.quoteBox\)"#, in: code), 1,
                       "PrintRhythm.row is told how the quote is drawn")
        XCTAssertEqual(count(#"if options\.palette\.quoteBox \{"#, in: code), 1,
                       "the quote view draws what the palette says")
        // Print: the job decides (`preparePrint` → `forPrint`), the command
        // hands it the export's own preparation, untouched.
        XCTAssertEqual(count(#"prepare: PDFExportManager\.prepare\(documentText:options:\),"#, in: code), 1)
        XCTAssertEqual(count(#"ExportOptions\.forExport\("#, in: code), 0,
                       "Export as PDF's look comes from its panel's choices (ExportPanelTests)")
        XCTAssertEqual(count(#"ExportOptions\.(standard|documentTheme|forPrint)\("#, in: code), 0,
                       "the export file builds no look of its own")
        // The outline, the page numbers and the title (T3c review, C1): each
        // read from the options, where the options say.
        XCTAssertEqual(count(#"let outline = options\.outline\s*\?\s*PDFOutlinePlan\.plan\("#, in: code), 1,
                       "the outline planned when the options ask for it")
        XCTAssertEqual(count(#"PDFOutlineWriter\.write\(outline, to: pdfContext, pageHeight: pageHeight, topMargin: margin\)"#,
                             in: code), 1, "and written into the PDF")
        // A page is drawn as soon as it is final (J): by what the document is
        // known to have then — two pages at least before the last block's,
        // the whole count after it.
        XCTAssertEqual(count(#"if options\.pageNumbers && PageNumbers\.shows\(pageCount: pagesAtLeast\) \{"#,
                             in: code), 1, "numbers only when asked, never on a one-page document")
        XCTAssertEqual(count(#"PageNumbers\.(shows|draw)\("#, in: code), 2, "decided and drawn in one place")
        XCTAssertEqual(count(#"while drawnPages < paginator\.page \{ drawPage\(pagesAtLeast: paginator\.page \+ 1\) \}"#,
                             in: code), 1)
        XCTAssertEqual(count(#"while drawnPages < pageCount \{ drawPage\(pagesAtLeast: pageCount\) \}"#, in: code), 1)
        XCTAssertEqual(count(#"PDFOutlineWriter\.auxiliaryInfo\(title: options\.title\)"#, in: code), 1,
                       "the PDF's title is the options' title")
        XCTAssertEqual(count(#"title: url\.map\(ExportOptions\.title\(forSavedFile:\)\)\)"#, in: code), 1,
                       "the options' title is the saved file's name (C2)")
        XCTAssertEqual(count(#"title: suggestedName|title: url\.path|title: documentURL"#, in: code), 0,
                       "never the source's name, never a path")
        let prepared = Self.code(preparation.lines)
        XCTAssertEqual(count(#"let options = ExportOptions\.forPrint\(\)"#, in: prepared), 1)
        XCTAssertEqual(count(#"forExport\(|documentTheme\("#, in: prepared), 0, "Print never takes a theme")
    }

    /// A formula is printed for what it is drawn on (release's math, merged
    /// into the themed export): in a themed export the window's own ink and
    /// grounds — the theme's text on its page, its header band, its alert
    /// tints (`MathGround`), so a formula in a Dracula PDF is the picture the
    /// Dracula window draws (ink and ground are its cache key) and the colour
    /// rule judges an author's colours on the dark ground; the standard look
    /// keeps black on white paper, header band and tints over white
    /// (release's print, byte for byte).
    func testFormulasArePrintedForTheirGround() {
        func rgb(_ color: NSColor) -> [Int] {
            let c = color.usingColorSpace(.sRGB) ?? color
            return [c.redComponent, c.greenComponent, c.blueComponent, c.alphaComponent].map { Int(($0 * 1000).rounded()) }
        }
        for (name, scheme) in [(ThemeName.nord, ColorScheme.dark), (ThemeName.dracula, .dark),
                               (ThemeName.solarizedLight, .light), (ThemeName.github, .light), (ThemeName.auto, .dark)] {
            let theme = MarkdownTheme.theme(named: name, colorScheme: scheme)
            let palette = ExportOptions.documentTheme(theme).palette
            let label = "\(name) \(scheme)"
            let side = NSAppearance(named: theme.isDark ? .darkAqua : .aqua)
            var window: (ink: NSColor, page: NSColor, header: NSColor, alerts: [NSColor]) =
                (.clear, .clear, .clear, [])
            (side ?? NSApp.effectiveAppearance).performAsCurrentDrawingAppearance {
                window = (NSColor(theme.textColor).usingColorSpace(.sRGB) ?? .clear,
                          MathGround.page(theme).usingColorSpace(.sRGB) ?? .clear,
                          MathGround.tableHeader(theme).usingColorSpace(.sRGB) ?? .clear,
                          AlertKind.allCases.map { MathGround.alert($0, theme: theme).usingColorSpace(.sRGB) ?? .clear })
            }
            XCTAssertEqual(rgb(palette.mathText), rgb(window.ink), "\(label): the window's formula ink")
            XCTAssertEqual(rgb(palette.formulaPage), rgb(window.page), "\(label): on the page")
            XCTAssertEqual(rgb(palette.formulaTableHeader), rgb(window.header), "\(label): on the header band")
            XCTAssertEqual(AlertKind.allCases.map { rgb(palette.formulaAlert($0)) }, window.alerts.map(rgb),
                           "\(label): on each alert's tint")
        }
        let standard = ExportOptions.standard(fonts: .system)
        let paper = NSColor.white
        XCTAssertEqual(rgb(standard.palette.mathText), rgb(.black))
        XCTAssertEqual(rgb(standard.palette.formulaPage), rgb(paper), "white paper")
        XCTAssertEqual(rgb(standard.palette.formulaTableHeader),
                       rgb(MathGround.tableHeader(standard.theme, page: paper)), "release's header ground")
        XCTAssertEqual(AlertKind.allCases.map { rgb(standard.palette.formulaAlert($0)) },
                       AlertKind.allCases.map { rgb(MathGround.alert($0, theme: standard.theme, page: paper)) },
                       "release's alert grounds")
    }

    /// The print path hands every formula its palette's ink and ground: the
    /// header band's and an alert's where they are drawn on, the page
    /// elsewhere — never white paper written in place.
    func testThePrintedFormulasTakeTheirGroundFromThePalette() throws {
        let sources = try Self.printPathSources()
        let code = Self.code(try XCTUnwrap(sources.first { $0.file == "MarkdownExport.swift" }).lines)
        func count(_ pattern: String) -> Int {
            (try? NSRegularExpression(pattern: pattern))?.numberOfMatches(
                in: code, range: NSRange(code.startIndex..., in: code)) ?? -1
        }
        XCTAssertEqual(count(#"ground: row == nil \? palette\.formulaTableHeader : nil, inWindowsBox: false\)"#), 1,
                       "header cells (in SwiftUI's own box, as before 1.17)")
        XCTAssertEqual(count(#"private var ground: NSColor \{ options\.palette\.formulaAlert\(kind\) \}"#), 1)
        XCTAssertEqual(count(#"(?<!back)ground: ground(, column: \$1)?\)"#), 4,
                       "an alert's lines, headings (1.17) and display formulas, and the quoted formula's test "
                       + "(`drawsDisplayFormula`)")
        XCTAssertEqual(count(#"let ground = ground \?\? palette\.formulaPage"#), 1, "text: the page by default")
        // Every display formula — a `$$` block, a quote's, an alert's, a
        // note's (v1.17, T5c) — through the palette's one call
        // (`PrintPalette.displayFormula`: its ink or a note's text ink
        // resolved on the palette's side, the ground or the page).
        XCTAssertEqual(count(#"palette\.displayFormula\(latex, fontSize: fontSize, ink: ink\.map \{ palette\.nsColor\(\$0\) \},\s*ground: ground, column: column\)"#),
                       1, "the printed display formula")
        XCTAssertEqual(count(#"palette\.drawsDisplayFormula\(latex, ground: ground\)"#), 1, "a quoted display formula")
        XCTAssertEqual(count(#"MathFormula\.displayBlock\("#), 0, "no display formula printed past the palette")
        XCTAssertEqual(count(#"\?\? palette\.mathText,\s*background: ground, maxWidth: maxWidth\)"#), 1,
                       "inline: ink and ground")
        XCTAssertEqual(count(#"MathGround\.(tableHeader|alert|page)\("#), 0, "no ground of the window's page in print")
    }

    /// `lines` as one string, comments left out (as `colourWrites` reads them).
    static func code(_ lines: [String]) -> String {
        lines.compactMap { line -> String? in
            let code = line.trimmingCharacters(in: .whitespaces)
            if code.hasPrefix("//") { return nil }
            return code.components(separatedBy: " //").first ?? code
        }.joined(separator: "\n")
    }

    /// The scan finds what it is for, and passes the palette's own words.
    func testTheColourScanFindsLiteralsAndPassesRoles() {
        let literals = [
            ".foregroundColor(.black)", ".background(Color(white: 0.95))", ".fill(Color.gray.opacity(0.4))",
            "pdfContext.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)", "MarkdownRenderer(colorScheme: .light)",
            "private let theme = MarkdownTheme.exportTheme(for: .light)", "Color(hex: \"282A36\")",
            "kind.accentColor(isDark: false)", "webView.evaluateJavaScript(\"renderDiagram(\\(json), false);\")",
            "var mathImage = MathImage(latex: latex, textColor: NSColor(white: 0, alpha: 1))",
        ]
        for literal in literals {
            XCTAssertFalse(Self.colourWrites(in: [literal]).isEmpty, "not found: \(literal)")
        }
        let roles = [
            ".foregroundColor(palette.text)", ".background(options.palette.codeBackground)",
            "options.palette.fillPage(pdfContext, mediaBox: mediaBox)", "MarkdownRenderer(theme: options.theme)",
            ".environment(\\.colorScheme, options.colorScheme)", "/// `.black` in a comment is not code",
            "color: linkColor.map { palette.nsColor($0) } ?? palette.mathText",
            "renderDiagram(\\(jsLiteral), \\(isDark ? \"true\" : \"false\"));",
        ]
        for role in roles {
            XCTAssertEqual(Self.colourWrites(in: [role]), [], role)
        }
    }
}
