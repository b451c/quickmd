import SwiftUI
import UniformTypeIdentifiers
#if DEBUG
import os
#endif

extension UTType {
    static var markdown: UTType {
        UTType(importedAs: "net.daringfireball.markdown")
    }

    /// Markdown files with a name the system's own Markdown type leaves out
    /// (`.mdown`, `.mkd`): `MarkdownFileKind.ownTypeIdentifier`.
    static var ownMarkdown: UTType {
        UTType(exportedAs: MarkdownFileKind.ownTypeIdentifier, conformingTo: .markdown)
    }

    /// A TextBundle (textbundle.org, #73): a package folder `Name.textbundle`
    /// holding `text.md` and `assets/`. IMPORTED in Info.plist, never
    /// exported: we do not own the format, so the declaration of the reader's
    /// own TextBundle app wins where there is one, and ours is only the
    /// fallback that makes Finder and the open panel see one document.
    static var textBundle: UTType {
        UTType(importedAs: TextBundle.typeIdentifier)
    }
}

/// THE rule for which file of a TextBundle is its text, written once: the
/// document read uses it on the wrapper's children, and the view (#73 T2)
/// uses the same rule, so the two can never pick different files.
///
/// Among the package's TOP-LEVEL children, the regular file named
/// `text.<ext>` (ASCII case-insensitive) whose extension is one the app
/// already treats as Markdown (`MarkdownFileKind.extensions`, read, never
/// added to: no `txt`, no `textbundle`). `text.html` / `text.rtf` are not
/// Markdown: a bundle with only those does not open. `info.json` is not read.
enum TextBundle {
    static let typeIdentifier = "org.textbundle.package"

    /// `md` first (the format's own name), then the rest in sorted order:
    /// `MarkdownFileKind.extensions` is a Set and has no order of its own
    /// (its iteration order changes from run to run), and sorted gives md,
    /// markdown, mdown, mkd: the order Info.plist lists them.
    static let textFileExtensions: [String] = MarkdownFileKind.extensions.sorted {
        ($0 == "md" ? 0 : 1, $0) < ($1 == "md" ? 0 : 1, $1)
    }

    /// The name of the text file among `children` (name as written on disk,
    /// and whether it is a regular file), or nil when there is none. Only
    /// names and kinds are looked at; nothing is read. A folder or a symbolic
    /// link named `text.md` is skipped. Two spellings of one extension (only
    /// a case-sensitive volume can hold both) go by name order, so the choice
    /// is the same on every run.
    static func textFileName<Children: Sequence>(among children: Children) -> String?
    where Children.Element == (name: String, isRegularFile: Bool) {
        var best: (rank: Int, name: String)?
        for child in children where child.isRegularFile {
            guard let rank = extensionRank(ofTextFileNamed: child.name) else { continue }
            if let current = best, (current.rank, current.name) <= (rank, child.name) { continue }
            best = (rank, child.name)
        }
        return best?.name
    }

    /// `name` is one THE rule could pick (`text.<ext>`, any case of an
    /// extension in `textFileExtensions`): the only names whose kind a
    /// listing has to stat (`textFileCandidates(of:)`).
    static func isTextFileCandidate(_ name: String) -> Bool {
        extensionRank(ofTextFileNamed: name) != nil
    }

    /// The position of `name`'s extension in `textFileExtensions` when the
    /// name is exactly `text.<ext>`. A name with any non-ASCII character
    /// never matches: the format's names are ASCII, and Unicode lowercasing
    /// would let a lookalike in (the Kelvin sign U+212A lowercases to "k").
    private static func extensionRank(ofTextFileNamed name: String) -> Int? {
        guard name.utf8.allSatisfy({ $0 < 0x80 }) else { return nil }
        let lowercased = name.lowercased()
        let stem = "text."
        guard lowercased.hasPrefix(stem) else { return nil }
        return textFileExtensions.firstIndex(of: String(lowercased.dropFirst(stem.count)))
    }
}

