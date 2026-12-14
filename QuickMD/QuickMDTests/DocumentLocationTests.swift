import Foundation
import XCTest

/// A TextBundle behaves like a document (#73, T2 / T3): ONE pure value,
/// `DocumentLocation`, keeps the document's IDENTITY (`X.textbundle`: title,
/// recents, reading place, anchors) apart from its DISK (`X.textbundle/text.md`:
/// watched, reloaded, edited, handed to the external editor; the base of
/// pictures and links). For a plain file both are the file, byte for byte
/// the URL every consumer was handed before: the regression guard here.
final class DocumentLocationTests: XCTestCase {

    /// Upper bound only (constraint 28): a passing wait ends at its event.
    private static let timeout: TimeInterval = 15

    private var directory: URL!
    private var watches: [DocumentFileWatch] = []

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocumentLocationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        watches.forEach { $0.stop() }
        watches.removeAll()
        try? FileManager.default.removeItem(at: directory)
    }

    // MARK: - The value: a plain file is what it always was

    /// Every disk consumer of a plain `.md` gets exactly the URL it got before
    /// #73: the watcher, Source Edit (read, write, names, Save a Copy), the
    /// image loader, Print / PDF, the external editor, the link base and the
    /// self-link check, the editing registry and the folder to ask for.
    func testAPlainFileHandsEveryConsumerTheURLItHadBefore() throws {
        let paths = ["/Users/reader/Notes/doc.md", "/Users/reader/Moje notatki/zażółć gęślą.md",
                     "/Users/reader/README", "/Volumes/Disk/a/b/../c.markdown"]
        for path in paths {
            let url = URL(fileURLWithPath: path)
            let location = DocumentLocation(documentURL: url)
            let label = path
            // The file itself, byte for byte.
            XCTAssertEqual(location.contentURL, url, label)
            XCTAssertEqual(location.contentURL.absoluteString, url.absoluteString, label)
            XCTAssertFalse(location.isTextBundle, label)
            XCTAssertNil(location.packageURL, "one watcher, as before: \(label)")
            // Folder of relative paths: what ImageSource.resolve, the link
            // base and folderToAsk derived from the document URL.
            XCTAssertEqual(location.baseFolder, url.deletingLastPathComponent(), label)
            XCTAssertEqual(location.baseFolder.absoluteString, url.deletingLastPathComponent().absoluteString, label)
            // Source Edit's names and Save a Copy, as the session made them.
            XCTAssertEqual(location.displayName, url.lastPathComponent, label)
            XCTAssertEqual(location.copyFolder, url.deletingLastPathComponent(), label)
            let base = url.deletingPathExtension().lastPathComponent
            XCTAssertEqual(location.copyName, url.pathExtension.isEmpty ? "\(base) copy" : "\(base) copy.\(url.pathExtension)",
                           label)
            // Pictures: the same resolved file as with the document URL.
            for raw in ["img/a b.png", "a%20b.png", "../up.png", "/abs/x.png"] {
                XCTAssertEqual(Self.describe(ImageSource.resolve(raw, documentURL: location.contentURL)),
                               Self.describe(ImageSource.resolve(raw, documentURL: url)), "\(label) \(raw)")
            }
            // Print / PDF.
            XCTAssertEqual(ExportDocumentLocation(url: location.contentURL).url, url, label)
            // Links: the window's old expression, and its self check.
            let folder = url.deletingLastPathComponent()
            for raw in ["other.md", "img/a.pdf", "../up.md", "/abs/x.md", "doc.md#install", "#top"] {
                let link = try XCTUnwrap(URL(string: raw.replacingOccurrences(of: " ", with: "%20")))
                let before = link.path.hasPrefix("/") ? URL(fileURLWithPath: link.path)
                    : folder.appendingPathComponent(link.path)
                XCTAssertEqual(location.resolvedLinkTarget(link), before, "\(label) \(raw)")
                XCTAssertEqual(location.isSameDocument(before),
                               before.standardizedFileURL.path == url.standardizedFileURL.path, "\(label) \(raw)")
            }
            // The folder to ask for.
            let picture = folder.appendingPathComponent("img/a.png")
            XCTAssertEqual(FolderAccessBroker.folderToAsk(forFileAt: picture, documentURL: location.contentURL),
                           FolderAccessBroker.folderToAsk(forFileAt: picture, documentURL: url), label)
        }
    }

    /// The watcher of a plain file: one, on the file, for the four events it always had.
    func testAPlainFileIsWatchedExactlyAsBefore() throws {
        XCTAssertEqual(FileWatcher.contentEvents, [.write, .extend, .delete, .rename])
        let file = directory.appendingPathComponent("doc.md")
        try Data("# Doc\n".utf8).write(to: file)
        let watch = DocumentFileWatch()
        watches.append(watch)
        watch.start(DocumentLocation(documentURL: file))
        XCTAssertEqual(watch.watched.map(\.path), [file.path])
        XCTAssertEqual(watch.watched.map(\.events), [FileWatcher.contentEvents])
    }

    // MARK: - The value: a bundle

    func testABundleSeparatesItsIdentityFromItsTextFile() throws {
        let cases: [(URL, String, parent: String, copyName: String)] = [
            (URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle"), "text.md", "/Users/reader/Notes", "X copy.md"),
            (URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle/", isDirectory: true), "text.md",
             "/Users/reader/Notes", "X copy.md"),
            (URL(fileURLWithPath: "/Users/reader/Moje notatki/Zażółć gęślą.textbundle"), "text.md",
             "/Users/reader/Moje notatki", "Zażółć gęślą copy.md"),
            (URL(fileURLWithPath: "/Users/reader/N/Y.textbundle"), "Text.MD", "/Users/reader/N", "Y copy.MD"),
        ]
        for (bundle, name, parent, copyName) in cases {
            let label = bundle.absoluteString
            let location = DocumentLocation(documentURL: bundle, textFileName: name)
            let bundlePath = bundle.standardizedFileURL.path
            XCTAssertTrue(location.isTextBundle, label)
            XCTAssertEqual(location.contentURL.path, bundlePath + "/" + name, label)
            XCTAssertEqual(location.contentURL.lastPathComponent, name, "the name as on disk: \(label)")
            XCTAssertEqual(location.baseFolder.standardizedFileURL.path, bundlePath, label)
            XCTAssertEqual(location.packageURL, bundle, label)
            XCTAssertEqual(location.displayName, bundle.lastPathComponent, "prompts name the bundle: \(label)")
            XCTAssertEqual(location.copyFolder.standardizedFileURL.path, parent, "never inside the package: \(label)")
            XCTAssertEqual(location.copyName, copyName, label)
            // Pictures and links resolve from the bundle.
            guard case .file(let picture)? = ImageSource.resolve("assets/a b.png", documentURL: location.contentURL) else {
                return XCTFail(label)
            }
            XCTAssertEqual(picture.standardizedFileURL.path, bundlePath + "/assets/a b.png", label)
            XCTAssertEqual(location.resolvedLinkTarget(URL(string: "assets/a.pdf")!).standardizedFileURL.path,
                           bundlePath + "/assets/a.pdf", label)
            XCTAssertEqual(location.resolvedLinkTarget(URL(string: "../x.md")!).standardizedFileURL.path,
                           parent + "/x.md", label)
            // `text.md#h` and the bundle itself are this document; a sibling is not.
            XCTAssertTrue(location.isSameDocument(location.resolvedLinkTarget(URL(string: "\(name)#h")!)), label)
            XCTAssertTrue(location.isSameDocument(URL(fileURLWithPath: bundlePath)), label)
            XCTAssertTrue(location.isSameDocument(URL(fileURLWithPath: bundlePath + "/", isDirectory: true)), label)
            XCTAssertFalse(location.isSameDocument(location.resolvedLinkTarget(URL(string: "other.md#h")!)), label)
            // The PDF's own link rule, handed the text file, knows `text.md#x` too.
            XCTAssertEqual(PrintedLinks.sameDocumentFragment(of: URL(string: "\(name)#x")!,
                                                             documentPath: location.contentURL.standardizedFileURL.path),
                           "x", label)
        }
    }

    /// What T1 did with the bundle URL as the base: `assets/a.png` resolved
    /// beside the bundle (a wrong picture when the folder has its own
    /// `assets/`). Control for the case above.
    func testTheBundleURLAsTheBaseWouldResolvePicturesBesideIt() {
        let bundle = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle")
        guard case .file(let picture)? = ImageSource.resolve("assets/a.png", documentURL: bundle) else {
            return XCTFail("a file source")
        }
        XCTAssertEqual(picture.path, "/Users/reader/Notes/assets/a.png")
    }

    // MARK: - Identity: the keys are the bundle's (rows 17-22 unchanged)

    func testTheKeysOfABundleAreTheBundles() {
        let bundle = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle")
        let slashed = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle/", isDirectory: true)
        XCTAssertNotEqual(bundle, slashed, "control: URL equality sees the slash")
        let location = DocumentLocation(documentURL: slashed, textFileName: "text.md")
        // Recents (row 17): one key per document, slash or not; never the text file's.
        XCTAssertEqual(RecentDocumentsStore.fileKey(location.documentURL), RecentDocumentsStore.fileKey(bundle))
        XCTAssertEqual(RecentDocumentsStore.entryURL(location.documentURL), RecentDocumentsStore.entryURL(bundle))
        XCTAssertNotEqual(RecentDocumentsStore.fileKey(location.contentURL), RecentDocumentsStore.fileKey(bundle))
        // Reading place (row 18).
        XCTAssertEqual(ReadingPlaces.key(for: location.documentURL, canonicalPath: nil),
                       ReadingPlaces.key(for: bundle, canonicalPath: nil))
        XCTAssertNotEqual(ReadingPlaces.key(for: location.contentURL, canonicalPath: nil),
                          ReadingPlaces.key(for: bundle, canonicalPath: nil))
        // Cross-document anchors (row 19), the PDF's name (row 22).
        XCTAssertEqual(CrossDocumentAnchors.key(for: location.documentURL), CrossDocumentAnchors.key(for: bundle))
        XCTAssertEqual(location.documentURL.deletingPathExtension().lastPathComponent, "X")
    }

    /// The view hands the IDENTITY to every key and the TEXT FILE to every
    /// disk consumer (pinned on the source: the view cannot run in a test).
    func testTheViewHandsTheIdentityToKeysAndTheTextFileToTheDisk() throws {
        let source = try String(contentsOf: Self.sources.appendingPathComponent("MarkdownView.swift"), encoding: .utf8)
        let all = source.components(separatedBy: "\n")
        func lines(containing marker: String) -> [String] { all.filter { $0.contains(marker) } }
        // Identity.
        for marker in ["RecentDocumentsStore.shared.noteOpened(", "RecentDocumentsStore.shared.documentMoved(",
                       "CrossDocumentAnchors.key(for:", "CrossDocumentAnchors.shared.take(for:",
                       "RecentDocumentsSidebar(theme: theme, currentURL:", "deletingPathExtension().lastPathComponent"] {
            let found = lines(containing: marker)
            XCTAssertFalse(found.isEmpty, marker)
            for line in found { XCTAssertFalse(line.contains("contentURL") || line.contains("location"), line) }
        }
        // Disk: every one goes through the location's text file.
        for marker in ["SandboxAccessManager.shared.setEditing(", "ExportDocumentLocation(url:", "ImageBlockView(url:",
                       "ImageRowView(images:", "requestAccess(forFileAt: finalURL", "watcher.start(", "openInEditor(url"] {
            let found = lines(containing: marker)
            XCTAssertFalse(found.isEmpty, marker)
            for line in found where !line.contains("openInEditor(url") && !line.contains("watcher.start(") {
                XCTAssertTrue(line.contains("location?.contentURL"), line)
            }
        }
        XCTAssertTrue(source.contains("let url = location?.contentURL else { return }"), "the external editor's URL")
        XCTAssertTrue(source.contains("watcher.start(location)"))
        XCTAssertTrue(source.contains("SourceEditSession.Environment(\n            location: location,"))
        XCTAssertTrue(source.contains("SourceEditSession.Environment(location: location)"))
        XCTAssertFalse(source.contains("documentURL.deletingLastPathComponent()"), "no base folder of its own")
        XCTAssertFalse(source.contains("MarkdownFileKind.isMarkdown(finalURL)"))
        XCTAssertTrue(source.contains("LocalLinkOpening.opening(for: finalURL)"))
        XCTAssertTrue(source.contains("CrossDocumentAnchors.shared.request(fragment, for: document)"))
        XCTAssertTrue(source.contains("DocumentOpener.open(document)"))
        XCTAssertFalse(source.contains("DocumentOpener.open(finalURL)"), "never the unchecked bundle")
        // Leaving Source Edit hands the file back to the watch (rev-b2 finding 1).
        XCTAssertTrue(source.contains("if !active { fileWatcher?.ownershipEnded() }"))
    }

    /// `QuickMD/QuickMD`, the app's sources.
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD", isDirectory: true)

    // MARK: - Picking the text file again

    func testTheTextFileIsPickedAgainByTheOneRule() {
        let bundle = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle")
        let location = DocumentLocation(documentURL: bundle, textFileName: "text.md")
        let renamed = location.repicked(among: [(name: "info.json", isRegularFile: true), (name: "assets", isRegularFile: false),
                                                (name: "text.markdown", isRegularFile: true)])
        XCTAssertEqual(renamed?.textFileName, "text.markdown")
        XCTAssertEqual(renamed?.documentURL, bundle, "the identity is kept")
        XCTAssertNil(location.repicked(among: [(name: "text.md", isRegularFile: true)]), "the same file: nothing to follow")
        XCTAssertNil(location.repicked(among: [(name: "info.json", isRegularFile: true)]), "none qualifies")
        XCTAssertNil(location.repicked(among: [(name: "text.mkd", isRegularFile: false)]), "a folder is never the text")
        XCTAssertEqual(location.repicked(among: [(name: "text.md", isRegularFile: false),
                                                 (name: "text.mkd", isRegularFile: true)])?.textFileName, "text.mkd")
        XCTAssertNil(DocumentLocation(documentURL: URL(fileURLWithPath: "/a/doc.md"))
            .repicked(among: [(name: "text.md", isRegularFile: true)]), "a plain file is never re-picked")
    }

    /// The listing is the top level only, names and kinds by `lstat`.
    func testTheTopLevelListingIsNamesAndKindsOnly() throws {
        let bundle = try makeBundle("L.textbundle", text: "# L\n")
        try Data("{}".utf8).write(to: bundle.appendingPathComponent("info.json"))
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("deep".utf8).write(to: bundle.appendingPathComponent("assets/text.markdown"))
        try FileManager.default.createSymbolicLink(at: bundle.appendingPathComponent("text.mdown"),
                                                   withDestinationURL: bundle.appendingPathComponent("text.md"))
        let children = try XCTUnwrap(TextBundle.topLevelChildren(of: bundle))
        let kinds = Dictionary(uniqueKeysWithValues: children.map { ($0.name, $0.isRegularFile) })
        XCTAssertEqual(kinds, ["text.md": true, "info.json": true, "assets": false, "text.mdown": false])
        XCTAssertNil(TextBundle.topLevelChildren(of: directory.appendingPathComponent("Missing.textbundle")))
        // The rule over it: a symbolic link is never the text (as with FileWrapper).
        try FileManager.default.removeItem(at: bundle.appendingPathComponent("text.md"))
        XCTAssertNil(TextBundle.textFileName(among: try XCTUnwrap(TextBundle.topLevelChildren(of: bundle))))
    }

    // MARK: - Watching the text file (real files)

    func testABundleWatchesItsTextFileAndThePackageForIdentityOnly() throws {
        XCTAssertEqual(FileWatcher.identityEvents, [.delete, .rename])
        XCTAssertFalse(FileWatcher.identityEvents.contains(.write), "an entry added to the package reads nothing")
        let bundle = try makeBundle("W.textbundle", text: "# W\n")
        let location = DocumentLocation(documentURL: bundle, textFileName: "text.md")
        let watch = DocumentFileWatch()
        watches.append(watch)
        watch.start(location)
        XCTAssertEqual(watch.watched.map(\.path), [location.contentURL.path, bundle.path])
        XCTAssertEqual(watch.watched.map(\.events), [FileWatcher.contentEvents, FileWatcher.identityEvents])
    }

    func testAnInPlaceWriteOfTheTextFileIsSeen() throws {
        let bundle = try makeBundle("A.textbundle", text: "# A\n")
        let recorder = watch(bundle)
        let changed = expectation(description: "onChange")
        changed.assertForOverFulfill = false
        recorder.onChange = { _ in changed.fulfill() }
        let handle = try FileHandle(forWritingTo: bundle.appendingPathComponent("text.md"))
        handle.seekToEndOfFile()
        handle.write(Data("more\n".utf8))
        try handle.close()
        wait(for: [changed], timeout: Self.timeout)
        XCTAssertEqual(recorder.missing, 0)
    }

    func testAnAtomicSaveOfTheTextFileIsSeen() throws {
        let bundle = try makeBundle("B.textbundle", text: "# B\n")
        let recorder = watch(bundle)
        let changed = expectation(description: "onChange")
        changed.assertForOverFulfill = false
        recorder.onChange = { location in
            if (try? String(contentsOf: location.contentURL, encoding: .utf8)) == "saved\n" { changed.fulfill() }
        }
        try "saved\n".write(to: bundle.appendingPathComponent("text.md"), atomically: true, encoding: .utf8)
        wait(for: [changed], timeout: Self.timeout)
        XCTAssertEqual(recorder.missing, 0, "an atomic save is not a missing file")
    }

    /// The whole package swapped at its path, the old one KEPT (renamed
    /// away): the old text.md's descriptor sees nothing, the package's does.
    /// The new package's text is read, and its text file is watched from then on.
    func testAPackageSwappedAtItsPathIsFollowed() throws {
        let bundle = try makeBundle("C.textbundle", text: "old\n")
        let recorder = watch(bundle)
        let swapped = expectation(description: "the new package's text")
        swapped.assertForOverFulfill = false
        recorder.onChange = { location in
            if (try? String(contentsOf: location.contentURL, encoding: .utf8)) == "new\n" { swapped.fulfill() }
        }
        let staging = directory.appendingPathComponent("staging", isDirectory: true)
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let replacement = staging.appendingPathComponent("C.textbundle", isDirectory: true)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        try Data("new\n".utf8).write(to: replacement.appendingPathComponent("text.md"))
        try FileManager.default.moveItem(at: bundle, to: directory.appendingPathComponent("C-old.textbundle"))
        try FileManager.default.moveItem(at: replacement, to: bundle)
        wait(for: [swapped], timeout: Self.timeout)

        // Re-armed on the NEW text file: an in-place write to it is seen.
        let rewritten = expectation(description: "a write to the new text file")
        rewritten.assertForOverFulfill = false
        recorder.onChange = { location in
            if (try? String(contentsOf: location.contentURL, encoding: .utf8)) == "new\nmore\n" { rewritten.fulfill() }
        }
        let handle = try FileHandle(forWritingTo: bundle.appendingPathComponent("text.md"))
        handle.seekToEndOfFile()
        handle.write(Data("more\n".utf8))
        try handle.close()
        wait(for: [rewritten], timeout: Self.timeout)
    }

    /// A swapped package whose text file has another name: followed.
    func testASwappedPackageWithAnotherTextFileIsFollowed() throws {
        let bundle = try makeBundle("D.textbundle", text: "old\n")
        let recorder = watch(bundle)
        let followed = expectation(description: "location change")
        followed.assertForOverFulfill = false
        recorder.onLocationChange = { location in
            if location.textFileName == "text.markdown" { followed.fulfill() }
        }
        let replacement = directory.appendingPathComponent("staging-D", isDirectory: true)
        try FileManager.default.createDirectory(at: replacement, withIntermediateDirectories: true)
        try Data("long\n".utf8).write(to: replacement.appendingPathComponent("text.markdown"))
        try FileManager.default.moveItem(at: bundle, to: directory.appendingPathComponent("D-old.textbundle"))
        try FileManager.default.moveItem(at: replacement, to: bundle)
        wait(for: [followed], timeout: Self.timeout)
        XCTAssertEqual(recorder.watch.location?.contentURL.lastPathComponent, "text.markdown")
    }

    /// Another app renamed text.md -> text.markdown: picked again, no banner.
    func testATextFileRenamedByAnotherAppIsPickedAgain() throws {
        let bundle = try makeBundle("E.textbundle", text: "# E\n")
        let recorder = watch(bundle)
        let followed = expectation(description: "location change")
        let read = expectation(description: "onChange with the new location")
        read.assertForOverFulfill = false
        recorder.onLocationChange = { location in
            XCTAssertEqual(location.textFileName, "text.markdown")
            followed.fulfill()
        }
        recorder.onChange = { location in
            if location.textFileName == "text.markdown" { read.fulfill() }
        }
        try FileManager.default.moveItem(at: bundle.appendingPathComponent("text.md"),
                                         to: bundle.appendingPathComponent("text.markdown"))
        wait(for: [followed, read], timeout: Self.timeout)
        XCTAssertEqual(recorder.missing, 0, "no missing banner")
        XCTAssertEqual(recorder.watch.watched.first?.path, bundle.appendingPathComponent("text.markdown").path)
    }

    /// While Source Edit owns the file nothing is picked again: the banner.
    func testNothingIsPickedAgainWhileTheFileIsOwned() throws {
        let bundle = try makeBundle("F.textbundle", text: "# F\n")
        let recorder = watch(bundle, mayRepick: false)
        let missing = expectation(description: "missing")
        recorder.onMissing = { missing.fulfill() }
        recorder.onLocationChange = { _ in XCTFail("no pick while owned") }
        try FileManager.default.moveItem(at: bundle.appendingPathComponent("text.md"),
                                         to: bundle.appendingPathComponent("text.markdown"))
        wait(for: [missing], timeout: Self.timeout)
        XCTAssertEqual(recorder.watch.location?.textFileName, "text.md")
    }

    /// rev-b2 finding 1, the reviewer's sequence: Source Edit owns the text
    /// file, another app renames it (the banner, nothing picked), Source Edit
    /// ends: the file is picked again AT ONCE (read, so the banner goes), and
    /// a later write to the new name is seen. No wait for "nothing happens":
    /// the pick and the read happen inside `ownershipEnded`.
    func testATextFileRenamedWhileOwnedIsPickedWhenEditingEnds() throws {
        let bundle = try makeBundle("R.textbundle", text: "# R\n")
        var owned = true
        let recorder = Recorder(watch: DocumentFileWatch())
        recorder.attach()
        recorder.watch.mayRepick = { !owned }
        recorders.append(recorder)
        watches.append(recorder.watch)
        recorder.watch.start(DocumentLocation(documentURL: bundle, textFileName: "text.md"))
        let missing = expectation(description: "missing while owned")
        recorder.onMissing = { missing.fulfill() }
        let renamed = bundle.appendingPathComponent("text.markdown")
        try FileManager.default.moveItem(at: bundle.appendingPathComponent("text.md"), to: renamed)
        wait(for: [missing], timeout: Self.timeout)
        XCTAssertEqual(recorder.watch.location?.textFileName, "text.md", "nothing picked while owned")

        recorder.onMissing = {}
        var picked: [String?] = []
        var read: [String?] = []
        recorder.onLocationChange = { picked.append($0.textFileName) }
        recorder.onChange = { read.append($0.textFileName) }
        owned = false
        recorder.watch.ownershipEnded()
        XCTAssertEqual(picked, ["text.markdown"], "picked at once")
        XCTAssertEqual(read, ["text.markdown"], "and read: the banner goes")
        XCTAssertEqual(recorder.missing, 1, "no second banner")
        XCTAssertEqual(recorder.watch.watched.first?.path, renamed.path)

        let written = expectation(description: "a write to the new name")
        written.assertForOverFulfill = false
        recorder.onChange = { location in
            if (try? String(contentsOf: location.contentURL, encoding: .utf8)) == "# R\nmore\n" { written.fulfill() }
        }
        let handle = try FileHandle(forWritingTo: renamed)
        handle.seekToEndOfFile()
        handle.write(Data("more\n".utf8))
        try handle.close()
        wait(for: [written], timeout: Self.timeout)
    }

    /// `ownershipEnded` starts nothing over for a plain file (its banner is
    /// true) or a text file that is there. A start over would report a
    /// missing plain file again at once (inside the call): counted.
    func testOwnershipEndedLeavesAPlainFileAndAPresentTextFileAlone() throws {
        let file = directory.appendingPathComponent("plain.md")
        try Data("# P\n".utf8).write(to: file)
        let recorder = Recorder(watch: DocumentFileWatch())
        recorder.attach()
        recorders.append(recorder)
        watches.append(recorder.watch)
        recorder.watch.start(DocumentLocation(documentURL: file))
        let missing = expectation(description: "missing")
        recorder.onMissing = { missing.fulfill() }
        try FileManager.default.removeItem(at: file)
        wait(for: [missing], timeout: Self.timeout)
        recorder.onMissing = {}
        recorder.watch.ownershipEnded()
        XCTAssertEqual(recorder.missing, 1, "a plain file is not started over")

        let bundle = try makeBundle("S.textbundle", text: "# S\n")
        let present = watch(bundle)
        var events = 0
        present.onChange = { _ in events += 1 }
        present.onLocationChange = { _ in events += 1 }
        present.watch.ownershipEnded()
        XCTAssertEqual(events, 0, "a text file that is there is not read again")
        XCTAssertEqual(present.missing, 0)
    }

    func testADeletedBundleIsMissing() throws {
        let bundle = try makeBundle("G.textbundle", text: "# G\n")
        let recorder = watch(bundle)
        let missing = expectation(description: "missing")
        missing.assertForOverFulfill = false
        recorder.onMissing = { missing.fulfill() }
        try FileManager.default.removeItem(at: bundle)
        wait(for: [missing], timeout: Self.timeout)
    }

    /// Starting on a bundle whose text file is already gone (⌘R after a
    /// rename the watcher did not see) picks it inside `start`.
    func testStartingOnAGoneTextFilePicksAgain() throws {
        let bundle = try makeBundle("H.textbundle", text: "# H\n")
        try FileManager.default.moveItem(at: bundle.appendingPathComponent("text.md"),
                                         to: bundle.appendingPathComponent("text.mkd"))
        let recorder = Recorder(watch: DocumentFileWatch())
        var picked: [String?] = []
        recorder.onLocationChange = { picked.append($0.textFileName) }
        recorder.attach()
        watches.append(recorder.watch)
        recorder.watch.start(DocumentLocation(documentURL: bundle, textFileName: "text.md"))
        XCTAssertEqual(picked, ["text.mkd"], "picked synchronously inside start")
        XCTAssertEqual(recorder.missing, 0)
        XCTAssertEqual(recorder.watch.location?.textFileName, "text.mkd")
    }

    // MARK: - Links and the editing registry

    /// Row 11: a link to another TextBundle opens in QuickMD like Markdown;
    /// a link INTO one is the Markdown file it names.
    func testATextBundleLinkOpensInQuickMD() {
        for path in ["/a/Other.textbundle", "/a/Other.TextBundle", "/a/Y.textbundle/text.md", "/a/b.md", "/a/c.MKD"] {
            XCTAssertTrue(LocalLinkOpening.opensInQuickMD(URL(fileURLWithPath: path)), path)
        }
        XCTAssertTrue(LocalLinkOpening.opensInQuickMD(URL(fileURLWithPath: "/a/Other.textbundle/", isDirectory: true)))
        for path in ["/a/b.txt", "/a/b.textpack", "/a/Calculator.app", "/a/b.textbundle.zip", "/a/textbundle", "/a/b.rtfd"] {
            XCTAssertFalse(LocalLinkOpening.opensInQuickMD(URL(fileURLWithPath: path)), path)
        }
        XCTAssertFalse(MarkdownFileKind.extensions.contains("textbundle"), "the listing's predicate is not widened")
        XCTAssertFalse(MarkdownFileKind.isMarkdown(URL(fileURLWithPath: "/a/Other.textbundle")))
    }

    /// Row 13: the URL the view registers for "being edited" is the URL its
    /// pictures and links ask with; the identity would not match.
    func testTheEditingRegistryAndThePicturesUseOneURL() {
        let location = DocumentLocation(documentURL: URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle"),
                                        textFileName: "text.md")
        var registry = SourceEditRegistry()
        let token = UUID()
        registry.set(location.contentURL, window: token, active: true)
        XCTAssertTrue(registry.isEditing(location.contentURL))
        XCTAssertFalse(registry.isEditing(location.documentURL), "control: the bundle URL is another key")
        registry.set(nil, window: token, active: false)
        XCTAssertFalse(registry.isEditing(location.contentURL))
    }

    /// Row 16: the open document's row in the recent list is found with or
    /// without a trailing slash on the window's URL.
    func testTheCurrentRowIsFoundWithOrWithoutATrailingSlash() {
        let bundle = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle")
        let slashed = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle/", isDirectory: true)
        let row = RecentDocumentsStore.entryURL(bundle)
        XCTAssertNotEqual(slashed.standardizedFileURL, row.standardizedFileURL, "control: what the list compared")
        XCTAssertTrue(RecentDocumentsStore.isSameDocument(slashed, row))
        XCTAssertTrue(RecentDocumentsStore.isSameDocument(bundle, row))
        XCTAssertFalse(RecentDocumentsStore.isSameDocument(nil, row))
        XCTAssertFalse(RecentDocumentsStore.isSameDocument(URL(fileURLWithPath: "/Users/reader/Notes/Y.textbundle"), row))
        let plain = URL(fileURLWithPath: "/Users/reader/doc.md")
        XCTAssertTrue(RecentDocumentsStore.isSameDocument(plain, RecentDocumentsStore.entryURL(plain)))
    }

    // MARK: - Helpers

    /// `ImageSource` is not Equatable: its file URL byte for byte.
    private static func describe(_ source: ImageSource?) -> String {
        guard let source else { return "nil" }
        if case .file(let url) = source { return "file " + url.absoluteString }
        return "other \(source)"
    }

    private func makeBundle(_ name: String, text: String) throws -> URL {
        let bundle = directory.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: bundle.appendingPathComponent("text.md"))
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: bundle.appendingPathComponent("assets/a.png"))
        return bundle
    }

    /// The watch's callbacks, settable per test after the start.
    private final class Recorder {
        let watch: DocumentFileWatch
        var onChange: (DocumentLocation) -> Void = { _ in }
        var onLocationChange: (DocumentLocation) -> Void = { _ in }
        var onMissing: () -> Void = {}
        var missing = 0

        init(watch: DocumentFileWatch) { self.watch = watch }

        func attach() {
            watch.onChange = { [unowned self] in self.onChange($0) }
            watch.onLocationChange = { [unowned self] in self.onLocationChange($0) }
            watch.onFileMissing = { [unowned self] in
                self.missing += 1
                self.onMissing()
            }
        }
    }

    private var recorders: [Recorder] = []

    private func watch(_ bundle: URL, mayRepick: Bool = true) -> Recorder {
        let recorder = Recorder(watch: DocumentFileWatch())
        recorder.attach()
        recorder.watch.mayRepick = { mayRepick }
        recorders.append(recorder)
        watches.append(recorder.watch)
        recorder.watch.start(DocumentLocation(documentURL: bundle, textFileName: "text.md"))
        return recorder
    }
}
