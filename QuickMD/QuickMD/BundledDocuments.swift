import Foundation

// MARK: - Documents that ship inside the app (Help ▸ Acknowledgements)

/// A document inside QuickMD's own bundle — Help ▸ Acknowledgements
/// (`Acknowledgements.md` in Contents/Resources), or any Markdown file a
/// reader opens from the app's package contents — is read, never kept and
/// never edited:
/// - It never joins a recent list. Ours and the system's (which the Dock
///   shows) through `RecentDocumentsStore.register`, the one place that lists
///   a document; AppKit's own notes for it (open, close, quit, restore) are
///   refused by the note gate (`RecentDocumentsStore.installGates`).
/// - Edit Source, Edit Side by Side and Open in External Editor are disabled
///   for it (`SourceEditMenuState.isBundledDocument`), and the Edit pill is
///   not shown. The App Store build's bundle is read-only (Source Edit would
///   refuse with a toast); the GitHub / Homebrew build's bundle is usually
///   the reader's own folder, where a save would break the app's signature.
/// - The App Store rating prompt neither counts it nor appears over it
///   (`ReviewPromptEligibility`).
/// - Its reading place (spec T2c, `ReadingPlacesStore`, key
///   `readingPositions`) is never looked up and never stored: the store's
///   hook, `ReadingPlaces.isRemembered`, asks `contains` at the opening's
///   lookup and at every save.
///
/// How `contains` decides, for any spelling the system may report:
/// 1. Text, no disk: a path without `..` that lies inside the bundle's own
///    spelling (`lexicalPath`: `.` and empty segments dropped, `/private/tmp`
///    `/private/var` `/private/etc` read as `/tmp` `/var` `/etc`, NFD) is
///    inside. Exact because QuickMD's bundle holds no symbolic link that
///    could lead out of it (pinned on the built app by
///    `AcknowledgementsTests.testTheAppHoldsNoSymbolicLink`): the full check
///    below would say the same.
/// 2. Otherwise the disk: the file's canonical path (`canonicalPath(of:)`:
///    symlinks, `..` after a symlink, firmlinks such as
///    `/System/Volumes/Data`, the letter case of a case-insensitive volume)
///    against the bundle's canonical path, resolved ONCE per bundle
///    (`Location`). A file that is not there takes its folder's canonical
///    path plus its name.
///
/// The disk answer is remembered per path (`Memo`, bounded), keyed by its
/// `lexicalPath`, so AppKit's spelling and the recent store's (`entryURL`)
/// are one entry: ONE resolve per document, at its first question (AppKit's
/// note as it opens, while the file was just read, or the window's
/// appearance). Later questions — the window, `RecentDocumentsStore.register`,
/// the reading place's lookup and saves, the close note, a re-open — are a
/// lookup, so the main thread never touches a network volume again for it,
/// even one that went away meanwhile. Left as
/// it is: the answer lasts the session, so a path that later becomes another
/// file (a bundle file replaced by an ordinary one at the same path, or the
/// reverse) keeps its first answer until the app quits.
enum BundledDocuments {
    /// Help ▸ Acknowledgements: `Resources/Acknowledgements.md` in the source
    /// tree, `Contents/Resources/Acknowledgements.md` in the app.
    static let acknowledgementsFileName = "Acknowledgements.md"

