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
/// - Spec T2c (reopen where the reader stopped) asks `contains` before it
///   stores a place: a bundled document's place is never remembered.
///
/// `contains` is PURE: string operations on the two paths, nothing read from
/// disk — it is asked inside AppKit's recent-document note.
enum BundledDocuments {
    /// Help ▸ Acknowledgements: `Resources/Acknowledgements.md` in the source
    /// tree, `Contents/Resources/Acknowledgements.md` in the app.
    static let acknowledgementsFileName = "Acknowledgements.md"

    /// The bundled Acknowledgements document, or nil when the bundle has none.
    static func acknowledgementsURL(in bundle: Bundle = .main) -> URL? {
        let name = acknowledgementsFileName as NSString
        return bundle.url(forResource: name.deletingPathExtension, withExtension: name.pathExtension)
    }

    /// The running app's bundle, in `lexicalPath` form (computed once).
    private static let mainBundlePath = lexicalPath(Bundle.main.bundleURL.path)

    /// `url` is a file inside the running app's bundle.
    static func contains(_ url: URL?) -> Bool {
        contains(url, bundlePath: mainBundlePath)
    }

    /// `url` is a file inside the bundle at `bundleURL` (strictly inside: the
    /// bundle folder itself is not a document).
    static func contains(_ url: URL?, inBundleAt bundleURL: URL) -> Bool {
        contains(url, bundlePath: lexicalPath(bundleURL.path))
    }

    private static func contains(_ url: URL?, bundlePath: String) -> Bool {
        guard let url, url.isFileURL, bundlePath != "/" else { return false }
        return lexicalPath(url.path).hasPrefix(bundlePath + "/")
    }

    /// A path as text, so two spellings of one place compare equal without
    /// touching the disk: empty and `.` segments dropped, `..` takes the
    /// previous segment back (a path that textually climbs out of the bundle
    /// is outside it, one that climbs in is inside), the three `/private`
    /// links (`/private/tmp`, `/private/var`, `/private/etc`) written as
    /// `/tmp`, `/var`, `/etc` (a translocated app lives under `/private/var`,
    /// AppKit may report either form), decomposed Unicode (NFD).
    static func lexicalPath(_ text: String) -> String {
        var segments: [Substring] = []
        for segment in text.split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".":
                continue
            case "..":
                if !segments.isEmpty { segments.removeLast() }
            default:
                segments.append(segment)
            }
        }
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
}
