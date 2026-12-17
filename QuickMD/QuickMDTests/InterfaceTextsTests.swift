import SwiftUI
import XCTest

/// Part 2 of #69 (1.18): the interface texts composed outside the parser and
/// the renderer, tested through the very functions their windows call
/// (`InterfaceTexts.swift` and the types that own a text). The expected
/// values are what the base (c917c41) returned for the same inputs, written
/// out; where a text differs from the base on purpose, the test says so.
///
/// Constraint 28: the lookups read the test bundle's own English tables;
/// an argument in a right-to-left script is expected as the OS formats it,
/// measured (`osShown`), never assumed.
final class InterfaceTextsTests: XCTestCase {

    private static let hebrew = "\u{05DE}\u{05E1}\u{05DE}\u{05DB}\u{05D9}\u{05DD}"

    // MARK: - Toasts and menus of the window

    /// The zoom pill, Settings ▸ Fonts ▸ Default zoom and the zoom toast:
    /// the number as the base wrote it (zoom stays under 1000 %, so never
    /// grouped); every Default zoom choice as the Picker read it before
    /// (the renderer's `DefaultZoom.title`, gone in 1.18, written out).
    func testZoomTextsReadAsBefore() {
        let expected: [(Double, String)] = [(0.5, "50%"), (0.9, "90%"), (1.0, "100%"), (1.1, "110%"),
                                            (1.25, "125%"), (1.234, "123%"), (1.75, "175%"), (3.0, "300%")]
        for (scale, text) in expected {
            XCTAssertEqual(ZoomText.percent(scale), text)
            XCTAssertEqual(ZoomText.toast(scale), "Zoom \(text)")
        }
        XCTAssertEqual(DefaultZoom.choices.map(ZoomText.percent), ["90%", "100%", "110%", "125%", "150%", "175%", "200%"],
                       "as the Picker read before")
    }

    /// Reading Mode's toast: Esc ends it unless Source Edit owns Esc.
    func testTheReadingModeToastReadsAsBefore() {
        XCTAssertEqual(ReadingModeText.toast(isEditing: false), "Reading Mode (Esc to exit)")
        XCTAssertEqual(ReadingModeText.toast(isEditing: true), "Reading Mode")
    }

    /// The confirmation before a link opens another application: the
    /// scheme inside the title's quotation marks, the address middle-cut.
    func testTheSchemeLinkConfirmationReadsAsBefore() throws {
        XCTAssertEqual(SchemeLinkText.title(scheme: "mailto"), "Open \u{201C}mailto:\u{201D} link?")
        XCTAssertEqual(SchemeLinkText.title(scheme: "x-bbedit"), "Open \u{201C}x-bbedit:\u{201D} link?")
        let mail = try XCTUnwrap(URL(string: "mailto:someone@example.org"))
        XCTAssertEqual(SchemeLinkText.message(url: mail), "This link opens another application:\nmailto:someone@example.org")
        let long = try XCTUnwrap(URL(string: "x-app://open?q=" + String(repeating: "a", count: 500)))
        XCTAssertEqual(SchemeLinkText.message(url: long),
                       "This link opens another application:\n"
                       + DisplayString.middleTruncated(long.absoluteString, maxLength: 200))
    }

    /// The document's context menu: Look Up with the selection in quotation
    /// marks. An RTL selection comes back as the OS formats an argument.
    func testTheLookUpItemReadsAsBefore() {
        XCTAssertEqual(DocumentMenuText.lookUp("tide"), "Look Up \u{201C}tide\u{201D}")
        XCTAssertEqual(DocumentMenuText.lookUp("say \"hi\""), "Look Up \u{201C}say \"hi\"\u{201D}")
        XCTAssertEqual(DocumentMenuText.lookUp(Self.hebrew), "Look Up \u{201C}" + osShown(Self.hebrew) + "\u{201D}")
    }

