import XCTest

/// Interface languages (1.18, #69): the lookup seam (`L10n`), the worked
/// example of each call shape, and the two String Catalogs.
///
/// Constraint 28: nothing here depends on the Mac's or the process's language
/// (this Mac runs in Polish, CI in English). The seam reads the test bundle's
/// own `en.lproj` with `Locale("en")`; the catalogs are read as JSON from the
/// source tree, never through a lookup; a language's plural categories come
/// from the system's own plural rules (`PluralRules`), never a hand table.
final class L10nTests: XCTestCase {

    // MARK: - The seam

    /// Under `xcodebuild test` the code lives in QuickMDTests.xctest, not in
    /// `Bundle.main` (the xctest runner): the lookups read that bundle's
    /// compiled English tables, a folder with no language folder in it, so the
    /// process's language has nothing to choose from.
    func testLookupsReadTheTestBundlesOwnEnglishTables() throws {
        let tables = L10n.tablesBundle
        XCTAssertEqual(tables.bundleURL.lastPathComponent, "en.lproj")
        let codeBundle = tables.bundleURL.deletingLastPathComponent()   // Resources
            .deletingLastPathComponent().deletingLastPathComponent()     // Contents, the bundle
        XCTAssertEqual(codeBundle.pathExtension, "xctest", codeBundle.path)
        XCTAssertNotEqual(codeBundle.standardizedFileURL, Bundle.main.bundleURL.standardizedFileURL)
        XCTAssertNotNil(tables.path(forResource: "Localizable", ofType: "stringsdict"),
                        "the test target compiles Localizable.xcstrings into its own en.lproj")
        let inside = try FileManager.default.contentsOfDirectory(atPath: tables.bundlePath)
        XCTAssertFalse(inside.contains { $0.hasSuffix(".lproj") }, "\(inside)")
        XCTAssertEqual(L10n.locale.identifier, "en")
        XCTAssertEqual(L10n.tablesLanguage, "en")
    }

    /// The same English under any process language. In every run this pins
    /// the result; run under `-AppleLanguages (pl)` / `(zh-Hans)` (an
    /// `.xctestrun` with CommandLineArguments, see the T1 report) it proves
    /// the process language does not reach the lookup. The line printed says
    /// which language the process ran in.
    func testThePluralReadsEnglishWhateverTheProcessLanguage() {
        print("L10nTests: process languages \(Locale.preferredLanguages.prefix(2)), "
              + "Locale.current \(Locale.current.identifier), "
              + "Bundle.main \(Bundle.main.preferredLocalizations)")
        XCTAssertEqual(CopiedCode.toast(commands: 0), "Copied 0 commands")
        XCTAssertEqual(CopiedCode.toast(commands: 1), "Copied command")
        XCTAssertEqual(CopiedCode.toast(commands: 2), "Copied 2 commands")
        XCTAssertEqual(CopiedCode.toast(commands: 5), "Copied 5 commands")
        XCTAssertEqual(CopiedCode.toast(commands: 22), "Copied 22 commands")
        XCTAssertEqual(CopiedCode.toast(commands: 1234), "Copied 1,234 commands")
        XCTAssertEqual(L10n.tr("Edit Side by Side"), "Edit Side by Side")
    }

    // MARK: - A caller's locale lends its region, never its plural rule

    /// The English one / other whatever locale a caller passes. The review's
    /// inputs first: over English tables a Chinese locale read "Copied 1
    /// commands" and a Swiss French one "Copied command" for 0 (their own
    /// plural rules). The number is checked by value, in whatever digits.
    func testTheEnglishPluralHoldsForEveryLocaleACallerCanPass() {
        for identifier in ["zh_CN", "fr_CH", "hi_IN", "en_PL", "pl_PL", "ar_SA", "de_CH"] {
            let locale = Locale(identifier: identifier)
            XCTAssertEqual(CopiedCode.toast(commands: 1, locale: locale), "Copied command", identifier)
            for count in [0, 2, 5, 22, 101] {
                let text = CopiedCode.toast(commands: count, locale: locale)
                XCTAssertTrue(text.hasPrefix("Copied ") && text.hasSuffix(" commands"), "\(identifier) \(count): \(text)")
                XCTAssertEqual(Self.number(in: text), count, "\(identifier): \(text)")
            }
        }
    }

    /// A lookup runs in the tables' language and the caller's region; an
    /// English caller's locale is used as it is (in the app that keeps the
    /// reader's own number settings of `Locale.current`).
    func testALookupRunsInTheTablesLanguageAndTheCallersRegion() {
        for identifier in ["zh_CN", "fr_CH", "hi_IN", "pl_PL", "ar_SA", "de_CH", "fr", "en_PL", "en_US", "en_IN", "en"] {
            let caller = Locale(identifier: identifier)
            let lookup = L10n.lookupLocale(for: caller)
            XCTAssertEqual(lookup.language.languageCode?.identifier, "en", identifier)
            XCTAssertEqual(lookup.language.region?.identifier, caller.language.region?.identifier, identifier)
            if caller.language.languageCode?.identifier == "en" {
                XCTAssertEqual(lookup.identifier, caller.identifier, "\(identifier) is used as it is")
            }
        }
    }

    // MARK: - The worked examples (one of each call shape, for T2)

    /// A plural through the wrapper keeps, byte for byte, the number format
    /// of the locale it runs with: for an English locale the caller's own, as
    /// the `NumberFormatter` it replaced did; for any other the tables'
    /// language in the caller's region (`L10n.lookupLocale(for:)`).
    func testThePluralGroupsTheNumberAsTheFormatterDid() {
        for identifier in ["en_US", "en_GB", "en_IN", "en_PL", "en_DE", "en_CH", "de_DE", "fr_FR", "pl_PL"] {
            let caller = Locale(identifier: identifier)
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.locale = L10n.lookupLocale(for: caller)
            for count in [2, 999, 1000, 1234, 12345, 1_234_567] {
                let number = formatter.string(from: NSNumber(value: count)) ?? ""
                XCTAssertEqual(CopiedCode.toast(commands: count, locale: caller), "Copied \(number) commands",
                               "\(identifier) \(count)")
            }
            XCTAssertEqual(CopiedCode.toast(commands: 1, locale: caller), "Copied command", identifier)
        }
    }

    /// A sentence once cut around its argument is ONE key now; the English
    /// reads as the three pieces it was built from.
    func testTheLineLinkExplanationIsOneSentence() {
        let names = ExternalEditorManager.lineLinkEditors.map(\.name)
        XCTAssertEqual(ExternalEditorManager.lineLinkExplanation,
                       "\u{2318}E opens the document at the line you are reading ("
                       + names.joined(separator: ", ") + ").")
    }

    /// One English text with two meanings gets a key of its own through
    /// `L10n.tr(resource:)`, read from the same tables in the same locale as
    /// `L10n.tr(_:)` when the resource names `L10n.tablesBundle`; `.main`
    /// (the resource's default) is the xctest runner here, whose missing
    /// tables would read "Copied 1 commands", and is refused.
    func testAKeyThatIsNotItsEnglishTextReadsTheSameTables() {
        // `BundleDescription`, not the `Bundle` overload: that one needs a newer SDK than CI's.
        let tables = LocalizedStringResource.BundleDescription.atURL(L10n.tablesBundle.bundleURL)
        XCTAssertEqual(L10n.tr(resource: LocalizedStringResource("folder.state.open", defaultValue: "Open",
                                                                bundle: tables,
                                                                comment: "Adjective: the folder is open")), "Open")
        XCTAssertEqual(L10n.tr(resource: LocalizedStringResource("Copied \(1) commands", bundle: tables)),
                       "Copied command")
        XCTAssertEqual(L10n.tr(resource: LocalizedStringResource("Copied \(1234) commands", bundle: tables)),
                       "Copied 1,234 commands")
        XCTAssertTrue(L10n.readsTheTables(LocalizedStringResource("folder.state.open", defaultValue: "Open",
                                                                  bundle: tables)))
        XCTAssertFalse(L10n.readsTheTables(LocalizedStringResource("folder.state.open", defaultValue: "Open")),
                       "a resource of .main reads the xctest runner's (missing) tables")
    }

    // MARK: - Arguments in right-to-left scripts

