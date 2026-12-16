import Foundation

/// Where a document lives on disk (#73): ONE pure value, derived from what the
/// window already has: the document's identity URL (NSDocument's `fileURL`,
/// `X.textbundle` for a TextBundle) and, for a bundle, the name of its text
/// file (`MarkdownDocument.textFileName`, picked by `TextBundle.textFileName`).
///
/// Two roles, never mixed:
/// - IDENTITY, `documentURL`: the title, the recent lists, the reading-place
///   key, cross-document anchors, Open Recent, the PDF's default name. To the
///   reader a bundle is ONE document, so all of these name the bundle (and
///   keep their keys: nothing of this type is stored).
/// - DISK, `contentURL` and `baseFolder`: the file the window watches and
///   reloads, Source Edit reads and writes, the external editor opens and the
///   editing registry is keyed by; the folder relative pictures and links
///   resolve from (the bundle itself, so `assets/a.png` is the bundle's).
///
/// For a plain file both roles are the file, byte for byte the URL every
/// consumer was handed before (`contentURL == documentURL`, `baseFolder ==
/// documentURL.deletingLastPathComponent()`). Derived, never stored twice: a
/// rename or move of the bundle reaches every consumer through `documentURL`.
struct DocumentLocation: Equatable {
    /// The document as the system knows it (`X.textbundle` or `doc.md`).
    let documentURL: URL
    /// The bundle's text file (`text.md`, as written on disk); nil for a plain file.
    let textFileName: String?

    init(documentURL: URL, textFileName: String? = nil) {
        self.documentURL = documentURL
        self.textFileName = textFileName
    }

    var isTextBundle: Bool { textFileName != nil }

    /// The file whose bytes are the document's text.
    var contentURL: URL {
        guard let textFileName else { return documentURL }
        return documentURL.appendingPathComponent(textFileName, isDirectory: false)
    }

    /// The folder relative paths resolve from: the bundle, or the plain file's folder.
    var baseFolder: URL { contentURL.deletingLastPathComponent() }

    /// The package itself, watched for being replaced as a whole (an app that
    /// saves a bundle by swapping folders leaves the old `text.md` untouched,
    /// so its descriptor sees nothing). Nil for a plain file.
    var packageURL: URL? { isTextBundle ? documentURL : nil }

    /// How Source Edit's refusals, prompts and save alerts name the file:
    /// “doc.md”, or “text.md” in “X.textbundle” (`SavedFileName`).
    var savedFileName: SavedFileName { SavedFileName(textFileAt: contentURL) }

    /// Where Save a Copy starts: the folder that holds the DOCUMENT, never the
    /// inside of a package.
    var copyFolder: URL { documentURL.deletingLastPathComponent() }

    /// Save a Copy's suggested name: the document's name with the text file's
    /// extension (`X copy.md`); for a plain file `doc copy.md` (`README copy`
    /// without an extension), the name Source Edit always offered.
    var copyName: String {
        let base = documentURL.deletingPathExtension().lastPathComponent
        let ext = contentURL.pathExtension
        return ext.isEmpty ? "\(base) copy" : "\(base) copy.\(ext)"
    }

    /// A local link's file (scheme nil or `file`): an absolute path as
    /// written, a relative one from `baseFolder`. The window's rule since
    /// 1.15, with the base the bundle for a bundle.
    func resolvedLinkTarget(_ link: URL) -> URL {
        link.path.hasPrefix("/") ? URL(fileURLWithPath: link.path) : baseFolder.appendingPathComponent(link.path)
    }

    /// `url` is this document: its text file (`text.md#install` inside the
    /// bundle) or the document itself (`../X.textbundle#install`), compared
    /// by standardized path (a trailing slash does not count). For a plain
    /// file both are the file: the rule the window had.
    func isSameDocument(_ url: URL) -> Bool {
        let path = url.standardizedFileURL.path
        return path == contentURL.standardizedFileURL.path || path == documentURL.standardizedFileURL.path
    }

