import XCTest

/// Interface strings of the app shell and the views (1.18, #69, T2 part 1).
///
/// Every text these files build in code now comes from the String Catalog
/// (`L10n.tr`), and in English it reads, byte for byte, as 1.18's base built
/// it: the expected values below are what the base returned for the same
/// inputs, written out. Two documented differences only: an argument in a
/// right-to-left script comes back wrapped in Unicode isolates (display text,
/// `L10nTests.testAnArgumentInARightToLeftScriptComesBackIsolated`), checked
/// here by role; and the four three-dot texts became an ellipsis.
///
/// Constraint 28: the lookups read the test bundle's own English tables
/// (`L10n`), whatever language the Mac runs in; the catalog is read as JSON
/// from the source tree.
///
/// Four sites live in files this target does not compile (QuickMDApp.swift
/// holds `@main`; the views are not test sources): `Site` repeats each one's
/// call exactly (the same literal, so the same key, and arguments of the same
/// types). That each key comes from that site is what the sync's extraction
/// records; the catalog holding it, with no English of its own that differs
/// from the key, is pinned below. (English tables hold only what the key
/// cannot say: the plural forms. A plain key's English IS the key.)
final class InterfaceStringsTests: XCTestCase {

    private static let hebrew = "\u{05DE}\u{05E1}\u{05DE}\u{05DB}\u{05D9}\u{05DD}"        // "documents"
    private static let arabic = "\u{0645}\u{062D}\u{0631}\u{0631} \u{0627}\u{0644}\u{0646}\u{0635}\u{0648}\u{0635}"

    /// The calls of the sites the test target cannot compile, as written there.
    private enum Site {
        /// QuickMDApp.swift, `OpenFolderFlow.emptyFolderMessage(name:isTruncated:)`.
        static func emptyFolderMessage(name: String, isTruncated: Bool) -> String {
            let shown = LocalLinkSafety.displayName(name)
            return isTruncated ? L10n.tr("\u{201C}\(shown)\u{201D} is too large to list")
                               : L10n.tr("No Markdown files in \u{201C}\(shown)\u{201D}")
        }
        /// Views/RecentDocumentsSidebar.swift, `truncatedNote(fileCount:)`.
        static func truncatedNote(fileCount: Int) -> String { L10n.tr("Showing the first \(fileCount) files") }
        /// QuickMDApp.swift, `UpdateMenuButton.upToDateText(version:)` (GitHub build).
        static func upToDateText(version: String) -> String { L10n.tr("You're up to date (v\(version))") }
        /// TipJarManager.swift, `verificationFailed(_:)` (App Store build).
        static func verificationFailed(_ reason: String) -> String { L10n.tr("Verification failed: \(reason)") }
    }

    /// The keys of this task's composed and counted sites and of the texts
    /// SwiftUI looks up from these files: each is in the catalog, and its
    /// English, where the catalog writes one, is the key's own text (the
    /// positional `%1$@` the catalog writes for two arguments reads as the
    /// key's `%@`). The plural is in the built English table.
    func testTheCatalogKeepsTheKeysEnglish() throws {
        let strings = try Self.catalogStrings()
        let keys = [
            "\u{201C}%@\u{201D} is too large to list", "No Markdown files in \u{201C}%@\u{201D}",
            "Showing the first %lld files", "You're up to date (v%@)", "Verification failed: %@",
            "Opened in %@", "Opened in %@ at line %@", "%@: %@", "Import failed: %@", "%@ \u{201C}%@\u{201D}",
            "theme name \u{201C}%@\u{201D} collides with a built-in theme \u{2014} rename it",
            "invalid hex color (expected 6 or 8 hex digits) in: %@",
            "font not installed, using the system font instead: %@",
            "Update check failed \u{2014} try again later", "Section", "Expand section", "Collapse section",
            "Compact", "Comfortable", "Auto", "Small Tip", "Medium Tip", "Large Tip",
            "Reset zoom", "Reset zoom to %@ (\u{2318}0)", "Copy source", "Reload", "Reload from disk (\u{2318}R)",
            "Edit", "Side by Side",
            "Edit source (\u{2325}\u{2318}E) \u{00B7} Option-click to edit side by side (\u{2325}\u{21E7}\u{2318}E)",
            "Save", "Save (\u{2318}S)", "Editor Only", "Show the editor only (\u{2325}\u{21E7}\u{2318}E)",
            "Show the rendered document beside the editor (\u{2325}\u{21E7}\u{2318}E)", "Done",
            "Done editing (Esc)", "Tip Jar", "Support QuickMD", "Support",
            "Can\u{2019}t read this folder", "This folder is too large to list", "No Markdown files",
            "Body text", "Code", "System (San Francisco)", "System (SF Mono)",
            "The quick brown fox jumps over the lazy dog \u{2014} 0123456789",
            "OK", "Open", "Cancel", "Select", "Import", "Use This Editor", "Choose Your External Editor",
            "Find\u{2026}", "Search\u{2026}", "Loading\u{2026}", "Processing\u{2026}",
        ]
        for key in keys {
            guard let entry = strings[key] else { XCTFail("\"\(key)\" is not in the catalog"); continue }
            let english = (entry["localizations"] as? [String: Any])?["en"] as? [String: Any]
            var texts: [String] = []
            if let unit = english?["stringUnit"] as? [String: Any], let value = unit["value"] as? String {
                texts.append(value)
            }
            let forms = (english?["variations"] as? [String: Any])?["plural"] as? [String: [String: Any]] ?? [:]
            texts += forms.values.compactMap { ($0["stringUnit"] as? [String: Any])?["value"] as? String }
            for text in texts {
                let sequential = text.replacingOccurrences(of: "%1$@", with: "%@")
                    .replacingOccurrences(of: "%2$@", with: "%@")
                XCTAssertEqual(sequential, key, "the catalog's English of \"\(key)\" is not the key")
            }
        }
        Self.assertInTable("Showing the first %lld files")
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
            XCTAssertEqual(Site.emptyFolderMessage(name: item.name, isTruncated: true), item.large)
            XCTAssertEqual(Site.emptyFolderMessage(name: item.name, isTruncated: false), item.empty)
        }
        Self.assertIsolated(Site.emptyFolderMessage(name: Self.hebrew, isTruncated: true),
                            reads: "\u{201C}\(Self.hebrew)\u{201D} is too large to list")
        Self.assertIsolated(Site.emptyFolderMessage(name: Self.hebrew, isTruncated: false),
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
        Self.assertIsolated(ExternalEditorManager.toastText(for: .init(appName: Self.arabic, line: 7)),
                            reads: "Opened in \(Self.arabic) at line 7")
    }