    /// How the OS formats the `%@` arguments of ONE lookup, MEASURED on this
    /// Mac through the same API with a plain reference, never assumed. macOS
    /// 27 wraps EVERY argument of a lookup in a Unicode isolate (U+2066…U+2068
    /// … U+2069) as soon as one of them holds right-to-left letters (a Latin
    /// "7" beside an Arabic name included), and leaves a lookup of Latin
    /// arguments as it is; another release may wrap otherwise or not at all
    /// (CI runs macOS 15). The reference is built in code (no literal: no
    /// key, never in the table): a Latin letter, like the English around
    /// every real argument, then the arguments between private-use
    /// separators. The lookup falls back to formatting it exactly as it
    /// formats every plain key (plain keys have no English of their own in
    /// the table). `viaResource`: the same through `L10n.tr(resource:)`, the
    /// path of the site-named keys. What it assumes: the OS decides from the
    /// arguments and the direction of the text around them, not from the
    /// words.
    static func formattedArguments(_ arguments: [String], viaResource: Bool = false) -> [String] {
        let separator = "\u{E000}"
        var value = String.LocalizationValue.StringInterpolation(literalCapacity: 2 + arguments.count,
                                                                 interpolationCount: arguments.count)
        value.appendLiteral("x" + separator)
        for argument in arguments {
            value.appendInterpolation(argument)
            value.appendLiteral(separator)
        }
        let reference = String.LocalizationValue(stringInterpolation: value)
        let got = viaResource
            ? L10n.tr(resource: LocalizedStringResource(reference, bundle: .atURL(L10n.tablesBundle.bundleURL)))
            : L10n.tr(reference)
        let pieces = got.components(separatedBy: separator)
        guard pieces.count == arguments.count + 2, pieces.first == "x", pieces.last == "" else { return [got] }
        return Array(pieces[1...arguments.count])
    }

    /// `formattedArguments` of a lookup with one argument.
    static func formattedArgument(_ argument: String, viaResource: Bool = false) -> String {
        formattedArguments([argument], viaResource: viaResource).first ?? argument
    }

    /// An argument comes back as the OS formats it (`formattedArguments`,
    /// measured): the sentence is the base's with the argument replaced by
    /// its measured form. By ROLE, on every release: the only change the
    /// formatter may make is ONE isolate pair around the whole argument
    /// (opened by U+2066, U+2067 or U+2068, closed by U+2069), never inside
    /// it, and a lookup of Latin arguments only is never touched. This is why file names,
    /// settings values, identifiers and clipboard text never go through
    /// `L10n.tr` (L10n.swift's header).
    ///
    /// On macOS 15 (CI): the equalities hold whether that release wraps or
    /// not (both sides come from the same formatter). The role assertions
    /// fail only if a release changes an argument in some other way than one
    /// pair around it, or wraps a lookup of Latin arguments only: then every
    /// English pin with a plain argument in this suite fails with them,
    /// which is the signal.
    func testAnArgumentInARightToLeftScriptComesBackAsTheOSFormatsIt() {
        let prefix = "\u{2318}E opens the document at the line you are reading ("
        for name in ["\u{05E2}\u{05D5}\u{05E8}\u{05DA}", "\u{0645}\u{062D}\u{0631}\u{0631} \u{0627}\u{0644}\u{0646}\u{0635}\u{0648}\u{0635}",
                     "TextMate, \u{05E2}\u{05D5}\u{05E8}\u{05DA}"] {
            let got = L10n.tr("\u{2318}E opens the document at the line you are reading (\(name)).")
            let shown = Self.formattedArgument(name)
            let scalars = got.unicodeScalars.map { String(format: "%04X", $0.value) }.joined(separator: " ")
            XCTAssertEqual(got, prefix + shown + ").", scalars)
            XCTAssertEqual(Self.withoutBidiControls(got), prefix + name + ").", scalars)
            XCTAssertTrue(Self.isTheArgumentOrOneIsolateAroundIt(shown, name), scalars)
            XCTAssertEqual(Self.formattedArgument(name, viaResource: true), shown, "both lookup paths format alike")
        }
        for latin in ["TextMate, BBEdit", "Visual Studio Code", "My \"Editor\"", "1234"] {
            XCTAssertEqual(Self.formattedArgument(latin), latin, "a lookup of Latin arguments is never touched")
            XCTAssertEqual(Self.formattedArgument(latin, viaResource: true), latin)
        }
        let pair = Self.formattedArguments(["\u{05E2}\u{05D5}\u{05E8}\u{05DA}", "7"])
        XCTAssertEqual(pair.count, 2)
        XCTAssertTrue(zip(pair, ["\u{05E2}\u{05D5}\u{05E8}\u{05DA}", "7"]).allSatisfy(Self.isTheArgumentOrOneIsolateAroundIt),
                      "\(pair)")
        let latin = L10n.tr("\u{2318}E opens the document at the line you are reading (\("TextMate, BBEdit")).")
        XCTAssertEqual(latin, "\u{2318}E opens the document at the line you are reading (TextMate, BBEdit).")
    }

    /// True when `shown` is `argument` itself, or `argument` inside one
    /// isolate pair and nothing else.
    static func isTheArgumentOrOneIsolateAroundIt(_ shown: String, _ argument: String) -> Bool {
        if shown == argument { return true }
        let scalars = Array(shown.unicodeScalars)
        guard scalars.count >= 2, let first = scalars.first, let last = scalars.last,
              (0x2066...0x2068).contains(first.value), last.value == 0x2069 else { return false }
        var inner = String.UnicodeScalarView()
        inner.append(contentsOf: scalars[1..<(scalars.count - 1)])
        return String(inner) == argument
    }

    /// The four sites T1 converted read byte for byte as before the lookup.
    func testTheFourT1SitesStayByteEqual() {
        let editingSideBySide = SourceEditMenuState(isEditing: true, isDirty: false, isSideBySide: true)
        let names = ExternalEditorManager.lineLinkEditors.map(\.name).joined(separator: ", ")
        var outputs = [
            SourceEditMenuState.sideBySideTitle(for: nil),
            SourceEditMenuState.sideBySideTitle(for: editingSideBySide),
            CopiedCode.toast(commands: 1), CopiedCode.toast(commands: 2), CopiedCode.toast(commands: 1234),
            ExternalEditorManager.lineLinkExplanation,
        ]
        XCTAssertEqual(outputs, ["Edit Side by Side", "Editor Only",
                                 "Copied command", "Copied 2 commands", "Copied 1,234 commands",
                                 "\u{2318}E opens the document at the line you are reading (\(names))."])
        // `FontPickerView.header` takes a `LocalizedStringKey`: SwiftUI reads
        // the key in the tables, and each reads as itself.
        for key in ["Size and spacing", "Body text", "Code"] {
            let text = L10n.tablesBundle.localizedString(forKey: key, value: nil, table: nil)
            XCTAssertEqual(text, key)
            outputs.append(text)
        }
        for text in outputs { XCTAssertEqual(Self.withoutBidiControls(text), text, "no isolate in \(text)") }
    }

    // MARK: - The catalogs

    /// The languages that SHIP. Each one must be complete in both catalogs:
    /// a language ships only complete, else the system switches its own menus
    /// and panels while ours stay half English. English is the source (its
    /// text is the key). T4 / T5 add "pl" / "zh-Hans" here when the language
    /// is translated and reviewed, never before; no other language may appear
    /// in a catalog (any entry compiles its `.lproj` into the app). Polish
    /// since #69 T4, Simplified Chinese since #69 T5, French and Spanish since 1.19
    /// (`project.pbxproj` `knownRegions` names them too).
    static let shippedLanguages = ["en", "pl", "zh-Hans", "fr", "es"]

    /// Keys the code shows that are no interface text: a measuring "H"
    /// (`PrintedText` takes print's line metrics from it), an empty `Text`, a
    /// pure format, an emoji, names. Marked `shouldTranslate: false` in the
    /// catalog; a shipped language that translates one fails the audit.
    static let notInterfaceText = ["", "H", "H\nH", "%lld/%lld", "\u{2615}", "Ko-fi", "Buy Me a Coffee"]

    static let sourcesURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("QuickMD")

    /// Both catalogs pass the audit for the shipped languages (see `audit`).
    /// A key the code uses that the catalog lacks is no audit's to find:
    /// `l10n-sync.sh --check` is that guard (exit 1, release step).
    func testTheCatalogsAreCompleteForEveryShippedLanguage() throws {
        XCTAssertTrue(Self.shippedLanguages.contains("en"), "English is the source and ships")
        var counts: [String] = []
        for name in ["Localizable", "InfoPlist"] {
            let json = try Self.catalogJSON(name)
            counts.append("\(name).xcstrings \(Self.strings(json).count) keys")
            XCTAssertEqual(Self.audit(json, name: name, shipped: Self.shippedLanguages), [])
        }
        print("L10nTests: \(counts.joined(separator: ", ")); shipped: \(Self.shippedLanguages.joined(separator: ", "))")
    }

    func testKeysThatAreNoInterfaceTextAreMarkedSo() throws {
        let strings = Self.strings(try Self.catalogJSON("Localizable"))
        for key in Self.notInterfaceText {
            XCTAssertNotNil(strings[key], "\(key.debugDescription) is in the catalog")
            XCTAssertEqual(strings[key]?["shouldTranslate"] as? Bool, false, "\(key.debugDescription): shouldTranslate false")
        }
    }

