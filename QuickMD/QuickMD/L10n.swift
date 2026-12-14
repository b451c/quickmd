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
// Where it may be called: where the text is needed, when an alert, toast,
// panel, menu or accessibility string is built. Never per block or per row
// of a document (parsing, layout, measuring, drawing): a lookup reads a
// table Foundation caches, cheap but not free, and the document's own text
// is never translated.

enum L10n {
    /// The English text `value` in the reader's language (English in tests).
    ///
    /// `locale` formats the numbers AND picks the plural rule, so it must be
    /// of the tables' language: leave it out, or pass on a `locale:`
    /// parameter that defaults to `L10n.locale` (kept where a test pins the
    /// number grouping, `CopiedCode.toast`).
    static func tr(_ value: String.LocalizationValue, locale: Locale = L10n.locale) -> String {
        String(localized: value, bundle: tables.bundle, locale: locale)
    }

    /// The locale lookups format with: the reader's in the app, English in
    /// tests (see the file's header).
    static var locale: Locale {
        tables.pinsEnglish ? english : .current
    }

    /// The bundle lookups read: `Bundle.main` in the app, the test bundle's
    /// `en.lproj` under `xcodebuild test`. For the tests that pin the seam.
    static var tablesBundle: Bundle { tables.bundle }

    // MARK: - The seam

    /// A class compiled with this file, so `Bundle(for:)` names the bundle
    /// that holds the code: the app, or QuickMDTests.xctest.
    private final class CodeBundleToken {}

    private struct Tables {
        let bundle: Bundle
        let pinsEnglish: Bool
    }

    private static let english = Locale(identifier: "en")

    /// Decided once per process (a `static let` is initialised once,
    /// thread-safe), from where the code lives: nothing a test does changes it.
    private static let tables: Tables = {
        let code = Bundle(for: CodeBundleToken.self)
        guard code.bundleURL.standardizedFileURL != Bundle.main.bundleURL.standardizedFileURL else {
            return Tables(bundle: .main, pinsEnglish: false)
        }
        // The test bundle. Without its en.lproj (the catalog left the test
        // target's resources) plain keys still read as their English key;
        // `L10nTests` fails on that, so it never goes unnoticed.
        let englishTables = code.path(forResource: "en", ofType: "lproj").flatMap(Bundle.init(path:))
        return Tables(bundle: englishTables ?? code, pinsEnglish: true)
    }()
}