    /// The editor list joins with the separator key, whose English is ", ".
    func testTheListSeparatorIsACommaAndASpaceInEnglish() {
        XCTAssertEqual(ExternalEditorManager.listSeparator, ", ")
        XCTAssertEqual(CustomThemeStore.listSeparator, ", ")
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
        Self.assertIsolated(CustomThemeStore.fileProblem("\(Self.hebrew).json", "x"), reads: "\(Self.hebrew).json: x")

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
        Self.assertIsolated(try XCTUnwrap(Self.theme(code: Self.arabic).fontWarning),
                            reads: "font not installed, using the system font instead: codeFontFamily \u{201C}\(Self.arabic)\u{201D}")
    }

    /// The sidebar note under a folder a limit cut short: ONE plural key; in
    /// English both forms read as the base did, number grouped as
    /// `formatted()` groups it in an English locale.
    func testTheTruncatedFolderNoteReadsAsBefore() {
        let expected: [(Int, String)] = [(0, "Showing the first 0 files"), (1, "Showing the first 1 files"),
                                         (2, "Showing the first 2 files"), (5, "Showing the first 5 files"),
                                         (1234, "Showing the first 1,234 files"),
                                         (2000, "Showing the first 2,000 files")]
        for (count, text) in expected {
            XCTAssertEqual(Site.truncatedNote(fileCount: count), text)
        }
    }

    /// The Tip Jar's verification failure and the update checker's status
    /// (the version goes in as text: never grouped).
    func testTipJarAndUpdateStatusesReadAsBefore() {
        XCTAssertEqual(Site.verificationFailed("The transaction could not be verified."),
                       "Verification failed: The transaction could not be verified.")
        XCTAssertEqual(Site.verificationFailed(""), "Verification failed: ")
        XCTAssertEqual(Site.upToDateText(version: "1.18"), "You're up to date (v1.18)")
        XCTAssertEqual(Site.upToDateText(version: "1.18.1"), "You're up to date (v1.18.1)")
        XCTAssertEqual(Site.upToDateText(version: "1234"), "You're up to date (v1234)")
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

    /// The four three-dot texts are the system's ellipsis now (the lead's
    /// decision): the new keys are in the catalog, the old ones gone.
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
    /// plural (without that the audit would have nothing to hold it to).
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
        XCTAssertEqual(L10nTests.audit(catalog(entry), name: "L", shipped: ["en", "pl"]), [])

        localizations["pl"] = unit("Pokazano pierwsze %lld plik\u{00F3}w")
        entry["localizations"] = localizations
        XCTAssertEqual(L10nTests.audit(catalog(entry), name: "L", shipped: ["en", "pl"]),
                       ["L: \"\(key)\" [pl] argument 1 varies by plural in the source, not here"])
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

    /// An argument in a right-to-left script: an isolate opens and closes,
    /// and without the isolates the text is the base's.
    private static func assertIsolated(_ got: String, reads expected: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        let scalars = got.unicodeScalars.map { String(format: "%04X", $0.value) }.joined(separator: " ")
        XCTAssertTrue(got.unicodeScalars.contains { (0x2066...0x2068).contains($0.value) }, "no isolate opens: \(scalars)",
                      file: file, line: line)
        XCTAssertTrue(got.unicodeScalars.contains { $0.value == 0x2069 }, "no isolate closes: \(scalars)",
                      file: file, line: line)
        let plain = String(String.UnicodeScalarView(got.unicodeScalars.filter { !(0x2066...0x2069).contains($0.value) }))
        XCTAssertEqual(plain, expected, scalars, file: file, line: line)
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
