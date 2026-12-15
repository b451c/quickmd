import SwiftUI
import os

// MARK: - Custom Theme Store

/// Loads user-defined themes from `~/Library/Application Support/QuickMD/Themes/*.json`
/// and exposes them to the picker. Watches the folder for changes (live reload).
///
/// Thread safety: `themes` is read from any thread (e.g. background parsers calling
/// `MarkdownTheme.theme(named:)`). Writes happen only on the main queue (the file
/// watcher uses `.main`). An NSLock guards the array.
final class CustomThemeStore: ObservableObject {
    static let shared = CustomThemeStore()

    private let lock = NSLock()
    private var _themes: [MarkdownTheme] = []
    private var _lastError: String?

    /// Snapshot of currently loaded custom themes. Safe to read from any thread.
    var themes: [MarkdownTheme] {
        lock.lock(); defer { lock.unlock() }
        return _themes
    }

    var lastError: String? {
        lock.lock(); defer { lock.unlock() }
        return _lastError
    }

    private let logger = Logger(subsystem: "pl.falami.studio.QuickMD", category: "CustomThemeStore")
    private var folderSource: DispatchSourceFileSystemObject?
    private var folderDescriptor: Int32 = -1

    private init() {
        ensureThemesFolderExists()
        reload()
        startWatching()
    }

    deinit {
        folderSource?.cancel()
        if folderDescriptor >= 0 {
            close(folderDescriptor)
        }
    }

    // MARK: - Public API

    func theme(named name: String) -> MarkdownTheme? {
        lock.lock(); defer { lock.unlock() }
        return _themes.first(where: { $0.name == name })
    }

    /// URL of the themes folder (created if missing).
    var themesFolderURL: URL {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return support.appendingPathComponent("QuickMD/Themes", isDirectory: true)
    }

    /// Re-read all `*.json` files from the themes folder. Safe to call repeatedly.
    /// Notifies SwiftUI subscribers from the main queue.
    func reload() {
        let folder = themesFolderURL
        var loaded: [MarkdownTheme] = []
        var errors: [String] = []

        if let entries = try? FileManager.default.contentsOfDirectory(
            at: folder,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) {
            let decoder = JSONDecoder()
            for url in entries.sorted(by: { $0.lastPathComponent < $1.lastPathComponent })
                where url.pathExtension.lowercased() == "json" {
                do {
                    let data = try Data(contentsOf: url)
                    let dto = try decoder.decode(CustomThemeDTO.self, from: data)
                    if let problem = dto.validationError {
                        errors.append(Self.fileProblem(url.lastPathComponent, problem))
                        logger.warning("Rejected theme \(url.lastPathComponent, privacy: .public): \(problem, privacy: .public)")
                    } else {
                        // Font warnings don't reject the theme — it loads with
                        // the system font in place of the missing family.
                        if let warning = dto.fontWarning {
                            errors.append(Self.fileProblem(url.lastPathComponent, warning))
                            logger.warning("Theme \(url.lastPathComponent, privacy: .public): \(warning, privacy: .public)")
                        }
                        loaded.append(dto.toTheme())
                    }
                } catch {
                    let name = url.lastPathComponent
                    errors.append(Self.fileProblem(name, error.localizedDescription))
                    logger.warning("Failed to load theme \(name, privacy: .public): \(error.localizedDescription, privacy: .public)")
                }
            }
        }

        let errorString = errors.isEmpty ? nil : errors.joined(separator: "\n")

        let publish = {
            self.lock.lock()
            self._themes = loaded
            self._lastError = errorString
            self.lock.unlock()
            self.objectWillChange.send()
        }
        if Thread.isMainThread {
            publish()
        } else {
            DispatchQueue.main.async(execute: publish)
        }
    }

