import Foundation

// MARK: - Interface language lookups (1.18, #69)
//
// Every text the app itself shows the reader and builds IN CODE (an alert, a
// toast, a panel, a menu title a function returns, an accessibility string
// set from AppKit) is looked up here, and only here:
// `L10n.tr("Opened in \(app) at line \(String(line))")`. The English text is the key:
// the parameter is a `String.LocalizationValue`, so the literal at the call
// site is what the compiler extracts into `Localizable.xcstrings`, each
// interpolation becoming a format argument (`%@`, `%lld`; a plural varies on
// its `%lld`). A `String` parameter would hide the literal from extraction.
// A number that is a NAME (a line number, a version, a footnote's number)
// goes in as `String(n)`: an `Int` argument is formatted with the locale's
// grouping, and line 1234 would read "1,234".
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
// locale may wrap an argument that holds right-to-left letters in the
// Unicode isolates U+2068 … U+2069, whatever the language (macOS 27 does:
// the editor names "محرر النصوص" and "עורך" come back as
// "(\u{2068}…\u{2069})"; whether an older macOS does is the OS's choice, so
// the tests measure it instead of assuming it:
// `L10nTests.testAnArgumentInARightToLeftScriptComesBackAsTheOSFormatsIt`),
// right for display, wrong as a name on disk, a defaults value or a pasted
// text.
//
// One English text with two meanings ("Open" the verb and "Open" the state)
// needs two keys: `L10n.tr(resource: LocalizedStringResource("folder.open",
// defaultValue: "Open", bundle: .atURL(L10n.tablesBundle.bundleURL), comment: "…"))`. The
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
// is never translated. A fixed text a row shows is a `static let` looked up
// once per process; a row text with arguments is a `Template`, looked up
// once and filled per row. Debug builds count the lookups per thread
// (`lookupsOnThisThread`), and a test holds a document's parse, render and
// measure to a count that does not grow with the document.

enum L10n {
    /// The English text `value` in the reader's language (English in tests).
    ///
    /// `locale` lends its region's number format; the plural rule stays the
    /// tables' language's whatever is passed (see the file's header).
    static func tr(_ value: String.LocalizationValue, locale: Locale = L10n.locale) -> String {
        #if DEBUG
        countLookup()
        #endif
        return String(localized: value, bundle: tables.bundle, locale: lookupLocale(for: locale))
    }

    /// A lookup whose key is not its English text: the homonym form (one
    /// English text, two meanings, two keys) or a key with a comment for the
    /// translator. Made with `bundle: L10n.tablesBundle`, it reads the same
    /// tables, in the same locale, as `tr(_:)`; a resource of another bundle
    /// (`.main`, the default, is the xctest runner in tests) stops a Debug run.
    static func tr(resource: LocalizedStringResource) -> String {
        assert(readsTheTables(resource), "L10n.tr(resource:) needs bundle: L10n.tablesBundle")
        #if DEBUG
        countLookup()
        #endif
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

    /// What stands between two names of a list inside a sentence (editor
    /// names, theme field names, font names): a key of its own, never ", "
    /// typed into a translated sentence (Chinese writes "、"). The one place
    /// the key is read. The bundle as `.atURL`: the `Bundle` overload of this
    /// initializer is newer than some SDKs CI builds with.
    static var listSeparator: String {
        tr(resource: LocalizedStringResource(
            "list.separator", defaultValue: ", ", bundle: .atURL(tablesBundle.bundleURL),
            comment: "Between two names in a list inside a sentence (editor names, theme field names, font names)."))
    }

    /// A text with arguments that a document row shows (a footnote
    /// reference's spoken words, an image's placeholder): looked up ONCE,
    /// the first time it is needed, with `slot(0)`, `slot(1)` … standing for
    /// the arguments, then filled per row by plain substitution, so a row
    /// never costs a lookup. Kept as a `static let` at its site:
    /// `static let words = L10n.Template(L10n.tr("Footnote \(L10n.Template.slot(0))"))`,
    /// then `words(String(number))`. The arguments go in as they are, as the
    /// texts these sites built before 1.18 did: no isolate is added around
    /// one, and an isolate the lookup put around a slot is dropped, so the
    /// result is the same on every macOS.
    struct Template: Sendable {
        /// Argument `index`'s stand-in: a private-use character (U+E000 on),
        /// which no text of ours holds. A document's text only ever arrives
        /// as an argument, and arguments are never searched for slots.
        static func slot(_ index: Int) -> String {
            String(Character(Unicode.Scalar(firstSlot + UInt32(index))!))
        }
        private static let firstSlot: UInt32 = 0xE000
        private static let lastSlot: UInt32 = 0xE00F

        /// The looked-up text, its slots as they are.
        private let scalars: [Unicode.Scalar]

        init(_ lookedUp: String) {
            var kept: [Unicode.Scalar] = []
            let all = Array(lookedUp.unicodeScalars)
            for (index, scalar) in all.enumerated() {
                let isOpen = (0x2066...0x2068).contains(scalar.value)
                if isOpen, index + 1 < all.count, Self.isSlot(all[index + 1]) { continue }
                if scalar.value == 0x2069, index > 0, Self.isSlot(all[index - 1]) { continue }
                kept.append(scalar)
            }
            scalars = kept
        }

        /// The text with each slot replaced by its argument (one pass: an
        /// argument is never read again); a slot without an argument is
        /// left out.
        func callAsFunction(_ arguments: String...) -> String {
            var result = String.UnicodeScalarView()
            for scalar in scalars {
                guard Self.isSlot(scalar) else { result.append(scalar); continue }
                let index = Int(scalar.value - Self.firstSlot)
                if index < arguments.count { result.append(contentsOf: arguments[index].unicodeScalars) }
            }
            return String(result)
        }

        private static func isSlot(_ scalar: Unicode.Scalar) -> Bool {
            (firstSlot...lastSlot).contains(scalar.value)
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

    #if DEBUG
    /// Tests: how many lookups (`tr`, `tr(resource:)`) ran ON THE CALLING
    /// THREAD so far. Per thread: a test counts its own work only, whatever
    /// another thread looks up meanwhile.
    static var lookupsOnThisThread: Int {
        Thread.current.threadDictionary[lookupsKey] as? Int ?? 0
    }
    private static let lookupsKey = "QuickMD.L10n.lookups"
    private static func countLookup() {
        Thread.current.threadDictionary[lookupsKey] = lookupsOnThisThread + 1
    }
    #endif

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
