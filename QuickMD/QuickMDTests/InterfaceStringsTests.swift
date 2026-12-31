import XCTest

/// Interface strings of the app shell and the views (1.18, #69, T2 part 1).
///
/// Every text these files build in code now comes from the String Catalog
/// (`L10n.tr`), and in English it reads, byte for byte, as 1.18's base built
/// it: the expected values below are what the base returned for the same
/// inputs, written out. Documented differences only: an argument in a
/// right-to-left script may come back wrapped in Unicode isolates (display
/// text; whether it does is the OS's choice, measured, never assumed:
/// `L10nTests.formattedArguments`), checked here by role; the four three-dot
/// texts became an ellipsis; and the truncated folder note's English "one"
/// reads "Showing the first 1 file" (K26).
///
/// Constraint 28: the lookups read the test bundle's own English tables
/// (`L10n`), whatever language the Mac runs in; the catalog is read as JSON
/// from the source tree, the sources as text.
///
/// Every composed text is built by a function this target compiles, and the
/// window calls that very function (#69 part 2, N1): the views that show them
/// (QuickMDApp.swift holds `@main`; the views are not test sources) only
/// call `FolderListing.emptyFolderMessage`, `FolderBrowserStore.truncatedNote`,
/// `UpdateStatusText.upToDate`, `TipJarText.verificationFailed`.
final class InterfaceStringsTests: XCTestCase {

    private static let hebrew = "\u{05DE}\u{05E1}\u{05DE}\u{05DB}\u{05D9}\u{05DD}"        // "documents"
    private static let arabic = "\u{0645}\u{062D}\u{0631}\u{0631} \u{0627}\u{0644}\u{0646}\u{0635}\u{0648}\u{0635}"

    // MARK: - The catalog and the code (#69 part 2, S1)

    /// The calls whose whole literal argument the compiler extracts as a
    /// key: ours (`L10n.tr`, `LocalizedStringResource`), SwiftUI's, and the
    /// parameters of our views and helpers that take a `LocalizedStringKey`
    /// (`call:label` for a labelled one, `L10nTests.SwiftLiterals.Found`). A
    /// new such parameter must be added here (part 2's review, N1).
    static let keyCalls: Set<String> = [
        "tr", "LocalizedStringResource", "Text", "Button", "help", "accessibilityLabel", "accessibilityHint",
        "Label", "Picker", "Toggle", "Menu", "CommandMenu", "Window", "Section", "Link", "TextField", "alert",
        "confirmationDialog", "navigationTitle", "GroupBox", "LabeledContent", "ProgressView",
        "ChromePill:title", "ChromePill:help", "ChromePillLabel:title", "header", "familyPicker",
        "familyPicker:systemLabel",
    ]

    /// The keys whose English is not their own text (site-named keys,
    /// `L10n.tr(resource:)`): the English each must read (positions
    /// dropped: `%1$@` reads `%@`).
    static let siteNamedEnglish: [String: String] = [
        "list.separator": ", ",
        "zoom.percent": "%lld%%",
        "theme.fileProblem": "%@: %@",
        "theme.missingFont": "%@ \u{201C}%@\u{201D}",
        "openRecent.sharedName": "%@ \u{2014} %@",
    ]

    /// Every key that varies by plural in English, with its "one" form (its
    /// "other" form is the key). A key that varies by plural and is not
    /// here, or is here and does not, fails.
    static let englishSingular: [String: String] = [
        "Showing the first %lld files": "Showing the first %lld file",
        "Copied %lld commands": "Copied command",
        "Copied %lld characters": "Copied %lld character",
        "%lld diagrams exported as code: drawing them took too long":
            "%lld diagram exported as code: drawing it took too long",
        "%lld diagrams printed as code: drawing them took too long":
            "%lld diagram printed as code: drawing it took too long",
    ]

    /// Every key whose English counts SEVERAL things in one sentence: each
    /// number varies on its own (a substitution per number, as Xcode's editor
    /// writes them), so the audit holds a translation to every number (part
    /// 2's review, S1: a flat "3 słów" passed while only the source decided).
    /// Per substitution its "one" form; its "other" form holds the key's own
    /// words, so the sentence with every "other" is the key.
    static let englishSingularSubstitutions: [String: [String: String]] = [
        "Copied %lld characters \u{00B7} %lld words": ["characters": "%arg character", "words": "%arg word"],
    ]

    /// EVERY key of the catalog is a literal of the shipped code (no key
    /// lives in the catalog alone: one renamed there, or left behind by a
    /// change of the code, fails here with its name), and every literal the
    /// shipped code hands to a key call is a key of the catalog. Read from
    /// the sources as text, so CI needs no sync tool. The control runs every
    /// time: the same check refuses the real catalog with one key renamed.
    func testEveryKeyOfTheCatalogIsALiteralOfTheShippedCode() throws {
        let strings = try Self.catalogStrings()
        let code = try Self.shippedLiterals()
        XCTAssertGreaterThan(code.files, 100, "the app's sources were found at \(L10nTests.sourcesURL.path)")
        XCTAssertEqual(Self.keysNotInTheCode(Array(strings.keys), code: code.all), [],
                       "keys in the catalog that no shipped code uses (renamed in the catalog alone, or stale: run l10n-sync.sh)")

        let skeletons = Set(strings.keys.map(L10nTests.keySkeleton))
        let notKeys = code.atKeyCalls.filter { !skeletons.contains($0.key) }
            .map { "\($0.value): \"\($0.key)\"" }.sorted()
        XCTAssertEqual(notKeys, [], "literals at a key call that the catalog does not hold (run l10n-sync.sh)")
        for (site, key) in [("ChromeButtons.swift", "Reset zoom"), ("ChromeButtons.swift", "Side by Side"),
                            ("ChromeButtons.swift", "Support"), ("FontPickerView.swift", "Size and spacing"),
                            ("FontPickerView.swift", "System (SF Mono)"), ("ImageBlockView.swift", "Link: \u{1}"),
                            ("MarkdownView.swift", "Parsing\u{2026}")] {
            XCTAssertEqual(code.atKeyCalls[key], site, "\"\(key)\" is seen at its key call")
        }

        let original = "Reset zoom to %@ (\u{2318}0)"
        XCTAssertNotNil(strings[original], "the control's key is in the catalog")
        let renamed = strings.keys.map { $0 == original ? "Reset the zoom to %@ (\u{2318}0)" : $0 }
        XCTAssertEqual(Self.keysNotInTheCode(renamed, code: code.all), ["Reset the zoom to %@ (\u{2318}0)"],
                       "control: a key renamed in the catalog alone is refused")
    }