    /// Copies the given JSON file into the themes folder and reloads.
    /// Returns true on success.
    @discardableResult
    func importTheme(from sourceURL: URL) -> Bool {
        let folder = themesFolderURL
        let destination = folder.appendingPathComponent(sourceURL.lastPathComponent)

        do {
            let data = try Data(contentsOf: sourceURL)
            let dto = try JSONDecoder().decode(CustomThemeDTO.self, from: data)
            if let problem = dto.validationError {
                let message = Self.importFailed(problem)
                DispatchQueue.main.async {
                    self.lock.lock()
                    self._lastError = message
                    self.lock.unlock()
                    self.objectWillChange.send()
                }
                logger.error("Theme import rejected: \(problem, privacy: .public)")
                return false
            }

            if FileManager.default.fileExists(atPath: destination.path) {
                try FileManager.default.removeItem(at: destination)
            }
            try FileManager.default.copyItem(at: sourceURL, to: destination)
            reload()
            return true
        } catch {
            let message = Self.importFailed(error.localizedDescription)
            DispatchQueue.main.async {
                self.lock.lock()
                self._lastError = message
                self.lock.unlock()
                self.objectWillChange.send()
            }
            logger.error("Theme import failed: \(error.localizedDescription, privacy: .public)")
            return false
        }
    }

    // MARK: - Messages (Settings ▸ Themes shows them under the list)

    /// One line per theme file: its name, then what is wrong with it. A key
    /// of its own, not ": " typed between them (Chinese writes "："); named
    /// for this site (a key of placeholders only would be joined by any
    /// other site that writes the same shape).
    static func fileProblem(_ fileName: String, _ problem: String) -> String {
        L10n.tr(resource: LocalizedStringResource(
            "theme.fileProblem", defaultValue: "\(fileName): \(problem)",
            bundle: .atURL(L10n.tablesBundle.bundleURL),
            comment: "Settings ▸ Themes, one line per faulty theme file under the theme list: the first %@ is the file's name, the second what is wrong with it (our sentence or the system's)."))
    }

    /// An import that was refused; `reason` is ours or the system's text.
    static func importFailed(_ reason: String) -> String {
        L10n.tr("Import failed: \(reason)")
    }

    // MARK: - Private

    private func ensureThemesFolderExists() {
        let folder = themesFolderURL
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    private func startWatching() {
        let folder = themesFolderURL
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        folderDescriptor = descriptor

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .delete, .rename],
            queue: .main
        )
        source.setEventHandler { [weak self] in
            self?.reload()
        }
        source.setCancelHandler { [weak self] in
            if let fd = self?.folderDescriptor, fd >= 0 {
                close(fd)
                self?.folderDescriptor = -1
            }
        }
        source.resume()
        folderSource = source
    }
}

// MARK: - JSON DTO

/// Disk format for a custom theme. All colors are hex strings (6 or 8 chars, optional `#`).
/// `bodyFontFamily` / `codeFontFamily` are optional font families (issue #18);
/// absent = system fonts / the user's Settings choice.
/// Internal (not private) so unit tests can exercise decoding + validation.
struct CustomThemeDTO: Decodable {
    let name: String
    let isDark: Bool
    let bodyFontFamily: String?
    let codeFontFamily: String?
    let textColor: String
    let secondaryTextColor: String
    let linkColor: String
    let blockquoteColor: String
    let backgroundColor: String
    let codeBackgroundColor: String
    let headerBackgroundColor: String
    let borderColor: String
    let keywordColor: String
    let stringColor: String
    let commentColor: String
    let numberColor: String
    let typeColor: String
    let checkboxColor: String