    /// The bundled Acknowledgements document, or nil when the bundle has none.
    static func acknowledgementsURL(in bundle: Bundle = .main) -> URL? {
        let name = acknowledgementsFileName as NSString
        return bundle.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension)
    }

    /// A bundle's two spellings: as text, and canonical (resolved on disk
    /// when the location is made; nil when the bundle does not resolve).
    struct Location {
        let textPath: String
        let canonicalPath: String?

        init(_ bundleURL: URL) {
            textPath = BundledDocuments.lexicalPath(bundleURL.path)
            canonicalPath = BundledDocuments.canonicalPath(of: bundleURL)
        }
    }

    /// The running app's bundle, resolved once, at the first question.
    private static let mainBundle = Location(Bundle.main.bundleURL)
    /// The running app's remembered disk answers.
    private static let mainMemo = Memo()

    /// `url` is a file inside the running app's bundle.
    static func contains(_ url: URL?) -> Bool {
        contains(url, in: mainBundle, memo: mainMemo)
    }

    /// `url` is a file inside the bundle at `bundleURL`, answered afresh
    /// (nothing remembered).
    static func contains(_ url: URL?, inBundleAt bundleURL: URL) -> Bool {
        contains(url, in: Location(bundleURL), memo: Memo())
    }

    /// Step 1 alone, never the disk: the text already shows `url` inside the
    /// running bundle (Help ▸ Acknowledgements opens in the bundle's own
    /// spelling). A view's first answer, before its `contains`.
    static func textuallyContains(_ url: URL?) -> Bool {
        guard let url, url.isFileURL else { return false }
        return isTextuallyInside(url, mainBundle)
    }

    /// Strictly inside: the bundle folder itself is not a document; nil, a
    /// non-file URL and a root bundle contain nothing. `resolve` is the
    /// disk's answer for a path (tests count it).
    static func contains(_ url: URL?, in bundle: Location, memo: Memo,
                         resolve: (URL) -> String? = BundledDocuments.canonicalPath(of:)) -> Bool {
        guard let url, url.isFileURL else { return false }
        if isTextuallyInside(url, bundle) { return true }
        guard let bundlePath = bundle.canonicalPath, bundlePath != "/" else { return false }
        return memo.answer(for: bundlePath + "\u{0}" + lexicalPath(url.path)) {
            resolve(url).map { isInside($0, bundlePath) } ?? false
        }
    }

    private static func isTextuallyInside(_ url: URL, _ bundle: Location) -> Bool {
        guard bundle.textPath != "/", !url.path.split(separator: "/").contains("..") else { return false }
        return isInside(lexicalPath(url.path), bundle.textPath)
    }

    private static func isInside(_ path: String, _ folder: String) -> Bool {
        path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The canonical path of `url`: `realpath` (every symlink, the last
    /// component's too, `..` after a symlink, the volume's letter case), then
    /// `canonicalPathKey` on that (firmlinks, which `realpath` leaves as
    /// written; alone it does not follow a symlink in the last component —
    /// both measured). For a file that is not there: its folder's canonical
    /// path plus its name; nil when neither resolves. Touches the disk.
    static func canonicalPath(of url: URL) -> String? {
        func resolved(_ url: URL) -> String? {
            guard let real = realpath(url.path, nil) else { return nil }
            defer { free(real) }
            let path = String(cString: real)
            return (try? URL(fileURLWithPath: path).resourceValues(forKeys: [.canonicalPathKey]))?.canonicalPath ?? path
        }
        if let path = resolved(url) { return path }
        let name = url.lastPathComponent
        guard !name.isEmpty, name != "..", name != ".",
              let folder = resolved(url.deletingLastPathComponent()) else { return nil }
        return (folder as NSString).appendingPathComponent(name)
    }

    /// A path as text, so two spellings of one place compare equal without
    /// touching the disk — the rule of `RecentDocumentsStore.fileKey`: empty
    /// and `.` segments dropped, `..` KEPT as written (after a symlink it
    /// names another place than its lexical parent; only the disk can fold
    /// it), the three `/private` links (`/private/tmp`, `/private/var`,
    /// `/private/etc`) written as `/tmp`, `/var`, `/etc` (a translocated app
    /// lives under `/private/var`, AppKit may report either form), decomposed
    /// Unicode (NFD). Because it is the store's rule, the recent store's
    /// spelling of a document (`entryURL`) and AppKit's share one `Memo` entry.
    static func lexicalPath(_ text: String) -> String {
        let segments = text.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        var path = "/" + segments.joined(separator: "/")
        for link in ["/tmp", "/var", "/etc"] {
            let target = "/private" + link
            if path == target || path.hasPrefix(target + "/") {
                path.removeFirst("/private".count)
                break
            }
        }
        return path.decomposedStringWithCanonicalMapping
    }

    /// Disk answers by (bundle, document path). Bounded: emptied when it
    /// holds `limit` answers (a session opens far fewer documents). Locked,
    /// the disk read outside the lock: asked from AppKit's note gate as well
    /// as from views.
    final class Memo: @unchecked Sendable {
        static let limit = 512
        private let lock = NSLock()
        private var answers: [String: Bool] = [:]

        func answer(for key: String, otherwise resolve: () -> Bool) -> Bool {
            lock.lock()
            let known = answers[key]
            lock.unlock()
            if let known { return known }
            let inside = resolve()
            lock.lock()
            if answers.count >= Self.limit { answers.removeAll() }
            answers[key] = inside
            lock.unlock()
            return inside
        }
    }
}