    /// The About window's copyright line (the owner's O23 / O24, 1.18):
    /// Info.plist's `NSHumanReadableCopyright` and every entry of the key in
    /// `InfoPlist.xcstrings` are one line, "Copyright © <year> <holder>. All
    /// rights reserved.", whose holder and first year are the repository's
    /// `LICENSE`'s ("Copyright (c) <year> <holder> (…)"): read from the
    /// files, never from a calendar (constraint 28).
    func testTheCopyrightLineNamesTheLicencesHolderAndYear() throws {
        let root = Self.sourcesURL.deletingLastPathComponent().deletingLastPathComponent()
        let licence = try String(contentsOf: root.appendingPathComponent("LICENSE"), encoding: .utf8)
        let notice = try XCTUnwrap(licence.split(separator: "\n").first { $0.hasPrefix("Copyright (c) ") })
        let licensed = try XCTUnwrap(notice.wholeMatch(of: /Copyright \(c\) (\d{4})(?:[-–]\d{4})? (.+?)(?: \(.*\))?/),
                                     String(notice))
        let plist = try XCTUnwrap(NSDictionary(contentsOf: Self.sourcesURL.appendingPathComponent("Info.plist")))
        let line = try XCTUnwrap(plist["NSHumanReadableCopyright"] as? String)
        let shown = try XCTUnwrap(line.wholeMatch(of: /Copyright © (\d{4})(?:[-–]\d{4})? (.+)\. All rights reserved\./),
                                  line)
        XCTAssertEqual(String(shown.1), String(licensed.1), "the first year")
        XCTAssertEqual(String(shown.2), String(licensed.2), "the holder")
        let entry = try XCTUnwrap(Self.strings(try Self.catalogJSON("InfoPlist"))["NSHumanReadableCopyright"])
        let localizations = try XCTUnwrap(entry["localizations"] as? [String: [String: Any]])
        XCTAssertNotNil(localizations["en"])
        for (language, localization) in localizations {
            XCTAssertEqual((localization["stringUnit"] as? [String: Any])?["value"] as? String, line, language)
        }
    }

    /// The audit against every real key: the catalog translated into Polish
    /// and into Chinese as a translator would (plurals with the language's
    /// categories, specifiers kept, no-interface keys left alone) passes; it
    /// fails while the language does not ship. The real catalog's own
    /// translations (every shipped language but English) are set aside first
    /// (`withoutLanguage`), so the fabricated one is what the audit reads, and
    /// the shipped list is English plus the fabricated language
    /// (`["en", language]`), then English alone.
    func testTheRealCatalogTranslatedInFullPasses() throws {
        let real = try Self.catalogJSON("Localizable")
        let englishOnly = Self.shippedLanguages.filter { $0 != "en" }.reduce(real) { Self.withoutLanguage($1, $0) }
        for language in ["pl", "zh-Hans"] {
            let json = Self.translated(englishOnly, into: language)
            XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", language]), [], language)
            XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en"]).count, 1, language)
        }
    }

    /// `json` with no entry of `language` (the catalog as it was before that
    /// language came in).
    private static func withoutLanguage(_ language: String, _ json: [String: Any]) -> [String: Any] {
        var json = json
        json["strings"] = strings(json).mapValues { entry -> [String: Any] in
            var entry = entry
            var localizations = entry["localizations"] as? [String: Any] ?? [:]
            localizations[language] = nil
            entry["localizations"] = localizations
            return entry
        }
        return json
    }