    /// The control of the code -> catalog half at the call shapes part 2's
    /// review found unseen (N1): a NEW literal at a pill's `title:` /
    /// `help:`, at `header(…)`, at `familyPicker(…, systemLabel:)` and in
    /// either branch of a ternary inside `.help(…)` / `title:` is refused;
    /// the same shapes with keys of the catalog pass.
    func testANewLiteralAtEveryKeyCallShapeIsRefused() throws {
        let skeletons = Set(try Self.catalogStrings().keys.map(L10nTests.keySkeleton))
        func refused(_ source: String) -> [String] {
            L10nTests.SwiftLiterals.scan(source)
                .filter { $0.call.map(Self.keyCalls.contains) == true && !skeletons.contains($0.skeleton) }
                .map(\.skeleton)
        }
        let shapes = #"""
            ChromePill(theme: theme, title: "%1$@", help: "%2$@", action: action) { }
            ChromePill(
                theme: theme,
                title: isSideBySide ? "%3$@" : "%4$@",
                help: "x", action: action) { }
            ChromePillLabel(theme: theme, title: "%5$@") { }
            header("%6$@"); familyPicker("%7$@", selection: $family, systemLabel: "%8$@")
            .help(flag ? "%9$@" : "%10$@")
            .accessibilityLabel(alt.isEmpty ? "%11$@" : "%12$@: \(alt)")
            """#
        let fresh = (1...12).map { "Brand-new text \($0)" }
        var source = shapes
        for (index, text) in fresh.enumerated().reversed() { source = source.replacingOccurrences(of: "%\(index + 1)$@", with: text) }
        var expected = fresh
        expected[11] += ": \u{1}"
        expected.insert("x", at: 4)   // a help: that is no key either
        XCTAssertEqual(refused(source), expected)
        let known = ["Reset zoom", "Copy source", "Editor Only", "Side by Side", "Support", "Size and spacing", "Code",
                     "System (SF Mono)", "Collapse", "Expand", "Enlarge image", "Enlarge image"]
        source = shapes.replacingOccurrences(of: "help: \"x\"", with: "help: \"Save (\u{2318}S)\"")
        for (index, text) in known.enumerated().reversed() { source = source.replacingOccurrences(of: "%\(index + 1)$@", with: text) }
        XCTAssertEqual(refused(source), [], "the same shapes with the catalog's keys")
    }

    /// Every key's English is the key's own text, except the site-named
    /// keys (`siteNamedEnglish`), the plural forms (`englishSingular`:
    /// "other" is the key, "one" as listed; K26 made the folder note's
    /// "one" singular) and the sentences that count two things
    /// (`englishSingularSubstitutions`: with every "other" form the key).
    /// The plurals are in the built English table.
    func testTheCatalogKeepsTheKeysEnglish() throws {
        let strings = try Self.catalogStrings()
        var plurals = Set<String>()
        var substituted = Set<String>()
        for (key, entry) in strings {
            let english = (entry["localizations"] as? [String: Any])?["en"] as? [String: Any]
            if let unit = english?["stringUnit"] as? [String: Any], var value = unit["value"] as? String {
                if let substitutions = english?["substitutions"] as? [String: [String: Any]] {
                    substituted.insert(key)
                    var singular: [String: String] = [:]
                    for (name, substitution) in substitutions {
                        let forms = (substitution["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] ?? [:]
                        func form(_ category: String) -> String? {
                            (forms[category]?["stringUnit"] as? [String: Any])?["value"] as? String
                        }
                        XCTAssertEqual(Set(forms.keys), ["one", "other"], "English plural categories of \(name) in \"\(key)\"")
                        XCTAssertEqual(substitution["formatSpecifier"] as? String, "lld", "\(name) in \"\(key)\"")
                        singular[name] = form("one")
                        value = value.replacingOccurrences(
                            of: "%#@\(name)@",
                            with: (form("other") ?? "").replacingOccurrences(of: "%arg", with: "%lld"))
                    }
                    XCTAssertEqual(singular, Self.englishSingularSubstitutions[key], "the English \"one\" forms of \"\(key)\"")
                }
                XCTAssertEqual(Self.sequential(value), Self.siteNamedEnglish[key] ?? key,
                               "the catalog's English of \"\(key)\"")
            } else {
                XCTAssertNil(Self.siteNamedEnglish[key], "\"\(key)\" is site-named: its English is written")
            }
            guard let forms = (english?["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] else {
                continue
            }
            plurals.insert(key)
            func form(_ category: String) -> String? {
                ((forms[category]?["stringUnit"] as? [String: Any])?["value"] as? String).map(Self.sequential)
            }
            XCTAssertEqual(Set(forms.keys), ["one", "other"], "English plural categories of \"\(key)\"")
            XCTAssertEqual(form("other"), key, "the English \"other\" of \"\(key)\"")
            XCTAssertEqual(form("one"), Self.englishSingular[key], "the English \"one\" of \"\(key)\"")
        }
        XCTAssertEqual(plurals, Set(Self.englishSingular.keys), "the keys that vary by plural in English")
        XCTAssertEqual(substituted, Set(Self.englishSingularSubstitutions.keys),
                       "the keys that vary by plural on several numbers in English")
        for key in Self.englishSingular.keys { Self.assertInTable(key) }
        for key in Self.englishSingularSubstitutions.keys { Self.assertInTable(key) }
        XCTAssertEqual(Set(Self.siteNamedEnglish.keys).subtracting(strings.keys), [], "site-named keys in the catalog")
    }

    // MARK: - Composed sentences

    /// File ▸ Open Folder… with nothing to open: one sentence per case, the
    /// quotation marks inside the key.
    func testOpenFolderMessagesReadAsBefore() {
        let cases: [(name: String, large: String, empty: String)] = [
            ("", "\u{201C}\u{201D} is too large to list", "No Markdown files in \u{201C}\u{201D}"),
            ("Notes", "\u{201C}Notes\u{201D} is too large to list", "No Markdown files in \u{201C}Notes\u{201D}"),
            ("My \"Docs\"", "\u{201C}My \"Docs\"\u{201D} is too large to list",
             "No Markdown files in \u{201C}My \"Docs\"\u{201D}"),
            ("Bob\u{2019}s \u{201C}x\u{201D}", "\u{201C}Bob\u{2019}s \u{201C}x\u{201D}\u{201D} is too large to list",
             "No Markdown files in \u{201C}Bob\u{2019}s \u{201C}x\u{201D}\u{201D}"),
            ("/", "\u{201C}/\u{201D} is too large to list", "No Markdown files in \u{201C}/\u{201D}"),
            ("a\nb", "\u{201C}a b\u{201D} is too large to list", "No Markdown files in \u{201C}a b\u{201D}"),
        ]
        for item in cases {
            XCTAssertEqual(FolderListing.emptyFolderMessage(name: item.name, isTruncated: true), item.large)
            XCTAssertEqual(FolderListing.emptyFolderMessage(name: item.name, isTruncated: false), item.empty)
        }
        Self.assertShown(FolderListing.emptyFolderMessage(name: Self.hebrew, isTruncated: true),
                         "\u{201C}" + osShown(Self.hebrew) + "\u{201D} is too large to list",
                         reads: "\u{201C}\(Self.hebrew)\u{201D} is too large to list")
        Self.assertShown(FolderListing.emptyFolderMessage(name: Self.hebrew, isTruncated: false),
                         "No Markdown files in \u{201C}" + osShown(Self.hebrew) + "\u{201D}",
                         reads: "No Markdown files in \u{201C}\(Self.hebrew)\u{201D}")
    }

    /// The ⌘E toast: the line number is never grouped ("at line 1234", as
    /// the base's plain interpolation wrote it).
    func testEditorToastsReadAsBefore() {
        for app in ["Visual Studio Code", "Typora", "My \"Editor\"", "BBEdit\u{2019}s"] {
            XCTAssertEqual(ExternalEditorManager.toastText(for: .init(appName: app, line: nil)), "Opened in \(app)")
        }
        let lines: [(Int, String)] = [(0, "0"), (1, "1"), (2, "2"), (5, "5"), (42, "42"), (1234, "1234"),
                                      (123_456, "123456")]
        for (line, written) in lines {
            XCTAssertEqual(ExternalEditorManager.toastText(for: .init(appName: "Visual Studio Code", line: line)),
                           "Opened in Visual Studio Code at line \(written)")
        }
        XCTAssertEqual(ExternalEditorManager.toastText(for: .init(appName: "Visual Studio Code", line: 1234)),
                       "Opened in Visual Studio Code at line 1234")
        // Both arguments as the OS formats them together (macOS 27 wraps the "7" too).
        let shown = osShownAll([Self.arabic, "7"])
        Self.assertShown(ExternalEditorManager.toastText(for: .init(appName: Self.arabic, line: 7)),
                         "Opened in " + shown[0] + " at line " + shown[1], reads: "Opened in \(Self.arabic) at line 7")
    }

    /// The editor list and the theme messages join with the separator key
    /// (one reading of it, `L10n.listSeparator`), whose English is ", ".
    func testTheListSeparatorIsACommaAndASpaceInEnglish() {
        XCTAssertEqual(L10n.listSeparator, ", ")
        XCTAssertEqual(ExternalEditorManager.lineLinkExplanation,
                       "\u{2318}E opens the document at the line you are reading "
                       + "(Visual Studio Code, VS Code Insiders, BBEdit, TextMate, Nova).")
    }

    /// Settings ▸ Themes: the line per file, the import failure, and the
    /// three validation sentences (field names stay as the JSON has them).
    func testThemeMessagesReadAsBefore() throws {
        XCTAssertEqual(CustomThemeStore.fileProblem("Nord+.json", "invalid hex color"), "Nord+.json: invalid hex color")
        XCTAssertEqual(CustomThemeStore.fileProblem("my \"theme\".json", "x"), "my \"theme\".json: x")
        XCTAssertEqual(CustomThemeStore.importFailed("The file couldn\u{2019}t be opened."),
                       "Import failed: The file couldn\u{2019}t be opened.")
        let problem = osShownAll(["\(Self.hebrew).json", "x"], viaResource: true)
        Self.assertShown(CustomThemeStore.fileProblem("\(Self.hebrew).json", "x"),
                         problem[0] + ": " + problem[1], reads: "\(Self.hebrew).json: x")

        for name in ["Dracula", "Auto", "GitHub"] {
            XCTAssertEqual(try Self.theme(name: name).validationError,
                           "theme name \u{201C}\(name)\u{201D} collides with a built-in theme \u{2014} rename it")
        }
        XCTAssertEqual(try Self.theme(colors: ["backgroundColor": "ZZZ"]).validationError,
                       "invalid hex color (expected 6 or 8 hex digits) in: backgroundColor")
        XCTAssertEqual(try Self.theme(colors: ["textColor": "12", "backgroundColor": "ZZZ"]).validationError,
                       "invalid hex color (expected 6 or 8 hex digits) in: textColor, backgroundColor")
        XCTAssertEqual(try Self.theme(colors: ["textColor": "12", "linkColor": "", "typeColor": "GGGGGG",
                                               "checkboxColor": "#12345"]).validationError,
                       "invalid hex color (expected 6 or 8 hex digits) in: textColor, linkColor, typeColor, checkboxColor")
        XCTAssertNil(try Self.theme().validationError)

        let missing = "NoSuchFamily-QuickMD-Test"
        XCTAssertNil(try Self.theme().fontWarning)
        XCTAssertEqual(try Self.theme(body: missing).fontWarning,
                       "font not installed, using the system font instead: bodyFontFamily \u{201C}\(missing)\u{201D}")
        XCTAssertEqual(try Self.theme(body: missing, code: "No \"Such\" Mono").fontWarning,
                       "font not installed, using the system font instead: bodyFontFamily \u{201C}\(missing)\u{201D}, "
                       + "codeFontFamily \u{201C}No \"Such\" Mono\u{201D}")
        // Two lookups: the item formats the family, the sentence the item.
        let font = osShownAll(["codeFontFamily", Self.arabic], viaResource: true)
        let item = font[0] + " \u{201C}" + font[1] + "\u{201D}"
        Self.assertShown(try XCTUnwrap(Self.theme(code: Self.arabic).fontWarning),
                         "font not installed, using the system font instead: " + osShown(item),
                         reads: "font not installed, using the system font instead: codeFontFamily \u{201C}\(Self.arabic)\u{201D}")
    }

    /// The sidebar note under a folder a limit cut short: ONE plural key; in
    /// English "other" reads as the base did, number grouped as `formatted()`
    /// groups it in an English locale, and "one" is singular (K26: the base
    /// read "Showing the first 1 files").
    func testTheTruncatedFolderNoteReadsAsBefore() {
        let expected: [(Int, String)] = [(0, "Showing the first 0 files"), (1, "Showing the first 1 file"),
                                         (2, "Showing the first 2 files"), (5, "Showing the first 5 files"),
                                         (1234, "Showing the first 1,234 files"),
                                         (2000, "Showing the first 2,000 files")]
        for (count, text) in expected {
            XCTAssertEqual(FolderBrowserStore.truncatedNote(fileCount: count), text)
        }
    }

    /// The Tip Jar's verification failure and the update checker's status
    /// (the version goes in as text: never grouped).
    func testTipJarAndUpdateStatusesReadAsBefore() {
        XCTAssertEqual(TipJarText.verificationFailed("The transaction could not be verified."),
                       "Verification failed: The transaction could not be verified.")
        XCTAssertEqual(TipJarText.verificationFailed(""), "Verification failed: ")
        XCTAssertEqual(UpdateStatusText.upToDate(version: "1.18"), "You're up to date (v1.18)")
        XCTAssertEqual(UpdateStatusText.upToDate(version: "1.18.1"), "You're up to date (v1.18.1)")
        XCTAssertEqual(UpdateStatusText.upToDate(version: "1234"), "You're up to date (v1234)")
    }

    // MARK: - Labels

    /// Labels a function returns: the spacing segments and the theme label (a
    /// name is never looked up, so it never gains an isolate).
    func testLabelsReadAsBefore() {
        XCTAssertEqual(BodySpacing.compact.title, "Compact")
        XCTAssertEqual(BodySpacing.comfortable.title, "Comfortable")
        XCTAssertEqual(ThemeName.allBuiltIn.map(ThemeName.displayName), ThemeName.allBuiltIn)
        for custom in ["M\u{00F3}j motyw", Self.hebrew, "Auto2", "auto"] {
            XCTAssertEqual(ThemeName.displayName(custom), custom, "a theme's name is shown as it is")
        }
    }

    /// The zoom pill's tool tip, a key SwiftUI formats: the percentage goes
    /// in as text and reads as the base's sentence.
    func testTheZoomTooltipReadsAsBefore() {
        let format = L10n.tablesBundle.localizedString(forKey: "Reset zoom to %@ (\u{2318}0)", value: nil, table: nil)
        XCTAssertEqual(String(format: format, locale: Locale(identifier: "en"), "120%"), "Reset zoom to 120% (\u{2318}0)")
    }

    /// The four three-dot texts are the system's ellipsis now:
    /// the new keys are in the catalog, the old ones gone.
    func testTheThreeDotTextsBecameAnEllipsis() throws {
        let strings = try Self.catalogStrings()
        for word in ["Find", "Search", "Loading", "Processing"] {
            XCTAssertNotNil(strings[word + "\u{2026}"], word)
            XCTAssertNil(strings[word + "..."], word)
        }
    }

    // MARK: - The catalog audit on this task's plural (negative control)

    /// The audit holds a translation of this task's plural key to the
    /// language's plural forms: Polish with one / few / many / other passes,
    /// the same text flattened into one form fails. The English entry IS a
    /// plural (without that the audit would have nothing to hold it to). The
    /// entry is the real one: its other shipped languages stay in.
    func testTheAuditRefusesTheFolderNoteFlattened() throws {
        let key = "Showing the first %lld files"
        let strings = try Self.catalogStrings()
        var entry = try XCTUnwrap(strings[key])
        let english = (entry["localizations"] as? [String: Any])?["en"] as? [String: Any]
        let forms = (english?["variations"] as? [String: Any])?["plural"] as? [String: Any]
        XCTAssertEqual(Set((forms ?? [:]).keys), ["one", "other"], "English varies by plural")

        func unit(_ value: String) -> [String: Any] { ["stringUnit": ["state": "translated", "value": value]] }
        var localizations = entry["localizations"] as? [String: Any] ?? [:]
        localizations["pl"] = ["variations": ["plural": [
            "one": unit("Pokazano pierwszy %lld plik"), "few": unit("Pokazano pierwsze %lld pliki"),
            "many": unit("Pokazano pierwszych %lld plik\u{00F3}w"), "other": unit("Pokazano pierwszego %lld pliku"),
        ]]]
        entry["localizations"] = localizations
        func catalog(_ entry: [String: Any]) -> [String: Any] {
            ["sourceLanguage": "en", "version": "1.0", "strings": [key: entry]]
        }
        XCTAssertEqual(L10nTests.audit(catalog(entry), name: "L", shipped: L10nTests.shippedLanguages), [])

        localizations["pl"] = unit("Pokazano pierwsze %lld plik\u{00F3}w")
        entry["localizations"] = localizations
        XCTAssertEqual(L10nTests.audit(catalog(entry), name: "L", shipped: L10nTests.shippedLanguages),
                       ["L: \"\(key)\" [pl] argument 1 varies by plural in the source, not here"])
    }

    // MARK: - Polish (#69 T4)

    /// The Polish plural by role (the copy toast): one = 1, few = 2-4 and
    /// 22-24 …, many = 0, 5-21, 25 …; the toast with two counts inflects both;
    /// a "one" form may drop its number ("Skopiowano polecenie").
    func testThePolishPluralCountsAsPolishDoes() throws {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Self.polishLocale
        func written(_ count: Int) -> String { formatter.string(from: NSNumber(value: count)) ?? "" }
        for (count, noun) in [(1, "znak"), (2, "znaki"), (5, "znak\u{F3}w"), (22, "znaki"), (25, "znak\u{F3}w"), (1234, "znaki")] {
            XCTAssertEqual(try Self.polish("Copied \(count) characters"), "Skopiowano \(written(count)) \(noun)", "\(count)")
        }
        for (characters, words, expected) in [(3, 2, "3 znaki \u{B7} 2 s\u{142}owa"), (25, 5, "25 znak\u{F3}w \u{B7} 5 s\u{142}\u{F3}w"),
                                              (1, 1, "1 znak \u{B7} 1 s\u{142}owo"), (22, 12, "22 znaki \u{B7} 12 s\u{142}\u{F3}w")] {
            XCTAssertEqual(try Self.polish("Copied \(characters) characters \u{00B7} \(words) words"), "Skopiowano " + expected)
        }
        XCTAssertEqual(try Self.polish("Copied \(1) commands"), "Skopiowano polecenie")
        XCTAssertEqual(try Self.polish("Copied \(24) commands"), "Skopiowano 24 polecenia")
    }

    /// A Polish sentence that names the arguments in another order than the
    /// English (the encoding first): the positions (`%2$@ … %1$@`) hold.
    func testAPolishSentenceReordersItsArguments() throws {
        let (name, encoding) = ("notatki.md", "UTF-16")
        let shown = osShownAll([name, encoding])
        XCTAssertEqual(try Self.polish("\u{201C}\(name)\u{201D} uses \(encoding), which cannot store some of the characters you typed."),
                       "Kodowanie \(shown[1]) pliku \u{201E}\(shown[0])\u{201D} nie pozwala zachowa\u{107} niekt\u{F3}rych wpisanych znak\u{F3}w.")
    }

    /// A file-name sentence: Polish quotation marks „…” around the name, the
    /// system's own wording (AppKit's Document table), and a non-breaking
    /// space after the one-letter "w" (an alert's text wraps).
    func testAPolishFileNameSentenceQuotesThePolishWay() throws {
        let name = "notatki.md"
        XCTAssertEqual(try Self.polish("Do you want to save the changes you made to \u{201C}\(name)\u{201D}?"),
                       "Czy chcesz zachowa\u{107} zmiany dokonane w\u{00A0}dokumencie \u{201E}\(osShown(name))\u{201D}?")
    }

    /// A heading's id is the same in every interface language: a link to
    /// `## ![logo](x.png) Title` written on one Mac works on another, in the
    /// window and in an exported PDF. The heading itself reads Polish.
    func testAPictureInAHeadingGivesOneIdInEveryLanguage() throws {
        let words = MarkdownRenderer.ImagePlaceholderWords(
            untitled: try Self.polish("[Image]"),
            titled: L10n.Template(try Self.polish("[Image: \(L10n.Template.slot(0))]")))
        let english = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
        let polish = english.withImagePlaceholderWords(words)
        for (title, id) in [("![logo](x.png) Title", "image-logo-title"), ("![](x.png) Title", "image-title")] {
            XCTAssertEqual(HeadingAnchors.ids(for: [english.headingAnchorText(title)]), [id])
            XCTAssertEqual(HeadingAnchors.ids(for: [polish.headingAnchorText(title)]), [id])
        }
        XCTAssertEqual(String(polish.renderInline("![logo](x.png) Title").characters), "[Obrazek: logo] Title")
    }

    /// An inline image's placeholder in Polish (#69 part 3, the owner's
    /// O11: words the app writes into the document are translated):
    /// "[Obrazek]" / "[Obrazek: alt]", the catalog's word for a picture, the
    /// alt as written. Everything else as in English, run by run: the
    /// attribute that marks a picture (`ImagePlaceholderAttribute`), its own
    /// link and a linked picture's outer link, the look, and the footnote
    /// rule (a reference beside a picture is numbered, one inside its alt is
    /// text). The Polish words come from the test bundle's own pl.lproj,
    /// never from the Mac's language (constraint 28).
    func testAnInlineImageReadsPolishAndBehavesAsInEnglish() throws {
        let words = MarkdownRenderer.ImagePlaceholderWords(
            untitled: try Self.polish("[Image]"),
            titled: L10n.Template(try Self.polish("[Image: \(L10n.Template.slot(0))]")))
        let english = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light),
                                       footnoteDefinitions: [(id: "a", content: "A")])
        let polish = english.withImagePlaceholderWords(words)
        let line = "See ![logo](p.png), [![b[^a]](i.svg)](https://x.org) and ![](q.png)[^a]."
        let inEnglish = english.renderInline(line)
        let inPolish = polish.renderInline(line)
        XCTAssertEqual(String(inEnglish.characters), "See [Image: logo], [Image: b[^a]] and [Image]\u{00B9}.")
        XCTAssertEqual(String(inPolish.characters), "See [Obrazek: logo], [Obrazek: b[^a]] and [Obrazek]\u{00B9}.")
        XCTAssertEqual(inPolish.runs.count, inEnglish.runs.count)
        for (pl, en) in zip(inPolish.runs, inEnglish.runs) {
            let englishText = String(inEnglish[en.range].characters)
            XCTAssertEqual(pl.attributes, en.attributes, englishText)
            let expected = en[ImagePlaceholderAttribute.self] == true
                ? englishText.replacingOccurrences(of: "[Image", with: "[Obrazek") : englishText
            XCTAssertEqual(String(inPolish[pl.range].characters), expected)
        }
        XCTAssertEqual(inPolish.runs.filter { $0[ImagePlaceholderAttribute.self] == true }.count, 3)
        XCTAssertEqual(inPolish.runs.compactMap(\.link).map(\.absoluteString), ["p.png", "https://x.org", "q.png", "#fn:1"])
        XCTAssertEqual(inPolish.runs.compactMap { $0[FootnoteNumberAttribute.self] }, [1])
    }

    private static let polishLocale = Locale(identifier: "pl")

    /// The test bundle's own Polish tables (the target compiles the catalog),
    /// read on purpose: the seam pins English for every other test, so these
    /// pins read Polish whatever the process's language.
    private static func polish(_ value: String.LocalizationValue) throws -> String {
        let url = L10n.tablesBundle.bundleURL.deletingLastPathComponent().appendingPathComponent("pl.lproj")
        let tables = try XCTUnwrap(Bundle(url: url), "the test bundle holds pl.lproj")
        return String(localized: value, bundle: tables, locale: polishLocale)
    }

    // MARK: - Spanish

    /// The Spanish plural by role (the copy toasts): 1 takes the singular,
    /// 2 and 5 the plural, a round million "de" before the noun (the
    /// category "many", which English does not have); the number is
    /// written the Spanish way. The toast with two counts bends each noun by
    /// its own number.
    func testTheSpanishPluralCountsAsSpanishDoes() throws {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = Self.spanishLocale
        func written(_ count: Int) -> String { formatter.string(from: NSNumber(value: count)) ?? "" }
        for (count, noun) in [(1, "car\u{E1}cter"), (2, "caracteres"), (5, "caracteres"), (1234, "caracteres"),
                              (1_000_000, "de caracteres")] {
            XCTAssertEqual(try Self.spanish("Copied \(count) characters"), "Copiado: \(written(count)) \(noun)", "\(count)")
        }
        for (characters, words, expected) in [(1, 1, "1 car\u{E1}cter \u{B7} 1 palabra"), (5, 1, "5 caracteres \u{B7} 1 palabra"),
                                              (25, 2, "25 caracteres \u{B7} 2 palabras")] {
            XCTAssertEqual(try Self.spanish("Copied \(characters) characters \u{00B7} \(words) words"), "Copiado: " + expected)
        }
        XCTAssertEqual(try Self.spanish("Copied \(1) commands"), "Comando copiado")
        XCTAssertEqual(try Self.spanish("Copied \(5) commands"), "Copiado: 5 comandos")
    }

    /// A Spanish sentence that names the arguments in another order than the
    /// English (the encoding first): the positions (`%2$@ … %1$@`) hold.
    func testASpanishSentenceReordersItsArguments() throws {
        let (name, encoding) = ("notas.md", "UTF-16")
        let shown = osShownAll([name, encoding])
        XCTAssertEqual(try Self.spanish("\u{201C}\(name)\u{201D} uses \(encoding), which cannot store some of the characters you typed."),
                       "La codificaci\u{F3}n \(shown[1]) de \u{201C}\(shown[0])\u{201D} no admite algunos de los caracteres que escribiste.")
    }

    /// A file-name question: the name in “…” (never «…»: macOS's own Spanish
    /// writes “…”), the question opened with ¿, the system's own wording
    /// (AppKit's Document table).
    func testASpanishFileNameQuestionReadsAsTheSystems() throws {
        let name = "notas.md"
        XCTAssertEqual(try Self.spanish("Do you want to save the changes you made to \u{201C}\(name)\u{201D}?"),
                       "\u{BF}Quieres guardar los cambios realizados en el documento \u{201C}\(osShown(name))\u{201D}?")
    }

    private static let spanishLocale = Locale(identifier: "es")

    /// The test bundle's own Spanish tables, read on purpose (as `polish`).
    private static func spanish(_ value: String.LocalizationValue) throws -> String {
        let url = L10n.tablesBundle.bundleURL.deletingLastPathComponent().appendingPathComponent("es.lproj")
        let tables = try XCTUnwrap(Bundle(url: url), "the test bundle holds es.lproj")
        return String(localized: value, bundle: tables, locale: spanishLocale)
    }

    // MARK: - Simplified Chinese (#69 T5)

    /// The Chinese plural by role (the copy toast): Chinese has the one
    /// category "other", so every count writes its number, 1 too, with the
    /// measure word and no space (Apple's own Chinese writes none between
    /// Chinese and digits); the toast with two counts writes both.
    func testTheChinesePluralWritesEveryCount() throws {
        for count in [1, 2, 5] {
            XCTAssertEqual(try Self.chinese("Copied \(count) commands"), "\u{5DF2}\u{62F7}\u{8D1D}\(count)\u{6761}\u{547D}\u{4EE4}", "\(count)")
            XCTAssertEqual(try Self.chinese("Copied \(count) characters"), "\u{5DF2}\u{62F7}\u{8D1D}\(count)\u{4E2A}\u{5B57}\u{7B26}", "\(count)")
        }
        XCTAssertEqual(try Self.chinese("Copied \(5) characters \u{00B7} \(2) words"),
                       "\u{5DF2}\u{62F7}\u{8D1D}5\u{4E2A}\u{5B57}\u{7B26} \u{00B7} 2\u{4E2A}\u{8BCD}")
    }

    /// A Chinese sentence that names the arguments in another order than the
    /// English (the package before the file in it): the positions
    /// (`%2$@ … %1$@`) hold.
    func testAChineseSentenceReordersItsArguments() throws {
        let (name, package) = ("notes.md", "Trip.textbundle")
        let shown = osShownAll([name, package])
        XCTAssertEqual(try Self.chinese("\u{201C}\(name)\u{201D} in \u{201C}\(package)\u{201D} could not be read."),
                       "\u{672A}\u{80FD}\u{8BFB}\u{53D6}\u{201C}\(shown[1])\u{201D}\u{4E2D}\u{7684}\u{201C}\(shown[0])\u{201D}\u{3002}")
    }

    /// A file-name sentence: the name in “…” with no space around it and
    /// a full-width question mark, word for word the system's own sentence
    /// (AppKit's Document table: "Do you want to save the changes made to the
    /// document “%@”?").
    func testAChineseFileNameSentenceQuotesAsTheSystemDoes() throws {
        let name = "notes.md"
        XCTAssertEqual(try Self.chinese("Do you want to save the changes you made to \u{201C}\(name)\u{201D}?"),
                       "\u{4F60}\u{8981}\u{4FDD}\u{5B58}\u{5BF9}\u{6587}\u{7A3F}\u{201C}\(osShown(name))\u{201D}\u{6240}\u{505A}\u{7684}\u{66F4}\u{6539}\u{5417}\u{FF1F}")
    }

    private static let chineseLocale = Locale(identifier: "zh-Hans")

    /// The test bundle's own Chinese tables, read on purpose (as `polish`).
    private static func chinese(_ value: String.LocalizationValue) throws -> String {
        let url = L10n.tablesBundle.bundleURL.deletingLastPathComponent().appendingPathComponent("zh-Hans.lproj")
        let tables = try XCTUnwrap(Bundle(url: url), "the test bundle holds zh-Hans.lproj")
        return String(localized: value, bundle: tables, locale: chineseLocale)
    }

    // MARK: - French (1.19)

    /// The French plural by role (the copy toasts): "one" covers 0 AND 1, so
    /// both take the singular and both keep their number; from 2 on the plural.
    /// The toast with two counts varies each of them by itself.
    func testTheFrenchPluralTakesTheSingularForZeroAndOne() throws {
        for (count, commands, characters) in [(0, "commande copi\u{E9}e", "caract\u{E8}re copi\u{E9}"),
                                              (1, "commande copi\u{E9}e", "caract\u{E8}re copi\u{E9}"),
                                              (2, "commandes copi\u{E9}es", "caract\u{E8}res copi\u{E9}s"),
                                              (5, "commandes copi\u{E9}es", "caract\u{E8}res copi\u{E9}s")] {
            XCTAssertEqual(try Self.french("Copied \(count) commands"), "\(count) \(commands)", "\(count)")
            XCTAssertEqual(try Self.french("Copied \(count) characters"), "\(count) \(characters)", "\(count)")
        }
        XCTAssertEqual(try Self.french("Copied \(5) characters \u{00B7} \(1) words"),
                       "5 caract\u{E8}res \u{00B7} 1 mot copi\u{E9}")
        XCTAssertEqual(try Self.french("Copied \(5) characters \u{00B7} \(2) words"),
                       "5 caract\u{E8}res \u{00B7} 2 mots copi\u{E9}s")
    }

    /// A file-name sentence: « » and the question mark with a
    /// no-break space (U+00A0), word for word the system's own sentence
    /// (AppKit's Document table: "Do you want to save the changes made to the
    /// document “%@”?").
    func testAFrenchFileNameSentenceQuotesAsTheSystemDoes() throws {
        let name = "notes.md"
        XCTAssertEqual(try Self.french("Do you want to save the changes you made to \u{201C}\(name)\u{201D}?"),
                       "Souhaitez-vous enregistrer les modifications apport\u{E9}es au document \u{AB}\u{A0}\(osShown(name))\u{A0}\u{BB}\u{A0}?")
    }

    /// A French sentence built in another order than the English (the reason
    /// first, "Impossible de …", then the file and its package) keeps each
    /// argument in its role.
    func testAFrenchSentenceInAnotherOrderKeepsTheRoles() throws {
        let (name, package) = ("notes.md", "Trip.textbundle")
        let shown = osShownAll([name, package])
        XCTAssertEqual(try Self.french("\u{201C}\(name)\u{201D} in \u{201C}\(package)\u{201D} could not be read."),
                       "Impossible de lire le fichier \u{AB}\u{A0}\(shown[0])\u{A0}\u{BB} de \u{AB}\u{A0}\(shown[1])\u{A0}\u{BB}.")
    }

    private static let frenchLocale = Locale(identifier: "fr")

    /// The test bundle's own French tables, read on purpose (as `polish`).
    private static func french(_ value: String.LocalizationValue) throws -> String {
        let url = L10n.tablesBundle.bundleURL.deletingLastPathComponent().appendingPathComponent("fr.lproj")
        let tables = try XCTUnwrap(Bundle(url: url), "the test bundle holds fr.lproj")
        return String(localized: value, bundle: tables, locale: frenchLocale)
    }

    // MARK: - Helpers

    /// The English table's text for `key`; a failure when the key is not in
    /// the table (the lookup would hand back the sentinel).
    @discardableResult
    private static func assertInTable(_ key: String, file: StaticString = #filePath, line: UInt = #line) -> String {
        let missing = "\u{0000}not in the table"
        let text = L10n.tablesBundle.localizedString(forKey: key, value: missing, table: nil)
        XCTAssertNotEqual(text, missing, "\"\(key)\" is not in the English table", file: file, line: line)
        return text
    }

    /// An argument in a right-to-left script: the text is `expected`, built
    /// from the OS's MEASURED formatting of the lookup's arguments together
    /// (`osShown`, `osShownAll`: isolates on a release that adds them, none on
    /// one that does not; it assumes only that a release decides from the
    /// arguments and the direction of the text around them, not from the
    /// words), and without bidi controls it is the base's text.
    private static func assertShown(_ got: String, _ expected: String, reads base: String,
                                    file: StaticString = #filePath, line: UInt = #line) {
        let scalars = got.unicodeScalars.map { String(format: "%04X", $0.value) }.joined(separator: " ")
        XCTAssertEqual(got, expected, scalars, file: file, line: line)
        let plain = String(String.UnicodeScalarView(got.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
        XCTAssertEqual(plain, base, scalars, file: file, line: line)
    }

    /// The literals of every shipped (not DEBUG-only) line of the app's
    /// sources as skeletons; those at a key call (`keyCalls`) with the file
    /// that holds them.
    private static func shippedLiterals() throws -> (all: Set<String>, atKeyCalls: [String: String], files: Int) {
        var all = Set<String>()
        var atKeyCalls: [String: String] = [:]
        var files = 0
        let enumerator = FileManager.default.enumerator(at: L10nTests.sourcesURL, includingPropertiesForKeys: nil)
        while let url = enumerator?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            files += 1
            for literal in L10nTests.SwiftLiterals.scan(try String(contentsOf: url, encoding: .utf8)) where !literal.debugOnly {
                all.insert(literal.skeleton)
                if let call = literal.call, keyCalls.contains(call) { atKeyCalls[literal.skeleton] = url.lastPathComponent }
            }
        }
        return (all, atKeyCalls, files)
    }

    /// The keys whose skeleton no shipped literal has, sorted.
    private static func keysNotInTheCode(_ keys: [String], code: Set<String>) -> [String] {
        keys.filter { !code.contains(L10nTests.keySkeleton($0)) }.sorted()
    }

    /// A catalog text with its positions dropped (`%1$@` reads `%@`).
    private static func sequential(_ text: String) -> String {
        text.replacingOccurrences(of: #"%([0-9]+)\$"#, with: "%", options: .regularExpression)
    }

    /// A custom theme as its JSON file would hold it; `colors` overrides.
    private static func theme(name: String = "My Theme", colors: [String: String] = [:],
                              body: String? = nil, code: String? = nil) throws -> CustomThemeDTO {
        var fields: [String: Any] = [
            "name": name, "isDark": false,
            "textColor": "000000", "secondaryTextColor": "666666", "linkColor": "0000FF",
            "blockquoteColor": "666666", "backgroundColor": "FFFFFF", "codeBackgroundColor": "EEEEEE",
            "headerBackgroundColor": "DDDDDD", "borderColor": "CCCCCC", "keywordColor": "AA00AA",
            "stringColor": "AA5500", "commentColor": "666666", "numberColor": "22AA22",
            "typeColor": "1166AA", "checkboxColor": "00AA00",
        ]
        for (field, value) in colors { fields[field] = value }
        if let body { fields["bodyFontFamily"] = body }
        if let code { fields["codeFontFamily"] = code }
        return try JSONDecoder().decode(CustomThemeDTO.self, from: JSONSerialization.data(withJSONObject: fields))
    }

    private static func catalogStrings() throws -> [String: [String: Any]] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/Localizable.xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return json?["strings"] as? [String: [String: Any]] ?? [:]
    }
}

/// How the OS formats the one argument of a lookup, measured
/// (`L10nTests.formattedArguments`).
func osShown(_ argument: String, viaResource: Bool = false) -> String {
    L10nTests.formattedArgument(argument, viaResource: viaResource)
}

/// How the OS formats the arguments of one lookup together, measured
/// (`L10nTests.formattedArguments`); always as many as were passed.
func osShownAll(_ arguments: [String], viaResource: Bool = false) -> [String] {
    let shown = L10nTests.formattedArguments(arguments, viaResource: viaResource)
    return shown.count == arguments.count ? shown : arguments.map { _ in shown.joined() }
}
