import XCTest

/// Interface languages (1.18, #69): the lookup seam (`L10n`), the worked
/// example of each call shape, and the two String Catalogs.
///
/// Constraint 28: nothing here depends on the Mac's or the process's language
/// (this Mac runs in Polish, CI in English). The seam reads the test bundle's
/// own `en.lproj` with `Locale("en")`; the catalogs are read as JSON from the
/// source tree, never through a lookup.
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

    // MARK: - The worked examples (one of each call shape, for T2)

    /// A plural through the wrapper keeps the number format of the locale it
    /// is given, as the `NumberFormatter` it replaced did, byte for byte.
    func testThePluralGroupsTheNumberAsTheFormatterDid() {
        for identifier in ["en_US", "en_GB", "de_DE", "fr_FR", "pl_PL", "en_IN"] {
            let locale = Locale(identifier: identifier)
            let formatter = NumberFormatter()
            formatter.numberStyle = .decimal
            formatter.locale = locale
            for count in [2, 999, 1000, 1234, 12345, 1_234_567] {
                let number = formatter.string(from: NSNumber(value: count)) ?? ""
                XCTAssertEqual(CopiedCode.toast(commands: count, locale: locale), "Copied \(number) commands",
                               "\(identifier) \(count)")
            }
            XCTAssertEqual(CopiedCode.toast(commands: 1, locale: locale), "Copied command", identifier)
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

    // MARK: - The catalogs

    /// The languages that SHIP. Each one must be complete in both catalogs:
    /// a language ships only complete, else the system switches its own menus
    /// and panels while ours stay half English. English is the source (its
    /// text is the key). T4 / T5 add "pl" / "zh-Hans" here when the language
    /// is translated and reviewed, never before.
    static let shippedLanguages = ["en"]

    /// The plural categories a language's integers use (CLDR). A shipped
    /// language must be listed here, so its plurals are checked in full.
    static let pluralCategories: [String: Set<String>] = [
        "en": ["one", "other"],
        "pl": ["one", "few", "many", "other"],
        "zh-Hans": ["other"],
    ]

    static let sourcesURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("QuickMD")

    /// Both catalogs, per shipped language: every key without a translation
    /// and every stale key (in the catalog, no longer in the code: an English
    /// edit is a new key). With only English shipped it passes and says how
    /// many keys there are.
    func testTheCatalogsAreCompleteForEveryShippedLanguage() throws {
        for language in Self.shippedLanguages {
            XCTAssertNotNil(Self.pluralCategories[language], "\(language): add its plural categories")
        }
        var counts: [String] = []
        for name in ["Localizable", "InfoPlist"] {
            let catalog = try Self.catalog(name)
            XCTAssertEqual(catalog.sourceLanguage, "en", name)
            counts.append("\(name).xcstrings \(catalog.strings.count) keys")
            let stale = catalog.strings.filter { ($0.value["extractionState"] as? String) == "stale" }.keys.sorted()
            XCTAssertEqual(stale, [], "\(name): stale keys (run l10n-sync.sh, then translate the new text)")
            for language in Self.shippedLanguages {
                var missing: [String] = []
                for (key, entry) in catalog.strings where (entry["shouldTranslate"] as? Bool) != false {
                    let localizations = entry["localizations"] as? [String: Any] ?? [:]
                    guard let localization = localizations[language] as? [String: Any] else {
                        if language != catalog.sourceLanguage { missing.append(key) }
                        continue
                    }
                    missing += Self.problems(in: localization, language: language,
                                             isSource: language == catalog.sourceLanguage).map { "\(key) (\($0))" }
                }
                XCTAssertEqual(missing.sorted(), [], "\(name): not translated into \(language)")
            }
        }
        print("L10nTests: \(counts.joined(separator: ", ")); shipped: \(Self.shippedLanguages.joined(separator: ", "))")
    }

    /// No key comes from code compiled only in Debug: a Debug build extracts
    /// it, Release ships without it. A catalog key whose only occurrence in
    /// the app's sources is inside `#if DEBUG` fails here (the sync tool
    /// syncs from Release builds; this catches a Debug build's sync, e.g. in
    /// Xcode).
    func testNoKeyComesFromDebugOnlyCode() throws {
        var debugOnly = Set<String>()
        var shipped = Set<String>()
        let files = FileManager.default.enumerator(at: Self.sourcesURL, includingPropertiesForKeys: nil)
        var scanned = 0
        while let url = files?.nextObject() as? URL {
            guard url.pathExtension == "swift" else { continue }
            scanned += 1
            let text = try String(contentsOf: url, encoding: .utf8)
            var branches: [Bool] = []   // per open #if: is this branch `#if DEBUG`?
            for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
                let trimmed = line.drop(while: { $0 == " " || $0 == "\t" })
                if trimmed.hasPrefix("#if") {
                    branches.append(trimmed.dropFirst(3).trimmingCharacters(in: .whitespaces) == "DEBUG")
                } else if trimmed.hasPrefix("#else") || trimmed.hasPrefix("#elseif") {
                    if !branches.isEmpty { branches[branches.count - 1] = false }
                } else if trimmed.hasPrefix("#endif") {
                    _ = branches.popLast()
                } else {
                    let literals = Self.literalSkeletons(in: line)
                    if branches.contains(true) { debugOnly.formUnion(literals) } else { shipped.formUnion(literals) }
                }
            }
        }
        XCTAssertGreaterThan(scanned, 100, "the app's sources were found at \(Self.sourcesURL.path)")
        XCTAssertFalse(debugOnly.isEmpty, "the scan saw the DEBUG-only code")
        let keys = try Self.catalog("Localizable").strings.keys
        let fromDebug = keys.filter {
            let skeleton = Self.keySkeleton($0)
            return debugOnly.contains(skeleton) && !shipped.contains(skeleton)
        }
        XCTAssertEqual(fromDebug.sorted(), [], "keys found only in #if DEBUG code")
    }

    // MARK: - Helpers

    private struct Catalog {
        let sourceLanguage: String
        let strings: [String: [String: Any]]
    }

    private static func catalog(_ name: String) throws -> Catalog {
        let data = try Data(contentsOf: sourcesURL.appendingPathComponent("\(name).xcstrings"))
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any], name)
        return Catalog(sourceLanguage: json["sourceLanguage"] as? String ?? "",
                       strings: json["strings"] as? [String: [String: Any]] ?? [:])
    }

    /// What is missing in one language's entry: an untranslated string unit,
    /// a plural category the language needs, an untranslated substitution.
    /// The source language's text is what the code says, so its state is not
    /// asked (the sync writes "new" for a source value it generated itself,
    /// `%1$lld/%2$lld`); its plurals must still be complete.
    private static func problems(in entry: [String: Any], language: String, isSource: Bool) -> [String] {
        var found: [String] = []
        if let unit = entry["stringUnit"] as? [String: Any] {
            let state = unit["state"] as? String ?? "none"
            if !isSource, state != "translated" { found.append("state \(state)") }
            if (unit["value"] as? String ?? "").isEmpty { found.append("empty") }
        }
        func nested(_ name: String, _ value: Any) -> [String] {
            problems(in: value as? [String: Any] ?? [:], language: language, isSource: isSource).map { "\(name): \($0)" }
        }
        if let variations = entry["variations"] as? [String: Any] {
            if let plural = variations["plural"] as? [String: Any] {
                let needed = pluralCategories[language] ?? ["other"]
                for category in needed.subtracting(plural.keys).sorted() { found.append("no plural \(category)") }
                for (category, variant) in plural { found += nested(category, variant) }
            }
            if let device = variations["device"] as? [String: Any] {
                for (kind, variant) in device { found += nested(kind, variant) }
            }
        }
        if let substitutions = entry["substitutions"] as? [String: Any] {
            for (name, substitution) in substitutions { found += nested(name, substitution) }
        }
        if entry["stringUnit"] == nil, entry["variations"] == nil { found.append("no text") }
        return found
    }

    /// A key as a skeleton: every format specifier one placeholder, `%%` a
    /// percent sign — comparable with `literalSkeletons(in:)`.
    static func keySkeleton(_ key: String) -> String {
        let specifier = try! NSRegularExpression(pattern: #"%(?:\d+\$)?(?:ll|l|h|hh|q|z|t|j)?[@dDuUxXoOfeEgGcCsSpaAi]"#)
        var text = key.replacingOccurrences(of: "%%", with: "\u{2}")
        text = specifier.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text),
                                                  withTemplate: "\u{1}")
        return text.replacingOccurrences(of: "\u{2}", with: "%")
    }

    /// The string literals on one line of Swift, each as a skeleton: escapes
    /// resolved, every interpolation `\(…)` one placeholder. Literals nested
    /// inside an interpolation are skipped (they are plain `String`s, never
    /// keys); a multi-line or raw literal ends the scan of the line.
    static func literalSkeletons(in line: Substring) -> [String] {
        let scalars = Array(line.unicodeScalars)
        var found: [String] = []
        var index = 0
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "/", index + 1 < scalars.count, scalars[index + 1] == "/" { break }
            if scalar == "\"" {
                if index + 2 < scalars.count, scalars[index + 1] == "\"", scalars[index + 2] == "\"" { break }
                if index > 0, scalars[index - 1] == "#" { break }
                let (literal, next) = readLiteral(scalars, from: index + 1)
                found.append(literal)
                index = next
                continue
            }
            index += 1
        }
        return found
    }

    private static func readLiteral(_ scalars: [Unicode.Scalar], from start: Int) -> (String, Int) {
        var text = String.UnicodeScalarView()
        var index = start
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\"" { return (String(text), index + 1) }
            guard scalar == "\\", index + 1 < scalars.count else {
                text.append(scalar)
                index += 1
                continue
            }
            let escaped = scalars[index + 1]
            switch escaped {
            case "n": text.append("\n"); index += 2
            case "t": text.append("\t"); index += 2
            case "r": text.append("\r"); index += 2
            case "0": text.append("\0"); index += 2
            case "(":
                text.append("\u{1}")
                index = skipInterpolation(scalars, from: index + 2)
            case "u":
                var hex = ""
                var cursor = index + 3   // past `\u{`
                while cursor < scalars.count, scalars[cursor] != "}" {
                    hex.unicodeScalars.append(scalars[cursor])
                    cursor += 1
                }
                if let value = UInt32(hex, radix: 16), let decoded = Unicode.Scalar(value) { text.append(decoded) }
                index = cursor + 1
            default:
                text.append(escaped)
                index += 2
            }
        }
        return (String(text), index)
    }

    private static func skipInterpolation(_ scalars: [Unicode.Scalar], from start: Int) -> Int {
        var depth = 1
        var index = start
        while index < scalars.count {
            switch scalars[index] {
            case "\"":
                index = readLiteral(scalars, from: index + 1).1
                continue
            case "(":
                depth += 1
            case ")":
                depth -= 1
                if depth == 0 { return index + 1 }
            default:
                break
            }
            index += 1
        }
        return index
    }
}
