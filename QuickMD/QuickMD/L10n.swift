import Foundation

// MARK: - Interface language lookups (1.18, #69)
//
// Every text the app itself shows the reader and builds IN CODE (an alert, a
// toast, a panel, a menu title a function returns, an accessibility string
// set from AppKit) is looked up here, and only here:
// `L10n.tr("Opened in \(app) at line \(line)")`. The English text is the key:
// the parameter is a `String.LocalizationValue`, so the literal at the call
// site is what the compiler extracts into `Localizable.xcstrings`, each
// interpolation becoming a format argument (`%@`, `%lld`; a plural varies on
// its `%lld`). A `String` parameter would hide the literal from extraction.
// SwiftUI literals (`Text("…")`, `Button("…")`, `.help("…")`) are keys
// already and need nothing; a helper that only feeds SwiftUI takes a
// `LocalizedStringKey` instead of a `String` (`FontPickerView.header`).
//
// What NEVER goes through a lookup: text that is shown AND compared, stored
// or handed on. File names, settings values, identifiers and clipboard text
// are built without it, and only the sentence that SHOWS them is looked up.
// Two reasons. A translation changes the words: a copy named with
// `L10n.tr("\(base) copy")` would be a different file on a Polish Mac and
// would never match the name the English build wrote. And formatting with a
// locale wraps an argument that holds right-to-left letters in the Unicode
// isolates U+2068 … U+2069, whatever the language: the editor names
// "محرر النصوص" and "עורך" come back as "(\u{2068}…\u{2069})"
// (`L10nTests.testAnArgumentInARightToLeftScriptComesBackIsolated`), right
// for display, wrong as a name on disk, a defaults value or a pasted text.
//
// One English text with two meanings ("Open" the verb and "Open" the state)
// needs two keys: `L10n.tr(resource: LocalizedStringResource("folder.open",
// defaultValue: "Open", bundle: L10n.tablesBundle, comment: "…"))`. The
// compiler extracts key, English value and comment from that call site (the
// bundle need not be a literal); a wrapper of ours taking a key and a default
// would extract the default as a key of its own. A resource's bundle cannot
// be changed after it is made, so the call site names the tables' bundle.
//
// The seam: the tables come from the bundle that holds THIS code. In the app
// that is `Bundle.main`, read as the system reads it (the reader's language;
// `Locale.current` for plural rules and numbers). The test target compiles the
// app's sources itself (constraint 17), so under `xcodebuild test` this code
// lives in QuickMDTests.xctest and `Bundle.main` is the xctest runner, which
// has no tables (a plural would read "Copied 1 commands"). There the lookup
// reads the test bundle's own `en.lproj` (the target compiles the catalog
// too) with `Locale("en")`: one folder with one set of tables leaves the
// process's language nothing to choose, and the explicit locale fixes the
// plural rule and the number format. Every test sees English whatever
// language the Mac or the test process runs in (constraint 28), with no
// setUp and no state a test could change or leave behind; parallel test
// processes each decide the same.
//
// The locale formats the numbers AND picks the plural rule. So the language
// of the locale a lookup runs with is always the TABLES' language; a caller's
// `locale:` brings only its region and number settings (`lookupLocale(for:)`).
// Without that, a Chinese locale over English tables read "Copied 1 commands"
// and a French one "Copied command" for 0.
//
// Where it may be called: where the text is needed, when an alert, toast,
// panel, menu or accessibility string is built. Never per block or per row
// of a document (parsing, layout, measuring, drawing): a lookup reads a
// table Foundation caches, cheap but not free, and the document's own text
// is never translated.

enum L10n {
    /// The English text `value` in the reader's language (English in tests).
    ///
    /// `locale` lends its region's number format; the plural rule stays the
    /// tables' language's whatever is passed (see the file's header).
    static func tr(_ value: String.LocalizationValue, locale: Locale = L10n.locale) -> String {
        String(localized: value, bundle: tables.bundle, locale: lookupLocale(for: locale))
    }

    /// A lookup whose key is not its English text: the homonym form (one
    /// English text, two meanings, two keys) or a key with a comment for the
    /// translator. Made with `bundle: L10n.tablesBundle`, it reads the same
    /// tables, in the same locale, as `tr(_:)`; a resource of another bundle
    /// (`.main`, the default, is the xctest runner in tests) stops a Debug run.
    static func tr(resource: LocalizedStringResource) -> String {
        assert(readsTheTables(resource), "L10n.tr(resource:) needs bundle: L10n.tablesBundle")
        var resource = resource
        resource.locale = lookupLocale(for: locale)
        return String(localized: resource)
    }

    /// Whether `resource` was made for the tables `tr(_:)` reads.
    static func readsTheTables(_ resource: LocalizedStringResource) -> Bool {
        switch resource.bundle {
        case .atURL(let url): return url.standardizedFileURL == tables.bundle.bundleURL.standardizedFileURL
        case .main: return tables.bundle === Bundle.main
        case .forClass(let type): return Bundle(for: type) === tables.bundle
        @unknown default: return false
        }
    }

    /// The locale lookups format with: the reader's in the app, English in
    /// tests (see the file's header).
    static var locale: Locale {
        tables.pinsEnglish ? english : .current
    }

    /// The locale a lookup runs with for a caller's `locale`: the caller's
    /// own when it is already of the tables' language (in the app
    /// `Locale.current` is: it keeps the reader's own number settings), else
    /// the tables' language with the caller's region and explicit number
    /// keywords, so the plural rule is always the one the tables were
    /// written for.
    static func lookupLocale(for caller: Locale) -> Locale {
        let language = Locale.Language.Components(identifier: tables.language)
        guard caller.language.languageCode != language.languageCode else { return caller }
        var components = Locale.Components(locale: caller)
        components.languageComponents = Locale.Language.Components(
            languageCode: language.languageCode, script: language.script, region: caller.language.region)
        return Locale(components: components)
    }

    /// The bundle lookups read: `Bundle.main` in the app, the test bundle's
    /// `en.lproj` under `xcodebuild test`. For the tests that pin the seam.
    static var tablesBundle: Bundle { tables.bundle }

    /// The language of the tables lookups read: the localization the system
    /// resolved for the app ("en" while English is the only one), "en" in
    /// tests.
    static var tablesLanguage: String { tables.language }

    // MARK: - The seam

    /// A class compiled with this file, so `Bundle(for:)` names the bundle
    /// that holds the code: the app, or QuickMDTests.xctest.
    private final class CodeBundleToken {}

    private struct Tables {
        let bundle: Bundle
        let language: String
        let pinsEnglish: Bool
    }

    private static let english = Locale(identifier: "en")

    /// Decided once per process (a `static let` is initialised once,
    /// thread-safe), from where the code lives: nothing a test does changes it.
    private static let tables: Tables = {
        let code = Bundle(for: CodeBundleToken.self)
        guard code.bundleURL.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else {
            // "Base" holds no text of ours: it never names the language.
            let resolved = Bundle.main.preferredLocalizations.first { $0 != "Base" }
            return Tables(bundle: .main, language: resolved ?? Bundle.main.developmentLocalization ?? "en",
                          pinsEnglish: false)
        }
        // The test bundle. Without its en.lproj (the catalog left the test
        // target's resources) plain keys still read as their English key;
        // `L10nTests` fails on that, so it never goes unnoticed.
        let englishTables = code.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
        return Tables(bundle: englishTables ?? code, language: "en", pinsEnglish: true)
    }()
}
