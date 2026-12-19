import XCTest
import AppKit

/// The sandboxed build's own recent list (1.18.1, `OwnRecentList`) behind
/// the store's seams (`RecentDocumentsStore.Environment.forBuild`), the
/// opener's choice (`RecentFileOpening`) and its access ledger
/// (`RecentFileAccess`). Why: in the sandboxed build every note on the
/// SYSTEM's recent list makes macOS mark the file with
/// `com.apple.quarantine`; the own list keeps read-only bookmarks instead.
///
/// Every test builds its own list, store and ledger over fakes: AppKit's
/// side (the system list, its notes through the installed gates, its
/// clears), a bookmark maker that answers only when the test says so, and
/// the sandbox switch as a value. Nothing touches `NSDocumentController`,
/// the real defaults, a real bookmark, the file system or the clock.
///
/// Negative controls (each checked by breaking the code on purpose; see the
/// report of task R1):
/// the sandboxed note gate answering `allowsNote` → `testTheSandboxedBuildNeverRunsAppKitsNoteAndListsOnItsOwnList`;
/// no `isMigrating` check in the clear gate → `testTheMigrationMovesTheSystemListOnceInOrderWithoutTheClearPolicy`;
/// no ticket check in `askBookmark` → `testABookmarkJoinsItsEntryLaterAndAClearOrANewerAskSinceWins`;
/// `begin` starting again for a held file → `testAccessIsStartedOncePerFileAndStoppedOnlyWhenNothingShowsIt`.
@MainActor
final class OwnRecentListTests: XCTestCase {

    private final class FakeDocument: NSObject {
        let url: URL
        init(_ url: URL) { self.url = url }
    }

    /// AppKit's side: the system's list, its own notes (`noteNewRecentDocument:`)
    /// through the installed note gate, its clears through the clear gate.
    @MainActor
    private final class AppKitSide {
        var urls: [URL] = []
        var reads = 0
        /// AppKit's ORIGINAL `noteNewRecentDocument:` ran (the gate let it).
        var originalNotes = 0
        var clears = 0
        var open: [FakeDocument] = []
        var gatesAnswer = RecentDocumentsStore.Gates(notes: true, clears: true, opens: true)
        var noteGate: ((AnyObject?) -> Bool)?
        var clearGate: (@MainActor () -> Void)?
        let defaults: UserDefaults

        init(defaults: UserDefaults) {
            self.defaults = defaults
        }

        var environment: RecentDocumentsStore.Environment {
            .init(
                systemRecents: { [unowned self] in reads += 1; return urls },
                noteSystem: { [unowned self] url in put(url) },
                clearSystem: { [unowned self] in appKitClears() },
                openDocuments: { [unowned self] in open },
                fileURL: { ($0 as? FakeDocument)?.url },
                installGates: { [unowned self] allowsNote, willClear, _ in
                    if gatesAnswer.notes { noteGate = allowsNote }
                    if gatesAnswer.clears { clearGate = willClear }
                    return gatesAnswer
                },
                defaults: defaults,
                // Never answered: canonical spellings are not what this is about.
                resolveCanonicalPath: { _, _ in })
        }

        private func put(_ url: URL) {
            urls.removeAll { $0 == url }
            urls.insert(url, at: 0)
        }

        func appKitNotes(_ document: FakeDocument) {
            guard noteGate?(document) ?? true else { return }
            originalNotes += 1
            put(document.url)
        }

        func appKitClears() {
            clearGate?()
            clears += 1
            urls.removeAll()
        }

        func openDocument(_ url: URL) -> FakeDocument {
            let document = FakeDocument(url)
            open.append(document)
            appKitNotes(document)
            return document
        }

        func close(_ document: FakeDocument) {
            appKitNotes(document)
            open.removeAll { $0 === document }
        }
    }

