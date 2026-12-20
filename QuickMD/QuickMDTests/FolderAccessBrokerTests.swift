import XCTest

/// `FolderAccessBroker`: the sandboxed build asks for folder access at most
/// once per folder per session, for the document's folder, covers
/// subfolders, shares one panel, and the unsandboxed build never asks.
/// Panels, bookmarks and readiness are injected (a recording fake).
@MainActor
final class FolderAccessBrokerTests: XCTestCase {

    /// The fake world: which folders have saved bookmarks, what the panel
    /// answers, and what was asked.
    private final class World {
        var saved: [URL] = []
        var answer: (URL) -> URL? = { _ in nil }
        var prompts: [String] = []
        /// Why each panel asked, in order (its message).
        var purposes: [FolderAccessBroker.Purpose] = []
        var granted: [URL] = []
        var restored: [URL] = []
        var saves: [URL] = []
        /// Panels held back until the test releases them (all of them: a
        /// broken coalescing must FAIL by its prompt count, never hang).
        var gates: [CheckedContinuation<Void, Never>] = []
        var holdPanels = false
    }

    /// `restore`: what restoring a saved bookmark does (default: it works).
    private func broker(_ world: World, sandboxed: Bool = true,
                        restore: ((URL) -> FolderAccessBroker.RestoreOutcome)? = nil) -> FolderAccessBroker {
        FolderAccessBroker(environment: .init(
            isSandboxed: sandboxed,
            savedFolders: { world.saved },
            restore: { folder in
                world.restored.append(folder)
                return restore?(folder) ?? .restored
            },
            waitUntilReady: {
                guard world.holdPanels else { return }
                await withCheckedContinuation { world.gates.append($0) }
            },
            prompt: { folder, purpose in
                world.prompts.append(FolderAccessBroker.canonicalPath(folder))
                world.purposes.append(purpose)
                return world.answer(folder)
            },
            save: { folder in world.saves.append(folder); return true },
            didGrant: { world.granted.append($0) }))
    }

    private var root: URL!
    private var document: URL { root.appendingPathComponent("docs/README.md") }
    private func file(_ path: String) -> URL { root.appendingPathComponent(path) }

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderAccessBrokerTests-\(UUID().uuidString)", isDirectory: true)
        for folder in ["docs/badges/deep", "docs/images", "elsewhere"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(folder),
                                                    withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    /// Decline once: no further panel for ten pictures in that folder and
    /// below, all denied.
    func testDeclineOnceThenNeverAgainThisSession() async {
        let world = World()
        let access = broker(world)
        var results: [Bool] = []
        for index in 0..<10 {
            let picture = index % 2 == 0 ? "docs/badges/b\(index).svg" : "docs/badges/deep/b\(index).svg"
            results.append(await access.requestAccess(forFileAt: file(picture), documentURL: document,
                                                      explicit: false))
        }
        XCTAssertEqual(results, Array(repeating: false, count: 10))
        XCTAssertEqual(world.prompts, [FolderAccessBroker.canonicalPath(file("docs"))],
                       "one panel, for the DOCUMENT's folder")
        XCTAssertEqual(access.decision(forFileAt: file("docs/images/x.png"), documentURL: document, explicit: false),
                       .declined, "a sibling subfolder of the declined document folder too")
    }

    /// Granting the document's folder covers its subfolders: no panel for them.
    func testGrantingTheDocumentFolderCoversSubfolders() async {
        let world = World()
        world.answer = { $0 }
        let access = broker(world)
        let first = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                               explicit: false)
        XCTAssertTrue(first)
        for picture in ["docs/badges/b.svg", "docs/badges/deep/c.svg", "docs/images/d.png", "docs/e.png"] {
            let granted = await access.requestAccess(forFileAt: file(picture), documentURL: document, explicit: false)
            XCTAssertTrue(granted, picture)
        }
        XCTAssertEqual(world.prompts.count, 1)
        XCTAssertEqual(world.granted.map(FolderAccessBroker.canonicalPath), [FolderAccessBroker.canonicalPath(file("docs"))])
        // Outside the document's folder: its own folder is asked for.
        _ = await access.requestAccess(forFileAt: file("elsewhere/x.png"), documentURL: document, explicit: false)
        XCTAssertEqual(world.prompts.last, FolderAccessBroker.canonicalPath(file("elsewhere")))
    }