    /// The same document with its text file picked again among the bundle's
    /// top-level `children` (THE rule, `TextBundle.textFileName`), for a text
    /// file another app renamed (`text.md` -> `text.markdown`) or a package
    /// replaced as a whole. Nil when this is not a bundle, when no file
    /// qualifies, or when the pick is the current file.
    func repicked<Children: Sequence>(among children: Children) -> DocumentLocation?
    where Children.Element == (name: String, isRegularFile: Bool) {
        guard isTextBundle, let name = TextBundle.textFileName(among: children), name != textFileName else { return nil }
        return DocumentLocation(documentURL: documentURL, textFileName: name)
    }
}

/// How every message of the save family names the file it is about:
/// entering Source Edit (a refusal), the unsaved-changes prompt, the conflict
/// and encoding prompts, a failed save (`DocumentFileWriter.WriteError`). A
/// plain file is “notes.md”, as always; a TextBundle's text file (its folder
/// named `*.textbundle`) is “text.md” in “X.textbundle” (#73, K14): the
/// reader opened the bundle, and what is missing, read-only or changed is
/// the file inside it. ONE rule, by the file's URL, so no two messages about
/// one document name it two ways (a refusal used to name the bundle alone
/// while the failed save named both).
struct SavedFileName: Equatable, ExpressibleByStringLiteral {
    /// The file's name as written on disk.
    let file: String
    /// The bundle that holds the file; nil for a plain file.
    let bundle: String?

    init(file: String, bundle: String? = nil) {
        self.file = file
        self.bundle = bundle
    }

    /// A plain file's name ("Untitled"; tests).
    init(stringLiteral value: String) {
        self.init(file: value)
    }

    init(textFileAt url: URL) {
        let folder = url.deletingLastPathComponent()
        self.init(file: url.lastPathComponent,
                  bundle: TextBundle.isTextBundle(folder) ? folder.lastPathComponent : nil)
    }

    /// A message that names the file. ONE key per sentence and per form —
    /// a plain file (“notes.md” …), a TextBundle's file in its bundle
    /// (“text.md” in “X.textbundle” …) — with the names and their quotation
    /// marks inside the key, so a language words and quotes both its own
    /// way. The caller writes both sentences as literals:
    /// `name.says({ L10n.tr("\u{201C}\($0)\u{201D} is read-only.") },
    ///            inBundle: { L10n.tr("\u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} is read-only.") })`.
    func says(_ plain: (_ file: String) -> String,
              inBundle: (_ file: String, _ bundle: String) -> String) -> String {
        guard let bundle else { return plain(file) }
        return inBundle(file, bundle)
    }
}

extension TextBundle {
    /// The format's package extension (textbundle.org).
    static let fileExtension = "textbundle"

    /// `url` names a TextBundle (`Other.textbundle`, any case). A name test:
    /// it opens in QuickMD, which then decides by reading it.
    static func isTextBundle(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == fileExtension
    }

    /// One top-level listing of a bundle, as picking its text file needs it.
    struct TopLevel {
        /// Entries at the top level, all of them (what a scan counts as read).
        let entryCount: Int
        /// The names THE rule could pick (`isTextFileCandidate`) with their
        /// kinds: the input of `textFileName(among:)`.
        let candidates: [(name: String, isRegularFile: Bool)]
    }

    /// The bundle's TOP LEVEL for picking the text file (again): one listing,
    /// and a kind only for the names THE rule could pick (`text.<ext>`).
    /// `lstat` (`attributesOfItem` does not follow links): a symbolic link is
    /// not a regular file, as for FileWrapper. Only candidates are stat'ed:
    /// a bundle with 20 000 pictures beside its text took 1.6 s when every
    /// entry was (rev-b3), and the scan, the watcher, a link click and the
    /// PDF's links all list bundles. Nothing is read and nothing below the
    /// top level is listed: `assets/` is one entry. Nil when the folder
    /// cannot be listed.
    static func textFileCandidates(of url: URL, fileManager: FileManager = .default) -> TopLevel? {
        guard let names = try? fileManager.contentsOfDirectory(atPath: url.path) else { return nil }
        let candidates = names.filter(isTextFileCandidate).map { name in
            let type = (try? fileManager.attributesOfItem(atPath: url.appendingPathComponent(name).path))?[.type]
            return (name: name, isRegularFile: (type as? FileAttributeType) == .typeRegular)
        }
        return TopLevel(entryCount: names.count, candidates: candidates)
    }
}
