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
/// the real defaults or the clock; one test touches a file (see below).
///
/// Negative controls (each checked by breaking the code on purpose; see the
/// report of task R1):
/// the sandboxed note gate answering `allowsNote` → `testTheSandboxedBuildNeverRunsAppKitsNoteAndListsOnItsOwnList`;
/// no `isMigrating` check in the clear gate → `testTheMigrationMovesTheSystemListOnceInOrderWithoutTheClearPolicy`;
/// no ticket check in `askBookmark` → `testABookmarkJoinsItsEntryLaterAndAClearOrANewerAskSinceWins`;
/// `begin` starting again for a held file → `testAccessIsStartedOncePerFileAndStoppedOnlyWhenNothingShowsIt`;
/// (1.18.1 fix round) no `entriesRemoved` in `hide` → `testARemovedRowForgetsItsFileOnTheOwnListAcrossARenameAndALaunch`,
/// `testTheLateCanonicalKeyOfARemovedRowRemovesItsEntryToo`; no mount check in `RecentFilePresence.judge` →
/// `testAFileIsGoneOnlyWhenMissingOnAVolumeThatIsThere`; no `touched` check in `dropGone` →
/// `testALateGoneAnswerKeepsAFileListedOrMovedSinceAndAClearWins`; no `dropRows` →
/// `testAGoneFileLeavesTheListAtLaunchAndAfterAFailedOpen`; `documentClosed` ignoring `unshown` →
/// `testAnOpenInFlightKeepsItsAccessThroughAnotherWindowsClose`; no `adopt` in `forBuild` →
/// `testANoteBeforeTheStoreReachesTheOwnListAndNeverAppKit`; (a file in a Trash) no Trash check on
/// the resolved bookmark or on an existing stored path in `judge` → `testAFileInATrashCountsAsDeleted`;
/// `plan` following a bookmark into a Trash, or opening a stored path in a Trash →
/// `testAFileInATrashIsNeitherFollowedNorOpenedFromThere`.
/// (1.18.1 last fixes) no removed-row filter in `migrateOnce` →
/// `testTheMigrationLeavesRemovedRowsBehindAndTouchesNoneOfTheirFiles`; no link check in `judge` →
/// `testAPathThroughALinkWithoutABookmarkIsNeverJudgedGone`; no `shown` check in `dropGone` →
/// `testTheLaunchPassKeepsTheEntryOfAFileADocumentShows`; `RestoredWindowsWait.whenOver` running at once →
/// `testTheLaunchPassWaitsForWindowRestoration`.
/// `testTheLiveProbeTellsAPresentFileFromADeletedOne` and
/// `testAPathThroughALinkWithoutABookmarkIsNeverJudgedGone` alone touch the
/// file system (a temporary folder of their own each).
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
        /// The note method was replaced before the store (the sandboxed
        /// build's launch gate): a later install keeps that gate, as
        /// `ObjCMethodGate.install` does.
        var noteMethodReplacedEarly = false
        /// Canonical-path questions, answered by the test (`answerCanonical`).
        var canonicalAsked: [(url: URL, answer: @MainActor (String?) -> Void)] = []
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
                    if gatesAnswer.notes, !noteMethodReplacedEarly { noteGate = allowsNote }
                    if gatesAnswer.clears { clearGate = willClear }
                    return gatesAnswer
                },
                defaults: defaults,
                // Answered only where a test says so.
                resolveCanonicalPath: { [unowned self] url, answer in canonicalAsked.append((url, answer)) })
        }

        /// Answers the canonical-path question asked last about `url`.
        func answerCanonical(of url: URL, with path: String) {
            guard let index = canonicalAsked.lastIndex(where: { $0.url.path == url.path }) else {
                return XCTFail("no canonical path asked for \(url.path)")
            }
            canonicalAsked.remove(at: index).answer(path)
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

    /// The gone-file judge (`OwnRecentList.Environment.findGone`), answered
    /// by the test.
    @MainActor
    private final class GoneFinder {
        var asked: [(paths: [String], atLaunch: Bool)] = []
        var pending: [@MainActor ([String]) -> Void] = []

        func answer(gone urls: [URL]) {
            pending.removeFirst()(urls.map(\.path))
        }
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

    private func makeOwnList(finder: GoneFinder? = nil) -> OwnRecentList {
        OwnRecentList(environment: .init(
            defaults: suite.defaults,
            maximumCount: { [unowned self] in bookmarks.maximumReads += 1; return bookmarks.maximumCount },
            makeBookmark: { [unowned self] url, done in
                bookmarks.asked.append(url)
                bookmarks.pending.append((url, done))
            },
            findGone: { entries, atLaunch, answer in
                finder?.asked.append((entries.map(\.path), atLaunch))
                finder?.pending.append(answer)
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

    /// A row the reader removed never moves to the own list: not one removed
    /// in 1.17 / 1.18.0 (still on the system's list, hidden by the filter),
    /// nor one removed in 1.18.1 while the migration waited for its bookmarks
    /// (the app quit first, so the system's list still holds it at the next
    /// launch). No path, no bookmark, its file never touched; the others
    /// move in order; the system's list is emptied.
    func testTheMigrationLeavesRemovedRowsBehindAndTouchesNoneOfTheirFiles() {
        // 1.18.0 left: the system's list, b removed from the sidebar.
        appKit.urls = [doc("a"), doc("b"), doc("c"), doc("d")]
        suite.defaults.set([Int64(bitPattern: RecentDocumentsStore.removalKey(for: doc("b")))],
                           forKey: RecentDocumentsStore.removedKeysDefaultsKey)
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        store.migrateSystemListOnce()
        XCTAssertEqual(own.urls, [doc("a"), doc("c"), doc("d")], "the others in order")
        XCTAssertEqual(store.documents, [doc("a"), doc("c"), doc("d")])
        XCTAssertEqual(bookmarks.asked, [doc("a"), doc("c"), doc("d")], "b's file is never touched")
        XCTAssertFalse(storedEntries().paths.contains(doc("b").path), "no path of b while the bookmarks are made")

        // 1.18.1: d removed while its bookmark is still to come; the app
        // quits before any answer.
        store.remove(doc("d"))
        bookmarks = Bookmarks()
        let nextOwn = makeOwnList()
        let next = makeStore(sandboxed: true, own: nextOwn)
        XCTAssertEqual(appKit.urls, [doc("a"), doc("b"), doc("c"), doc("d")], "the system's list was not emptied yet")
        next.migrateSystemListOnce()
        XCTAssertEqual(nextOwn.urls, [doc("a"), doc("c")])
        XCTAssertEqual(bookmarks.asked, [doc("a"), doc("c")], "neither b nor d is touched")
        bookmarks.answerAll()

        XCTAssertEqual(appKit.urls, [], "the system's list is emptied")
        XCTAssertEqual(appKit.clears, 1)
        XCTAssertEqual(next.clearsHandled, 0, "without the clear policy")
        XCTAssertEqual(next.removedKeyCount, 2, "the fingerprints stay")
        XCTAssertEqual(storedEntries().paths, [doc("a").path, doc("c").path], "no path of b or d")
        XCTAssertEqual(storedEntries().bookmarks, [Bookmarks.data(doc("a")), Bookmarks.data(doc("c"))],
                       "nor a bookmark")
        XCTAssertEqual(next.documents, [doc("a"), doc("c")])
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
        access.documentClosed(doc("b"))
        XCTAssertEqual(stops, [])
        openFiles = []
        access.documentClosed(doc("a2"))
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

    /// The stored paths and bookmarks of the own list's defaults.
    private func storedEntries() -> (paths: [String], bookmarks: [Data]) {
        let stored = suite.defaults.array(forKey: OwnRecentList.defaultsKey) as? [[String: Any]] ?? []
        return (stored.compactMap { $0["path"] as? String }, stored.compactMap { $0["bookmark"] as? Data })
    }

    func testARemovedRowForgetsItsFileOnTheOwnListAcrossARenameAndALaunch() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        let windowA = UUID()
        let a = appKit.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: windowA)
        _ = appKit.openDocument(doc("b"))
        store.noteOpened(doc("b"), window: UUID())
        bookmarks.answerAll()
        store.remove(doc("a"))
        XCTAssertEqual(store.shownSystemRecents(), [doc("b")])
        XCTAssertEqual(own.urls, [doc("b")], "the entry goes at once")
        XCTAssertNil(own.bookmark(for: doc("a")))
        XCTAssertEqual(storedEntries().paths, [doc("b").path], "no path of the removed file is kept")
        XCTAssertEqual(storedEntries().bookmarks, [Bookmarks.data(doc("b"))], "nor its bookmark")
        XCTAssertNotNil(suite.defaults.object(forKey: RecentDocumentsStore.removedKeysDefaultsKey),
                        "the fingerprint is the only trace")

        // The removed file renamed while open, then closed: nothing comes back.
        store.documentMoved(window: windowA, to: doc("a2"))
        appKit.close(a)
        XCTAssertEqual(own.urls, [doc("b")])
        XCTAssertEqual(store.shownSystemRecents(), [doc("b")])

        let nextOwn = makeOwnList()
        let next = makeStore(sandboxed: true, own: nextOwn)
        XCTAssertEqual(nextOwn.urls, [doc("b")], "not on the list after a relaunch")
        XCTAssertEqual(next.documents, [doc("b")])
        _ = appKit.openDocument(doc("a2"))
        next.noteOpened(doc("a2"), window: UUID())
        XCTAssertEqual(nextOwn.urls, [doc("a2"), doc("b")], "opened again, listed again")
        XCTAssertEqual(next.documents, [doc("a2"), doc("b")])
        XCTAssertEqual(next.shownSystemRecents(), [doc("a2"), doc("b")])
        XCTAssertEqual(appKit.originalNotes, 0)
    }

    /// A row in one spelling of a file listed in another (a symlinked
    /// folder): the canonical key is known only when its late answer comes,
    /// and that answer removes the entry too; a bookmark still to come for
    /// it joins nothing.
    func testTheLateCanonicalKeyOfARemovedRowRemovesItsEntryToo() {
        let own = makeOwnList()
        let store = makeStore(sandboxed: true, own: own)
        let link = URL(fileURLWithPath: "/OwnRecentListTests/link/c.md", isDirectory: false)
        let real = URL(fileURLWithPath: "/OwnRecentListTests/real/c.md", isDirectory: false)
        own.note(doc("b"))
        own.note(real)
        bookmarks.answerAll()
        own.refreshBookmark(for: real)
        store.noteOpened(link, window: UUID())
        XCTAssertEqual(store.documents.first, link)

        store.remove(link)
        XCTAssertEqual(own.urls, [real, doc("b")], "the immediate key is the link's: the entry waits for the answer")
        appKit.answerCanonical(of: link, with: real.path)
        XCTAssertEqual(own.urls, [doc("b")], "the late canonical key removes it")
        bookmarks.answerAll()
        XCTAssertEqual(storedEntries().paths, [doc("b").path])
        XCTAssertEqual(storedEntries().bookmarks, [Bookmarks.data(doc("b"))], "the late bookmark joined nothing")
        XCTAssertEqual(makeOwnList().urls, [doc("b")], "and after a relaunch")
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

    /// A file in a Trash counts as deleted when the reader picks its row:
    /// the entry never follows it there (no `entryMoved` into a Trash), the
    /// stored path is tried as for a deleted file (its failure drops the
    /// entry), and a stored path in a Trash is not opened at all. A window
    /// that shows the file still comes forward, and nothing moves.
    func testAFileInATrashIsNeitherFollowedNorOpenedFromThere() {
        typealias Plan = RecentFileOpening.Plan
        typealias Trash = RecentFileOpening.TrashLook
        let trashed = doc(".Trash/a")
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: trashed, isStale: false,
                                              trash: Trash(resolved: true)),
                       Plan(target: doc("a"), startsAccess: false, remakesBookmark: false, moved: false),
                       "as if its bookmark had not resolved: no move into the Trash")
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: trashed, isStale: true,
                                              trash: Trash(resolved: true)).remakesBookmark, false)
        XCTAssertEqual(RecentFileOpening.plan(stored: trashed, resolved: trashed, isStale: false,
                                              trash: Trash(stored: true, resolved: true)),
                       Plan(target: trashed, startsAccess: false, remakesBookmark: false, moved: false, opens: false),
                       "a row that followed its document into the Trash: not opened from there")
        XCTAssertFalse(RecentFileOpening.plan(stored: trashed, resolved: nil, isStale: false,
                                              trash: Trash(stored: true)).opens)
        XCTAssertEqual(RecentFileOpening.plan(stored: doc("a"), resolved: trashed, isStale: false,
                                              trash: Trash(resolved: true), shown: [trashed]),
                       Plan(target: trashed, startsAccess: false, remakesBookmark: false, moved: false),
                       "an open window shows it: that window comes forward, nothing moves")
        XCTAssertTrue(RecentFileOpening.plan(stored: trashed, resolved: nil, isStale: false,
                                             trash: Trash(stored: true), shown: [trashed]).opens)
        XCTAssertEqual(RecentFileOpening.plan(stored: trashed, resolved: doc("a"), isStale: false,
                                              trash: Trash(stored: true)),
                       Plan(target: doc("a"), startsAccess: true, remakesBookmark: false, moved: true),
                       "put back from the Trash: the entry follows it out")
    }

    func testAccessIsStartedOncePerFileAndStoppedOnlyWhenNothingShowsIt() {
        let access = makeAccess()
        access.documentClosed(doc("z"))
        XCTAssertEqual(openFilesReads, 0, "nothing held: nothing asked (the unsandboxed build)")

        XCTAssertTrue(access.begin(doc("a")))
        XCTAssertFalse(access.begin(doc("a")), "a second open starts nothing")
        XCTAssertEqual(starts, [doc("a")])
        openFiles = [doc("a")]
        access.documentClosed(doc("a"))
        XCTAssertEqual(stops, [], "never while a document shows it")
        openFiles = []
        access.documentClosed(doc("z"))
        XCTAssertEqual(stops, [doc("a")])
        XCTAssertEqual(access.heldCount, 0)
        access.documentClosed(doc("a"))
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

    /// An open in flight (begun, its document not yet in the controller)
    /// keeps its access through another window's close; once its document
    /// showed, the usual rule (released when nothing shows the file).
    func testAnOpenInFlightKeepsItsAccessThroughAnotherWindowsClose() {
        let access = makeAccess()
        XCTAssertTrue(access.begin(doc("a")))
        openFiles = []
        access.documentClosed(doc("b"))
        XCTAssertEqual(stops, [], "a's document has not joined yet: its access stays")

        openFiles = [doc("a")]
        access.documentClosed(doc("c"))
        XCTAssertFalse(access.begin(doc("a")))
        XCTAssertEqual(starts, [doc("a")], "started exactly once")
        XCTAssertEqual(stops, [])
        XCTAssertEqual(access.heldCount, 1)

        openFiles = []
        access.documentClosed(doc("a"))
        XCTAssertEqual(stops, [doc("a")], "its own close releases it")
        XCTAssertEqual(access.heldCount, 0)

        // Renamed while in flight: the mark follows the file.
        XCTAssertTrue(access.begin(doc("d")))
        access.fileMoved(fromKeys: [RecentDocumentsStore.fileKey(doc("d"))], to: doc("d2"))
        access.documentClosed(doc("b"))
        XCTAssertEqual(stops, [doc("a")])
        access.documentClosed(doc("d2"))
        XCTAssertEqual(stops, [doc("a"), doc("d")])
        XCTAssertEqual(starts.count, stops.count + access.heldCount, "balanced")
    }

    func testAFailedOpenGivesItsAccessBackAtOnceThroughOtherCloses() {
        let access = makeAccess()
        XCTAssertTrue(access.begin(doc("a")))
        access.documentClosed(doc("b"))
        XCTAssertEqual(stops, [])
        access.openFailed(doc("a"), begun: true)
        XCTAssertEqual(stops, [doc("a")], "at once")
        XCTAssertEqual(access.heldCount, 0)
        access.documentClosed(doc("b"))
        XCTAssertEqual(stops, [doc("a")], "once")
        XCTAssertTrue(access.begin(doc("a")), "a new open starts again")
        XCTAssertEqual(starts, [doc("a"), doc("a")])
    }

    // MARK: - Notes before launch ends

    /// The sandboxed build's launch gate (`QuickMDApp.init`) holds a note
    /// AppKit makes before the store exists, and the store's own list gets
    /// it when the store installs its gates; AppKit's original never runs.
    func testANoteBeforeTheStoreReachesTheOwnListAndNeverAppKit() {
        let gate = LaunchNoteGate()
        appKit.noteGate = { gate.note($0) }
        appKit.noteMethodReplacedEarly = true
        let early = appKit.openDocument(doc("early"))
        XCTAssertEqual(appKit.originalNotes, 0, "AppKit's original never runs")
        XCTAssertEqual(gate.heldCount, 1)
        let own = makeOwnList()
        XCTAssertEqual(own.urls, [])

        let store = RecentDocumentsStore(environment: .forBuild(
            isSandboxed: true, system: appKit.environment, ownList: own, access: makeAccess(), launchGate: gate))
        store.installGates()
        XCTAssertEqual(own.urls, [doc("early")], "the held note reaches the own list")
        XCTAssertEqual(gate.heldCount, 0)
        _ = appKit.openDocument(doc("later"))
        appKit.close(early)
        XCTAssertEqual(own.urls, [doc("early"), doc("later")])
        XCTAssertEqual(appKit.originalNotes, 0)
        XCTAssertEqual(appKit.urls, [], "the system's list is never written")
    }

    func testTheUnsandboxedBuildNeverAsksForTheLaunchGate() {
        var gatesMade = 0
        func launchGate() -> LaunchNoteGate? { gatesMade += 1; return LaunchNoteGate() }
        let store = RecentDocumentsStore(environment: .forBuild(
            isSandboxed: false, system: appKit.environment, ownList: makeOwnList(), access: makeAccess(),
            launchGate: launchGate()))
        store.installGates()
        _ = appKit.openDocument(doc("a"))
        XCTAssertEqual(gatesMade, 0)
        XCTAssertEqual(appKit.originalNotes, 1, "AppKit's own note, as in 1.18.0")
    }

    // MARK: - Gone files

    func testAGoneFileLeavesTheListAtLaunchAndAfterAFailedOpen() {
        let finder = GoneFinder()
        let own = makeOwnList(finder: finder)
        own.note(doc("a"))
        own.note(doc("b"))
        own.note(doc("c"))
        bookmarks.answerAll()
        let store = makeStore(sandboxed: true, own: own)
        XCTAssertEqual(store.documents, [doc("c"), doc("b"), doc("a")])

        store.dropGoneEntries()
        XCTAssertEqual(finder.asked.map(\.paths), [[doc("c").path, doc("b").path, doc("a").path]])
        XCTAssertEqual(finder.asked.map(\.atLaunch), [true])
        XCTAssertEqual(own.urls.count, 3, "nothing goes before the answer")
        finder.answer(gone: [doc("b")])
        XCTAssertEqual(own.urls, [doc("c"), doc("a")])
        XCTAssertEqual(storedEntries().paths, [doc("c").path, doc("a").path])
        XCTAssertEqual(store.documents, [doc("c"), doc("a")], "its row goes too")
        XCTAssertEqual(store.shownSystemRecents(), [doc("c"), doc("a")])
        XCTAssertNil(suite.defaults.object(forKey: RecentDocumentsStore.removedKeysDefaultsKey),
                     "no fingerprint: it was not removed by the reader")

        // A failed open asks about that file alone, not at launch.
        store.dropIfGone(doc("a"))
        XCTAssertEqual(finder.asked.last?.paths, [doc("a").path])
        XCTAssertEqual(finder.asked.last?.atLaunch, false)
        finder.answer(gone: [])
        XCTAssertEqual(own.urls, [doc("c"), doc("a")], "not gone (a volume away): kept")
        store.dropIfGone(doc("a"))
        finder.answer(gone: [doc("a")])
        XCTAssertEqual(own.urls, [doc("c")])
        XCTAssertEqual(store.documents, [doc("c")])
        store.dropIfGone(doc("unlisted"))
        XCTAssertEqual(finder.asked.count, 3, "a file not listed: nothing asked")
        XCTAssertEqual(appKit.originalNotes, 0)
    }

    /// THE rule for late answers: a file listed again, renamed or moved
    /// since the question is never dropped by its answer, nor anything after
    /// a clear.
    func testALateGoneAnswerKeepsAFileListedOrMovedSinceAndAClearWins() {
        let finder = GoneFinder()
        let own = makeOwnList(finder: finder)
        own.note(doc("a"))
        own.note(doc("b"))
        own.note(doc("c"))
        let store = makeStore(sandboxed: true, own: own)

        store.dropGoneEntries()
        own.note(doc("a"))
        own.move(fromKeys: [RecentDocumentsStore.fileKey(doc("b"))], to: doc("b2"))
        finder.answer(gone: [doc("a"), doc("b2"), doc("c")])
        XCTAssertEqual(own.urls, [doc("a"), doc("b2")], "only c, untouched since, goes")

        store.dropGoneEntries()
        store.clear()
        XCTAssertEqual(own.urls, [])
        finder.answer(gone: [doc("a")])
        XCTAssertEqual(own.urls, [])
        XCTAssertEqual(store.documents, [])
    }

    /// A window restored from the Trash keeps its row: the launch pass
    /// spares an entry whose file a document shows when its answer is
    /// applied (the click's comparison, `fileKey`: `/private/tmp/…` is
    /// `/tmp/…`), also a document that came after the question; once no
    /// window shows the file, the next launch drops it.
    func testTheLaunchPassKeepsTheEntryOfAFileADocumentShows() {
        let finder = GoneFinder()
        let own = makeOwnList(finder: finder)
        let trashed = URL(fileURLWithPath: "/tmp/OwnRecentListTests/.Trash/a.md", isDirectory: false)
        let late = URL(fileURLWithPath: "/tmp/OwnRecentListTests/.Trash/b.md", isDirectory: false)
        own.note(late)
        own.note(doc("c"))
        let store = makeStore(sandboxed: true, own: own)
        // Restored before the question (its note reached the list then).
        let restored = appKit.openDocument(trashed)
        bookmarks.answerAll()
        XCTAssertEqual(own.urls, [trashed, doc("c"), late])

        store.dropGoneEntries()
        // Restored after the question, under another spelling, its note not
        // (yet) on the list.
        appKit.open.append(FakeDocument(URL(fileURLWithPath: "/private/tmp/OwnRecentListTests/.Trash/b.md",
                                            isDirectory: false)))
        finder.answer(gone: [trashed, doc("c"), late])
        XCTAssertEqual(own.urls, [trashed, late], "the files windows show keep their entries; c goes")
        XCTAssertEqual(storedEntries().paths, [trashed.path, late.path])
        XCTAssertFalse(store.documents.contains(doc("c")))

        // The windows close; the next launch drops both.
        appKit.close(restored)
        appKit.open.removeAll()
        let nextOwn = makeOwnList(finder: finder)
        let next = makeStore(sandboxed: true, own: nextOwn)
        next.dropGoneEntries()
        finder.answer(gone: [trashed, late])
        XCTAssertEqual(nextOwn.urls, [])
        XCTAssertEqual(appKit.originalNotes, 0)
    }

    /// The launch pass waits for the end of window restoration
    /// (`RestoredWindowsWait`, AppKit's notification): a window restored
    /// after launch ended (measured: about 0.1 s after) is open when the
    /// answer spares its file. With nothing to restore the notification came
    /// before launch ended and the pass runs at once; a click's check never
    /// waits.
    func testTheLaunchPassWaitsForWindowRestoration() {
        let finder = GoneFinder()
        let own = makeOwnList(finder: finder)
        let trashed = URL(fileURLWithPath: "/tmp/OwnRecentListTests/.Trash/a.md", isDirectory: false)
        own.note(trashed)
        own.note(doc("c"))
        bookmarks.answerAll()
        let center = NotificationCenter()
        let restoration = RestoredWindowsWait()
        restoration.observe(center: center)
        let store = RecentDocumentsStore(environment: .forBuild(
            isSandboxed: true, system: appKit.environment, ownList: own, access: makeAccess(),
            restoration: restoration))
        store.installGates()

        store.dropGoneEntries()
        XCTAssertTrue(finder.asked.isEmpty, "nothing is asked while windows are being restored")
        store.dropIfGone(doc("c"))
        XCTAssertEqual(finder.asked.map(\.atLaunch), [false], "a click's check does not wait")
        finder.answer(gone: [])
        // The window comes back from the Trash; then AppKit says restoration is over.
        _ = appKit.openDocument(trashed)
        center.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        XCTAssertEqual(finder.asked.map(\.atLaunch), [false, true])
        finder.answer(gone: [trashed, doc("c")])
        XCTAssertEqual(own.urls, [trashed], "the restored window's entry stays, c goes")
        center.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        XCTAssertEqual(finder.asked.count, 2, "once")

        // Nothing to restore: the notification came before launch ended.
        let earlyCenter = NotificationCenter()
        let early = RestoredWindowsWait()
        early.observe(center: earlyCenter)
        earlyCenter.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        let next = RecentDocumentsStore(environment: .forBuild(
            isSandboxed: true, system: appKit.environment, ownList: makeOwnList(finder: finder), access: makeAccess(),
            restoration: early))
        next.dropGoneEntries()
        XCTAssertEqual(finder.asked.count, 3, "at once")
    }

    func testTheUnsandboxedBuildDropsNothingItself() {
        let finder = GoneFinder()
        appKit.urls = [doc("a")]
        let store = makeStore(sandboxed: false, own: makeOwnList(finder: finder))
        store.dropGoneEntries()
        store.dropIfGone(doc("a"))
        XCTAssertTrue(finder.asked.isEmpty)
        XCTAssertEqual(store.documents, [doc("a")])
    }

    private typealias Presence = RecentFilePresence

    /// `resolves`: the bookmark finds its file (at `found`, else a moved
    /// one); `trash`: the paths a Trash holds.
    private func probe(path: Presence.PathState = .missing, mounts: [String: Presence.MountState] = [:],
                       recorded: (mountPoint: String, uuid: String?)? = nil,
                       resolves: Bool = false, found: URL? = nil, trash: Set<String> = [],
                       link: Bool = false) -> Presence.Probe {
        let found = found ?? URL(fileURLWithPath: "/Users/someone/moved/a.md", isDirectory: false)
        return Presence.Probe(pathState: { _ in path }, mountState: { mounts[$0] ?? .absent },
                       recordedVolume: { _ in recorded }, resolves: { _ in resolves ? found : nil },
                       isInTrash: { trash.contains($0.path) }, throughLink: { _ in link })
    }

    /// Deleted versus away: a missing path is GONE only on a volume that is
    /// there now (the startup volume, or a mounted one that is the volume the
    /// bookmark recorded) and when the bookmark does not find the file.
    func testAFileIsGoneOnlyWhenMissingOnAVolumeThatIsThere() {
        let bookmark = Data("bookmark".utf8)
        let home = "/Users/someone/a.md"
        XCTAssertEqual(Presence.judge(path: home, bookmark: nil, probe: probe(path: .exists)), .present)
        XCTAssertEqual(Presence.judge(path: home, bookmark: nil, probe: probe()), .gone, "deleted on the startup volume")
        XCTAssertEqual(Presence.judge(path: home, bookmark: bookmark, probe: probe(recorded: ("/", "BOOT"))), .gone)
        XCTAssertEqual(Presence.judge(path: home, bookmark: bookmark, probe: probe(recorded: ("/", "BOOT"), resolves: true)),
                       .present, "moved: its bookmark finds it")
        XCTAssertEqual(Presence.judge(path: home, bookmark: nil, probe: probe(path: .unknown)), .unknown,
                       "a look refused: kept")

        let disk = "/Volumes/Disk/notes/a.md"
        XCTAssertEqual(Presence.judge(path: disk, bookmark: nil, probe: probe()), .unknown, "the disk is not mounted: kept")
        XCTAssertEqual(Presence.judge(path: disk, bookmark: nil, probe: probe(mounts: ["/Volumes/Disk": .unknown])),
                       .unknown)
        XCTAssertEqual(Presence.judge(path: disk, bookmark: nil,
                                      probe: probe(mounts: ["/Volumes/Disk": .mounted(uuid: "D1")])), .gone)
        let recorded: (mountPoint: String, uuid: String?) = ("/Volumes/Disk", "D1")
        XCTAssertEqual(Presence.judge(path: disk, bookmark: bookmark,
                                      probe: probe(mounts: ["/Volumes/Disk": .mounted(uuid: "OTHER")], recorded: recorded)),
                       .unknown, "another disk under the same name: kept")
        XCTAssertEqual(Presence.judge(path: disk, bookmark: bookmark,
                                      probe: probe(mounts: ["/Volumes/Disk": .mounted(uuid: nil)], recorded: recorded)),
                       .unknown, "its UUID unreadable: kept")
        XCTAssertEqual(Presence.judge(path: disk, bookmark: bookmark,
                                      probe: probe(mounts: ["/Volumes/Disk": .mounted(uuid: "D1")], recorded: recorded)),
                       .gone)
        XCTAssertEqual(Presence.judge(path: disk, bookmark: bookmark,
                                      probe: probe(mounts: ["/Volumes/Disk": .mounted(uuid: "D1")], recorded: recorded,
                                                   resolves: true)), .present)
        XCTAssertEqual(Presence.judge(path: "/Volumes/Disk 1/notes/a.md", bookmark: bookmark,
                                      probe: probe(mounts: ["/Volumes/Disk 1": .mounted(uuid: "D2")], recorded: recorded)),
                       .unknown, "the volume the bookmark recorded decides, not the path")
        XCTAssertEqual(Presence.judge(path: "/net/server/a.md", bookmark: nil, probe: probe()), .unknown)
        XCTAssertEqual(Presence.judge(path: "/Network/Servers/a.md", bookmark: nil, probe: probe()), .unknown)
        XCTAssertEqual(Presence.judge(path: "/Volumes/a.md", bookmark: nil, probe: probe()), .unknown)
    }

    /// A file in a Trash counts as deleted: a bookmark that follows it there
    /// (`~/.Trash`, or a volume's `.Trashes/<uid>`) does not keep its entry,
    /// and neither does a stored path in a Trash (the row followed an open
    /// document there). A move anywhere else still keeps it.
    func testAFileInATrashCountsAsDeleted() {
        let bookmark = Data("bookmark".utf8)
        let home = "/Users/someone/a.md"
        let homeTrash = URL(fileURLWithPath: "/Users/someone/.Trash/a.md", isDirectory: false)
        XCTAssertEqual(Presence.judge(path: home, bookmark: bookmark,
                                      probe: probe(recorded: ("/", "BOOT"), resolves: true, found: homeTrash,
                                                   trash: [homeTrash.path])),
                       .gone, "its bookmark resolves into the Trash")
        XCTAssertEqual(Presence.judge(path: home, bookmark: bookmark,
                                      probe: probe(recorded: ("/", "BOOT"), resolves: true, found: homeTrash)),
                       .present, "the same place outside a Trash: moved, kept")
        XCTAssertEqual(Presence.judge(path: homeTrash.path, bookmark: bookmark,
                                      probe: probe(path: .exists, recorded: ("/", "BOOT"), resolves: true,
                                                   found: homeTrash, trash: [homeTrash.path])),
                       .gone, "its stored path is in the Trash")
        XCTAssertEqual(Presence.judge(path: homeTrash.path, bookmark: nil,
                                      probe: probe(path: .exists, trash: [homeTrash.path])), .gone)

        let disk = "/Volumes/Disk/notes/a.md"
        let diskTrash = URL(fileURLWithPath: "/Volumes/Disk/.Trashes/501/a.md", isDirectory: false)
        let recorded: (mountPoint: String, uuid: String?) = ("/Volumes/Disk", "D1")
        XCTAssertEqual(Presence.judge(path: disk, bookmark: bookmark,
                                      probe: probe(mounts: ["/Volumes/Disk": .mounted(uuid: "D1")], recorded: recorded,
                                                   resolves: true, found: diskTrash, trash: [diskTrash.path])),
                       .gone, "a volume's Trash too")
        XCTAssertEqual(Presence.judge(path: disk, bookmark: bookmark,
                                      probe: probe(recorded: recorded, resolves: true, found: diskTrash,
                                                   trash: [diskTrash.path])),
                       .unknown, "its volume is away: nothing is looked at, kept")
    }

    func testTheLaunchCheckJudgesOnlyTheStartupVolume() {
        let bookmark = Data("bookmark".utf8)
        XCTAssertTrue(Presence.isOnStartupVolume(path: "/Users/someone/a.md", bookmark: nil, probe: probe()))
        XCTAssertTrue(Presence.isOnStartupVolume(path: "/private/tmp/a.md", bookmark: bookmark,
                                                 probe: probe(recorded: ("/", "BOOT"))))
        XCTAssertFalse(Presence.isOnStartupVolume(path: "/Volumes/Disk/a.md", bookmark: nil, probe: probe()))
        XCTAssertFalse(Presence.isOnStartupVolume(path: "/Users/someone/a.md", bookmark: bookmark,
                                                  probe: probe(recorded: ("/Volumes/Disk", "D1"))),
                       "the bookmark's record decides")
        XCTAssertFalse(Presence.isOnStartupVolume(path: "/net/server/a.md", bookmark: nil, probe: probe()))
    }

    /// The live probe on a real file in the temporary folder (the startup
    /// volume): present, then gone once deleted. The only test here that
    /// touches the file system.
    func testTheLiveProbeTellsAPresentFileFromADeletedOne() throws {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwnRecentListTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("a.md", isDirectory: false)
        try Data("# a\n".utf8).write(to: file)
        let bookmark = try? ReadOnlyBookmark.make(for: file)
        let live = Presence.Probe.live

        XCTAssertEqual(Presence.judge(path: file.path, bookmark: bookmark, probe: live), .present)
        XCTAssertTrue(Presence.isOnStartupVolume(path: file.path, bookmark: bookmark, probe: live))
        XCTAssertEqual(live.pathState(file.appendingPathComponent("b.md").path), .missing, "ENOTDIR is missing")
        XCTAssertEqual(live.mountState(folder.path), .unknown, "a folder on its parent's device is no mount point")
        XCTAssertEqual(live.mountState(folder.appendingPathComponent("absent").path), .absent)
        XCTAssertFalse(live.isInTrash(file), "a file in the temporary folder is in no Trash")
        XCTAssertFalse(live.isInTrash(folder), "nor is a folder")
        try FileManager.default.removeItem(at: file)
        XCTAssertFalse(live.isInTrash(file), "a missing file: false")
        XCTAssertEqual(Presence.judge(path: file.path, bookmark: bookmark, probe: live), .gone)
        XCTAssertEqual(Presence.judge(path: file.path, bookmark: nil, probe: live), .gone)
    }

    /// An entry WITHOUT a bookmark whose path runs through a symbolic link is
    /// never judged gone (at launch nor by `dropIfGone`): the link may lead
    /// to a volume that is away (`~/Work` → `/Volumes/Ext/Work`), which its
    /// path alone cannot tell. Real files in a temporary folder: a folder
    /// reached through a link, its target present, then removed. The same
    /// file by its real path, and an entry WITH a bookmark, are judged as
    /// before.
    func testAPathThroughALinkWithoutABookmarkIsNeverJudgedGone() throws {
        let missingHome = "/Users/someone/Work/a.md"
        XCTAssertEqual(Presence.judge(path: missingHome, bookmark: nil, probe: probe(link: true)), .unknown)
        XCTAssertEqual(Presence.judge(path: missingHome, bookmark: Data("bookmark".utf8),
                                      probe: probe(recorded: ("/", "BOOT"), link: true)),
                       .gone, "with a bookmark: the bookmark's volume decides, as before")

        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("OwnRecentListTests-\(UUID().uuidString)", isDirectory: true)
        let target = folder.appendingPathComponent("Ext", isDirectory: true)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let link = folder.appendingPathComponent("Work", isDirectory: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let real = target.appendingPathComponent("a.md", isDirectory: false)
        try Data("# a\n".utf8).write(to: real)
        let viaLink = link.appendingPathComponent("a.md", isDirectory: false).path
        let bookmark = try? ReadOnlyBookmark.make(for: URL(fileURLWithPath: viaLink, isDirectory: false))
        let live = Presence.Probe.live

        XCTAssertFalse(live.throughLink(real.path), "the temporary folder's own /var is the system's link: not counted")
        XCTAssertTrue(live.throughLink(viaLink))
        XCTAssertTrue(live.throughLink(link.path), "the last component counts too")
        XCTAssertTrue(Presence.isOnStartupVolume(path: viaLink, bookmark: nil, probe: live),
                      "the launch pass judges it (its path names no other volume)")
        XCTAssertEqual(Presence.judge(path: viaLink, bookmark: nil, probe: live), .unknown, "target there: kept")
        XCTAssertEqual(Presence.judge(path: real.path, bookmark: nil, probe: live), .present)

        // The target goes, as a disk behind the link that is away.
        try FileManager.default.removeItem(at: target)
        XCTAssertEqual(live.pathState(viaLink), .missing, "the link dangles")
        XCTAssertEqual(Presence.judge(path: viaLink, bookmark: nil, probe: live), .unknown, "target gone: still kept")
        XCTAssertEqual(Presence.judge(path: real.path, bookmark: nil, probe: live), .gone,
                       "the real path, no link: the rule as before")
        if let bookmark {
            XCTAssertEqual(Presence.judge(path: viaLink, bookmark: bookmark, probe: live), .gone,
                           "with a bookmark: unchanged")
        }
    }

    func testTheReadOnlyBookmarkAllowsOnlyReading() {
        XCTAssertTrue(ReadOnlyBookmark.creationOptions.contains(.securityScopeAllowOnlyReadAccess),
                      "a read-write bookmark of a document makes macOS mark it")
        XCTAssertTrue(ReadOnlyBookmark.creationOptions.contains(.withSecurityScope))
    }
}