    /// The explicit Grant asks again after a decline, and a grant clears it.
    func testExplicitGrantAsksAgainAfterADecline() async {
        let world = World()
        let access = broker(world)
        let declined = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                  explicit: false)
        XCTAssertFalse(declined)
        world.answer = { $0 }
        let quiet = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                               explicit: false)
        XCTAssertFalse(quiet, "not explicit: still declined, no panel")
        XCTAssertEqual(world.prompts.count, 1)
        let explicit = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                  explicit: true)
        XCTAssertTrue(explicit)
        XCTAssertEqual(world.prompts.count, 2)
        XCTAssertTrue(access.declinedFolders.isEmpty, "the grant cleared the decline it covers")
    }

    /// Two pictures asking while the panel is up share its answer.
    func testConcurrentRequestsShareOnePanel() async {
        let world = World()
        world.holdPanels = true
        world.answer = { $0 }
        let access = broker(world)
        async let first = access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                               explicit: false)
        async let second = access.requestAccess(forFileAt: file("docs/images/b.png"), documentURL: document,
                                                explicit: false)
        // Let both start; then answer the panel(s).
        for _ in 0..<50 { await Task.yield() }
        world.holdPanels = false
        world.gates.forEach { $0.resume() }
        world.gates.removeAll()
        let results = await [first, second]
        XCTAssertEqual(results, [true, true])
        XCTAssertEqual(world.prompts.count, 1)
    }

    /// A saved bookmark for an ANCESTOR serves the file, through `/tmp` vs
    /// `/private/tmp` style symlinks; no panel.
    func testSavedBookmarkOfAnAncestorIsRestoredWithoutAPanel() async {
        let world = World()
        let real = FolderAccessBroker.canonicalPath(file("docs"))
        // The temp directory lives under a symlink (`/var` → `/private/var`):
        // save the unresolved form, ask with the resolved one.
        world.saved = [file("docs")]
        let access = broker(world)
        let granted = await access.requestAccess(forFileAt: URL(fileURLWithPath: real + "/badges/deep/x.svg"),
                                                 documentURL: document, explicit: false)
        XCTAssertTrue(granted)
        XCTAssertTrue(world.prompts.isEmpty)
        XCTAssertEqual(world.restored.count, 1)
        XCTAssertTrue(access.restoreWithoutAsking(forFileAt: file("docs/images/y.png")))
        XCTAssertFalse(access.restoreWithoutAsking(forFileAt: file("elsewhere/z.png")))
        XCTAssertTrue(world.prompts.isEmpty, "print never asks")
    }

    /// The GitHub/Homebrew build (no sandbox) never asks.
    func testUnsandboxedNeverAsks() async {
        let world = World()
        world.answer = { $0 }
        let access = broker(world, sandboxed: false)
        let granted = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                 explicit: true)
        XCTAssertFalse(granted)
        XCTAssertTrue(world.prompts.isEmpty)
    }

    /// Source Edit (1.18.1): the press asks for the document's folder with
    /// its own message, even after the folder was declined for a picture
    /// (explicit); a picture's panel keeps its message.
    func testEditAccessAsksForTheDocumentsFolderAndSaysWhy() async {
        let world = World()
        let access = broker(world)
        let picture = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                 explicit: false)
        XCTAssertFalse(picture)
        world.answer = { $0 }
        let edit = await access.requestEditAccess(forFileAt: document, documentName: "README.md")
        XCTAssertEqual(edit, .granted)
        let docs = FolderAccessBroker.canonicalPath(file("docs"))
        XCTAssertEqual(world.prompts, [docs, docs])
        XCTAssertEqual(world.purposes, [.localFiles, .editing(documentName: "README.md")])
        XCTAssertTrue(access.declinedFolders.isEmpty, "the grant cleared the picture's decline")
        let second = await access.requestEditAccess(forFileAt: file("docs/other.md"), documentName: "other.md")
        XCTAssertEqual(second, .granted)
        XCTAssertEqual(world.prompts.count, 2, "a second document in the granted folder asks nothing")
    }

    /// One panel at a time: a press while a picture's panel for the same
    /// folder is up takes that panel's answer, granted or declined. Driven
    /// by conditions, not by a number of yields (rule 28): the picture's
    /// panel is held at its gate before the press starts, and the press
    /// waits for that panel before the gate opens (else, on a starved
    /// thread, the declined panel could end first and the press, explicit,
    /// would rightly ask again).
    func testEditAccessSharesAPanelThatIsUp() async {
        for grants in [true, false] {
            let world = World()
            world.holdPanels = true
            world.answer = { grants ? $0 : nil }
            let access = broker(world)
            async let picture = access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                     explicit: false)
            await until("the picture's panel is up") { world.gates.count == 1 }
            // The press runs on the main actor from its first line to its
            // wait for the panel up, with no suspension in between: once it
            // has started, it waits for that panel.
            let pressed = Flag()
            let edit = Task { @MainActor in
                pressed.isSet = true
                return await access.requestEditAccess(forFileAt: document, documentName: "README.md")
            }
            await until("the press waits for the panel") { pressed.isSet }
            world.holdPanels = false
            world.gates.forEach { $0.resume() }
            world.gates.removeAll()
            let results = await (picture, edit.value)
            XCTAssertEqual(results.0, grants)
            XCTAssertEqual(results.1, grants ? .granted : .declined)
            XCTAssertEqual(world.prompts.count, 1, "one panel")
        }
    }

    private final class Flag { var isSet = false }

    /// Waits until `condition` holds; the deadline is an upper bound only (a
    /// passing wait ends as soon as it holds). Fails the test when it never does.
    private func until(_ what: String, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(15)
        while !condition() {
            guard Date() < deadline else {
                XCTFail("never: \(what)")
                return
            }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
    }

    /// Unsandboxed: the edit request never asks.
    func testEditAccessUnsandboxedNeverAsks() async {
        let world = World()
        world.answer = { $0 }
        let edit = await broker(world, sandboxed: false).requestEditAccess(forFileAt: document,
                                                                           documentName: "README.md")
        XCTAssertEqual(edit, .declined)
        XCTAssertTrue(world.prompts.isEmpty)
    }

    func testCoversAndFolderToAsk() {
        XCTAssertTrue(FolderAccessBroker.covers("/a/b", "/a/b/c.png"))
        XCTAssertTrue(FolderAccessBroker.covers("/a/b", "/a/b"))
        XCTAssertFalse(FolderAccessBroker.covers("/a/b", "/a/bc/x.png"), "a prefix of a NAME is not a folder")
        XCTAssertTrue(FolderAccessBroker.covers("/", "/x"))
        XCTAssertEqual(FolderAccessBroker.folderToAsk(forFileAt: file("docs/badges/a.svg"), documentURL: document)?
                        .standardizedFileURL.path, file("docs").standardizedFileURL.path)
        XCTAssertEqual(FolderAccessBroker.folderToAsk(forFileAt: file("elsewhere/a.svg"), documentURL: document)?
                        .standardizedFileURL.path, file("elsewhere").standardizedFileURL.path)
        XCTAssertEqual(FolderAccessBroker.folderToAsk(forFileAt: file("elsewhere/a.svg"), documentURL: nil)?
                        .standardizedFileURL.path, file("elsewhere").standardizedFileURL.path)
    }

    /// A TextBundle (#73) is a package: a panel shows it as a file, so it is
    /// never the folder asked for, nor any folder inside it. A file inside a
    /// bundle the app already reads (it opened it) asks for nothing at all.
    func testATextBundleIsNeverTheFolderAsked() {
        let notes = URL(fileURLWithPath: "/Users/reader/Notes", isDirectory: true)
        let bundle = notes.appendingPathComponent("Zażółć notes.textbundle", isDirectory: true)
        let text = bundle.appendingPathComponent("text.md")
        let readable: (String) -> Bool = { _ in true }
        let unreadable: (String) -> Bool = { _ in false }
        func ask(_ file: URL, _ document: URL?, _ isReadable: @escaping (String) -> Bool) -> String? {
            FolderAccessBroker.folderToAsk(forFileAt: file, documentURL: document, isReadable: isReadable)?
                .standardizedFileURL.path
        }
        // `../x.png` beside the bundle: the folder that holds it, as for a .md there.
        XCTAssertEqual(ask(notes.appendingPathComponent("x.png"), text, readable), notes.path)
        XCTAssertEqual(ask(notes.appendingPathComponent("x.png"), text, unreadable), notes.path)
        // Its own assets, the bundle opened (readable): nothing to ask.
        XCTAssertNil(ask(bundle.appendingPathComponent("assets/a.png"), text, readable))
        XCTAssertNil(ask(bundle.appendingPathComponent("assets/deep/b.png"), text, readable))
        // text.md opened on its own (the app has only that file): the bundle's folder.
        XCTAssertEqual(ask(bundle.appendingPathComponent("assets/a.png"), text, unreadable), notes.path)
        // A picture in ANOTHER bundle: the folder that holds that one, or
        // nothing when the app already reads it.
        let other = URL(fileURLWithPath: "/Volumes/Disk/Other.TEXTBUNDLE/assets/c.png")
        XCTAssertEqual(ask(other, text, unreadable), "/Volumes/Disk")
        XCTAssertNil(ask(other, text, readable))
        // A folder inside a bundle that is not the document's: lifted too.
        XCTAssertEqual(ask(bundle.appendingPathComponent("assets/deep/b.png"),
                           URL(fileURLWithPath: "/Elsewhere/doc.md"), unreadable), notes.path)
        // Nested by mistake: the OUTERMOST, so the answer is never inside a package.
        XCTAssertEqual(ask(bundle.appendingPathComponent("In.textbundle/assets/d.png"), nil, unreadable), notes.path)
        // Control: plain documents ask exactly as before (no bundle on the way).
        let doc = notes.appendingPathComponent("doc.md")
        XCTAssertEqual(ask(notes.appendingPathComponent("img/a.png"), doc, readable), notes.path)
        XCTAssertEqual(ask(URL(fileURLWithPath: "/Elsewhere/b.png"), doc, readable), "/Elsewhere")
        XCTAssertEqual(ask(notes.appendingPathComponent("Y.textbundle/assets/a.png"), doc, readable), notes.path,
                       "covered by the .md's own folder: that folder, never the bundle")
        XCTAssertEqual(ask(URL(fileURLWithPath: "/Elsewhere/b.png"), nil, unreadable), "/Elsewhere")
    }

    /// A picture asks for access FIRST, so a saved grant
    /// covering a picture inside a bundle the app reads (`folderToAsk` nil)
    /// is restored; deciding the card before asking skipped it. Refused:
    /// the plain error where no panel helps, else the card.
    func testAPictureRestoresASavedGrantEvenWhereNoPanelCouldHelp() async throws {
        let bundle = file("docs/Notes.textbundle")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("assets"),
                                                withIntermediateDirectories: true)
        let text = bundle.appendingPathComponent("text.md")
        let picture = bundle.appendingPathComponent("assets/a.png")
        XCTAssertNil(FolderAccessBroker.folderToAsk(forFileAt: picture, documentURL: text),
                     "precondition: the test process reads the bundle, so no panel could help")
        let world = World()
        world.saved = [file("docs")]
        var access = broker(world)
        let saved = await access.pictureAccess(forFileAt: picture, documentURL: text, explicit: false)
        XCTAssertEqual(saved, .granted)
        XCTAssertEqual(world.restored.map(FolderAccessBroker.canonicalPath),
                       [FolderAccessBroker.canonicalPath(file("docs"))], "the saved grant was restored")
        XCTAssertTrue(world.prompts.isEmpty)

        // Nothing saved: refused without a panel, and the plain error.
        let bare = World()
        access = broker(bare)
        let plain = await access.pictureAccess(forFileAt: picture, documentURL: text, explicit: true)
        XCTAssertEqual(plain, .plainError)
        XCTAssertTrue(bare.prompts.isEmpty)
        XCTAssertTrue(bare.restored.isEmpty)
        // A picture a panel could grant, declined: the card.
        let card = await access.pictureAccess(forFileAt: file("elsewhere/b.png"), documentURL: text, explicit: false)
        XCTAssertEqual(card, .grantCard)
        XCTAssertEqual(bare.prompts, [FolderAccessBroker.canonicalPath(file("elsewhere"))])

        // The view asks through it, with no pre-check of its own (pinned on
        // the source: the view cannot run in a test).
        let view = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/Views/ImageBlockView.swift"),
                              encoding: .utf8)
        XCTAssertTrue(view.contains("SandboxAccessManager.shared.pictureAccess("))
        XCTAssertFalse(view.contains("folderToAsk("), "the view decides nothing before asking")
    }

    /// Never a folder inside ANY package, not only a
    /// TextBundle. On a real tree the system answers (`.isPackageKey`): an
    /// `.app` and an `.rtfd` are packages on every Mac; a folder whose name
    /// only has a dot is not. The lift goes to the folder holding the
    /// OUTERMOST package, and a package the app reads asks for nothing.
    func testAFolderInsideAnyPackageIsLiftedOutOfIt() throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("FolderAccessBrokerTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let app = root.appendingPathComponent("Tool.app", isDirectory: true)
        let help = app.appendingPathComponent("Contents/Resources/Help.textbundle/assets", isDirectory: true)
        let rtfd = root.appendingPathComponent("Letter.rtfd", isDirectory: true)
        let dotted = root.appendingPathComponent("v1.2", isDirectory: true)
        for folder in [help, rtfd, dotted] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        }
        XCTAssertTrue(FolderAccessBroker.isPackage(app), "precondition: the system calls an .app a package")
        XCTAssertTrue(FolderAccessBroker.isPackage(rtfd), "precondition: and an .rtfd")
        XCTAssertFalse(FolderAccessBroker.isPackage(dotted))
        XCTAssertFalse(FolderAccessBroker.isPackage(root.appendingPathComponent("gone.app")), "nothing there: no")
        let unreadable: (String) -> Bool = { _ in false }
        let readable: (String) -> Bool = { _ in true }
        func ask(_ file: URL, _ document: URL?, _ isReadable: @escaping (String) -> Bool) -> String? {
            FolderAccessBroker.folderToAsk(forFileAt: file, documentURL: document, isReadable: isReadable)?
                .standardizedFileURL.path
        }
        let rootPath = root.standardizedFileURL.path
        // A picture deep in an app (through a TextBundle inside it): the
        // folder that holds the APP, the outermost package.
        XCTAssertEqual(ask(help.appendingPathComponent("a.png"), nil, unreadable), rootPath)
        XCTAssertEqual(ask(app.appendingPathComponent("Contents/Resources/b.png"), nil, unreadable), rootPath)
        XCTAssertEqual(ask(rtfd.appendingPathComponent("c.png"), nil, unreadable), rootPath)
        // A document inside a package: its folder would be in the package too.
        let readme = app.appendingPathComponent("Contents/Resources/README.md")
        XCTAssertEqual(ask(app.appendingPathComponent("Contents/Resources/img/d.png"), readme, unreadable), rootPath)
        // The app reads the package: nothing a panel could add.
        XCTAssertNil(ask(rtfd.appendingPathComponent("c.png"), nil, readable))
        // Control: a folder with a dot is a folder.
        XCTAssertEqual(ask(dotted.appendingPathComponent("e.png"), nil, unreadable),
                       dotted.standardizedFileURL.path)
        // The walk itself, with the answer injected (no host knowledge):
        // the first package from the root down wins.
        let byName: (URL) -> Bool = { $0.pathExtension == "plug" }
        XCTAssertEqual(FolderAccessBroker.folderToAsk(
                           forFileAt: URL(fileURLWithPath: "/a/Outer.plug/b/Inner.plug/c/f.png"), documentURL: nil,
                           isReadable: unreadable, isPackage: byName)?.path, "/a")
        XCTAssertEqual(FolderAccessBroker.folderToAsk(
                           forFileAt: URL(fileURLWithPath: "/a/b/f.png"), documentURL: nil,
                           isReadable: unreadable, isPackage: byName)?.path, "/a/b")
    }

    /// Through the broker: a picture inside the bundle the window shows never
    /// raises a panel (the test process reads the bundle, as the app reads a
    /// package it opened); `../x.png` asks for the bundle's folder, once.
    func testAPictureInsideTheOpenedBundleNeverAsksAndOneBesideItAsksForItsFolder() async throws {
        let bundle = file("docs/Notes.textbundle")
        try FileManager.default.createDirectory(at: bundle.appendingPathComponent("assets"),
                                                withIntermediateDirectories: true)
        let text = bundle.appendingPathComponent("text.md")
        let world = World()
        let access = broker(world)
        let inside = await access.requestAccess(forFileAt: bundle.appendingPathComponent("assets/a.png"),
                                                documentURL: text, explicit: true)
        XCTAssertFalse(inside)
        XCTAssertTrue(world.prompts.isEmpty, "no panel for a file in the opened bundle, not even on a click")
        let beside = await access.requestAccess(forFileAt: file("docs/x.png"), documentURL: text, explicit: false)
        XCTAssertFalse(beside, "declined: the World answers nil")
        XCTAssertEqual(world.prompts, [FolderAccessBroker.canonicalPath(file("docs"))])
    }

    /// Source Edit (seam review S1): an automatic request may not ask —
    /// no panel, nothing marked declined — and the explicit Grant still asks.
    func testAutomaticRequestsDuringSourceEditNeverAsk() async {
        let world = World()
        world.answer = { $0 }
        let access = broker(world)
        for _ in 0..<5 {
            let shown = await access.requestAccess(forFileAt: file("docs/assets/x.png"), documentURL: document,
                                                   explicit: false, mayAsk: false)
            XCTAssertFalse(shown)
        }
        XCTAssertTrue(world.prompts.isEmpty)
        XCTAssertTrue(access.declinedFolders.isEmpty, "not a decline: after editing it may ask")
        let granted = await access.requestAccess(forFileAt: file("docs/assets/x.png"), documentURL: document,
                                                 explicit: true, mayAsk: false)
        XCTAssertTrue(granted)
        XCTAssertEqual(world.prompts.count, 1)
    }

    /// Final review N6: an automatic panel is up (or waiting for the app to
    /// become active) when the reader clicks — the click's explicit request
    /// takes that panel's answer: one click, one panel. A later click asks.
    /// Driven by conditions, not by a number of yields (rule 28), as
    /// `testEditAccessSharesAPanelThatIsUp`: the automatic panel is held at
    /// its gate before the click starts, and the click waits for that panel
    /// before the gate opens (else, on a starved thread, the declined panel
    /// could end first and the click, explicit, would rightly ask again).
    func testExplicitRequestSharesAnAutomaticPanelsAnswer() async {
        let world = World()
        world.holdPanels = true
        let access = broker(world)
        async let automatic = access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                   explicit: false)
        await until("the automatic panel is up") { world.gates.count == 1 }
        // The click runs on the main actor from its first line to its wait
        // for the panel up, with no suspension in between: once it has
        // started, it waits for that panel.
        let clicked = Flag()
        let click = Task { @MainActor in
            clicked.isSet = true
            return await access.requestAccess(forFileAt: file("docs/other.md"), documentURL: document,
                                              explicit: true)
        }
        await until("the click waits for the panel") { clicked.isSet }
        world.holdPanels = false
        world.gates.forEach { $0.resume() }
        world.gates.removeAll()
        let results = await [automatic, click.value]
        XCTAssertEqual(results, [false, false])
        XCTAssertEqual(world.prompts.count, 1, "the click shared the declined panel")
        let again = await access.requestAccess(forFileAt: file("docs/other.md"), documentURL: document,
                                               explicit: true)
        XCTAssertFalse(again)
        XCTAssertEqual(world.prompts.count, 2, "a new click is a new question")
    }

    /// Final review N7: paths are compared as the disk spells them — a
    /// missing file under a symlinked folder (`/var` → `/private/var`) and,
    /// on a case-insensitive volume, `DOCS/` for `docs/`.
    func testCanonicalPathIsTheDiskSpelling() throws {
        let docs = FolderAccessBroker.canonicalPath(file("docs"))
        let missing = FolderAccessBroker.canonicalPath(file("docs/badges/none.svg"))
        XCTAssertTrue(FolderAccessBroker.covers(docs, missing), "\(docs) vs \(missing)")
        XCTAssertTrue(missing.hasSuffix("/badges/none.svg"))
        let caseSensitive = try file("docs").resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames ?? true
        if !caseSensitive {
            XCTAssertEqual(FolderAccessBroker.canonicalPath(file("DOCS/Badges")),
                           FolderAccessBroker.canonicalPath(file("docs/badges")))
            XCTAssertTrue(FolderAccessBroker.covers(docs, FolderAccessBroker.canonicalPath(file("DOCS/x.png"))))
        }
    }

    /// File ▸ Open Folder (#62): the folder chosen in the chooser is a
    /// grant in the sandbox — saved once, its files (and subfolders') are
    /// covered without a panel, a decline below it is cleared, waiting
    /// pictures are told.
    func testAUserChosenFolderCoversItsFilesWithoutAPanel() async {
        let world = World()
        let access = broker(world)
        let declined = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                  explicit: false)
        XCTAssertFalse(declined)
        XCTAssertEqual(world.prompts.count, 1)
        XCTAssertTrue(access.registerUserChosenFolder(file("docs")))
        XCTAssertEqual(world.saves.map(FolderAccessBroker.canonicalPath), [FolderAccessBroker.canonicalPath(file("docs"))])
        XCTAssertEqual(world.granted.map(FolderAccessBroker.canonicalPath), [FolderAccessBroker.canonicalPath(file("docs"))])
        XCTAssertTrue(access.declinedFolders.isEmpty, "the earlier decline below it is cleared")
        for picture in ["docs/badges/a.svg", "docs/images/b.png", "docs/badges/deep/c.svg", "docs/other.md"] {
            let granted = await access.requestAccess(forFileAt: file(picture), documentURL: document, explicit: false)
            XCTAssertTrue(granted, picture)
        }
        let link = await access.requestAccess(forFileAt: file("docs/other.md"), documentURL: document, explicit: true)
        XCTAssertTrue(link, "a link click in the folder does not ask either")
        XCTAssertEqual(world.prompts.count, 1, "no panel after the chooser")
        XCTAssertNotEqual(access.decision(forFileAt: file("elsewhere/x.png"), documentURL: document, explicit: false),
                          .granted, "outside the chosen folder nothing changed")
    }

    /// The same folder chosen three times: one save (one bookmark, one
    /// access start), one grant notice; a different folder still adds, and
    /// coverage / declines are as after one registration.
    func testTheSameChosenFolderRegisteredThreeTimesIsSavedOnce() async {
        let world = World()
        let access = broker(world)
        _ = await access.requestAccess(forFileAt: file("elsewhere/x.png"), documentURL: document, explicit: false)
        XCTAssertEqual(access.declinedFolders.count, 1)
        for _ in 0..<3 { XCTAssertTrue(access.registerUserChosenFolder(file("docs"))) }
        XCTAssertEqual(world.saves.count, 1, "one bookmark, one access start")
        XCTAssertEqual(world.granted.count, 1)
        XCTAssertEqual(access.grantedFolders, [FolderAccessBroker.canonicalPath(file("docs"))])
        XCTAssertEqual(access.declinedFolders.count, 1, "a decline elsewhere stays")
        let covered = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                 explicit: false)
        XCTAssertTrue(covered)
        XCTAssertTrue(access.registerUserChosenFolder(file("elsewhere")))
        XCTAssertEqual(world.saves.count, 2, "a different folder still adds")
        XCTAssertTrue(access.declinedFolders.isEmpty, "its grant clears the decline it covers")
    }

    /// The manager's guard (`saveGrant`): saved under THIS spelling's key
    /// AND active (any spelling of the same folder).
    func testIsActiveGrantNeedsItsOwnKeySavedAndAnActiveAccess() throws {
        let docs = file("docs")
        let alias = file("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: docs)
        let resolved = URL(fileURLWithPath: FolderAccessBroker.canonicalPath(docs))
        XCTAssertTrue(FolderAccessBroker.isActiveGrant(docs, saved: [docs], active: [resolved]),
                      "own key saved; a restored access in the resolved spelling is active")
        XCTAssertTrue(FolderAccessBroker.isActiveGrant(docs, saved: [file("docs/badges/..")], active: [docs]),
                      "`..` standardizes to the same key")
        XCTAssertFalse(FolderAccessBroker.isActiveGrant(alias, saved: [docs], active: [docs]),
                       "another spelling of a granted folder needs its own key")
        XCTAssertFalse(FolderAccessBroker.isActiveGrant(docs, saved: [docs], active: []), "saved, not active")
        XCTAssertFalse(FolderAccessBroker.isActiveGrant(docs, saved: [], active: [docs]), "active, not saved")
        XCTAssertFalse(FolderAccessBroker.isActiveGrant(file("docs/images"), saved: [docs], active: [docs]),
                       "a subfolder is a different folder")
    }

    /// Granted under spelling X by the broker's own panel (a picture's
    /// folder), then chosen as spelling Y (a symlink to it) through Open
    /// Folder: Y is saved under ITS key — the one `restoreAccess(Y)` looks
    /// up at relaunch — so the remembered folder comes back with access.
    /// Y chosen again: no second save.
    func testAChosenFolderInAnotherSpellingIsSavedUnderItsOwnKey() async throws {
        let alias = file("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file("docs"))
        XCTAssertEqual(FolderAccessBroker.canonicalPath(alias), FolderAccessBroker.canonicalPath(file("docs")))
        let world = World()
        world.answer = { $0 }
        let access = broker(world)
        let granted = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                 explicit: false)
        XCTAssertTrue(granted)
        XCTAssertEqual(world.saves.map(FolderAccessBroker.bookmarkKeyPath), [FolderAccessBroker.bookmarkKeyPath(file("docs"))])
        XCTAssertTrue(access.registerUserChosenFolder(alias))
        XCTAssertEqual(world.saves.map(FolderAccessBroker.bookmarkKeyPath),
                       [FolderAccessBroker.bookmarkKeyPath(file("docs")), FolderAccessBroker.bookmarkKeyPath(alias)],
                       "saved under the key restore looks up for the chosen spelling")
        XCTAssertTrue(access.registerUserChosenFolder(alias))
        XCTAssertTrue(access.registerUserChosenFolder(file("docs")))
        XCTAssertEqual(world.saves.count, 2, "each spelling once")
        // A bookmark saved in an earlier launch under Y counts as saved.
        let later = World()
        later.saved = [alias]
        let next = broker(later)
        _ = await next.requestAccess(forFileAt: file("docs/a.png"), documentURL: document, explicit: false)
        XCTAssertTrue(next.registerUserChosenFolder(alias))
        XCTAssertTrue(later.saves.isEmpty, "already under its key from the earlier launch")
    }

    /// A bookmark that failed: it no longer resolves, or it
    /// resolves and access does not start. The BROKER forgets it in its list
    /// for this session (`restore`; `savedFolders(_:forgetting:)`, by
    /// bookmark key only); the fake reports the outcome and forgets nothing
    /// itself. Sequence: Y (a second spelling of X) is remembered from an
    /// earlier launch but fails; a picture under X tries Y, and X is granted
    /// through the panel; then Y is chosen in Open Folder. Y must be saved
    /// again under its own key, or the remembered folder has no bookmark at
    /// the next launch. With the failed key left in the list the
    /// registration returned early (negative control: the forgetting line in
    /// `restore` removed fails here, for both outcomes).
    func testAFailedBookmarkIsForgottenSoItsFolderChosenAgainIsSaved() async throws {
        let alias = file("alias")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: file("docs"))
        for failure in [FolderAccessBroker.RestoreOutcome.unresolvable, .notStarted] {
            let world = World()
            world.saved = [alias]
            world.answer = { $0 }
            let access = broker(world, restore: { _ in failure })
            let granted = await access.requestAccess(forFileAt: file("docs/badges/a.svg"), documentURL: document,
                                                     explicit: false)
            XCTAssertTrue(granted)
            XCTAssertEqual(world.restored.map(FolderAccessBroker.bookmarkKeyPath), [FolderAccessBroker.bookmarkKeyPath(alias)],
                           "\(failure): the failing bookmark was tried")
            XCTAssertEqual(access.savedFolders.map(FolderAccessBroker.bookmarkKeyPath),
                           [FolderAccessBroker.bookmarkKeyPath(file("docs"))],
                           "\(failure): forgotten; the folder granted through the panel is listed")
            XCTAssertTrue(access.registerUserChosenFolder(alias))
            XCTAssertEqual(world.saves.map(FolderAccessBroker.bookmarkKeyPath),
                           [FolderAccessBroker.bookmarkKeyPath(file("docs")), FolderAccessBroker.bookmarkKeyPath(alias)],
                           "\(failure): the chosen spelling is saved again under the key a restore looks up")
        }
    }

    /// File ▸ Open Folder's remembered folder is restored through the broker
    /// too (`SandboxAccessManager.restoreAccess` → `restore`): a bookmark
    /// that fails there is forgotten the same way, and the folder chosen
    /// again is saved. A bookmark that works, or none at all, changes
    /// nothing in the list.
    func testRestoringARememberedFolderForgetsAFailedBookmark() throws {
        for failure in [FolderAccessBroker.RestoreOutcome.unresolvable, .notStarted] {
            let docs = file("docs"), elsewhere = file("elsewhere")
            let world = World()
            world.saved = [docs, elsewhere]
            var outcome = FolderAccessBroker.RestoreOutcome.restored
            let access = broker(world, restore: { _ in outcome })
            XCTAssertTrue(access.restore(docs))
            outcome = .notSaved
            XCTAssertFalse(access.restore(file("docs/images")))
            XCTAssertEqual(access.savedFolders, [docs, elsewhere], "a working or missing bookmark leaves the list")
            outcome = failure
            XCTAssertFalse(access.restore(docs))
            XCTAssertEqual(access.savedFolders, [elsewhere], "\(failure): only the failed one goes")
            XCTAssertTrue(access.registerUserChosenFolder(docs))
            XCTAssertEqual(world.saves, [docs], "\(failure): chosen again, saved again")
            XCTAssertEqual(access.savedFolders, [elsewhere, docs])
        }
    }

    /// The restore step itself (`restoreBookmark`, what
    /// `SandboxAccessManager` runs with the defaults and the security-scoped
    /// calls): ONLY a bookmark that no longer resolves is deleted from the
    /// defaults (as in 1.16); one that resolves but whose access does not
    /// start is kept, so a passing failure (a disk slow to mount) never loses
    /// a working grant; a stale one is re-saved before access starts (as in
    /// 1.16). Negative controls: a delete on the start failure, or none on
    /// the resolve failure, fail here.
    func testOnlyABookmarkThatNoLongerResolvesIsDeleted() {
        struct Gone: Error {}
        let folder = file("docs")
        var calls: [String] = []
        func run(_ data: Data?, resolves: Bool, stale: Bool = false, starts: Bool) -> FolderAccessBroker.RestoreOutcome {
            calls = []
            return FolderAccessBroker.restoreBookmark(
                data,
                resolve: { _ in
                    calls.append("resolve")
                    guard resolves else { throw Gone() }
                    return (folder, stale)
                },
                refresh: { _ in calls.append("refresh") },
                start: { _ in calls.append("start"); return starts },
                delete: { calls.append("delete") })
        }
        let data = Data("bookmark".utf8)
        XCTAssertEqual(run(nil, resolves: true, starts: true), .notSaved)
        XCTAssertEqual(calls, [])
        XCTAssertEqual(run(data, resolves: false, starts: true), .unresolvable)
        XCTAssertEqual(calls, ["resolve", "delete"], "deleted, as in 1.16; never started")
        XCTAssertEqual(run(data, resolves: true, starts: false), .notStarted)
        XCTAssertEqual(calls, ["resolve", "start"], "kept: nothing deleted")
        XCTAssertEqual(run(data, resolves: true, stale: true, starts: false), .notStarted)
        XCTAssertEqual(calls, ["resolve", "refresh", "start"], "a stale bookmark is re-saved, then kept")
        XCTAssertEqual(run(data, resolves: true, stale: true, starts: true), .restored)
        XCTAssertEqual(calls, ["resolve", "refresh", "start"])
        XCTAssertEqual(run(data, resolves: true, starts: true), .restored)
        XCTAssertEqual(calls, ["resolve", "start"])
    }

    /// The list edit itself: only the stale key goes (its `..` spelling is
    /// the same key); another spelling of the same folder and other folders
    /// stay; the manager's save guard then saves the folder again.
    func testForgettingAStaleBookmarkDropsOnlyItsOwnKey() throws {
        let docs = file("docs"), alias = file("alias"), images = file("docs/images")
        try FileManager.default.createSymbolicLink(at: alias, withDestinationURL: docs)
        let saved = [docs, alias, images]
        XCTAssertEqual(FolderAccessBroker.savedFolders(saved, forgetting: alias), [docs, images])
        XCTAssertEqual(FolderAccessBroker.savedFolders(saved, forgetting: file("docs/badges/..")), [alias, images],
                       "`..` standardizes to the same key")
        XCTAssertEqual(FolderAccessBroker.savedFolders(saved, forgetting: file("elsewhere")), saved)
        let resolved = URL(fileURLWithPath: FolderAccessBroker.canonicalPath(docs))
        XCTAssertTrue(FolderAccessBroker.isActiveGrant(alias, saved: saved, active: [resolved]),
                      "while the stale key is listed, saving it again would be skipped")
        XCTAssertFalse(FolderAccessBroker.isActiveGrant(alias, saved: FolderAccessBroker.savedFolders(saved, forgetting: alias),
                                                        active: [resolved]),
                       "once forgotten it is saved again")
    }

    /// Unsandboxed (GitHub/Homebrew) the chooser's folder is only a path:
    /// nothing is saved, granted or announced.
    func testAUserChosenFolderIsNeverRegisteredUnsandboxed() {
        let world = World()
        let access = broker(world, sandboxed: false)
        XCTAssertFalse(access.registerUserChosenFolder(file("docs")))
        XCTAssertTrue(world.saves.isEmpty)
        XCTAssertTrue(world.granted.isEmpty)
        XCTAssertTrue(access.grantedFolders.isEmpty)
        XCTAssertEqual(access.decision(forFileAt: file("docs/a.png"), documentURL: document, explicit: false), .declined)
    }

    /// Final review N1: the editing mark is ended by the window's token, not
    /// by the URL it reports at the end (a renamed/moved document).
    func testSourceEditRegistryEndsByToken() {
        var registry = SourceEditRegistry()
        let old = file("docs/README.md"), renamed = file("docs/INTRO.md")
        let window = UUID(), other = UUID()
        registry.set(old, window: window, active: true)
        XCTAssertTrue(registry.isEditing(old))
        registry.set(renamed, window: window, active: false)
        XCTAssertFalse(registry.isEditing(old), "renamed while editing: the old path is free again")
        XCTAssertFalse(registry.isEditing(renamed))
        registry.set(old, window: window, active: true)
        registry.set(old, window: other, active: true)
        registry.set(old, window: window, active: false)
        XCTAssertTrue(registry.isEditing(old), "another window still edits it")
        registry.set(old, window: other, active: false)
        XCTAssertFalse(registry.isEditing(old))
        XCTAssertFalse(registry.isEditing(nil))
    }

    /// "Never while editing" is app-wide for automatic requests:
    /// the registry answers for ANY window too, and ends by the
    /// token like the per-document answer (a rename while editing leaves
    /// nothing behind that would silence every picture).
    func testSourceEditRegistryAnswersForAnyWindow() {
        var registry = SourceEditRegistry()
        let first = file("docs/one.md"), renamed = file("docs/uno.md"), second = file("docs/two.md")
        let window = UUID(), other = UUID()
        XCTAssertFalse(registry.isEditingAnywhere)
        registry.set(first, window: window, active: true)
        XCTAssertTrue(registry.isEditingAnywhere)
        XCTAssertFalse(registry.isEditing(second), "control: the other document itself is not edited")
        registry.set(second, window: other, active: true)
        registry.set(renamed, window: window, active: false)
        XCTAssertTrue(registry.isEditingAnywhere, "another window still edits")
        registry.set(second, window: other, active: false)
        XCTAssertFalse(registry.isEditingAnywhere, "the last session ended")
        registry.set(nil, window: window, active: true)
        XCTAssertFalse(registry.isEditingAnywhere, "no document, no session")
    }
}