    /// The bookmark maker and the system's number, answered by the test.
    @MainActor
    private final class Bookmarks {
        var pending: [(URL, @MainActor (Data?) -> Void)] = []
        var asked: [URL] = []
        /// Paths whose file does not let itself be bookmarked.
        var refused: Set<String> = []
        var maximumCount = 10
        var maximumReads = 0

        func answerAll() {
            while !pending.isEmpty {
                let (url, done) = pending.removeFirst()
                done(refused.contains(url.path) ? nil : Self.data(url))
            }
        }

        static func data(_ url: URL) -> Data { Data("bookmark:\(url.path)".utf8) }
    }

    private var suite: TemporaryDefaults!
    private var appKit: AppKitSide!
    private var bookmarks: Bookmarks!
    private var starts: [URL] = []
    private var stops: [URL] = []
    private var openFiles: [URL] = []
    private var openFilesReads = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        suite = try TemporaryDefaults("OwnRecentListTests")
        appKit = AppKitSide(defaults: suite.defaults)
        bookmarks = Bookmarks()
        starts = []
        stops = []
        openFiles = []
        openFilesReads = 0
    }

    override func tearDown() {
        appKit = nil
        bookmarks = nil
        suite?.remove()
        suite = nil
        super.tearDown()
    }

    private func doc(_ name: String) -> URL {
        URL(fileURLWithPath: "/OwnRecentListTests/\(name).md", isDirectory: false)
    }

    private func makeOwnList() -> OwnRecentList {
        OwnRecentList(environment: .init(
            defaults: suite.defaults,
            maximumCount: { [unowned self] in bookmarks.maximumReads += 1; return bookmarks.maximumCount },
            makeBookmark: { [unowned self] url, done in
                bookmarks.asked.append(url)
                bookmarks.pending.append((url, done))
            }))
    }

    private func makeAccess() -> RecentFileAccess {
        RecentFileAccess(environment: .init(
            start: { [unowned self] in starts.append($0); return true },
            stop: { [unowned self] in stops.append($0) },
            openFiles: { [unowned self] in openFilesReads += 1; return openFiles }))
    }

    /// A store as the app has it after launch, over AppKit's side, in the
    /// build `sandboxed` names.
    private func makeStore(sandboxed: Bool, own: OwnRecentList, access: RecentFileAccess? = nil,
                           installingGates: Bool = true) -> RecentDocumentsStore {
        let store = RecentDocumentsStore(environment: .forBuild(
            isSandboxed: sandboxed, system: appKit.environment, ownList: own, access: access ?? makeAccess()))
        if installingGates { store.installGates() }
        return store
    }

    private func paths(_ list: OwnRecentList) -> [String] { list.entries.map(\.path) }

    // MARK: - The note gate and the two builds

    func testTheSandboxedBuildNeverRunsAppKitsNoteAndListsOnItsOwnList() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)

        let a = appKit.openDocument(doc("a"))
        XCTAssertEqual(appKit.originalNotes, 0, "AppKit's own note at the opening never runs")
        XCTAssertEqual(own.urls, [doc("a")], "it goes on the own list, with the document's file")
        store.noteOpened(doc("a"), window: UUID())
        let b = appKit.openDocument(doc("b"))
        store.noteOpened(doc("b"), window: UUID())
        appKit.close(a)
        appKit.close(b)

        XCTAssertEqual(appKit.originalNotes, 0, "nor at the close")
        XCTAssertEqual(appKit.urls, [], "the system's list is never written")
        XCTAssertEqual(own.urls, [doc("b"), doc("a")])
        XCTAssertEqual(store.documents, [doc("b"), doc("a")])
        XCTAssertEqual(store.shownSystemRecents(), [doc("b"), doc("a")], "the store reads the own list")
        XCTAssertEqual(appKit.reads, 0, "and never the system's")
    }

    func testTheUnsandboxedBuildIsTheSystemListExactlyAndMakesNoOwnList() {
        var ownListsMade = 0
        var accessesMade = 0
        func own() -> OwnRecentList { ownListsMade += 1; return makeOwnList() }
        func access() -> RecentFileAccess { accessesMade += 1; return makeAccess() }
        appKit.urls = [doc("seed")]
        let store = RecentDocumentsStore(environment: .forBuild(
            isSandboxed: false, system: appKit.environment, ownList: own(), access: access()))
        store.installGates()

        let a = appKit.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        appKit.close(a)

        XCTAssertEqual(appKit.originalNotes, 2, "AppKit's own notes run, as in 1.18.0")
        XCTAssertEqual(appKit.urls, [doc("a"), doc("seed")])
        XCTAssertEqual(store.documents, [doc("a"), doc("seed")])
        XCTAssertEqual(ownListsMade, 0, "no own list is created")
        XCTAssertEqual(accessesMade, 0)
        XCTAssertNil(suite.defaults.object(forKey: OwnRecentList.defaultsKey))
        store.migrateSystemListOnce()
        XCTAssertEqual(appKit.urls, [doc("a"), doc("seed")], "nothing is moved")
        XCTAssertNil(suite.defaults.object(forKey: OwnRecentList.migratedDefaultsKey))
    }

    func testARefusedNoteStaysRefusedAndABundledDocumentIsNeverListed() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        let a = appKit.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        store.clear()
        appKit.close(a)
        XCTAssertEqual(own.urls, [], "the close of a document open at the clear is refused")
        XCTAssertEqual(store.documents, [])

        let bundled = Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Acknowledgements.md",
                                                                   isDirectory: false)
        let acknowledgements = appKit.openDocument(bundled)
        store.noteOpened(bundled, window: UUID())
        appKit.close(acknowledgements)
        XCTAssertEqual(own.urls, [])
        XCTAssertEqual(appKit.originalNotes, 0)
    }

    func testOneClearRunsTheClearPolicyOnceInBothBuilds() {
        for sandboxed in [false, true] {
            setUpFresh()
            let own = makeOwnList()
            let store = makeStore(sandboxed: sandboxed, own: own)
            _ = appKit.openDocument(doc("a"))
            store.noteOpened(doc("a"), window: UUID())

            store.clear()
            XCTAssertEqual(store.clearsHandled, 1, "sandboxed \(sandboxed): the sidebar's clear")
            XCTAssertEqual(appKit.clears, 1, "AppKit's clear is still sent")
            XCTAssertEqual(own.urls, [])
            XCTAssertEqual(store.documents, [])

            // AppKit's own Clear Menu (where one is left).
            _ = appKit.openDocument(doc("b"))
            store.noteOpened(doc("b"), window: UUID())
            appKit.appKitClears()
            XCTAssertEqual(store.clearsHandled, 2, "sandboxed \(sandboxed): AppKit's own clear")
            XCTAssertEqual(own.urls, [], "the own list goes with every clear")
            XCTAssertEqual(store.documents, [])
        }
        // Without the clear gate the store's fallback runs the policy once.
        setUpFresh()
        appKit.gatesAnswer = .init(notes: true, clears: false, opens: true)
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        store.noteOpened(doc("c"), window: UUID())
        store.clear()
        XCTAssertEqual(store.clearsHandled, 1)
        XCTAssertEqual(own.urls, [])
    }

    private func setUpFresh() {
        suite?.remove()
        suite = try? TemporaryDefaults("OwnRecentListTests")
        appKit = AppKitSide(defaults: suite.defaults)
        bookmarks = Bookmarks()
    }

    // MARK: - Migration

    func testTheMigrationMovesTheSystemListOnceInOrderWithoutTheClearPolicy() {
        // What 1.18.0 left: the system's list, a removed row.
        appKit.urls = [doc("a"), doc("b"), doc("c"), doc("d")]
        suite.defaults.set([Int64(bitPattern: RecentDocumentsStore.removalKey(for: doc("gone")))],
                           forKey: RecentDocumentsStore.removedKeysDefaultsKey)
        bookmarks.maximumCount = 3
        bookmarks.refused = [doc("b").path]
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        // The document opened at launch registers before the migration.
        _ = appKit.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        XCTAssertEqual(bookmarks.maximumReads, 0, "the system's number is not asked before launch ended")

        store.migrateSystemListOnce()
        XCTAssertEqual(own.urls, [doc("x"), doc("a"), doc("b")], "after the own rows, in order, capped")
        XCTAssertEqual(store.documents, [doc("x"), doc("a"), doc("b")], "the session list shows them at once")
        XCTAssertEqual(appKit.clears, 0, "the system's list stays until the bookmarks are made")
        XCTAssertNil(suite.defaults.object(forKey: OwnRecentList.migratedDefaultsKey))
        XCTAssertEqual(bookmarks.asked, [doc("x"), doc("a"), doc("b")], "only the entries kept are touched")

        bookmarks.answerAll()
        XCTAssertEqual(appKit.urls, [], "the system's list is emptied")
        XCTAssertEqual(appKit.clears, 1)
        XCTAssertEqual(store.clearsHandled, 0, "WITHOUT the clear policy")
        XCTAssertEqual(store.removedKeyCount, 1, "the removed rows stay")
        XCTAssertEqual(store.documents, [doc("x"), doc("a"), doc("b")])
        XCTAssertEqual(own.entries.map(\.bookmark),
                       [Bookmarks.data(doc("x")), Bookmarks.data(doc("a")), nil],
                       "a file that does not let itself be bookmarked is kept by its path")
        XCTAssertEqual(suite.defaults.bool(forKey: OwnRecentList.migratedDefaultsKey), true)

        // The next launch: nothing moves again.
        appKit.urls = [doc("late")]
        let reads = appKit.reads
        let nextOwn = makeOwnList()
        let next = makeStore(sandboxed: true, own: nextOwn)
        next.migrateSystemListOnce()
        XCTAssertEqual(nextOwn.urls, [doc("x"), doc("a"), doc("b")])
        XCTAssertEqual(next.documents, [doc("x"), doc("a"), doc("b")])
        XCTAssertEqual(appKit.reads, reads, "the system's list is not read again")
        XCTAssertEqual(appKit.clears, 1)
    }

    func testAMigrationThatDidNotFinishRunsAgainWithoutDuplicates() {
        appKit.urls = [doc("a"), doc("b")]
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        store.migrateSystemListOnce()
        XCTAssertEqual(bookmarks.asked, [doc("a"), doc("b")])
        // The app quits before the answers.
        bookmarks = Bookmarks()
        let nextOwn = makeOwnList()
        let next = makeStore(sandboxed: true, own: nextOwn)
        XCTAssertEqual(next.documents, [doc("a"), doc("b")], "the rows were kept")
        next.migrateSystemListOnce()
        XCTAssertEqual(nextOwn.urls, [doc("a"), doc("b")], "nothing listed twice")
        XCTAssertEqual(bookmarks.asked, [doc("a"), doc("b")], "the bookmarks are asked again")
        bookmarks.answerAll()
        XCTAssertEqual(appKit.urls, [])
        XCTAssertEqual(next.clearsHandled, 0)
        XCTAssertTrue(suite.defaults.bool(forKey: OwnRecentList.migratedDefaultsKey))
    }

    func testAClearDuringTheMigrationWins() {
        appKit.urls = [doc("a"), doc("b")]
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        store.migrateSystemListOnce()
        store.clear()
        XCTAssertEqual(store.clearsHandled, 1)
        bookmarks.answerAll()
        XCTAssertEqual(own.urls, [], "a late answer adds nothing back")
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(store.clearsHandled, 1, "the migration's own clear runs no policy")
        XCTAssertTrue(suite.defaults.bool(forKey: OwnRecentList.migratedDefaultsKey))
    }

    // MARK: - The list

    func testTheListIsHeldToTheSystemsNumberOnlyAfterLaunchAndKeptAcrossLaunches() {
        bookmarks.maximumCount = 2
        let own = makeOwnList()
        for name in ["a", "b", "c"] { own.note(doc(name)) }
        XCTAssertEqual(own.urls, [doc("c"), doc("b"), doc("a")], "nothing trimmed before launch ended")
        XCTAssertEqual(bookmarks.maximumReads, 0)
        own.launchDidEnd()
        XCTAssertEqual(own.urls, [doc("c"), doc("b")])
        own.note(doc("d"))
        XCTAssertEqual(own.urls, [doc("d"), doc("c")])
        bookmarks.answerAll()

        let next = makeOwnList()
        XCTAssertEqual(next.urls, [doc("d"), doc("c")])
        XCTAssertEqual(next.entries.map(\.bookmark), [Bookmarks.data(doc("d")), Bookmarks.data(doc("c"))])
        bookmarks.maximumCount = 0
        next.launchDidEnd()
        XCTAssertEqual(next.urls, [], "the reader's \"None\" keeps nothing")
    }

    func testABookmarkJoinsItsEntryLaterAndAClearOrANewerAskSinceWins() {
        let own = makeOwnList()
        own.note(doc("a"))
        XCTAssertEqual(paths(own), [doc("a").path], "the row is there at once")
        XCTAssertNil(own.bookmark(for: doc("a")))
        bookmarks.answerAll()
        XCTAssertEqual(own.bookmark(for: doc("a")), Bookmarks.data(doc("a")))

        // A clear since the call wins.
        own.note(doc("b"))
        own.removeAll()
        bookmarks.answerAll()
        XCTAssertEqual(own.entries, [])
        XCTAssertNil(suite.defaults.object(forKey: OwnRecentList.defaultsKey), "an empty list removes the key")

        // Noted again while its bookmark is being made: asked once.
        own.note(doc("c"))
        own.note(doc("d"))
        own.note(doc("c"))
        XCTAssertEqual(bookmarks.asked.filter { $0 == doc("c") }.count, 1)
        // A newer ask wins over an older one: only the latest answer joins.
        own.refreshBookmark(for: doc("c"))
        let (_, older) = bookmarks.pending.removeFirst()
        older(Data("older".utf8))
        XCTAssertNil(own.bookmark(for: doc("c")))
        bookmarks.answerAll()
        XCTAssertEqual(own.bookmark(for: doc("c")), Bookmarks.data(doc("c")))

        // A listed file with a bookmark is moved to the top, no file touched.
        let asked = bookmarks.asked.count
        own.note(doc("c"))
        XCTAssertEqual(bookmarks.asked.count, asked)
        XCTAssertEqual(own.urls, [doc("c"), doc("d")])

        // One that cannot be bookmarked is kept with none.
        bookmarks.refused = [doc("e").path]
        own.note(doc("e"))
        bookmarks.answerAll()
        XCTAssertEqual(own.urls.first, doc("e"))
        XCTAssertNil(own.bookmark(for: doc("e")))
    }

    func testTheListStoresThePathAndTheBookmarkAndNothingElse() throws {
        let own = makeOwnList()
        own.note(doc("a"))
        own.note(doc("b"))
        bookmarks.answerAll()
        let stored = try XCTUnwrap(suite.defaults.array(forKey: OwnRecentList.defaultsKey) as? [[String: Any]])
        XCTAssertEqual(stored.map { Set($0.keys) }, [["path", "bookmark"], ["path", "bookmark"]])
        XCTAssertEqual(stored.compactMap { $0["path"] as? String }, [doc("b").path, doc("a").path])
    }

    func testTheMenuAndTheSeedReadTheOwnListWithoutTouchingAFile() {
        let own = makeOwnList()
        own.note(doc("a"))
        own.note(doc("b"))
        bookmarks.answerAll()
        let asked = bookmarks.asked.count
        let store = makeStore(sandboxed: true, own: own)
        XCTAssertEqual(store.documents, [doc("b"), doc("a")])
        let menu = store.openRecentMenuEnvironment(open: { _, _ in }, reportFailure: { _ in })
        XCTAssertEqual(menu.recents(), [doc("b"), doc("a")])
        XCTAssertEqual(bookmarks.asked.count, asked, "no bookmark made or resolved")
        XCTAssertEqual(appKit.reads, 0)
    }

    // MARK: - Renames and removed rows

    func testARenamedDocumentsEntryFollowsInPlaceWithAFreshBookmark() {
        let own = makeOwnList()
        let access = makeAccess()
        let store = makeStore(sandboxed: true, own: own, access: access)
        let window = UUID()
        store.noteOpened(doc("a"), window: window)
        store.noteOpened(doc("b"), window: UUID())
        bookmarks.answerAll()
        XCTAssertTrue(access.begin(doc("a")), "a's access, as the opener holds it")

        store.documentMoved(window: window, to: doc("a2"))
        XCTAssertEqual(own.urls, [doc("b"), doc("a2")], "in place")
        XCTAssertEqual(store.documents, [doc("b"), doc("a2")])
        XCTAssertEqual(bookmarks.asked.last, doc("a2"), "a fresh bookmark is asked")
        XCTAssertEqual(own.bookmark(for: doc("a2")), Bookmarks.data(doc("a")), "the old one stays until it joins")
        bookmarks.answerAll()
        XCTAssertEqual(own.bookmark(for: doc("a2")), Bookmarks.data(doc("a2")))

        // The access follows: not stopped while the renamed document shows it.
        openFiles = [doc("a2")]
        access.documentClosed()
        XCTAssertEqual(stops, [])
        openFiles = []
        access.documentClosed()
        XCTAssertEqual(stops, [doc("a")], "the URL that started")
    }

    func testAMoveOfAnotherWindowsFileLeavesTheEntryWhereItIs() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        let replaced = UUID()
        store.noteOpened(doc("x"), window: replaced)
        // Finder's "Replace": a new file under the name, opened in a new window.
        store.noteOpened(doc("x"), window: UUID())
        store.documentMoved(window: replaced, to: URL(fileURLWithPath: "/Trash/x.md", isDirectory: false))
        XCTAssertEqual(own.urls, [doc("x")])
        XCTAssertEqual(store.documents, [doc("x")])
    }

    func testTheRemovedRowsFilterWorksOnTheOwnListAcrossALaunchAndARename() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        let windowA = UUID()
        store.noteOpened(doc("a"), window: windowA)
        store.noteOpened(doc("b"), window: UUID())
        store.remove(doc("a"))
        XCTAssertEqual(store.shownSystemRecents(), [doc("b")])
        XCTAssertEqual(own.urls, [doc("b"), doc("a")], "the list itself is never rebuilt")

        // A removed file renamed: its entry follows and stays hidden.
        store.documentMoved(window: windowA, to: doc("a2"))
        XCTAssertEqual(own.urls, [doc("b"), doc("a2")])
        XCTAssertEqual(store.shownSystemRecents(), [doc("b")])

        let next = makeStore(sandboxed: true, own: makeOwnList())
        XCTAssertEqual(next.documents, [doc("b")], "hidden after a relaunch")
        next.noteOpened(doc("a2"), window: UUID())
        XCTAssertEqual(next.documents, [doc("a2"), doc("b")], "opened again, shown again")
        XCTAssertEqual(next.shownSystemRecents(), [doc("a2"), doc("b")])
    }

    func testAListedFileFoundElsewhereMovesItsRowAndEntryInPlace() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        store.noteOpened(doc("a"), window: UUID())
        store.noteOpened(doc("b"), window: UUID())
        bookmarks.answerAll()
        store.entryMoved(from: doc("a"), to: doc("moved/a"))
        XCTAssertEqual(store.documents, [doc("b"), doc("moved/a")])
        XCTAssertEqual(own.urls, [doc("b"), doc("moved/a")])
        XCTAssertEqual(bookmarks.asked.last, doc("moved/a"))
        // Its window registers the new path: one row.
        store.noteOpened(doc("moved/a"), window: UUID())
        XCTAssertEqual(store.documents, [doc("moved/a"), doc("b")])
        XCTAssertEqual(own.urls, [doc("moved/a"), doc("b")])
    }

    // MARK: - Opening

    func testTheOpenersChoice() {
        let data = Data("bookmark".utf8)
        XCTAssertEqual(RecentFileOpening.route(isSandboxed: false, bookmark: data), .path, "unsandboxed: the path, always")
        XCTAssertEqual(RecentFileOpening.route(isSandboxed: true, bookmark: nil), .path)
        XCTAssertEqual(RecentFileOpening.route(isSandboxed: true, bookmark: data), .bookmark(data))

        typealias Plan = RecentFileOpening.Plan
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: nil, isStale: false),
                       Plan(target: doc("a"), startsAccess: false, remakesBookmark: false, moved: false),
                       "it did not resolve: the stored path, as 1.18.0")
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: doc("a"), isStale: false),
                       Plan(target: doc("a"), startsAccess: true, remakesBookmark: false, moved: false))
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: doc("a"), isStale: true),
                       Plan(target: doc("a"), startsAccess: true, remakesBookmark: true, moved: false))
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: doc("elsewhere/a"), isStale: true),
                       Plan(target: doc("elsewhere/a"), startsAccess: true, remakesBookmark: false, moved: true),
                       "the RESOLVED file; the move makes the bookmark again")
        let tmp = URL(fileURLWithPath: "/tmp/OwnRecentListTests/a.md", isDirectory: false)
        let privateTmp = URL(fileURLWithPath: "/private/tmp/OwnRecentListTests/a.md", isDirectory: false)
        XCTAssertFalse(RecentFileOpening.plan(stored: tmp, resolved: privateTmp, isStale: false).moved,
                       "another spelling of the same path is no move")
    }

    func testAccessIsStartedOncePerFileAndStoppedOnlyWhenNothingShowsIt() {
        let access = makeAccess()
        access.documentClosed()
        XCTAssertEqual(openFilesReads, 0, "nothing held: nothing asked (the unsandboxed build)")

        XCTAssertTrue(access.begin(doc("a")))
        XCTAssertFalse(access.begin(doc("a")), "a second open starts nothing")
        XCTAssertEqual(starts, [doc("a")])
        openFiles = [doc("a")]
        access.documentClosed()
        XCTAssertEqual(stops, [], "never while a document shows it")
        openFiles = []
        access.documentClosed()
        XCTAssertEqual(stops, [doc("a")])
        XCTAssertEqual(access.heldCount, 0)
        access.documentClosed()
        XCTAssertEqual(stops, [doc("a")], "stopped once")

        // A failed open gives back the access it started, unless shown.
        XCTAssertTrue(access.begin(doc("b")))
        access.openFailed(doc("b"), begun: true)
        XCTAssertEqual(stops, [doc("a"), doc("b")])
        XCTAssertTrue(access.begin(doc("c")))
        openFiles = [doc("c")]
        access.openFailed(doc("c"), begun: true)
        access.openFailed(doc("c"), begun: false)
        XCTAssertEqual(stops, [doc("a"), doc("b")])
        XCTAssertEqual(starts.count, stops.count + access.heldCount, "balanced")
    }

    func testTheReadOnlyBookmarkAllowsOnlyReading() {
        XCTAssertTrue(ReadOnlyBookmark.creationOptions.contains(.securityScopeAllowOnlyReadAccess),
                      "a read-write bookmark of a document makes macOS mark it")
        XCTAssertTrue(ReadOnlyBookmark.creationOptions.contains(.withSecurityScope))
    }
}
