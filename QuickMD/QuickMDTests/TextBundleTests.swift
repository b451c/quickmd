import Foundation
import UniformTypeIdentifiers
import XCTest

/// A TextBundle (textbundle.org, #73) opens as a document: a package folder
/// `Name.textbundle` whose text is ONE top-level regular file `text.<ext>`
/// (ext one the app already treats as Markdown, `text.md` first). The read
/// goes through `MarkdownDocument.read(_:)`, the seam `init(configuration:)`
/// calls (a `ReadConfiguration` cannot be built in a test), and asks for the
/// contents of that one child only: a bundle's `assets/` may hold hundreds of
/// MB of pictures. The type itself is pinned on the SOURCE `Info.plist`
/// (`INFOPLIST_FILE = QuickMD/Info.plist`, nothing generated).
final class TextBundleTests: XCTestCase {

    // MARK: - Helpers

    private func file(_ text: String) -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }

    private func package(_ children: [String: FileWrapper]) -> FileWrapper {
        FileWrapper(directoryWithFileWrappers: children)
    }

    private func assertOpenFails(_ wrapper: FileWrapper, _ message: String,
                                 file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertThrowsError(try MarkdownDocument.read(wrapper), message, file: file, line: line) { error in
            // The same error a corrupt plain file gives today.
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadCorruptFile, message, file: file, line: line)
        }
    }

    // MARK: - Which file is the text

    func testTextMdIsTheText() throws {
        let bundle = package([
            "text.md": file("# Title\n\nBody\n"),
            "info.json": file(#"{"version":2}"#),
            "assets": package(["a.png": FileWrapper(regularFileWithContents: Data([0x89, 0x50]))]),
        ])
        let document = try MarkdownDocument.read(bundle)
        XCTAssertEqual(document.text, "# Title\n\nBody\n")
        XCTAssertEqual(document.textFileName, "text.md")
    }

    func testTheNameIsComparedIgnoringCaseAndKeptAsWritten() throws {
        let document = try MarkdownDocument.read(package(["Text.MD": file("upper")]))
        XCTAssertEqual(document.text, "upper")
        XCTAssertEqual(document.textFileName, "Text.MD", "T2 builds the content URL from the name as it is on disk")
    }

    func testTextMarkdownIsTheTextWhenThereIsNoTextMd() throws {
        let document = try MarkdownDocument.read(package(["text.markdown": file("long"), "info.json": file("{}")]))
        XCTAssertEqual(document.text, "long")
        XCTAssertEqual(document.textFileName, "text.markdown")
    }

    func testTextMdWinsOverTextMarkdown() throws {
        let document = try MarkdownDocument.read(package(["text.markdown": file("B"), "text.md": file("A")]))
        XCTAssertEqual(document.text, "A")
        XCTAssertEqual(document.textFileName, "text.md")
    }

    /// `text.md` first, then the rest of `MarkdownFileKind.extensions` in
    /// sorted order (a Set has none of its own; sorted is the order Info.plist
    /// lists them): md, markdown, mdown, mkd.
    func testTheExtensionsAreTriedInOneFixedOrder() {
        XCTAssertEqual(TextBundle.textFileExtensions, ["md", "markdown", "mdown", "mkd"])
        XCTAssertEqual(Set(TextBundle.textFileExtensions), MarkdownFileKind.extensions,
                       "the rule reads the app's own Markdown list, never a copy of it")
        func pick(_ names: [String]) -> String? {
            TextBundle.textFileName(among: names.map { (name: $0, isRegularFile: true) })
        }
        XCTAssertEqual(pick(["text.mkd", "text.mdown", "text.markdown", "text.md"]), "text.md")
        XCTAssertEqual(pick(["text.mkd", "text.mdown", "text.markdown"]), "text.markdown")
        XCTAssertEqual(pick(["text.mkd", "text.mdown"]), "text.mdown")
        XCTAssertEqual(pick(["text.mkd"]), "text.mkd")
        // Two spellings of one extension (only a case-sensitive volume can
        // hold both): the name order decides, the same on every run.
        XCTAssertEqual(pick(["text.md", "TEXT.md"]), "TEXT.md")
        XCTAssertEqual(pick(["TEXT.md", "text.md"]), "TEXT.md")
    }

    func testOnlyTheExactNameTextDotExtensionIsTheText() {
        func pick(_ name: String) -> String? {
            TextBundle.textFileName(among: [(name: name, isRegularFile: true)])
        }
        for name in ["text.tar.md", ".md", "text", "text.", "text.md ", " text.md", "mytext.md", "text-md", "text.md.bak"] {
            XCTAssertNil(pick(name), name)
        }
        // A non-ASCII lookalike never matches (no Unicode case folding: the
        // Kelvin sign U+212A lowercases to "k").
        XCTAssertNil(pick("text.m\u{212A}d"))
        XCTAssertEqual(pick("TeXt.MkD"), "TeXt.MkD")
    }

    // MARK: - No text file: the open fails as a corrupt file does

    func testABundleWithoutATextFileDoesNotOpen() {
        assertOpenFails(package(["info.json": file("{}"), "assets": package([:])]), "no text file")
        assertOpenFails(package([:]), "empty bundle")
    }

    func testABundleWhoseTextIsHTMLOrRTFDoesNotOpen() {
        assertOpenFails(package(["text.html": file("<p>x</p>"), "info.json": file("{}")]), "only text.html")
        assertOpenFails(package(["text.rtf": file("{\\rtf1 x}")]), "only text.rtf")
        // `txt` is not one of the app's Markdown extensions (the rule reads
        // MarkdownFileKind and never adds to it).
        assertOpenFails(package(["text.txt": file("plain")]), "only text.txt")
    }

    func testAFolderNamedTextMdIsNotTheText() throws {
        assertOpenFails(package(["text.md": package(["x.md": file("inner")])]), "a folder named text.md")
        // The rule skips it rather than failing on it: a regular file further
        // down the order is the text.
        let document = try MarkdownDocument.read(package([
            "text.md": package(["x.md": file("inner")]),
            "text.markdown": file("outer"),
        ]))
        XCTAssertEqual(document.text, "outer")
        XCTAssertEqual(document.textFileName, "text.markdown")
    }

    func testASymbolicLinkNamedTextMdIsNotTheText() {
        let link = FileWrapper(symbolicLinkWithDestinationURL: URL(fileURLWithPath: "/etc/hosts"))
        assertOpenFails(package(["text.md": link]), "a symbolic link is not a regular file")
    }

    // MARK: - Same decode and same line endings as a plain file (item 14)

    func testTheTextIsDecodedAndNormalizedExactlyAsAPlainFile() throws {
        let utf8BOM: [UInt8] = [0xEF, 0xBB, 0xBF]
        let utf16LE: [UInt8] = [0xFF, 0xFE] + Array("a\r\nb\rc".utf16.flatMap { [UInt8($0 & 0xFF), UInt8($0 >> 8)] })
        let utf16BE: [UInt8] = [0xFE, 0xFF] + Array("x\r\ny".utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] })
        let cases: [(String, [UInt8], String)] = [
            ("UTF-8 BOM + CRLF", utf8BOM + Array("# Tytuł\r\nzażółć\r\n".utf8), "# Tytuł\nzażółć\n"),
            ("UTF-8 lone CR", Array("a\rb\r".utf8), "a\nb\n"),
            ("UTF-8 BOM then a real U+FEFF", utf8BOM + utf8BOM + Array("x".utf8), "\u{FEFF}x"),
            ("UTF-16 LE BOM", utf16LE, "a\nb\nc"),
            ("UTF-16 BE BOM", utf16BE, "x\ny"),
            ("Latin-1 + CRLF", [0x63, 0x61, 0x66, 0xE9, 0x0D, 0x0A], "café\n"),
        ]
        for (label, bytes, expected) in cases {
            let data = Data(bytes)
            let plain = try MarkdownDocument.read(FileWrapper(regularFileWithContents: data))
            let bundled = try MarkdownDocument.read(package(["text.md": FileWrapper(regularFileWithContents: data)]))
            XCTAssertEqual(plain.text, expected, label)
            XCTAssertEqual(bundled.text.unicodeScalars.map(\.value), plain.text.unicodeScalars.map(\.value), label)
            XCTAssertNil(plain.textFileName, "a plain file has no text file name: \(label)")
        }
    }

    /// An empty text file is an empty document, from a bundle as from a plain
    /// file (a `guard !data.isEmpty` in either branch fails here).
    func testAnEmptyTextFileIsAnEmptyDocumentInBothForms() throws {
        let plain = try MarkdownDocument.read(FileWrapper(regularFileWithContents: Data()))
        XCTAssertEqual(plain.text, "")
        XCTAssertNil(plain.textFileName)
        let bundled = try MarkdownDocument.read(package(["text.md": FileWrapper(regularFileWithContents: Data())]))
        XCTAssertEqual(bundled.text, "")
        XCTAssertEqual(bundled.textFileName, "text.md")
    }

    func testAPlainFileStillOpensAsBefore() throws {
        let document = try MarkdownDocument.read(file("# Plain\r\n"))
        XCTAssertEqual(document.text, "# Plain\n")
        XCTAssertNil(document.textFileName)
        // A wrapper that is neither a file nor a folder fails as a corrupt
        // file, never with the exception `regularFileContents` raises for it.
        assertOpenFails(FileWrapper(symbolicLinkWithDestinationURL: URL(fileURLWithPath: "/etc/hosts")),
                        "a symbolic link wrapper")
    }

    // MARK: - Only the text file's contents are ever asked for

    /// A child that must never be read: records every request for its
    /// contents or for its children.
    private final class RecordingFileWrapper: FileWrapper {
        var contentRequests = 0
        var childRequests = 0

        override var regularFileContents: Data? {
            contentRequests += 1
            return super.regularFileContents
        }

        override var fileWrappers: [String: FileWrapper]? {
            childRequests += 1
            return super.fileWrappers
        }
    }

    func testOnlyTheTextFileIsAskedForItsContentsAndAssetsAreNeverListed() throws {
        let picture = RecordingFileWrapper(regularFileWithContents: Data(repeating: 0xAB, count: 4096))
        let assets = RecordingFileWrapper(directoryWithFileWrappers: ["photo.jpg": picture])
        let info = RecordingFileWrapper(regularFileWithContents: Data(#"{"version":2}"#.utf8))
        let other = RecordingFileWrapper(regularFileWithContents: Data("not chosen".utf8))
        let html = RecordingFileWrapper(regularFileWithContents: Data("<p>x</p>".utf8))
        let text = RecordingFileWrapper(regularFileWithContents: Data("# Chosen\n".utf8))
        let bundle = package([
            "assets": assets, "info.json": info, "text.markdown": other, "text.html": html, "text.md": text,
        ])
        // Building the folder may look at its children; only the read counts.
        for wrapper in [picture, assets, info, other, html, text] {
            wrapper.contentRequests = 0
            wrapper.childRequests = 0
        }

        let document = try MarkdownDocument.read(bundle)

        XCTAssertEqual(document.text, "# Chosen\n")
        XCTAssertEqual(text.contentRequests, 1, "the text file is read exactly once (control: the recorder sees it)")
        XCTAssertEqual(picture.contentRequests, 0, "a picture in assets/ is never read")
        XCTAssertEqual(assets.childRequests, 0, "assets/ is never listed")
        XCTAssertEqual(assets.contentRequests, 0)
        XCTAssertEqual(info.contentRequests, 0, "info.json is not read")
        XCTAssertEqual(other.contentRequests, 0, "a text file that lost to text.md is not read")
        XCTAssertEqual(html.contentRequests, 0)
    }

    // MARK: - The app's read goes through the seam

    /// `init(configuration:)` cannot be called in a test, so its body is
    /// pinned on the source: it hands the whole wrapper to the seam and reads
    /// nothing of it itself.
    func testTheDocumentInitializerReadsOnlyThroughTheSeam() throws {
        let source = try String(contentsOf: Self.sources.appendingPathComponent("MarkdownDocument.swift"), encoding: .utf8)
        XCTAssertEqual(source.components(separatedBy: "configuration.file").count - 1, 1,
                       "configuration.file is touched once")
        XCTAssertTrue(source.contains("self = try Self.read(configuration.file)"))
    }

    // MARK: - Never written as one file over a package (constraint 16's second wall)

    /// A write through the document would put ONE regular file at
    /// `X.textbundle` and lose `assets/`: for a document read from a package
    /// the wrapper is refused; a plain file's is the UTF-8 text as in 1.17.
    func testAWrapperForABundleDocumentIsRefusedAndAPlainOneIsTheText() throws {
        XCTAssertThrowsError(try MarkdownDocument.fileWrapper(text: "# A\n", textFileName: "text.md")) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileWriteNoPermission)
        }
        let plain = try MarkdownDocument.fileWrapper(text: "# Zażółć\n", textFileName: nil)
        XCTAssertTrue(plain.isRegularFile)
        XCTAssertEqual(plain.regularFileContents, Data("# Zażółć\n".utf8))
    }

    /// `fileWrapper(configuration:)` cannot be called in a test (no public
    /// `WriteConfiguration`): pinned on the source, it is the seam and nothing else.
    func testTheDocumentWriteGoesOnlyThroughTheSeam() throws {
        let source = try String(contentsOf: Self.sources.appendingPathComponent("MarkdownDocument.swift"), encoding: .utf8)
        let start = try XCTUnwrap(source.range(of: "func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {"))
        let body = source[start.upperBound...].prefix { $0 != "}" }
        XCTAssertEqual(body.trimmingCharacters(in: .whitespacesAndNewlines),
                       "try Self.fileWrapper(text: text, textFileName: textFileName)")
    }

    /// AppKit may write only the plain types (exactly 1.17's set): never the package.
    func testThePackageTypeIsNotWritable() {
        XCTAssertEqual(MarkdownDocument.writableContentTypes.map(\.identifier),
                       ["net.daringfireball.markdown", "public.plain-text"])
        XCTAssertFalse(MarkdownDocument.writableContentTypes.contains(.textBundle))
        XCTAssertTrue(MarkdownDocument.readableContentTypes.contains(.textBundle), "control: it is readable")
    }

    // MARK: - A locked text file says so

    /// A `chmod 000` text.md fails with the permission error a locked plain
    /// file gives (FileWrapper(url:) throws it for the plain file), not with
    /// "isn't in the correct format". Real files: the mode comes from disk.
    func testALockedTextFileFailsWithThePermissionError() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TextBundleTests-\(UUID().uuidString)", isDirectory: true)
        let bundle = folder.appendingPathComponent("Locked.textbundle", isDirectory: true)
        let text = bundle.appendingPathComponent("text.md")
        let plain = folder.appendingPathComponent("locked.md")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("# Locked\n".utf8).write(to: text)
        try Data("# Locked\n".utf8).write(to: plain)
        defer {
            for url in [text, plain] { chmod(url.path, 0o644) }
            try? FileManager.default.removeItem(at: folder)
        }
        // Control: readable, it opens.
        XCTAssertEqual(try MarkdownDocument.read(FileWrapper(url: bundle, options: [])).text, "# Locked\n")

        chmod(text.path, 0)
        chmod(plain.path, 0)
        XCTAssertThrowsError(try FileWrapper(url: plain, options: [])) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission, "what a locked plain file gives")
        }
        let wrapper = try FileWrapper(url: bundle, options: [])
        XCTAssertThrowsError(try MarkdownDocument.read(wrapper)) { error in
            XCTAssertEqual((error as? CocoaError)?.code, .fileReadNoPermission)
        }
    }

    /// The text file went away after the package was listed (its mode still
    /// says readable): a corrupt file, as before; the permission error is
    /// only for a mode that says so.
    func testATextFileGoneAfterTheListingStaysACorruptFile() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("TextBundleTests-\(UUID().uuidString)", isDirectory: true)
        let bundle = folder.appendingPathComponent("Gone.textbundle", isDirectory: true)
        let text = bundle.appendingPathComponent("text.md")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        try Data("# Gone\n".utf8).write(to: text)
        defer { try? FileManager.default.removeItem(at: folder) }
        let wrapper = try FileWrapper(url: bundle, options: [])
        try FileManager.default.removeItem(at: text)
        assertOpenFails(wrapper, "deleted after the listing")
    }

    func testTheReadableTypesAddTheTextBundleAfterThePlainFileTypes() {
        XCTAssertEqual(UTType.textBundle.identifier, TextBundle.typeIdentifier)
        XCTAssertEqual(TextBundle.typeIdentifier, "org.textbundle.package")
        XCTAssertEqual(MarkdownDocument.readableContentTypes.map(\.identifier),
                       ["net.daringfireball.markdown", "public.plain-text", "org.textbundle.package"])
    }

    #if DEBUG
    /// The measurement of #73 (T0) counts every document read from a package
    /// (Debug only); a plain file and a failed read leave it alone.
    func testEveryReadFromAPackageIsCountedInDebug() throws {
        let before = TextBundle.packageReads
        _ = try MarkdownDocument.read(package(["text.md": file("one")]))
        XCTAssertEqual(TextBundle.packageReads, before + 1)
        _ = try MarkdownDocument.read(file("plain"))
        _ = try? MarkdownDocument.read(package(["text.html": file("x")]))
        XCTAssertEqual(TextBundle.packageReads, before + 1)
    }
    #endif

    // MARK: - Info.plist: an imported package type, a Viewer at rank Alternate

    /// `QuickMD/QuickMD`, the app's sources.
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD", isDirectory: true)

    private func infoPlist() throws -> [String: Any] {
        let data = try Data(contentsOf: Self.sources.appendingPathComponent("Info.plist"))
        return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
    }

    func testTheTextBundleTypeIsImportedAsAPackageAndNeverExported() throws {
        let plist = try infoPlist()
        let imported = try XCTUnwrap(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        let declarations = imported.filter { $0["UTTypeIdentifier"] as? String == "org.textbundle.package" }
        XCTAssertEqual(declarations.count, 1)
        let declaration = try XCTUnwrap(declarations.first)
        let conforms = try XCTUnwrap(declaration["UTTypeConformsTo"] as? [String])
        XCTAssertEqual(conforms, ["com.apple.package"],
                       "Finder and the open panel see one document; nothing else (textbundle.org/spec)")
        let tags = try XCTUnwrap(declaration["UTTypeTagSpecification"] as? [String: Any])
        XCTAssertEqual(tags["public.filename-extension"] as? [String], ["textbundle"])

        let exported = plist["UTExportedTypeDeclarations"] as? [[String: Any]] ?? []
        XCTAssertFalse(exported.contains { ($0["UTTypeIdentifier"] as? String)?.hasPrefix("org.textbundle") == true },
                       "we do not own the format")
        // The zipped form is not declared (owner O2: not for now).
        let text = String(decoding: try Data(contentsOf: Self.sources.appendingPathComponent("Info.plist")), as: UTF8.self)
        XCTAssertFalse(text.contains("textpack"))
        XCTAssertFalse(text.contains("org.textbundle.compressed"))
    }

    func testTheTextBundleDocumentTypeIsAViewerThatNeverTakesDoubleClick() throws {
        let types = try XCTUnwrap(try infoPlist()["CFBundleDocumentTypes"] as? [[String: Any]])
        let bundles = types.filter { ($0["LSItemContentTypes"] as? [String])?.contains("org.textbundle.package") == true }
        XCTAssertEqual(bundles.count, 1)
        let bundle = try XCTUnwrap(bundles.first)
        XCTAssertEqual(bundle["LSItemContentTypes"] as? [String], ["org.textbundle.package"], "a type of its own")
        XCTAssertEqual(bundle["CFBundleTypeName"] as? String, "TextBundle")
        XCTAssertEqual(bundle["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(bundle["LSHandlerRank"] as? String, "Alternate",
                       "the reader's own TextBundle editor keeps double-click")
    }

    /// Control: the plain types QuickMD already had are untouched.
    func testTheMarkdownAndPlainTextTypesAreUnchanged() throws {
        let plist = try infoPlist()
        let types = try XCTUnwrap(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        XCTAssertEqual(types.count, 3)
        let markdown = try XCTUnwrap(types.first { ($0["LSItemContentTypes"] as? [String]) == ["net.daringfireball.markdown"] })
        XCTAssertEqual(markdown["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(markdown["LSHandlerRank"] as? String, "Owner")
        let plain = try XCTUnwrap(types.first { ($0["LSItemContentTypes"] as? [String]) == ["public.plain-text"] })
        XCTAssertEqual(plain["CFBundleTypeRole"] as? String, "Viewer")
        XCTAssertEqual(plain["LSHandlerRank"] as? String, "Alternate")
        let imported = try XCTUnwrap(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        let markdownType = try XCTUnwrap(imported.first { $0["UTTypeIdentifier"] as? String == "net.daringfireball.markdown" })
        let tags = try XCTUnwrap(markdownType["UTTypeTagSpecification"] as? [String: Any])
        XCTAssertEqual(tags["public.filename-extension"] as? [String], ["md", "markdown", "mdown", "mkd"])
        XCTAssertEqual(markdownType["UTTypeConformsTo"] as? [String], ["public.plain-text"])
    }
}