    /// The banner over a document that went away: one whole sentence per
    /// case, the path inside it.
    func testTheFileBannerSaysEachCaseInOneSentence() {
        XCTAssertEqual(FileWatcher.Problem.missing.bannerText(path: "/a/b.md"), "File no longer exists at /a/b.md")
        XCTAssertEqual(FileWatcher.Problem.missing.bannerText(path: nil), "File no longer exists at this location")
        XCTAssertEqual(FileWatcher.Problem.unreadable.bannerText(path: "/a/b.md"), "File can\u{2019}t be read at /a/b.md")
        XCTAssertEqual(FileWatcher.Problem.unreadable.bannerText(path: nil), "File can\u{2019}t be read at this location")
        let path = "/Users/me/\(Self.hebrew).md"
        XCTAssertEqual(FileWatcher.Problem.missing.bannerText(path: path), "File no longer exists at " + osShown(path))
    }

    /// File ▸ Open Recent: a name two entries share, then the folder's.
    @MainActor
    func testASharedNameInOpenRecentReadsAsBefore() {
        XCTAssertEqual(OpenRecentMenu.sharedNameTitle("notes.md", folder: "work"), "notes.md \u{2014} work")
        XCTAssertEqual(OpenRecentMenu.sharedNameTitle("a \"b\".md", folder: "c\u{2019}d"), "a \"b\".md \u{2014} c\u{2019}d")
        XCTAssertEqual(OpenRecentMenu.title, "Open Recent")
        XCTAssertEqual(OpenRecentMenu.clearTitle, "Clear Menu")
    }

    /// Settings ▸ General ▸ Table of contents depth.
    func testTheTableOfContentsDepthsReadAsBefore() {
        XCTAssertEqual(ToCDepth.choices.map(\.title), ["All Headings", "Up to H2", "Up to H3", "Up to H4"])
    }

    /// Export as PDF's options: Auto reads as Settings ▸ Themes reads it
    /// (`ThemeName.displayName`), a theme of the reader's its own name.
    func testTheExportPanelNamesTheThemeAsSettingsDoes() {
        XCTAssertEqual(ExportPanelChoices.currentThemeTitle(ThemeName.displayName("Auto")), "Use the current theme (Auto)")
        XCTAssertEqual(ExportPanelChoices.currentThemeTitle(ThemeName.displayName("Nord")), "Use the current theme (Nord)")
        XCTAssertEqual(ExportPanelChoices.pageNumbersTitle, "Page numbers")
    }

    /// The toast after a Print or an Export in which diagrams printed as
    /// their source: one sentence per command, plural on the count. A
    /// documented difference: 1234 and up are grouped ("1,234") as every
    /// other count the app shows; the base wrote "1234".
    func testTheOutOfTimeToastReadsAsBefore() {
        for exported in [false, true] {
            let verb = exported ? "exported" : "printed"
            XCTAssertNil(DiagramPictures.outOfTimeMessage(count: 0, exported: exported))
            XCTAssertEqual(DiagramPictures.outOfTimeMessage(count: 1, exported: exported),
                           "1 diagram \(verb) as code: drawing it took too long")
            for (count, written) in [(2, "2"), (5, "5"), (1234, "1,234")] {
                XCTAssertEqual(DiagramPictures.outOfTimeMessage(count: count, exported: exported),
                               "\(written) diagrams \(verb) as code: drawing them took too long")
            }
        }
        XCTAssertEqual(WaitingToast.text, "Preparing diagrams\u{2026}")
    }