#if DEBUG
/// Measurement for #73 T0 (Debug only, CLAUDE.md item 12): how often a
/// document is read from a package (SwiftUI may read it again when the
/// package changes on disk), with one log line per read. Console / `log`
/// filter: subsystem == "pl.falami.studio.QuickMD" AND category == "TextBundle".
extension TextBundle {
    private static let readLock = NSLock()
    private static var packageReadCount = 0
    private static let readLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "TextBundle")

    /// Successful reads from a package since launch.
    static var packageReads: Int {
        readLock.lock()
        defer { readLock.unlock() }
        return packageReadCount
    }

    static func recordPackageRead(textFileName: String, bytes: Int) {
        readLock.lock()
        packageReadCount += 1
        let count = packageReadCount
        readLock.unlock()
        // Notice, not debug: kept in the log store, so `log show` finds it
        // after the run.
        readLog.notice("package read #\(count, privacy: .public): \(textFileName, privacy: .public), \(bytes, privacy: .public) bytes of text")
    }
}
#endif

struct MarkdownDocument: FileDocument, Sendable {
    var text: String

    /// The name of the text file inside a TextBundle (`text.md`, as written
    /// on disk), nil for a plain file. Kept for #73 T2: the view derives the
    /// file it watches, edits and resolves pictures against from it, without
    /// reading the package again.
    let textFileName: String?

    static var readableContentTypes: [UTType] { [.markdown, .ownMarkdown, .plainText, .textBundle] }

    init(text: String = "", textFileName: String? = nil) {
        self.text = text
        self.textFileName = textFileName
    }

    init(configuration: ReadConfiguration) throws {
        self = try Self.read(configuration.file)
    }

    /// THE read of a document from the wrapper the system hands over, a
    /// static seam because a `ReadConfiguration` cannot be built in a test.
    ///
    /// A plain file: its contents, as always. A directory can only be a
    /// TextBundle (the one package type QuickMD declares): its top-level
    /// children are judged by name and kind (`TextBundle.textFileName`), and
    /// ONLY the chosen child's contents are asked for. No other child is
    /// read, `assets/` is never listed and the wrapper is never copied: a
    /// bundle may hold hundreds of MB of pictures. Both go through the same
    /// decode and the same line-ending normalization (CLAUDE.md item 14); a
    /// bundle without a Markdown text file fails as a corrupt file does.
    ///
    /// The kind is checked BEFORE contents are asked for: `regularFileContents`
    /// of a folder or a symbolic link raises an Objective-C exception (it does
    /// not return nil), which no `catch` can stop.
    static func read(_ wrapper: FileWrapper) throws -> MarkdownDocument {
        if wrapper.isRegularFile {
            return MarkdownDocument(text: try text(of: wrapper.regularFileContents))
        }
        guard wrapper.isDirectory else { throw CocoaError(.fileReadCorruptFile) }
        let children = wrapper.fileWrappers ?? [:]
        let kinds = children.lazy.map { (name: $0.key, isRegularFile: $0.value.isRegularFile) }
        guard let name = TextBundle.textFileName(among: kinds), let child = children[name] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let data = child.regularFileContents
        // A text file the reader may not read (`chmod 000`) gives no contents;
        // its own recorded mode says why, so the open fails with the
        // permission error a locked plain file gives (FileWrapper(url:)
        // throws that one for a plain file before we are asked), not with
        // "isn't in the correct format". Any other missing contents (the file
        // went away after the package was listed) stays a corrupt file.
        if data == nil, Self.ownerMayNotRead(child) { throw CocoaError(.fileReadNoPermission) }
        let text = try text(of: data)
        #if DEBUG
        TextBundle.recordPackageRead(textFileName: name, bytes: data?.count ?? 0)
        #endif
        return MarkdownDocument(text: text, textFileName: name)
    }

    /// The wrapper's own recorded POSIX mode has no read bit for its owner.
    /// Only metadata the wrapper already holds (it was read with the package
    /// listing); nothing is opened.
    private static func ownerMayNotRead(_ wrapper: FileWrapper) -> Bool {
        guard let mode = wrapper.fileAttributes[FileAttributeKey.posixPermissions.rawValue] as? NSNumber else {
            return false
        }
        return mode.intValue & 0o400 == 0
    }

    /// Decode + normalize, the one path for a plain file and a bundle's text.
    private static func text(of data: Data?) throws -> String {
        guard let data, let string = decode(data) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return normalizeLineEndings(string)
    }

    /// Decode file data: UTF-8 first (also covers plain ASCII), then UTF-16
    /// when a byte-order mark is present (common for files saved by Windows
    /// editors), then Latin-1 as a lossless last resort so legacy text files
    /// still open instead of failing with a corrupt-file error.
    static func decode(_ data: Data) -> String? {
        decodeDetectingEncoding(data)?.text
    }