    /// The review's input (a): one Polish entry while Polish does not ship.
    func testALanguageThatDoesNotShipMustNotBeInACatalog() {
        var json = Self.fixture()
        Self.set(&json, "Reload", "pl", Self.unit("Wczytaj ponownie"))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en"]),
                       ["L: pl is in the catalog but does not ship (1 key, first \"Reload\")"])
    }

    /// The review's input (b), plural part: a plural flattened, a plural with
    /// English's categories, one with a category Polish never uses, and the
    /// Chinese plural that needs only "other".
    func testAPluralStaysPluralWithTheLanguagesOwnCategories() {
        let polish = Self.translated(Self.fixture(), into: "pl")
        XCTAssertEqual(Self.audit(polish, name: "L", shipped: ["en", "pl"]), [])
        var json = polish
        Self.set(&json, "Copied %lld commands", "pl", Self.unit("Skopiowano %lld polecen"))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]),
                       ["L: \"Copied %lld commands\" [pl] argument 1 varies by plural in the source, not here"])
        json = polish
        Self.set(&json, "Copied %lld commands", "pl", Self.plural(["one": "Skopiowano polecenie", "other": "Skopiowano %lld polecen"]))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]),
                       ["L: \"Copied %lld commands\" [pl] plural categories [one, other], pl needs [few, many, one, other]"])
        json = polish
        Self.set(&json, "Copied %lld commands", "pl", Self.plural(["one": "Skopiowano polecenie", "two": "Skopiowano %lld",
                                                                  "few": "Skopiowano %lld polecenia", "many": "Skopiowano %lld polecen",
                                                                  "other": "Skopiowano %lld polecenia"]))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]),
                       ["L: \"Copied %lld commands\" [pl] plural categories [few, many, one, other, two], pl needs [few, many, one, other]"])
        let chinese = Self.translated(Self.fixture(), into: "zh-Hans")
        XCTAssertEqual(Self.audit(chinese, name: "L", shipped: ["en", "zh-Hans"]), [])
        json = chinese
        Self.set(&json, "Copied %lld commands", "zh-Hans", Self.plural(["one": "\u{5DF2}\u{62F7}\u{8D1D} %lld", "other": "\u{5DF2}\u{62F7}\u{8D1D} %lld"]))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "zh-Hans"]),
                       ["L: \"Copied %lld commands\" [zh-Hans] plural categories [one, other], zh-Hans needs [other]"])
    }

    /// A form may leave its number out only where its category covers one
    /// number (Polish "one" = 1); "few" covers 2-4, 22-24 …
    func testAFormLeavesItsNumberOutOnlyWhereItCoversOneNumber() {
        var json = Self.translated(Self.fixture(), into: "pl")
        let forms = ["one": "Skopiowano polecenie", "few": "Skopiowano %lld polecenia",
                     "many": "Skopiowano %lld polecen", "other": "Skopiowano %lld polecenia"]
        Self.set(&json, "Copied %lld commands", "pl", Self.plural(forms))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [])
        Self.set(&json, "Copied %lld commands", "pl", Self.plural(forms.merging(["few": "Skopiowano polecenia"]) { $1 }))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]),
                       ["L: \"Copied %lld commands\" [pl] plural few: arguments [], the source has [1:lld]"])
    }

    /// The review's input (b), specifier part: `%@` -> `%lld`, an argument
    /// dropped, one doubled; positions that reorder are fine.
    func testATranslationCarriesTheSourcesFormatArguments() {
        var json = Self.translated(Self.fixture(), into: "pl")
        Self.set(&json, "Link: %@", "pl", Self.unit("\u{141}\u{0105}cze: %lld"))
        Self.set(&json, "Enlarge image: %@", "pl", Self.unit("Powi\u{0119}ksz obraz"))
        Self.set(&json, "Opened %@ in %@", "pl", Self.unit("Otwarto %1$@ w %1$@"))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [
            "L: \"Enlarge image: %@\" [pl] arguments [], the source has [1:@]",
            "L: \"Link: %@\" [pl] arguments [1:lld], the source has [1:@]",
            "L: \"Opened %@ in %@\" [pl] arguments [1:@, 1:@], the source has [1:@, 2:@]",
        ])
        Self.set(&json, "Link: %@", "pl", Self.unit("\u{141}\u{0105}cze: %@"))
        Self.set(&json, "Enlarge image: %@", "pl", Self.unit("Powi\u{0119}ksz obraz: %1$@"))
        Self.set(&json, "Opened %@ in %@", "pl", Self.unit("W %2$@ otwarto %1$@"))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [])
    }

    /// Two plurals in one sentence (T2's recipe): the catalog's
    /// substitutions are read, each with the language's categories and its
    /// `%arg`; a flattened sentence loses both plurals.
    func testTwoPluralsInOneSentenceAreCheckedThroughTheirSubstitutions() {
        var json = Self.fixture()
        let key = "%lld characters \u{00B7} %lld words"
        Self.addKey(&json, key)
        Self.set(&json, key, "en", Self.twoPlurals("%#@characters@ \u{00B7} %#@words@",
                                                  ["one": ("%arg character", "%arg word"), "other": ("%arg characters", "%arg words")]))
        json = Self.translated(json, into: "pl")
        let polish: [String: (String, String)] = ["one": ("%arg znak", "%arg s\u{0142}owo"), "few": ("%arg znaki", "%arg s\u{0142}owa"),
                                                  "many": ("%arg znak\u{00F3}w", "%arg s\u{0142}\u{00F3}w"), "other": ("%arg znaku", "%arg s\u{0142}owa")]
        Self.set(&json, key, "pl", Self.twoPlurals("%#@words@, %#@characters@", polish))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [])
        var holes = polish
        holes["many"] = nil
        holes["few"] = ("%arg znaki", "s\u{0142}owa")
        Self.set(&json, key, "pl", Self.twoPlurals("%#@words@, %#@characters@", holes))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [
            "L: \"\(key)\" [pl] substitution characters: plural categories [few, one, other], pl needs [few, many, one, other]",
            "L: \"\(key)\" [pl] substitution words: plural categories [few, one, other], pl needs [few, many, one, other]",
            "L: \"\(key)\" [pl] substitution words: plural few: %arg 0 times",
        ])
        Self.set(&json, key, "pl", Self.unit("%2$lld s\u{0142}\u{00F3}w, %1$lld znak\u{00F3}w"))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [
            "L: \"\(key)\" [pl] argument 1 varies by plural in the source, not here",
            "L: \"\(key)\" [pl] argument 2 varies by plural in the source, not here",
        ])
    }

    /// A key that is no interface text needs no translation, and a shipped
    /// language that translates one fails: a translated "H" would change
    /// print's line heights.
    func testAKeyThatIsNoInterfaceTextIsNeverTranslated() {
        var json = Self.translated(Self.fixture(), into: "pl")
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]), [])
        Self.set(&json, "H", "pl", Self.unit("\u{017B}"))
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en", "pl"]),
                       ["L: \"H\" is no interface text (shouldTranslate false) but has pl"])
    }

    /// Xcode 27's catalog reader refuses a version it does not know ("uses
    /// features from a newer Xcode"); an IDE edit can raise it, and CI's Xcode
    /// 16.4 reads 1.0.
    func testTheCatalogVersionIsTheOneXcode16Reads() {
        var json = Self.fixture()
        json["version"] = "1.1"
        XCTAssertEqual(Self.audit(json, name: "L", shipped: ["en"]),
                       ["L: version 1.1, not 1.0 (what Xcode 16.4 on CI reads; an IDE edit may raise it)"])
    }

    /// The plural categories come from the system's plural rules (ICU's
    /// keywords, the CLDR data Foundation's plural lookups use, the categories
    /// Xcode's catalog editor offers), not from a hand table.
    func testThePluralCategoriesAreTheSystemsRules() throws {
        let rules = try XCTUnwrap(PluralRules("pl"), "the system's plural rules (libicucore) were not found")
        XCTAssertEqual(rules.categories, ["one", "few", "many", "other"])
        XCTAssertEqual(rules.singleNumber, ["one"])
        XCTAssertEqual(PluralRules("zh-Hans")?.categories, ["other"])
        XCTAssertEqual(PluralRules("en")?.categories, ["one", "other"])
        XCTAssertEqual(PluralRules("en")?.singleNumber, ["one"])
        XCTAssertEqual(PluralRules("ar")?.categories, ["zero", "one", "two", "few", "many", "other"])
        XCTAssertEqual(PluralRules("ar")?.singleNumber, ["zero", "one", "two"])
    }

    // MARK: - No key from DEBUG-only code

    /// No key comes from code compiled only in Debug: a Debug build extracts
    /// it, Release ships without it. A catalog key whose only occurrence in
    /// the app's sources is inside `#if DEBUG` fails here (the sync tool
    /// syncs from Release builds; this catches a Debug build's sync, e.g. in
    /// Xcode).
    ///
    /// Open by design: a key whose literal ALSO appears in shipped code as a
    /// plain `String` (no key there) passes, because a text scan cannot tell
    /// a key from a `String` without the compiler's types. The sync from
    /// Release builds is the guard for that one: it marks such a key stale,
    /// and the audit fails on stale keys. `#if DEBUG && …` / `|| …` count as
    /// shipped.
    func testNoKeyComesFromDebugOnlyCode() throws {
        var debugOnly = Set<String>()
        var shipped = Set<String>()
        let files = FileManager.default.enumerator(at: Self.sourcesURL, includingPropertiesForKeys: nil)
        var scanned = 0
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            scanned += 1
            for literal in SwiftLiterals.scan(try String(contentsOf: url, encoding: .utf8)) {
                if literal.debugOnly { debugOnly.insert(literal.skeleton) } else { shipped.insert(literal.skeleton) }
            }
        }
        XCTAssertGreaterThan(scanned, 100, "the app's sources were found at \(Self.sourcesURL.path)")
        XCTAssertFalse(debugOnly.isEmpty, "the scan saw the DEBUG-only code")
        let keys = Self.strings(try Self.catalogJSON("Localizable")).keys
        let fromDebug = keys.filter {
            let skeleton = Self.keySkeleton($0)
            return debugOnly.contains(skeleton) && !shipped.contains(skeleton)
        }
        XCTAssertEqual(fromDebug.sorted(), [], "keys found only in #if DEBUG code")
    }

    /// The scan reads literals as the compiler does: comments skipped (also
    /// a `#if` inside one), multi-line literals whole and without their
    /// indentation (a `#if` line in their text is no directive), raw literals
    /// with their interpolations, a `// comment` after `#if DEBUG`, keys
    /// with `%.1f`-style specifiers, and the call a literal is the whole
    /// argument of: the first unlabelled one, a labelled one (`call:label`),
    /// either branch of a literal ternary that is the whole argument; none
    /// beside an operator, in a later unlabelled argument or a dictionary.
    func testTheDebugScanReadsSwiftAsTheCompilerDoes() {
        let source = [
            #"Text("Shipped \(count) items")  // "a comment, no literal""#,
            "#if DEBUG // instrumentation",
            #"Text("Debug only") /* "a block comment" "#,
            #"#if inside a block comment, no directive */"#,
            "#else",
            ##"Text(String(format: "%.1f MB", size)); Text(#"Raw \#(name) "quoted" \n"#)"##,
            "#endif",
            #"let page = """"#,
            #"    <p class="note">"#,
            #"    #if text, no directive"#,
            #"    Line \(n)"#,
            #"    """"#,
            #"Text("After")"#,
        ].joined(separator: "\n")
        let found = SwiftLiterals.scan(source)
        XCTAssertEqual(found.map { $0.skeleton }, ["Shipped \u{1} items", "Debug only", "%.1f MB", "Raw \u{1} \"quoted\" \\n",
                                               "<p class=\"note\">\n#if text, no directive\nLine \u{1}", "After"])
        XCTAssertEqual(found.map { $0.debugOnly }, [false, true, false, false, false, false])
        XCTAssertEqual(found.map { $0.call }, ["Text", "Text", "String:format", "Text", nil, "Text"])
        let calls = SwiftLiterals.scan(#"L10n.tr( "a" ); Text("b" + c); Text(verbatim: "d"); f(x ? "e" : "f"); .help("g", x)"#)
        XCTAssertEqual(calls.map { $0.call }, ["tr", nil, "Text:verbatim", "f", "f", "help"])
        // Part 2's review, N1: the sites the key scan did not see.
        let shapes = [
            #"ChromePill(theme: t, title: "h", help: "i", action: a) { }"#,
            #"ChromePill("#,
            #"    theme: theme,"#,
            #"    title: isOptionDown ? "j" : "k","#,
            #"    help: flag?.on == true ? "l" : "m\(n)")"#,
            #"header("o"); familyPicker("p", selection: $s, systemLabel: "q")"#,
            #"g(a, "r"); Text(a ? "s" + x : "t"); Text(c("u") ? "v" : "w"); d(["x": "y", z: "z"])"#,
            #"Color(hex: dark ? "1" : "2"); f(x ?? "3"); Text(a ? "4" : b)"#,
        ].joined(separator: "\n")
        let seen = SwiftLiterals.scan(shapes)
        XCTAssertEqual(seen.map { $0.skeleton }, ["h", "i", "j", "k", "l", "m\u{1}", "o", "p", "q", "r", "s", "t", "u", "v", "w",
                                              "x", "y", "z", "1", "2", "3", "4"])
        XCTAssertEqual(seen.map { $0.call }, ["ChromePill:title", "ChromePill:help", "ChromePill:title", "ChromePill:title",
                                          "ChromePill:help", "ChromePill:help", "header", "familyPicker",
                                          "familyPicker:systemLabel", nil, nil, nil, "c", nil, nil,
                                          nil, nil, nil, "Color:hex", "Color:hex", nil, nil])
        XCTAssertEqual(Self.keySkeleton("%.1f MB"), "\u{1} MB")
        XCTAssertEqual(Self.keySkeleton("%1$@ of %2$lld, 100%%"), "\u{1} of \u{1}, 100%")
        XCTAssertEqual(Self.keySkeleton("always use 100% and Compact."), "always use 100% and Compact.")
    }

    // MARK: - The audit

    /// Everything that keeps a catalog from shipping as it stands, one line
    /// each; empty = fine.
    /// - version "1.0", source language "en";
    /// - every language in any entry is a shipped one;
    /// - no stale key (an English edit is a new key: run l10n-sync.sh);
    /// - a key that is no interface text (`shouldTranslate: false`) has no
    ///   language but the source, and needs none;
    /// - every other key, per shipped language: translated (state, text), a
    ///   plural in the source is a plural here, with exactly the categories
    ///   the language's plural rules have, and every text carries the
    ///   source's format arguments (types and count; positions may reorder;
    ///   a plural form may leave its number out only where its category
    ///   covers one number).
    static func audit(_ json: [String: Any], name: String, shipped: [String]) -> [String] {
        var problems: [String] = []
        let source = json["sourceLanguage"] as? String ?? ""
        if source != "en" { problems.append("\(name): source language \(source.debugDescription), not en") }
        let version = json["version"] as? String ?? "none"
        if version != "1.0" {
            problems.append("\(name): version \(version), not 1.0 (what Xcode 16.4 on CI reads; an IDE edit may raise it)")
        }
        let strings = Self.strings(json)
        var keysByLanguage: [String: [String]] = [:]
        for (key, entry) in strings {
            for language in (entry["localizations"] as? [String: Any] ?? [:]).keys { keysByLanguage[language, default: []].append(key) }
        }
        for (language, keys) in keysByLanguage.sorted(by: { $0.key < $1.key }) where !shipped.contains(language) {
            let count = keys.count == 1 ? "1 key" : "\(keys.count) keys"
            problems.append("\(name): \(language) is in the catalog but does not ship (\(count), first \(keys.min()!.debugDescription))")
        }
        var rules: [String: PluralRules?] = [:]
        func rulesOf(_ language: String) -> PluralRules? {
            if let known = rules[language] { return known }
            let found = PluralRules(language)
            rules[language] = found
            return found
        }
        for (key, entry) in strings.sorted(by: { $0.key < $1.key }) {
            let label = "\(name): \(key.debugDescription)"
            if (entry["extractionState"] as? String) == "stale" {
                problems.append("\(label) is stale (no longer in the code: run l10n-sync.sh, translate the new text)")
            }
            let localizations = entry["localizations"] as? [String: Any] ?? [:]
            if (entry["shouldTranslate"] as? Bool) == false {
                for language in localizations.keys.sorted() where language != source {
                    problems.append("\(label) is no interface text (shouldTranslate false) but has \(language)")
                }
                continue
            }
            let sourceLocalization = localizations[source] as? [String: Any] ?? [:]
            let sourceArguments = Self.sourceArguments(key: key, entry: entry, sourceLocalization: sourceLocalization)
            let sourcePlurals = Self.pluralArguments(sourceLocalization, sourceArguments: sourceArguments)
            for language in shipped {
                let isSource = language == source
                guard let localization = localizations[language] as? [String: Any] else {
                    if !isSource { problems.append("\(label) not translated into \(language)") }
                    continue
                }
                guard let languageRules = rulesOf(language) else {
                    problems.append("\(label) [\(language)] the system has no plural rules for \(language)")
                    continue
                }
                var found: [String] = []
                if !isSource {
                    let varied = Self.pluralArguments(localization, sourceArguments: sourceArguments)
                    for position in sourcePlurals.subtracting(varied).sorted() {
                        found.append("argument \(position) varies by plural in the source, not here")
                    }
                }
                found += Self.problems(in: localization, isSource: isSource, sourceArguments: sourceArguments, rules: languageRules)
                problems += found.map { "\(label) [\(language)] \($0)" }
            }
        }
        return problems
    }

    /// One language's entry of a key: its text units, plural forms,
    /// device variants and substitutions.
    private static func problems(in localization: [String: Any], isSource: Bool,
                                 sourceArguments: [FormatArgument], rules: PluralRules) -> [String] {
        var found: [String] = []
        let substitutions = localization["substitutions"] as? [String: Any] ?? [:]
        func unitProblems(_ variant: Any?, _ path: String, mayDrop: FormatArgument?) -> [String] {
            guard let unit = (variant as? [String: Any])?["stringUnit"] as? [String: Any] else { return [path + "no text"] }
            var problems: [String] = []
            let state = unit["state"] as? String ?? "none"
            if !isSource, state != "translated" { problems.append(path + "state \(state)") }
            let value = unit["value"] as? String ?? ""
            if value.isEmpty { problems.append(path + "empty") }
            let parsed = FormatArgument.parse(value, substitutions: substitutions)
            for name in parsed.unknownSubstitutions { problems.append(path + "%#@\(name)@ names no substitution") }
            let got = parsed.arguments.sorted()
            var want = sourceArguments.sorted()
            if got != want, let mayDrop, let index = want.firstIndex(of: mayDrop) { want.remove(at: index) }
            if got != want && got != sourceArguments.sorted() {
                problems.append(path + "arguments \(got), the source has \(sourceArguments.sorted())")
            }
            return problems
        }
        func categoryProblems(_ plural: [String: Any], _ path: String) -> [String] {
            let got = Set(plural.keys)
            guard got != rules.categories else { return [] }
            return [path + "plural categories [\(got.sorted().joined(separator: ", "))], "
                    + "\(rules.language) needs [\(rules.categories.sorted().joined(separator: ", "))]"]
        }
        if localization["stringUnit"] != nil {
            found += unitProblems(localization, "", mayDrop: nil)
        }
        let variations = localization["variations"] as? [String: Any] ?? [:]
        if let plural = variations["plural"] as? [String: Any] {
            found += categoryProblems(plural, "")
            let varied = Self.variedArgument(sourceArguments)
            for (category, variant) in plural.sorted(by: { $0.key < $1.key }) {
                found += unitProblems(variant, "plural \(category): ",
                                      mayDrop: rules.singleNumber.contains(category) ? varied : nil)
            }
        }
        if let device = variations["device"] as? [String: Any] {
            for (kind, variant) in device.sorted(by: { $0.key < $1.key }) {
                found += problems(in: variant as? [String: Any] ?? [:], isSource: isSource,
                                  sourceArguments: sourceArguments, rules: rules).map { "device \(kind): \($0)" }
            }
        }
        for (name, value) in substitutions.sorted(by: { $0.key < $1.key }) {
            let substitution = value as? [String: Any] ?? [:]
            let path = "substitution \(name): "
            if substitution["argNum"] as? Int == nil || substitution["formatSpecifier"] as? String == nil {
                found.append(path + "no argNum / formatSpecifier")
            }
            guard let plural = (substitution["variations"] as? [String: Any])?["plural"] as? [String: Any] else {
                found.append(path + "no plural")
                continue
            }
            found += categoryProblems(plural, path)
            for (category, variant) in plural.sorted(by: { $0.key < $1.key }) {
                guard let unit = (variant as? [String: Any])?["stringUnit"] as? [String: Any] else {
                    found.append(path + "plural \(category): no text")
                    continue
                }
                let state = unit["state"] as? String ?? "none"
                if !isSource, state != "translated" { found.append(path + "plural \(category): state \(state)") }
                let parsed = FormatArgument.parse(unit["value"] as? String ?? "", inSubstitution: true)
                if !parsed.arguments.isEmpty || !parsed.unknownSubstitutions.isEmpty {
                    found.append(path + "plural \(category): a specifier other than %arg")
                }
                if parsed.argumentMarks > 1 || (parsed.argumentMarks == 0 && !rules.singleNumber.contains(category)) {
                    found.append(path + "plural \(category): %arg \(parsed.argumentMarks) times")
                }
            }
        }
        if localization["stringUnit"] == nil, localization["variations"] == nil { found.append("no text") }
        return found
    }

    /// The source's format arguments: the key's, unless the key is not its
    /// English text (extracted with a value: `L10n.tr(resource:)`), then the
    /// English value's.
    private static func sourceArguments(key: String, entry: [String: Any],
                                        sourceLocalization: [String: Any]) -> [FormatArgument] {
        guard (entry["extractionState"] as? String) == "extracted_with_value" else { return FormatArgument.parse(key).arguments }
        let substitutions = sourceLocalization["substitutions"] as? [String: Any] ?? [:]
        let unit = sourceLocalization["stringUnit"] as? [String: Any]
            ?? (((sourceLocalization["variations"] as? [String: Any])?["plural"] as? [String: Any])?["other"]
                as? [String: Any])?["stringUnit"] as? [String: Any]
        return FormatArgument.parse(unit?["value"] as? String ?? "", substitutions: substitutions).arguments
    }

    /// The argument a whole-text plural varies on: the first integer one.
    private static func variedArgument(_ arguments: [FormatArgument]) -> FormatArgument? {
        arguments.filter(\.isInteger).min()
    }

    /// The positions of the arguments an entry varies by plural on.
    private static func pluralArguments(_ localization: [String: Any], sourceArguments: [FormatArgument]) -> Set<Int> {
        var positions = Set<Int>()
        if (localization["variations"] as? [String: Any])?["plural"] != nil,
           let varied = variedArgument(sourceArguments) {
            positions.insert(varied.position)
        }
        for case let substitution as [String: Any] in (localization["substitutions"] as? [String: Any] ?? [:]).values
        where (substitution["variations"] as? [String: Any])?["plural"] != nil {
            if let position = substitution["argNum"] as? Int { positions.insert(position) }
        }
        return positions
    }

    // MARK: - Format arguments

    /// One argument of a format string: its position (explicit `%2$@` or
    /// counted) and its type (length and conversion: `lld`, `@`, `f`).
    struct FormatArgument: Hashable, Comparable, CustomStringConvertible {
        let position: Int
        let type: String

        var isInteger: Bool { type.last.map { "dDuUxXoOc".contains($0) } ?? false }
        var description: String { "\(position):\(type)" }
        static func < (lhs: Self, rhs: Self) -> Bool { (lhs.position, lhs.type) < (rhs.position, rhs.type) }

        struct Parsed {
            var arguments: [FormatArgument] = []
            var argumentMarks = 0
            var unknownSubstitutions: [String] = []
        }

        /// The arguments of `text`; `%%` is a percent sign, `%#@name@` a
        /// substitution (its `argNum` and `formatSpecifier`), `%arg` the
        /// argument inside a substitution's form.
        static func parse(_ text: String, substitutions: [String: Any] = [:], inSubstitution: Bool = false) -> Parsed {
            let ns = text as NSString
            var parsed = Parsed()
            var counted = 0
            var index = 0
            while index < ns.length {
                guard ns.character(at: index) == 0x25 else { index += 1; continue }   // %
                let rest = NSRange(location: index, length: ns.length - index)
                if index + 1 < ns.length, ns.character(at: index + 1) == 0x25 { index += 2; continue }
                if inSubstitution, ns.length - index >= 4, ns.substring(with: NSRange(location: index, length: 4)) == "%arg" {
                    parsed.argumentMarks += 1
                    index += 4
                    continue
                }
                if let match = substitutionToken.firstMatch(in: text, options: .anchored, range: rest) {
                    let name = ns.substring(with: match.range(at: 1))
                    counted += 1
                    if let substitution = substitutions[name] as? [String: Any] {
                        let specifier = (substitution["formatSpecifier"] as? String ?? "@").replacingOccurrences(of: "%", with: "")
                        parsed.arguments.append(FormatArgument(position: substitution["argNum"] as? Int ?? counted,
                                                               type: normalized(specifier)))
                    } else {
                        parsed.unknownSubstitutions.append(name)
                    }
                    index += match.range.length
                    continue
                }
                if let match = specifier.firstMatch(in: text, options: .anchored, range: rest) {
                    let explicit = match.range(at: 1).location == NSNotFound ? nil : Int(ns.substring(with: match.range(at: 1)))
                    if explicit == nil { counted += 1 }
                    let length = match.range(at: 2).location == NSNotFound ? "" : ns.substring(with: match.range(at: 2))
                    parsed.arguments.append(FormatArgument(position: explicit ?? counted,
                                                           type: normalized(length + ns.substring(with: match.range(at: 3)))))
                    index += match.range.length
                    continue
                }
                index += 1
            }
            return parsed
        }

        /// `q` is `ll`, `i` is `d`; everything else as written.
        private static func normalized(_ type: String) -> String {
            let long = type.replacingOccurrences(of: "q", with: "ll")
            return long.hasSuffix("i") ? String(long.dropLast()) + "d" : long
        }

        /// A format specifier: position, flags (no space flag: "100% and" is
        /// text, not `% a`), width, precision, length, conversion.
        static let specifier = try! NSRegularExpression(
            pattern: #"%(?:([1-9][0-9]*)\$)?[-+#0']*(?:[0-9]+|\*)?(?:\.(?:[0-9]+|\*))?(hh|h|ll|l|q|L|z|t|j)?([@dDiuUxXoOfFeEgGcCsSpaA])"#)
        private static let substitutionToken = try! NSRegularExpression(pattern: #"%#@([A-Za-z0-9_]+)@"#)
    }

    // MARK: - Plural rules

    /// A language's plural categories as the system's own plural rules
    /// report them: ICU's keywords (`uplrules_getKeywords` in libicucore,
    /// the CLDR data Foundation's plural lookups run on), which are the
    /// categories Xcode's catalog editor offers. Polish one / few / many /
    /// other ("other" covers fractions only; Apple's tables require it
    /// anyway), Chinese other, Arabic all six. Apple's tables also honour a
    /// "zero" form for 0 in any language; a catalog that wants one for a
    /// language whose rules lack it gets it added here first.
    /// `singleNumber`: the categories that cover exactly one integer of
    /// 0…1100 and the powers of ten up to 10⁹ (English and Polish "one";
    /// Arabic "zero", "one", "two"); only there may a form leave its number
    /// out ("Copied command"). French "one" covers 0 and 1, Russian "one" 21
    /// too: their forms keep the number.
    struct PluralRules {
        let language: String
        let categories: Set<String>
        let singleNumber: Set<String>

        init?(_ language: String) {
            guard let icu = ICU.functions else { return nil }
            var status: Int32 = 0
            let identifier = language.replacingOccurrences(of: "-", with: "_")
            guard let rules = identifier.withCString({ icu.open($0, &status) }), status <= 0 else { return nil }
            defer { icu.close(rules) }
            guard let keywords = icu.keywords(rules, &status), status <= 0 else { return nil }
            defer { icu.closeEnumeration(keywords) }
            var categories = Set<String>()
            var length: Int32 = 0
            while let keyword = icu.next(keywords, &length, &status), status <= 0 { categories.insert(String(cString: keyword)) }
            var samples = Array(0...1100)
            var power = 1000
            while power <= 1_000_000_000 {
                samples += [power, power + 1, 2 * power, 5 * power]
                power *= 10
            }
            var members: [String: Int] = [:]
            var buffer = [UInt16](repeating: 0, count: 32)
            let capacity = Int32(buffer.count)
            for number in samples {
                let written = icu.select(rules, Double(number), &buffer, capacity, &status)
                guard status <= 0, written > 0 else { return nil }
                members[String(decoding: buffer.prefix(Int(written)), as: UTF16.self), default: 0] += 1
            }
            guard !categories.isEmpty else { return nil }
            self.language = language
            self.categories = categories
            self.singleNumber = Set(members.filter { $0.value == 1 }.keys)
        }

        /// The ICU C functions, looked up once in the system's libicucore
        /// (exported, in the SDK's libicucore.tbd; looked up at run time so
        /// the test target links nothing new).
        private struct ICU {
            typealias Open = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<Int32>) -> OpaquePointer?
            typealias Keywords = @convention(c) (OpaquePointer, UnsafeMutablePointer<Int32>) -> OpaquePointer?
            typealias Next = @convention(c) (OpaquePointer, UnsafeMutablePointer<Int32>,
                                             UnsafeMutablePointer<Int32>) -> UnsafePointer<CChar>?
            typealias Select = @convention(c) (OpaquePointer, Double, UnsafeMutablePointer<UInt16>, Int32,
                                               UnsafeMutablePointer<Int32>) -> Int32
            typealias Close = @convention(c) (OpaquePointer) -> Void

            let open: Open
            let keywords: Keywords
            let next: Next
            let select: Select
            let closeEnumeration: Close
            let close: Close

            static let functions: ICU? = {
                guard let library = dlopen("/usr/lib/libicucore.dylib", RTLD_NOW) else { return nil }
                func symbol<T>(_ name: String, _: T.Type) -> T? {
                    dlsym(library, name).map { unsafeBitCast($0, to: T.self) }
                }
                guard let open = symbol("uplrules_open", Open.self),
                      let keywords = symbol("uplrules_getKeywords", Keywords.self),
                      let next = symbol("uenum_next", Next.self),
                      let select = symbol("uplrules_select", Select.self),
                      let closeEnumeration = symbol("uenum_close", Close.self),
                      let close = symbol("uplrules_close", Close.self) else { return nil }
                return ICU(open: open, keywords: keywords, next: next, select: select,
                           closeEnumeration: closeEnumeration, close: close)
            }()
        }
    }

    // MARK: - Swift literals (the DEBUG scan)

    /// The string literals of a Swift file as the compiler reads them, each
    /// as a skeleton (escapes resolved, every interpolation one placeholder
    /// `\u{1}`) with whether it sits in a `#if DEBUG` branch (`#else` of
    /// `#if !DEBUG` too). Line and block comments are skipped; multi-line
    /// literals are read whole and lose the indentation of their closing
    /// delimiter; raw literals (`#"…"#`) keep their backslashes and
    /// interpolate with `\#(…)`. Literals inside an interpolation are
    /// skipped (plain `String`s, never keys).
    struct SwiftLiterals {
        private let scalars: [Unicode.Scalar]
        private var index = 0
        /// Per open `#if`: its condition and whether the current branch is DEBUG-only.
        private var branches: [(condition: String, debug: Bool)] = []
        private var found: [Found] = []

        /// Per open bracket, innermost last: the name of the call it opens
        /// (`Text` for `Text(`), nil for a `(` without a name, `[` and `{`.
        private var brackets: [String?] = []
        /// The second branch of a literal ternary whose first branch was
        /// just read: where it starts and the call both branches belong to.
        private var ternaryElse: (start: Int, call: String)?

        /// One literal: its skeleton (every interpolation U+0001), whether
        /// only DEBUG code holds it, and the call it is the WHOLE argument
        /// of, the argument being the first unlabelled one (`tr` in
        /// `L10n.tr("…")`, `Text` in `Text("…")`) or a labelled one, named
        /// `call:label` (`ChromePill:title` in `ChromePill(theme: t, title:
        /// "…")`). A branch of a literal ternary that is the whole argument
        /// belongs to that call too (`help` for both texts of
        /// `.help(a ? "A" : "B")`). Nil beside an operator, in a later
        /// unlabelled argument, and in a ternary whose condition holds a
        /// literal (not read).
        typealias Found = (skeleton: String, debugOnly: Bool, call: String?)

        static func scan(_ text: String) -> [Found] {
            var scanner = SwiftLiterals(scalars: Array(text.unicodeScalars))
            scanner.run()
            return scanner.found
        }

        private init(scalars: [Unicode.Scalar]) { self.scalars = scalars }

        private func at(_ position: Int) -> Unicode.Scalar? { position < scalars.count ? scalars[position] : nil }

        private mutating func run() {
            var lineStart = true
            while let scalar = at(index) {
                if scalar == "\n" { lineStart = true; index += 1; continue }
                if scalar == " " || scalar == "\t" { index += 1; continue }
                if lineStart, scalar == "#", directive() { continue }
                lineStart = false
                if scalar == "/", at(index + 1) == "/" {
                    while let next = at(index), next != "\n" { index += 1 }
                    continue
                }
                if scalar == "/", at(index + 1) == "*" { index = endOfBlockComment(from: index); continue }
                if scalar == "\"" || scalar == "#", let read = literal(at: index) {
                    let call = call(around: index, end: read.end)
                    found.append((read.skeleton, branches.contains { $0.debug }, call))
                    index = read.end
                    continue
                }
                switch scalar {
                case "(": brackets.append(identifier(endingAt: index - 1))
                case "[", "{": brackets.append(nil)
                case ")", "]", "}": _ = brackets.popLast()
                default: break
                }
                index += 1
            }
        }

        /// `#if` / `#elseif` / `#else` / `#endif` at the start of a line:
        /// true (and past the line) when it is one.
        private mutating func directive() -> Bool {
            var cursor = index + 1
            var word = ""
            while let scalar = at(cursor), CharacterSet.letters.contains(scalar) { word.unicodeScalars.append(scalar); cursor += 1 }
            guard ["if", "elseif", "else", "endif"].contains(word) else { return false }
            var rest = ""
            while let scalar = at(cursor), scalar != "\n" { rest.unicodeScalars.append(scalar); cursor += 1 }
            if let comment = rest.range(of: "//") { rest = String(rest[..<comment.lowerBound]) }
            let condition = rest.trimmingCharacters(in: .whitespaces)
            switch word {
            case "if": branches.append((condition, condition == "DEBUG"))
            case "endif": _ = branches.popLast()
            case "elseif": if !branches.isEmpty { branches[branches.count - 1].debug = condition == "DEBUG" }
            default: if let open = branches.last { branches[branches.count - 1].debug = open.condition == "!DEBUG" }
            }
            index = cursor
            return true
        }

        /// The call the literal from `start` to `end` is the whole argument
        /// of, or a branch of the literal ternary that is (see `Found`).
        private mutating func call(around start: Int, end: Int) -> String? {
            if let pending = ternaryElse, pending.start == start {
                ternaryElse = nil
                return pending.call
            }
            let before = skipBack(from: start - 1)
            let after = skipForward(from: end)
            guard before >= 0 else { return nil }
            if at(after) == ")" || at(after) == "," {
                return argumentCall(headEndingAt: before)
            }
            // `cond ? "A" : "B"` as the whole argument: `?` with a space
            // before it (no optional chaining), then `: "B"` and the end.
            guard scalars[before] == "?", before > 0, isSpace(scalars[before - 1]), at(after) == ":" else { return nil }
            let elseStart = skipForward(from: after + 1)
            guard let elseBranch = literal(at: elseStart) else { return nil }
            let elseAfter = skipForward(from: elseBranch.end)
            guard at(elseAfter) == ")" || at(elseAfter) == "," else { return nil }
            var cursor = before - 1
            var depth = 0
            scan: while cursor >= 0 {
                switch scalars[cursor] {
                case "\"": return nil   // a literal in the condition: not read
                case ")", "]", "}": depth += 1
                case "(", "[", "{":
                    if depth == 0 { break scan }
                    depth -= 1
                case ",", ":": if depth == 0 { break scan }
                default: break
                }
                cursor -= 1
            }
            guard cursor >= 0, let call = argumentCall(headEndingAt: cursor) else { return nil }
            ternaryElse = (elseStart, call)
            return call
        }

        /// The call of an argument whose value starts after `position` (the
        /// last scalar before the value, spaces skipped): the call's name
        /// after its `(`, `name:label` after `label:`, nil after a `,` (a
        /// later unlabelled argument) or anything else.
        private func argumentCall(headEndingAt position: Int) -> String? {
            var cursor = skipBack(from: position)
            guard cursor >= 0 else { return nil }
            if scalars[cursor] == "(" { return identifier(endingAt: cursor - 1) }
            guard scalars[cursor] == ":" else { return nil }
            cursor = skipBack(from: cursor - 1)
            guard let label = identifier(endingAt: cursor) else { return nil }
            let open = skipBack(from: cursor - label.unicodeScalars.count)
            guard open >= 0 else { return nil }
            let name: String?
            switch scalars[open] {
            case "(": name = identifier(endingAt: open - 1)
            case ",": name = brackets.last ?? nil
            default: return nil
            }
            return name.map { "\($0):\(label)" }
        }

        /// The identifier whose last scalar is at `position` (none when that
        /// is no identifier scalar: a call's name touches its `(`).
        private func identifier(endingAt position: Int) -> String? {
            var cursor = position
            var name = ""
            while cursor >= 0, CharacterSet.alphanumerics.contains(scalars[cursor]) || scalars[cursor] == "_" {
                name.unicodeScalars.insert(scalars[cursor], at: name.unicodeScalars.startIndex)
                cursor -= 1
            }
            return name.isEmpty ? nil : name
        }

        private func isSpace(_ scalar: Unicode.Scalar?) -> Bool { scalar == " " || scalar == "\t" || scalar == "\n" }

        private func skipBack(from position: Int) -> Int {
            var cursor = position
            while cursor >= 0, isSpace(scalars[cursor]) { cursor -= 1 }
            return cursor
        }

        private func skipForward(from position: Int) -> Int {
            var cursor = position
            while isSpace(at(cursor)) { cursor += 1 }
            return cursor
        }

        private func endOfBlockComment(from start: Int) -> Int {
            var depth = 0
            var cursor = start
            while let scalar = at(cursor) {
                if scalar == "/", at(cursor + 1) == "*" { depth += 1; cursor += 2; continue }
                if scalar == "*", at(cursor + 1) == "/" {
                    depth -= 1
                    cursor += 2
                    if depth == 0 { return cursor }
                    continue
                }
                cursor += 1
            }
            return cursor
        }

        /// The literal that starts at `start` (`"`, `"""`, or `#`s before
        /// one): its skeleton and the position past it. Nil when the `#`
        /// starts no literal (`#available`, `#selector`).
        private func literal(at start: Int) -> (skeleton: String, end: Int)? {
            var cursor = start
            var hashes = 0
            while at(cursor) == "#" { hashes += 1; cursor += 1 }
            guard at(cursor) == "\"" else { return nil }
            guard at(cursor + 1) == "\"", at(cursor + 2) == "\"" else {
                return body(from: cursor + 1, hashes: hashes, indent: nil)
            }
            var first = cursor + 3   // the text starts on the line after `"""`
            while let scalar = at(first), scalar != "\n" { first += 1 }
            first += 1
            let unindented = body(from: first, hashes: hashes, indent: 0)
            var close = unindented.end - 3 - hashes
            var indent = 0
            while close > first, at(close - 1) == " " || at(close - 1) == "\t" { indent += 1; close -= 1 }
            return body(from: first, hashes: hashes, indent: indent)
        }

        private func closes(at position: Int, hashes: Int, multiLine: Bool) -> Bool {
            let quotes = multiLine ? 3 : 1
            for offset in 0..<quotes where at(position + offset) != "\"" { return false }
            for offset in 0..<hashes where at(position + quotes + offset) != "#" { return false }
            return true
        }

        /// A literal's text from `start` to its closing delimiter. `indent`:
        /// a multi-line literal's indentation, taken off every line (nil:
        /// a single-line literal, which a newline ends).
        private func body(from start: Int, hashes: Int, indent: Int?) -> (skeleton: String, end: Int) {
            var text = String.UnicodeScalarView()
            var cursor = start
            var lineStart = indent != nil
            while true {
                if lineStart, let indent {
                    var skipped = 0
                    while skipped < indent, at(cursor) == " " || at(cursor) == "\t" { cursor += 1; skipped += 1 }
                    lineStart = false
                }
                guard let scalar = at(cursor) else { break }
                if closes(at: cursor, hashes: hashes, multiLine: indent != nil) {
                    if indent != nil, text.last == "\n" { text.removeLast() }   // the last line break is no text
                    return (String(text), cursor + (indent != nil ? 3 : 1) + hashes)
                }
                if scalar == "\n" {
                    guard indent != nil else { break }
                    text.append("\n")
                    cursor += 1
                    lineStart = true
                    continue
                }
                var escapeHashes = 0
                while escapeHashes < hashes, at(cursor + 1 + escapeHashes) == "#" { escapeHashes += 1 }
                guard scalar == "\\", escapeHashes == hashes, let escaped = at(cursor + 1 + hashes) else {
                    text.append(scalar)
                    cursor += 1
                    continue
                }
                let after = cursor + 2 + hashes
                switch escaped {
                case "n": text.append("\n"); cursor = after
                case "t": text.append("\t"); cursor = after
                case "r": text.append("\r"); cursor = after
                case "0": text.append("\0"); cursor = after
                case "(": text.append("\u{1}"); cursor = endOfInterpolation(from: after)
                case "\n": cursor = after; lineStart = true   // a line continued
                case "u":
                    var hex = ""
                    var digit = after + 1   // past `{`
                    while let scalar = at(digit), scalar != "}" { hex.unicodeScalars.append(scalar); digit += 1 }
                    if let value = UInt32(hex, radix: 16), let decoded = Unicode.Scalar(value) { text.append(decoded) }
                    cursor = digit + 1
                default: text.append(escaped); cursor = after
                }
            }
            return (String(text), cursor)
        }

        private func endOfInterpolation(from start: Int) -> Int {
            var depth = 1
            var cursor = start
            while let scalar = at(cursor) {
                if scalar == "\"" || scalar == "#", let nested = literal(at: cursor) { cursor = nested.end; continue }
                if scalar == "(" { depth += 1 }
                if scalar == ")" {
                    depth -= 1
                    if depth == 0 { return cursor + 1 }
                }
                cursor += 1
            }
            return cursor
        }
    }

    /// A key as a skeleton: every format specifier one placeholder, `%%` a
    /// percent sign, comparable with `SwiftLiterals`' skeletons.
    static func keySkeleton(_ key: String) -> String {
        var text = key.replacingOccurrences(of: "%%", with: "\u{2}")
        text = FormatArgument.specifier.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                                 withTemplate: "\u{1}")
        return text.replacingOccurrences(of: "\u{2}", with: "%")
    }

    // MARK: - Helpers

    private static func catalogJSON(_ name: String) throws -> [String: Any] {
        let data = try Data(contentsOf: sourcesURL.appendingPathComponent("\(name).xcstrings"))
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], name)
    }

    private static func strings(_ json: [String: Any]) -> [String: [String: Any]] {
        json["strings"] as? [String: [String: Any]] ?? [:]
    }

    /// A small catalog with the review's keys: a plain one, two with an
    /// argument, the English plural, two that are no interface text, and two
    /// arguments that a translation may reorder.
    private static func fixture() -> [String: Any] {
        let strings: [String: Any] = [
            "Reload": [String: Any](),
            "Link: %@": [String: Any](),
            "Enlarge image: %@": [String: Any](),
            "Opened %@ in %@": [String: Any](),
            "Copied %lld commands": ["localizations": ["en": plural(["one": "Copied command", "other": "Copied %lld commands"])]],
            "H": ["shouldTranslate": false],
            "%lld/%lld": ["shouldTranslate": false,
                          "localizations": ["en": ["stringUnit": ["state": "new", "value": "%1$lld/%2$lld"]]]] as [String: Any],
        ]
        return ["sourceLanguage": "en", "version": "1.0", "strings": strings]
    }

    /// `json` translated into `language` as a translator would: every
    /// interface key, plurals with the language's own categories (each form
    /// from the English "other"), substitutions likewise (S1: "Copied %lld
    /// characters · %lld words" varies on both numbers), format arguments kept.
    private static func translated(_ json: [String: Any], into language: String) -> [String: Any] {
        var json = json
        var strings = Self.strings(json)
        let categories = PluralRules(language)?.categories ?? []
        for (key, entry) in strings where (entry["shouldTranslate"] as? Bool) != false {
            var localizations = entry["localizations"] as? [String: Any] ?? [:]
            let english = localizations["en"] as? [String: Any] ?? [:]
            if let substitutions = english["substitutions"] as? [String: [String: Any]],
               let format = (english["stringUnit"] as? [String: Any])?["value"] as? String {
                var translatedSubstitutions: [String: Any] = [:]
                for (name, substitution) in substitutions {
                    let forms = (substitution["variations"] as? [String: Any])?["plural"] as? [String: Any] ?? [:]
                    let other = ((forms["other"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String ?? "%arg"
                    var changed = substitution
                    changed["variations"] = ["plural": Dictionary(uniqueKeysWithValues: categories.map { ($0, unit("\(language) " + other)) })]
                    translatedSubstitutions[name] = changed
                }
                var localization = unit("\(language) " + format)
                localization["substitutions"] = translatedSubstitutions
                localizations[language] = localization
            } else if let plural = (english["variations"] as? [String: Any])?["plural"] as? [String: Any] {
                let other = ((plural["other"] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String ?? key
                localizations[language] = Self.plural(Dictionary(uniqueKeysWithValues: categories.map { ($0, "\(language) " + other) }))
            } else {
                // A site-named key's text is its English, not the key ("theme.fileProblem").
                let text = (english["stringUnit"] as? [String: Any])?["value"] as? String ?? key
                localizations[language] = unit("\(language) " + text)
            }
            var changed = entry
            changed["localizations"] = localizations
            strings[key] = changed
        }
        json["strings"] = strings
        return json
    }

    private static func addKey(_ json: inout [String: Any], _ key: String) {
        var strings = Self.strings(json)
        strings[key] = [:]
        json["strings"] = strings
    }

    private static func set(_ json: inout [String: Any], _ key: String, _ language: String, _ localization: [String: Any]) {
        var strings = Self.strings(json)
        var entry = strings[key] ?? [:]
        var localizations = entry["localizations"] as? [String: Any] ?? [:]
        localizations[language] = localization
        entry["localizations"] = localizations
        strings[key] = entry
        json["strings"] = strings
    }

    private static func unit(_ value: String) -> [String: Any] {
        ["stringUnit": ["state": "translated", "value": value]]
    }

    private static func plural(_ forms: [String: String]) -> [String: Any] {
        ["variations": ["plural": forms.mapValues { unit($0) }]]
    }

    /// An entry with two plural substitutions, "characters" (argument 1)
    /// and "words" (argument 2), as Xcode's catalog editor writes it.
    private static func twoPlurals(_ value: String, _ forms: [String: (String, String)]) -> [String: Any] {
        func substitution(_ position: Int, _ pick: ((String, String)) -> String) -> [String: Any] {
            ["argNum": position, "formatSpecifier": "lld", "variations": ["plural": forms.mapValues { unit(pick($0)) }]]
        }
        return ["stringUnit": ["state": "translated", "value": value],
                "substitutions": ["characters": substitution(1) { $0.0 }, "words": substitution(2) { $0.1 }]]
    }

    private static func withoutBidiControls(_ text: String) -> String {
        let controls: Set<UInt32> = [0x061C, 0x200E, 0x200F, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E,
                                     0x2066, 0x2067, 0x2068, 0x2069]
        return String(String.UnicodeScalarView(text.unicodeScalars.filter { !controls.contains($0.value) }))
    }

    /// The value of the decimal digits in `text`, in whatever script.
    private static func number(in text: String) -> Int? {
        let digits = text.compactMap { $0.isNumber ? $0.wholeNumberValue : nil }
        return digits.isEmpty ? nil : digits.reduce(0) { $0 * 10 + $1 }
    }
}