    /// The Copied toast: one key per case, plural on its counts.
    func testTheCopiedToastReadsAsBefore() {
        let english = Locale(identifier: "en_US")
        XCTAssertEqual(DocumentClipboard.summary(for: "", locale: english), "Copied 0 characters")
        XCTAssertEqual(DocumentClipboard.summary(for: "a", locale: english), "Copied 1 character")
        XCTAssertEqual(DocumentClipboard.summary(for: "ab", locale: english), "Copied 2 characters")
        XCTAssertEqual(DocumentClipboard.summary(for: "a b c", locale: english), "Copied 5 characters \u{00B7} 3 words")
        XCTAssertEqual(DocumentClipboard.summary(for: String(repeating: "a", count: 1234), locale: english),
                       "Copied 1,234 characters")
        XCTAssertEqual(DocumentClipboard.summary(for: String(repeating: "a ", count: 617), locale: english),
                       "Copied 1,234 characters \u{00B7} 617 words")
    }

    /// The sentence with two counts varies on BOTH (part 2's review, S1),
    /// and its English reads as the base's flat text for every count the
    /// toast can show: through the lookup the toast makes, for 0, 2, 5 and
    /// 1234 of each, byte for byte. The one difference, on purpose: a count
    /// of 1 is singular ("1 character", "1 word"), which this toast never
    /// shows (two words or more are at least three characters) but a
    /// translator reads as the "one" form. Through `summary`: every case
    /// with two words or more.
    func testTheCopiedSentenceWithTwoCountsReadsAsBefore() {
        let english = Locale(identifier: "en_US")
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = english
        func written(_ count: Int) -> String { formatter.string(from: NSNumber(value: count)) ?? "" }
        for characters in [0, 1, 2, 5, 1234] {
            for words in [0, 1, 2, 5, 1234] {
                let got = L10n.tr("Copied \(characters) characters \u{00B7} \(words) words", locale: english)
                let base = "Copied \(written(characters)) characters \u{00B7} \(written(words)) words"
                let expected = base
                    .replacingOccurrences(of: "Copied 1 characters", with: "Copied 1 character")
                    .replacingOccurrences(of: "\u{00B7} 1 words", with: "\u{00B7} 1 word")
                XCTAssertEqual(got, expected, "\(characters) characters, \(words) words")
                if characters != 1, words != 1 { XCTAssertEqual(got, base, "byte-equal with the base") }
            }
        }
        XCTAssertEqual(DocumentClipboard.summary(for: "a b", locale: english), "Copied 3 characters \u{00B7} 2 words")
        XCTAssertEqual(DocumentClipboard.summary(for: "a\u{00A0}b c\u{1F600}", locale: english),
                       "Copied 6 characters \u{00B7} 3 words")
    }

    // MARK: - Texts in document rows

    /// The text an image that could not be shown stands as, and the chip of
    /// a picture in a row. The alt is the AUTHOR's text: it goes in as it is
    /// written (no isolates, as before), only the words around it are ours.
    func testImageTextsReadAsBefore() {
        let doc = URL(fileURLWithPath: "/tmp/doc.md")
        func error(_ alt: String, _ raw: String, failure: ImageLoadFailure? = nil) -> String {
            ImageLabel.errorText(alt: alt, raw: raw, source: ImageSource.resolve(raw, documentURL: doc), failure: failure)
        }
        let size = ByteCountFormatter.string(fromByteCount: 3, countStyle: .file)   // the system's own words
        XCTAssertEqual(error("Logo", "logo.png"), "Image: Logo")
        XCTAssertEqual(error(Self.hebrew, "logo.png"), "Image: \(Self.hebrew)")
        XCTAssertEqual(error("say \"hi\"", "x.png"), "Image: say \"hi\"")
        XCTAssertEqual(error("", "missing.png"), "Image: missing.png")
        XCTAssertEqual(error("", "data:image/png;base64,AAAA"),
                       "Embedded image could not be shown (embedded PNG image, \(size))")
        XCTAssertEqual(error("", "data:image/png;base64,AAAA", failure: .tooLarge),
                       "Embedded image too large (embedded PNG image, \(size))")
        XCTAssertEqual(ImageLabel.errorText(alt: "", raw: "data:nothing", source: nil), "Embedded image could not be shown")

        XCTAssertEqual(BlockLayout.ImageRow.chipLabel(alt: ""), "Image")
        XCTAssertEqual(BlockLayout.ImageRow.chipLabel(alt: Self.hebrew), Self.hebrew)
    }