    /// `decode` plus the encoding that produced the text — UTF-16 reported
    /// with its byte order (taken from the BOM). This is the ONE place that
    /// decides how a file is read: `DocumentFileFormat` derives the encoding
    /// it writes back from here, so viewing and saving can never disagree.
    ///
    /// The BOM is detected on the BYTES and only the rest is decoded, so the
    /// text never carries it no matter what Foundation does (`encode` re-adds
    /// it from `hasBOM`), and a U+FEFF right after the BOM stays content.
    static func decodeDetectingEncoding(_ data: Data) -> (text: String, encoding: String.Encoding)? {
        if data.starts(with: utf8BOM) {
            // Not `String(data:encoding: .utf8)`: it strips a BOM from the
            // remainder too, so EF BB BF EF BB BF would lose three bytes on a
            // round trip. Strict stdlib decode: invalid bytes would come back
            // as U+FFFD, i.e. not byte-equal, and fall through to Latin-1.
            let body = data.dropFirst(utf8BOM.count)
            let string = String(decoding: body, as: UTF8.self)
            if string.utf8.elementsEqual(body) {
                return (string, .utf8)
            }
        } else if let string = String(data: data, encoding: .utf8) {
            return (string, .utf8)
        }
        if data.count >= 2 {
            let b0 = data[data.startIndex]
            let b1 = data[data.index(after: data.startIndex)]
            let encoding: String.Encoding?
            switch (b0, b1) {
            case (0xFF, 0xFE): encoding = .utf16LittleEndian
            case (0xFE, 0xFF): encoding = .utf16BigEndian
            default: encoding = nil
            }
            // The byte-order-specific encodings keep a leading U+FEFF as text.
            if let encoding, let string = String(data: data.dropFirst(2), encoding: encoding) {
                return (string, encoding)
            }
        }
        guard let string = String(data: data, encoding: .isoLatin1) else { return nil }
        return (string, .isoLatin1)
    }

    private static let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]

    /// The parser, the Mermaid bridge, and section extraction all assume LF
    /// line endings. Normalize once at the document boundary: CRLF (Windows)
    /// and lone CR (classic Mac) both become LF. Without this, `\r` survives
    /// `trimmingCharacters(in: .whitespaces)` and breaks suffix checks like
    /// the single-line `$$...$$` math detection.
    static func normalizeLineEndings(_ string: String) -> String {
        // NOTE: the scalar view is load-bearing. Swift treats "\r\n" as ONE
        // grapheme cluster, so both `contains("\r")` (Character comparison)
        // and `range(of: "\r")` (must land on a Character boundary) report
        // false for a pure-CRLF file and would skip normalization entirely.
        guard string.unicodeScalars.contains("\r") else { return string }
        return string
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
    }

    /// What AppKit may write through this document: the plain file types only
    /// (FileDocument's default would be every READABLE type, the TextBundle
    /// package included). The app never writes through it at all
    /// (constraint 16); this is the second wall.
    static var writableContentTypes: [UTType] { [.markdown, .ownMarkdown, .plainText] }

    /// Dead code by design (constraint 16): the viewer shell's NSDocument is
    /// never edited, and Source Edit writes the file itself
    /// (`DocumentFileWriter`). Kept because `FileDocument` requires it; the
    /// body is the static seam below so a test can reach it.
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        try Self.fileWrapper(text: text, textFileName: textFileName)
    }

    /// The wrapper AppKit would write for this document. For a document read
    /// from a TextBundle it THROWS: a wrapper made from the text alone is ONE
    /// regular file, and AppKit writing it at `X.textbundle` (an autosave in
    /// place, a Duplicate) replaces the package folder with that file, its
    /// `assets/` gone (reproduced in review on scratch bundles, both with
    /// `FileWrapper.write(.atomic)` and with a temp file + `replaceItemAt`).
    static func fileWrapper(text: String, textFileName: String?) throws -> FileWrapper {
        guard textFileName == nil else { throw CocoaError(.fileWriteNoPermission) }
        guard let data = text.data(using: .utf8) else {
            throw CocoaError(.fileWriteUnknown)
        }
        return FileWrapper(regularFileWithContents: data)
    }
}