    /// Field-level validation beyond JSON decoding. Without it, a typo'd hex
    /// value silently became black via `Color(hex:)` (often black-on-black),
    /// and a name colliding with a built-in theme was silently unselectable
    /// (built-ins win in `MarkdownTheme.theme(named:)`).
    var validationError: String? {
        if name == ThemeName.auto || ThemeName.allBuiltIn.contains(name) {
            return L10n.tr("theme name \u{201C}\(name)\u{201D} collides with a built-in theme — rename it")
        }
        let colors: [(field: String, value: String)] = [
            ("textColor", textColor), ("secondaryTextColor", secondaryTextColor),
            ("linkColor", linkColor), ("blockquoteColor", blockquoteColor),
            ("backgroundColor", backgroundColor), ("codeBackgroundColor", codeBackgroundColor),
            ("headerBackgroundColor", headerBackgroundColor), ("borderColor", borderColor),
            ("keywordColor", keywordColor), ("stringColor", stringColor),
            ("commentColor", commentColor), ("numberColor", numberColor),
            ("typeColor", typeColor), ("checkboxColor", checkboxColor),
        ]
        let bad = colors.filter { !Self.isValidHexColor($0.value) }.map(\.field)
        guard bad.isEmpty else {
            // The field names are the JSON's own: never translated.
            let fields = bad.joined(separator: L10n.listSeparator)
            return L10n.tr("invalid hex color (expected 6 or 8 hex digits) in: \(fields)")
        }
        return nil
    }

    /// Non-fatal: names a font family that isn't installed on this Mac. The
    /// theme still loads (that family renders with the system font), but the
    /// picker shows the message so a typo doesn't go unnoticed.
    var fontWarning: String? {
        let missing = [("bodyFontFamily", bodyFontFamily), ("codeFontFamily", codeFontFamily)]
            .compactMap { field, value -> String? in
                guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty, !DocumentFonts.isInstalled(value) else { return nil }
                // The field's JSON name, then the family it names in the
                // language's own quotation marks; named for this site.
                return L10n.tr(resource: LocalizedStringResource(
                    "theme.missingFont", defaultValue: "\(field) \u{201C}\(value)\u{201D}",
                    bundle: .atURL(L10n.tablesBundle.bundleURL),
                    comment: "Settings ▸ Themes, one item of a theme file's list of missing fonts: the first %@ is the theme's JSON field (bodyFontFamily or codeFontFamily, keep it), the second the font family it names; put your language's quotation marks around it."))
            }
        guard !missing.isEmpty else { return nil }
        let fonts = missing.joined(separator: L10n.listSeparator)
        return L10n.tr("font not installed, using the system font instead: \(fonts)")
    }

    /// Same trimming rules as `Color(hex:)`: optional `#`, surrounding whitespace.
    static func isValidHexColor(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: CharacterSet(charactersIn: "#").union(.whitespaces))
        guard trimmed.count == 6 || trimmed.count == 8 else { return false }
        return trimmed.allSatisfy(\.isHexDigit)
    }

    /// The theme as written, every text role readable on the grounds it is
    /// drawn on (`ReadableRoles.readable`): once per load, so what
    /// `MarkdownTheme.theme(named:)`, the views, export and the picker's
    /// swatches get is the resolved theme, never resolved again per draw.
    func toTheme() -> MarkdownTheme {
        ReadableRoles.readable(MarkdownTheme(
            name: name,
            isDark: isDark,
            textColor: Color(hex: textColor),
            secondaryTextColor: Color(hex: secondaryTextColor),
            linkColor: Color(hex: linkColor),
            blockquoteColor: Color(hex: blockquoteColor),
            backgroundColor: Color(hex: backgroundColor),
            codeBackgroundColor: Color(hex: codeBackgroundColor),
            headerBackgroundColor: Color(hex: headerBackgroundColor),
            borderColor: Color(hex: borderColor),
            keywordColor: Color(hex: keywordColor),
            stringColor: Color(hex: stringColor),
            commentColor: Color(hex: commentColor),
            numberColor: Color(hex: numberColor),
            typeColor: Color(hex: typeColor),
            checkboxColor: Color(hex: checkboxColor),
            // An uninstalled family is dropped (nil) rather than kept, so it
            // doesn't shadow the user's Settings choice in `resolvingFonts`.
            fonts: DocumentFonts(body: Self.installedOrNil(bodyFontFamily),
                                 code: Self.installedOrNil(codeFontFamily))
        ))
    }

    private static func installedOrNil(_ family: String?) -> String? {
        guard let family, DocumentFonts.isInstalled(family) else { return nil }
        return family
    }
}