    /// What VoiceOver says of a footnote reference and of a back link.
    func testFootnoteWordsReadAsBefore() {
        for count in [0, 1, 2, 5, 1234] {
            XCTAssertEqual(FootnoteLinks.referenceWords(count), "Footnote \(count)", "never grouped: a number as a name")
        }
        XCTAssertEqual(FootnoteLinks.backLinkWords, "Back to reference")
    }

    /// Source Edit's and the close guard's sentences: one key per sentence,
    /// the file's name (and its bundle's) inside, chosen by `says`.
    func testAFileNameSaysOneSentenceOrTheOtherWithItsBundle() {
        let plain = SavedFileName(file: "notes.md")
        let bundled = SavedFileName(file: "text.md", bundle: "Trip.textbundle")
        func says(_ name: SavedFileName) -> String {
            name.says({ "plain \($0)" }, inBundle: { "\($0) in \($1)" })
        }
        XCTAssertEqual(says(plain), "plain notes.md")
        XCTAssertEqual(says(bundled), "text.md in Trip.textbundle")
    }

    // MARK: - Template

    /// A row text with arguments is looked up once and filled per row: each
    /// slot takes its argument (in the translation's order), an isolate the
    /// formatter put around a slot goes, every other character stays, an
    /// argument is never read again for slots, and a slot without an
    /// argument is left out.
    func testATemplateFillsItsSlotsOnce() {
        let first = L10n.Template.slot(0)
        let second = L10n.Template.slot(1)
        XCTAssertEqual(first.unicodeScalars.first?.value, 0xE000)
        XCTAssertEqual(L10n.Template("Image: \(first)")("Logo"), "Image: Logo")
        XCTAssertEqual(L10n.Template("Image: \u{2068}\(first)\u{2069}")("Logo"), "Image: Logo")
        XCTAssertEqual(L10n.Template("\u{2067}\(first)\u{2069} / \u{2066}\(second)\u{2069}")("a", "b"), "a / b")
        XCTAssertEqual(L10n.Template("\(second) then \(first)")("a", "b"), "b then a")
        XCTAssertEqual(L10n.Template("\(first)+\(first)")("x"), "x+x")
        XCTAssertEqual(L10n.Template("<\(first)>")(second), "<\(second)>", "an argument is never read for slots")
        XCTAssertEqual(L10n.Template("A \(first)\(second)")("x"), "A x")
        XCTAssertEqual(L10n.Template("\u{2068}kept\u{2069} \(first)")("x"), "\u{2068}kept\u{2069} x")
        XCTAssertEqual(L10n.Template("no slot")("x"), "no slot")
    }

    // MARK: - Hot paths (#69 part 2, item 9)

    /// A document's parse, render and measure, and the texts its rows ask
    /// for (image errors, embedded-image labels, chips, footnote words),
    /// look a key up a number of times that does not grow with the
    /// document: fixed row texts are static lets, row texts with arguments
    /// `Template`s. Counted per thread (`L10n.lookupsOnThisThread`, Debug
    /// builds; the measure runs on the calling thread), at 1250 and 5000
    /// blocks after one warm-up pass.
    func testLookupsDoNotGrowWithTheDocument() throws {
        #if DEBUG
        let warm = Self.lookups(blocks: 40)
        let small = Self.lookups(blocks: 1250)
        let large = Self.lookups(blocks: 5000)
        XCTAssertEqual(small.count, large.count,
                       "lookups at \(small.blocks) and \(large.blocks) blocks (warm-up: \(warm.count))")
        XCTAssertEqual(large.count, 0, "after the warm-up, rows look nothing up")
        XCTAssertGreaterThanOrEqual(large.blocks, 5000)
        #else
        throw XCTSkip("the lookup counter exists in Debug builds only")
        #endif
    }

    #if DEBUG
    /// Lookups on this thread for one pass over a document of about
    /// `blocks` blocks: a quarter each paragraphs with a footnote reference
    /// and two inline images (their "[Image: …]" / "[Image]" placeholders),
    /// pictures that fail, rows of pictures, and embedded pictures.
    private static func lookups(blocks: Int) -> (count: Int, blocks: Int) {
        var markdown = ""
        for index in 0..<(blocks / 4) {
            markdown += "Text \(index) with a note[^n\(index % 50)], ![pic \(index)](p.png) and ![](q.png).\n\n"
            markdown += "![](missing-\(index).png)\n\n"
            markdown += "![a\(index)](x.png) ![](y.png)\n\n"
            markdown += "![](data:image/png;base64,AAAA)\n\n"
        }
        for note in 0..<50 { markdown += "[^n\(note)]: Note \(note).\n" }
        let doc = URL(fileURLWithPath: "/tmp/doc.md")
        let theme = MarkdownTheme.cached(for: .light)
        return autoreleasepool {
            let before = L10n.lookupsOnThisThread
            let parsed = MarkdownBlockParser(theme: theme).parse(markdown)
            _ = BlockHeightMeasurer.measure(blocks: parsed, theme: theme, fontScale: 1, contentWidth: 700, math: nil)
            for block in parsed {
                switch block.content {
                case .image(let url, let alt, _, _):
                    _ = ImageLabel.errorText(alt: alt, raw: url, source: ImageSource.resolve(url, documentURL: doc))
                case .imageRow(let images):
                    for image in images { _ = BlockLayout.ImageRow.chipLabel(alt: image.alt) }
                default: break
                }
            }
            return (L10n.lookupsOnThisThread - before, parsed.count)
        }
    }
    #endif

    // MARK: - The audit on this part's plurals

    /// The negative control of the catalog audit on this part's plural keys:
    /// a Polish entry with the four forms passes, one flattened to a single
    /// text is refused. The entry is the real one, so its other shipped
    /// languages (Chinese) stay in and the audit ships them too.
    func testTheAuditRefusesThisPartsPluralsFlattened() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        let strings = json?["strings"] as? [String: [String: Any]] ?? [:]
        func unit(_ value: String) -> [String: Any] { ["stringUnit": ["state": "translated", "value": value]] }
        let took = " jako kod: rysowanie trwa\u{0142}o za d\u{0142}ugo"
        let polish: [String: [String: String]] = [
            "Copied %lld characters": ["one": "Skopiowano %lld znak", "few": "Skopiowano %lld znaki",
                                       "many": "Skopiowano %lld znak\u{00F3}w", "other": "Skopiowano %lld znaku"],
            "%lld diagrams printed as code: drawing them took too long": [
                "one": "%lld diagram wydrukowano" + took, "few": "%lld diagramy wydrukowano" + took,
                "many": "%lld diagram\u{00F3}w wydrukowano" + took, "other": "%lld diagramu wydrukowano" + took],
        ]
        for (key, forms) in polish {
            var entry = try XCTUnwrap(strings[key], key)
            var localizations = entry["localizations"] as? [String: Any] ?? [:]
            localizations["pl"] = ["variations": ["plural": forms.mapValues(unit)]]
            entry["localizations"] = localizations
            func catalog(_ entry: [String: Any]) -> [String: Any] {
                ["sourceLanguage": "en", "version": "1.0", "strings": [key: entry]]
            }
            XCTAssertEqual(L10nTests.audit(catalog(entry), name: "L", shipped: L10nTests.shippedLanguages), [], key)
            localizations["pl"] = unit(forms["many"] ?? "")
            entry["localizations"] = localizations
            XCTAssertEqual(L10nTests.audit(catalog(entry), name: "L", shipped: L10nTests.shippedLanguages),
                           ["L: \"\(key)\" [pl] argument 1 varies by plural in the source, not here"])
        }
    }
}
