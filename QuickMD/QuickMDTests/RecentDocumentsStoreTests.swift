import XCTest
import AppKit

/// `RecentDocumentsStore`: a document joins the recent lists when its window
/// opens, once per window token, never again when the same window's tab is
/// shown; every clear (ours, or AppKit's own Clear Menu) stays cleared while
/// the cleared documents are still open — also when AppKit notes them by
/// itself as they close (`notePolicy`, asked by the gate in front of
/// `noteNewRecentDocument:`; the clear policy run by the gate in front of
/// `clearRecentDocuments:`). Every test builds its own store over a fake
/// AppKit: nothing here touches `NSDocumentController.shared`, the real
/// recent list, `RecentDocumentsStore.shared`, the runtime or the file system
/// (the URLs are only names). No waits, no clock.
@MainActor
final class RecentDocumentsStoreTests: XCTestCase {

    /// An open document as AppKit holds it: an object with a file URL.
    private final class FakeDocument: NSObject {
        let url: URL
        init(_ url: URL) { self.url = url }
    }

    /// A stand-in for AppKit with its shape: a noted URL moves to the top,
    /// clear empties the list; AppKit's own notes for a document (open,
    /// close, quit) go through the installed note gate, as
    /// `noteNewRecentDocument:` does, and every clear through the installed
    /// clear gate first, as `clearRecentDocuments:` does.
    @MainActor
    private final class SystemList {
        var urls: [URL] = []
        var reads = 0
        /// Our own registrations (`noteSystem`).
        var noted: [URL] = []
        var clears = 0
        var open: [FakeDocument] = []
        var openReads = 0
        var gateInstalls = 0
        var gatesAnswer = RecentDocumentsStore.Gates(notes: true, clears: true, opens: true)
        var noteGate: ((AnyObject?) -> Bool)?
        var clearGate: (@MainActor () -> Void)?
        var openGate: (@MainActor (AnyObject) -> Void)?
        /// The test's own defaults (`TemporaryDefaults`), never the real ones.
        let defaults: UserDefaults
        /// The remembered reading places the store forgets (T2c), over the
        /// same test defaults; nil for the tests that are not about them.
        var readingPlaces: ReadingPlacesStore?
        /// Canonical paths by path (a symlink's target, the volume's letter
        /// case); a path not in it cannot be read. No real file is touched.
        var canonical: [String: String] = [:]
        /// Resolutions asked for (the app's would each read one path, off
        /// the main thread).
        var canonicalReads = 0
        /// Asked, not answered yet: answered only by `resolvePending()`, so
        /// a test decides when "later" is (no clock, no queue).
        private var pending: [(URL, @MainActor (String?) -> Void)] = []

        init(defaults: UserDefaults) {
            self.defaults = defaults
        }

        /// Answers every resolution asked so far, in the order asked.
        func resolvePending() {
            while !pending.isEmpty {
                let (url, done) = pending.removeFirst()
                done(canonical[url.path])
            }
        }

        var environment: RecentDocumentsStore.Environment {
            .init(
                systemRecents: { [unowned self] in reads += 1; return urls },
                noteSystem: { [unowned self] url in
                    noted.append(url)
                    put(url)
                },
                clearSystem: { [unowned self] in appKitClears() },
                openDocuments: { [unowned self] in openReads += 1; return open },
                fileURL: { ($0 as? FakeDocument)?.url },
                installGates: { [unowned self] allowsNote, willClear, openedAgain in
                    gateInstalls += 1
                    if gatesAnswer.notes { noteGate = allowsNote }
                    if gatesAnswer.clears { clearGate = willClear }
                    if gatesAnswer.opens { openGate = openedAgain }
                    return gatesAnswer
                },
                defaults: defaults,
                resolveCanonicalPath: { [unowned self] url, done in
                    canonicalReads += 1
                    pending.append((url, done))
                },
                readingPlaces: readingPlaces)
        }

        private func put(_ url: URL) {
            urls.removeAll { $0 == url }
            urls.insert(url, at: 0)
        }

        /// AppKit's own note (`addDocument:` / `removeDocument:`), through
        /// the note gate when one is installed.
        func appKitNotes(_ document: FakeDocument) {
            if noteGate?(document) ?? true { put(document.url) }
        }

        /// `clearRecentDocuments:`, whoever sends it (our `clearSystem`, or
        /// AppKit's own Clear Menu on macOS 13 to 26): the clear gate first.
        func appKitClears() {
            clearGate?()
            clears += 1
            urls.removeAll()
        }

        /// The reader opens a document that is ALREADY open (Finder, `open`,
        /// the Dock, File ▸ Open…, our DocumentOpener): AppKit selects its tab
        /// and notes NOTHING (measured); its open funnel reports
        /// `documentWasAlreadyOpen` to the open gate.
        func appKitOpensAgain(_ document: FakeDocument) {
            openGate?(document)
        }

        /// A document opens: AppKit adds and notes it.
        func openDocument(_ url: URL) -> FakeDocument {
            let document = FakeDocument(url)
            open.append(document)
            appKitNotes(document)
            return document
        }

        /// A document closes (a tab closed, or the app quits): AppKit notes
        /// it, then lets it go.
        func close(_ document: FakeDocument) {
            appKitNotes(document)
            open.removeAll { $0 === document }
        }
    }

    private var system: SystemList!
    private var suite: TemporaryDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suite = try TemporaryDefaults("RecentDocumentsStoreTests")
        system = SystemList(defaults: suite.defaults)
    }

    override func tearDown() {
        system = nil
        suite?.remove()
        suite = nil
        super.tearDown()
    }

    private func doc(_ name: String) -> URL {
        URL(fileURLWithPath: "/RecentDocumentsStoreTests/\(name).md", isDirectory: false)
    }

    /// A store as the app has it after launch: gates installed (as
    /// `applicationDidFinishLaunching` does), unless a test says otherwise.
    private func makeStore(installingGates: Bool = true) -> RecentDocumentsStore {
        let store = RecentDocumentsStore(environment: system.environment)
        if installingGates { store.installGates() }
        return store
    }

    // MARK: - Seed

    func testTheStoreStartsWithTheSystemListAndWritesNothing() {
        system.urls = [doc("b"), doc("a")]
        let store = makeStore(installingGates: false)
        XCTAssertEqual(store.documents, [doc("b"), doc("a")])
        XCTAssertEqual(system.reads, 1)
        XCTAssertEqual(system.noted, [])
        XCTAssertEqual(system.clears, 0)
        XCTAssertEqual(system.gateInstalls, 0, "creating the store installs nothing")
        XCTAssertEqual(store.rememberedWindowCount, 0)
    }

    func testTheSeedIsStandardizedDeduplicatedAndCapped() {
        system.urls = [URL(fileURLWithPath: "/RecentDocumentsStoreTests/./x.md", isDirectory: false),
                       doc("y"), doc("x")]
        let store = makeStore()
        XCTAssertEqual(store.documents, [doc("x"), doc("y")])
        store.noteOpened(doc("x"), window: UUID())
        XCTAssertEqual(store.documents, [doc("x"), doc("y")], "one entry for x")

        system.urls = (0..<(RecentDocumentsStore.maxEntries + 10)).map { doc("s\($0)") }
        let full = makeStore()
        XCTAssertEqual(full.documents, (0..<RecentDocumentsStore.maxEntries).map { doc("s\($0)") })
    }

    // MARK: - De-duplication and the cap

    func testADocumentOpenedAgainInANewWindowMovesToTheTopOnce() {
        let store = makeStore()
        store.noteOpened(doc("x"), window: UUID())
        store.noteOpened(doc("y"), window: UUID())
        // Another spelling of x's path: the same document.
        store.noteOpened(URL(fileURLWithPath: "/RecentDocumentsStoreTests/./x.md", isDirectory: false), window: UUID())
        XCTAssertEqual(store.documents, [doc("x"), doc("y")])
        XCTAssertEqual(system.noted, [doc("x"), doc("y"), doc("x")],
                       "every new window tells the system, standardized")
        XCTAssertEqual(system.urls, [doc("x"), doc("y")])
    }

    func testTheListKeepsTheNewestDocumentsUpToTheCap() {
        let store = makeStore()
        let count = RecentDocumentsStore.maxEntries + 5
        for index in 0..<count {
            store.noteOpened(doc("d\(index)"), window: UUID())
        }
        XCTAssertEqual(store.documents.count, RecentDocumentsStore.maxEntries)
        XCTAssertEqual(store.documents.first, doc("d\(count - 1)"))
        XCTAssertEqual(store.documents.last, doc("d5"))
        XCTAssertFalse(store.documents.contains(doc("d4")))
        XCTAssertEqual(system.noted.count, count)
    }

    // MARK: - Once per window

    func testTheSameWindowTokenTwiceRegistersOnce() {
        let store = makeStore()
        let windowX = UUID()
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("y"), window: UUID())
        // x's tab is shown again: nothing moves, the system hears nothing.
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("x"), window: windowX)
        XCTAssertEqual(store.documents, [doc("y"), doc("x")], "the order is the order of opening")
        XCTAssertEqual(system.noted, [doc("x"), doc("y")])
    }

    func testClearEmptiesTheSessionListAndTheSystemList() {
        system.urls = [doc("a"), doc("b")]
        let store = makeStore()
        store.noteOpened(doc("c"), window: UUID())
        XCTAssertEqual(store.documents, [doc("c"), doc("a"), doc("b")])
        store.clear()
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
        XCTAssertEqual(system.clears, 1)
    }

    func testAfterClearAWindowAlreadyOpenDoesNotAddItsDocumentAgain() {
        let store = makeStore()
        let windowX = UUID()
        let windowY = UUID()
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("y"), window: windowY)
        store.clear()
        // Tabs shown again, and the tabs that come forward while windows
        // close at quit: the same views, the same tokens.
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("y"), window: windowY)
        store.noteOpened(doc("x"), window: windowX)
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [], "nothing is back after a relaunch")
        XCTAssertEqual(system.noted, [doc("x"), doc("y")])
    }

    func testAfterClearANewWindowAddsItsDocument() {
        let store = makeStore()
        store.noteOpened(doc("x"), window: UUID())
        store.clear()
        store.noteOpened(doc("x"), window: UUID())
        XCTAssertEqual(store.documents, [doc("x")])
        XCTAssertEqual(system.urls, [doc("x")])
        XCTAssertEqual(system.noted, [doc("x"), doc("x")])
    }

    // MARK: - Remove

    func testRemoveTakesTheDocumentOffTheSessionListAndNeverRebuildsTheSystemList() {
        system.urls = [doc("a")]
        let store = makeStore()
        let windowX = UUID()
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("y"), window: UUID())
        XCTAssertEqual(system.urls, [doc("y"), doc("x"), doc("a")])
        store.remove(URL(fileURLWithPath: "/RecentDocumentsStoreTests/./x.md", isDirectory: false))
        XCTAssertEqual(store.documents, [doc("y"), doc("a")])
        XCTAssertEqual(system.urls, [doc("y"), doc("x"), doc("a")], "AppKit's list is left alone")
        XCTAssertEqual(system.clears, 0, "remove never calls clearSystem")
        XCTAssertEqual(system.noted, [doc("x"), doc("y")])
        // Its tab shown again does not bring it back either.
        store.noteOpened(doc("x"), window: windowX)
        XCTAssertEqual(store.documents, [doc("y"), doc("a")])
    }

    func testRemoveOfAFileTheSystemDoesNotListLeavesTheSystemListAlone() {
        system.urls = [doc("a"), doc("b")]
        let store = makeStore()
        store.remove(doc("z"))
        XCTAssertEqual(system.clears, 0)
        XCTAssertEqual(system.noted, [])
        XCTAssertEqual(system.urls, [doc("a"), doc("b")])
        XCTAssertEqual(store.documents, [doc("a"), doc("b")])
    }

    func testARemovedDocumentThatIsOpenIsNotMovedToTheTopWhenItCloses() {
        let store = makeStore()
        let x = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        _ = system.openDocument(doc("y"))
        store.noteOpened(doc("y"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(store.documents, [doc("y")])
        system.close(x)
        XCTAssertEqual(system.urls, [doc("y"), doc("x")], "its close is refused: x stays below y")
        // Opened again later: an opening.
        _ = system.openDocument(doc("x"))
        XCTAssertEqual(system.urls, [doc("x"), doc("y")])
    }

    func testClearAfterRemoveEmptiesEverythingAndKeepsBothOff() {
        let store = makeStore()
        let x = system.openDocument(doc("x"))
        let y = system.openDocument(doc("y"))
        store.remove(doc("x"))
        store.clear()
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
        XCTAssertEqual(store.notePolicy.refusedCount, 2)
        system.close(x)
        system.close(y)
        XCTAssertEqual(system.urls, [])
    }

    // MARK: - The remembered windows are bounded

    func testTheRememberedWindowsAreCappedOldestFirst() {
        let store = makeStore()
        let first = UUID()
        store.noteOpened(doc("first"), window: first)
        var latest = first
        for index in 0..<RecentDocumentsStore.maxRememberedWindows {
            latest = UUID()
            store.noteOpened(doc("w\(index % 10)"), window: latest)
        }
        XCTAssertEqual(store.rememberedWindowCount, RecentDocumentsStore.maxRememberedWindows)
        let notedBefore = system.noted.count
        // The newest window is still remembered: nothing.
        store.noteOpened(doc("w9"), window: latest)
        XCTAssertEqual(system.noted.count, notedBefore)
        // The oldest was dropped: it registers again, as a new window would.
        store.noteOpened(doc("first"), window: first)
        XCTAssertEqual(system.noted.count, notedBefore + 1)
        XCTAssertEqual(store.documents.first, doc("first"))
        XCTAssertEqual(store.rememberedWindowCount, RecentDocumentsStore.maxRememberedWindows)
    }

    // MARK: - AppKit's own notes after a clear (the gates)

    func testInstallGatesPutsBothGatesInOnce() {
        let store = makeStore(installingGates: false)
        XCTAssertNil(store.gates)
        store.installGates()
        store.installGates()
        XCTAssertEqual(system.gateInstalls, 1)
        XCTAssertEqual(store.gates, .init(notes: true, clears: true, opens: true))
        // Before anything is refused the note gate lets everything through.
        let a = system.openDocument(doc("a"))
        system.close(a)
        XCTAssertEqual(system.urls, [doc("a")])
    }

    func testADocumentOpenAtClearIsNotListedAgainWhenItClosesOrTheAppQuits() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        let b = system.openDocument(doc("b"))
        store.noteOpened(doc("b"), window: UUID())
        XCTAssertEqual(system.urls, [doc("b"), doc("a")])
        store.clear()
        // A tab closed, then the app quits with the other one open.
        system.close(b)
        XCTAssertEqual(system.urls, [], "File ▸ Open Recent stays empty after the tab closes")
        system.close(a)
        XCTAssertEqual(system.urls, [], "nothing is back after a relaunch")
        XCTAssertEqual(store.documents, [])
    }

    func testAnyNoteForADocumentOpenAtClearIsRefusedWhileItLives() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.clear()
        // Whatever AppKit notes for it before the close (a rename, say).
        system.appKitNotes(a)
        system.appKitNotes(a)
        system.close(a)
        XCTAssertEqual(system.urls, [])
    }

    func testAfterClearTheSameFileOpenedAgainIsListed() {
        let store = makeStore()
        let first = system.openDocument(doc("a"))
        store.clear()
        system.close(first)
        XCTAssertEqual(system.urls, [])
        // Opened again: a new instance, an opening.
        let second = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        XCTAssertEqual(system.urls, [doc("a")])
        XCTAssertEqual(store.documents, [doc("a")])
        system.close(second)
        XCTAssertEqual(system.urls, [doc("a")])
    }

    func testADocumentOpenedAfterClearIsListedAtOpenAndAtClose() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.clear()
        let c = system.openDocument(doc("c"))
        XCTAssertEqual(system.urls, [doc("c")])
        system.close(a)
        system.close(c)
        XCTAssertEqual(system.urls, [doc("c")], "its close notes it as AppKit always did")
    }

    func testASecondClearAlsoKeepsTheDocumentsOpenThenOff() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.clear()
        let c = system.openDocument(doc("c"))
        store.clear()
        XCTAssertEqual(store.notePolicy.refusedCount, 2)
        system.close(c)
        system.close(a)
        XCTAssertEqual(system.urls, [])
    }

    func testFailedGatesStillClearBothListsWithOneRunOfThePolicy() {
        system.gatesAnswer = .init(notes: false, clears: false, opens: false)
        system.urls = [doc("a")]
        let store = makeStore()
        _ = system.openDocument(doc("a"))
        let reads = system.openReads
        store.clear()
        XCTAssertEqual(store.gates, .init(notes: false, clears: false, opens: false))
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
        XCTAssertEqual(store.clearsHandled, 1)
        XCTAssertEqual(system.openReads, reads + 1, "the open documents captured once")
        store.installGates()
        XCTAssertEqual(system.gateInstalls, 1, "not retried")
    }

    // MARK: - Every clear goes through AppKit's clear (the clear gate)

    func testAppKitsOwnClearMenuClearsTheSessionListAndKeepsOpenDocumentsOff() {
        // macOS 13 to 26: the system's Open Recent is healthy and its Clear
        // Menu sends clearRecentDocuments: without calling our code.
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        let b = system.openDocument(doc("b"))
        store.noteOpened(doc("b"), window: UUID())
        system.appKitClears()
        XCTAssertEqual(store.documents, [], "the sidebar is cleared at once, not at the next launch")
        XCTAssertEqual(system.urls, [])
        XCTAssertEqual(store.clearsHandled, 1)
        system.close(b)
        system.close(a)
        XCTAssertEqual(system.urls, [])
    }

    func testOneClearRunsTheClearPolicyOnce() {
        let store = makeStore()
        _ = system.openDocument(doc("a"))
        var reads = system.openReads
        store.clear()
        XCTAssertEqual(store.clearsHandled, 1)
        XCTAssertEqual(system.clears, 1)
        XCTAssertEqual(system.openReads, reads + 1, "one capture of the open documents")
        reads = system.openReads
        system.appKitClears()
        XCTAssertEqual(store.clearsHandled, 2)
        XCTAssertEqual(system.openReads, reads + 1)
    }

    func testARemoveIsNotAClear() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        let y = system.openDocument(doc("y"))
        store.noteOpened(doc("y"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(store.clearsHandled, 0)
        XCTAssertEqual(system.clears, 0)
        XCTAssertEqual(store.documents, [doc("y")])
        XCTAssertEqual(store.notePolicy.refusedCount, 1, "only the removed file's document")
        system.close(y)
        XCTAssertEqual(system.urls.first, doc("y"), "the others are noted as always")
    }

    // MARK: - A cleared document's window comes back (the policy backs the token)

    func testANewTokenForADocumentStillOpenSinceTheClearAddsNothing() {
        let store = makeStore()
        _ = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        store.clear()
        // Its view appears with a token the store no longer knows (dropped
        // by the cap, or an onAppear again): still the refused document.
        store.noteOpened(doc("a"), window: UUID())
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
    }

    func testANewTokenWithANewInstanceOfAClearedFileIsListed() {
        let store = makeStore()
        let first = system.openDocument(doc("a"))
        store.clear()
        system.close(first)
        _ = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        XCTAssertEqual(store.documents, [doc("a")])
        XCTAssertEqual(system.urls, [doc("a")])
    }

    // MARK: - An explicit open of an already open document (DocumentOpener)

    func testAnExplicitOpenOfAClearedOpenDocumentListsItAgain() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        _ = system.openDocument(doc("b"))
        store.clear()
        // A sidebar row / Open Recent entry / link for a: AppKit only
        // selects its tab. A link's `..` is matched by its resolved path.
        let link = URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../a.md", isDirectory: false)
        system.canonical[link.path] = doc("a").path
        store.noteOpenedAgain(link)
        system.resolvePending()
        XCTAssertEqual(store.documents, [doc("a")])
        XCTAssertEqual(system.urls, [doc("a")])
        XCTAssertEqual(store.notePolicy.refusedCount, 1, "b stays refused")
        system.close(a)
        XCTAssertEqual(system.urls, [doc("a")], "its close is noted again")
    }

    func testAnExplicitOpenOfARemovedOpenDocumentListsItAgain() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        store.remove(doc("x"))
        store.noteOpenedAgain(doc("x"))
        XCTAssertEqual(store.documents, [doc("x")])
        XCTAssertEqual(system.urls, [doc("x")])
    }

    func testAnExplicitOpenOfAFileNotOpenOrNotRefusedChangesNothing() {
        let store = makeStore()
        _ = system.openDocument(doc("b"))
        store.noteOpened(doc("b"), window: UUID())
        store.noteOpened(doc("c"), window: UUID())
        let noted = system.noted
        store.noteOpenedAgain(doc("z"))
        store.noteOpenedAgain(doc("b"))
        XCTAssertEqual(store.documents, [doc("c"), doc("b")], "the order of opening stays")
        XCTAssertEqual(system.noted, noted)
    }

    // MARK: - A renamed or moved open document

    /// Opens `names` in that order, one window each; returns the tokens.
    @discardableResult
    private func openWindows(_ store: RecentDocumentsStore, _ names: [String]) -> [String: UUID] {
        var tokens: [String: UUID] = [:]
        for name in names {
            let token = UUID()
            tokens[name] = token
            store.noteOpened(doc(name), window: token)
        }
        return tokens
    }

    func testAMovedDocumentKeepsItsPlaceUnderItsNewName() {
        let store = makeStore()
        let windows = openWindows(store, ["y", "x", "z"])
        let noted = system.noted
        store.documentMoved(window: windows["x"]!, to: doc("x2"))
        XCTAssertEqual(store.documents, [doc("z"), doc("x2"), doc("y")])
        XCTAssertEqual(system.noted, noted, "the system's entry is a bookmark and follows the file")
        // A second rename of the same window follows the first.
        store.documentMoved(window: windows["x"]!, to: doc("x3"))
        XCTAssertEqual(store.documents, [doc("z"), doc("x3"), doc("y")])
    }

    /// The GUI case (G1): a file under /tmp was listed as `/tmp/…` (its
    /// existing spelling), and after the rename the view reports
    /// `/private/tmp/…` — the old path is gone, so standardizing it no longer
    /// drops "/private". None of these paths exist here.
    func testARenameUnderTmpFindsTheRowWhateverTheSpellingOfThePaths() {
        let store = makeStore()
        let dir = "/tmp/RecentDocumentsStoreTests-\(UUID().uuidString)"
        let listed = URL(fileURLWithPath: dir + "/x.md", isDirectory: false)
        let token = UUID()
        store.noteOpened(listed, window: token)
        store.noteOpened(doc("y"), window: UUID())
        let renamed = URL(fileURLWithPath: "/private" + dir + "/x2.md", isDirectory: false)
        store.documentMoved(window: token, to: renamed)
        XCTAssertEqual(store.documents.map(\.lastPathComponent), ["y.md", "x2.md"])
        XCTAssertEqual(store.documents.count, 2)
    }

    func testOneFileUnderTmpIsOneRowInEitherSpelling() {
        let dir = "RecentDocumentsStoreTests-\(UUID().uuidString)"
        system.urls = [URL(fileURLWithPath: "/tmp/\(dir)/x.md", isDirectory: false)]
        let store = makeStore()
        store.noteOpened(URL(fileURLWithPath: "/private/tmp/\(dir)/x.md", isDirectory: false), window: UUID())
        XCTAssertEqual(store.documents.count, 1)
        store.remove(URL(fileURLWithPath: "/tmp/\(dir)/x.md", isDirectory: false))
        system.urls = [URL(fileURLWithPath: "/private/tmp/\(dir)/x.md", isDirectory: false)]
        XCTAssertEqual(store.shownSystemRecents(), [], "the removed key matches AppKit's other spelling")
    }

    func testTheFileKeyDoesNotDependOnTheFileExisting() {
        func key(_ path: String) -> String { RecentDocumentsStore.fileKey(URL(fileURLWithPath: path, isDirectory: false)) }
        let gone = "RecentDocumentsStoreTests-\(UUID().uuidString)"
        XCTAssertEqual(key("/private/tmp/\(gone)/x.md"), key("/tmp/\(gone)/x.md"))
        XCTAssertEqual(key("/private/var/\(gone)/x.md"), key("/var/\(gone)/x.md"))
        XCTAssertEqual(key("/private/etc/\(gone)/x.md"), key("/etc/\(gone)/x.md"))
        XCTAssertEqual(key("/tmp/\(gone)//./x.md"), key("/tmp/\(gone)/x.md"))
        XCTAssertNotEqual(key("/tmp/\(gone)/sub/../x.md"), key("/tmp/\(gone)/x.md"),
                          "`..` is never folded as text (J2): its own spelling until resolved")
        XCTAssertEqual(key("/tmp/\(gone)/caf\u{00E9}.md"), key("/tmp/\(gone)/cafe\u{0301}.md"))
        // A URL whose path stays precomposed (percent-encoded NFC; Foundation
        // decomposes only `fileURLWithPath`): one STORED key by our own rule.
        // (Strings compare canonically anyway; the hash is over bytes.)
        let precomposed = URL(string: "file:///tmp/\(gone)/caf%C3%A9.md")!
        XCTAssertTrue(precomposed.path.unicodeScalars.contains("\u{00E9}"), "the probe URL really is NFC")
        XCTAssertEqual(RecentDocumentsStore.removalKey(for: precomposed),
                       RecentDocumentsStore.removalKey(for: URL(fileURLWithPath: "/tmp/\(gone)/cafe\u{0301}.md", isDirectory: false)))
        XCTAssertEqual(key("/private/tmp/\(gone)/x.md"), "/tmp/\(gone)/x.md")
        // Only those three links, and only as whole components.
        XCTAssertEqual(key("/private/tmpx/\(gone).md"), "/private/tmpx/\(gone).md")
        XCTAssertEqual(key("/private/Users/\(gone).md"), "/private/Users/\(gone).md")
        XCTAssertNotEqual(key("/tmp/\(gone)/x.md"), key("/tmp/\(gone)/y.md"))
    }

    func testAMoveOfAnUnknownWindowOrARemovedRowAddsNothing() {
        let store = makeStore()
        let windows = openWindows(store, ["x", "y"])
        store.documentMoved(window: UUID(), to: doc("q"))
        XCTAssertEqual(store.documents, [doc("y"), doc("x")])
        store.remove(doc("x"))
        store.documentMoved(window: windows["x"]!, to: doc("x2"))
        XCTAssertEqual(store.documents, [doc("y")])
    }

    func testAfterClearAMovedDocumentIsNotAdded() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        let token = UUID()
        store.noteOpened(doc("x"), window: token)
        store.clear()
        store.documentMoved(window: token, to: doc("x2"))
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
    }

    func testAMoveOntoAListedNameLeavesOneEntry() {
        let store = makeStore()
        let windows = openWindows(store, ["n", "x"])
        let yWindow = UUID()
        store.noteOpened(URL(fileURLWithPath: "/RecentDocumentsStoreTests/./y.md", isDirectory: false), window: yWindow)
        store.documentMoved(window: windows["x"]!, to: doc("n"))
        XCTAssertEqual(store.documents, [doc("y"), doc("n")])
        store.documentMoved(window: yWindow, to: doc("y"))
        XCTAssertEqual(store.documents, [doc("y"), doc("n")], "another spelling is not a move")
    }

    /// Review S1 (G2): a listed document renamed onto a name that was
    /// removed earlier is the reader's open file under that name: shown.
    func testAListedDocumentRenamedOntoARemovedNameIsShown() {
        system.urls = [doc("z")]
        let store = makeStore()
        store.remove(doc("z"))
        let windows = openWindows(store, ["x"])
        store.documentMoved(window: windows["x"]!, to: doc("z"))
        system.urls = [doc("z")]  // AppKit's bookmark follows the file
        XCTAssertEqual(store.removedKeyCount, 0)
        XCTAssertEqual(store.shownSystemRecents(), [doc("z")])
        XCTAssertEqual(store.documents, [doc("z")])
        XCTAssertEqual(makeStore().documents, [doc("z")], "shown after a relaunch too")
    }

    // MARK: - A removed row stays removed (the one filter)

    private func storedKeys() -> [Int64]? {
        (suite.defaults.array(forKey: RecentDocumentsStore.removedKeysDefaultsKey))?
            .compactMap { ($0 as? NSNumber)?.int64Value }
    }

    func testARemovedRowStaysHiddenAfterARelaunch() {
        system.urls = [doc("y"), doc("x"), doc("z")]
        let store = makeStore()
        store.remove(doc("x"))
        XCTAssertEqual(store.documents, [doc("y"), doc("z")])
        XCTAssertEqual(system.urls, [doc("y"), doc("x"), doc("z")], "AppKit's list keeps it (recorded limit)")
        XCTAssertEqual(store.shownSystemRecents(), [doc("y"), doc("z")])
        // The next launch: a new store over the same system list and defaults.
        let relaunched = makeStore()
        XCTAssertEqual(relaunched.documents, [doc("y"), doc("z")])
        XCTAssertEqual(relaunched.shownSystemRecents(), [doc("y"), doc("z")])
    }

    func testOnlyAHashIsStoredNeverThePath() {
        let store = makeStore()
        store.remove(doc("x"))
        let key = RecentDocumentsStore.removalKey(for: doc("x"))
        XCTAssertEqual(storedKeys(), [Int64(bitPattern: key)])
        let raw = suite.defaults.persistentDomain(forName: suite.suiteName)?.description ?? ""
        XCTAssertFalse(raw.contains("RecentDocumentsStoreTests/x"), "no path text in the defaults")
    }

    func testARemovedFileOpenedAgainIsShownAgainAndItsKeyGoes() {
        system.urls = [doc("y"), doc("x")]
        let store = makeStore()
        store.remove(doc("x"))
        XCTAssertEqual(store.removedKeyCount, 1)
        _ = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        XCTAssertEqual(store.documents.first, doc("x"))
        XCTAssertEqual(store.shownSystemRecents().first, doc("x"))
        XCTAssertEqual(store.removedKeyCount, 0)
        XCTAssertNil(storedKeys(), "the defaults key is removed with the last key")
        XCTAssertEqual(makeStore().documents.first, doc("x"), "shown after a relaunch too")
    }

    func testARemovedOpenFileChosenAgainThroughOurCodeIsShownAgain() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(store.shownSystemRecents(), [])
        store.noteOpenedAgain(doc("x"))
        XCTAssertEqual(store.shownSystemRecents(), [doc("x")])
        XCTAssertEqual(store.removedKeyCount, 0)
    }

    func testAnyClearForgetsEveryRemovedRow() {
        let store = makeStore()
        store.remove(doc("x"))
        store.remove(doc("y"))
        store.clear()
        XCTAssertEqual(store.removedKeyCount, 0)
        XCTAssertNil(storedKeys())
        store.remove(doc("z"))
        system.appKitClears()
        XCTAssertEqual(store.removedKeyCount, 0, "AppKit's own Clear Menu too")
        // After the clear a file listed again is shown.
        store.noteOpened(doc("x"), window: UUID())
        XCTAssertEqual(store.shownSystemRecents(), [doc("x")])
    }

    func testTheRemovedRowsAreCappedOldestFirst() {
        let store = makeStore()
        let count = RecentDocumentsStore.maxRemovedKeys + 1
        for index in 0..<count { store.remove(doc("r\(index)")) }
        XCTAssertEqual(store.removedKeyCount, RecentDocumentsStore.maxRemovedKeys)
        XCTAssertEqual(storedKeys()?.count, RecentDocumentsStore.maxRemovedKeys)
        system.urls = [doc("r0"), doc("r1"), doc("r\(count - 1)")]
        XCTAssertEqual(store.shownSystemRecents(), [doc("r0")], "the oldest key went first")
    }

    func testTwoSpellingsOrTwoUnicodeFormsOfOnePathAreOneKey() {
        XCTAssertEqual(RecentDocumentsStore.removalKey(for: URL(fileURLWithPath: "/RecentDocumentsStoreTests/./x.md", isDirectory: false)),
                       RecentDocumentsStore.removalKey(for: doc("x")))
        XCTAssertEqual(RecentDocumentsStore.removalKey(for: doc("caf\u{00E9}")),
                       RecentDocumentsStore.removalKey(for: doc("cafe\u{0301}")))
        XCTAssertNotEqual(RecentDocumentsStore.removalKey(for: doc("x")), RecentDocumentsStore.removalKey(for: doc("y")))
        system.urls = [doc("x"), doc("y")]
        let store = makeStore()
        store.remove(URL(fileURLWithPath: "/RecentDocumentsStoreTests/./x.md", isDirectory: false))
        store.remove(doc("x"))
        XCTAssertEqual(store.removedKeyCount, 1)
        XCTAssertEqual(store.shownSystemRecents(), [doc("y")])
    }

    func testTheKeysAreWrittenOnlyWhenTheyChange() {
        let store = makeStore()
        store.remove(doc("x"))
        store.remove(doc("x"))
        XCTAssertEqual(store.removedKeysWrites, 1)
        store.noteOpened(doc("y"), window: UUID())
        store.clear()
        store.clear()
        XCTAssertEqual(store.removedKeysWrites, 2, "one for the clear that emptied them")
    }

    func testARemovedOpenFileRenamedStaysHidden() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        let token = UUID()
        store.noteOpened(doc("x"), window: token)
        store.remove(doc("x"))
        // The system's bookmark follows the file to its new name.
        store.documentMoved(window: token, to: doc("x2"))
        system.urls = [doc("x2")]
        XCTAssertEqual(store.shownSystemRecents(), [])
        XCTAssertEqual(store.removedKeyCount, 1)
    }

    func testTheOpenRecentMenuShowsTheListThroughTheSameFilter() {
        system.urls = [doc("y"), doc("x")]
        let store = makeStore()
        store.remove(doc("x"))
        let environment = store.openRecentMenuEnvironment(open: { _, _ in }, reportFailure: { _ in })
        XCTAssertEqual(environment.recents(), [doc("y")])
        let menu = OpenRecentMenu(mainMenu: { nil }, environment: environment)
        let submenu = NSMenu(title: "Open Recent")
        menu.menuNeedsUpdate(submenu)
        let titles = submenu.items.map(\.title)
        XCTAssertTrue(titles.contains("y.md"))
        XCTAssertFalse(titles.contains("x.md"))
        environment.clear()
        XCTAssertEqual(store.clearsHandled, 1, "Clear Menu is the store's clear")
        XCTAssertEqual(store.removedKeyCount, 0)
    }

    // MARK: - An open document opened again from outside (review K1)

    /// The window case: listed, removed (the tab stays open), then opened
    /// again by a double-click in Finder / `open` / the Dock / File ▸ Open….
    func testAnOpenFromOutsideOfARemovedOpenDocumentListsItAgain() {
        system.urls = [doc("other")]
        let store = makeStore()
        let via = system.openDocument(doc("via"))
        let window = UUID()
        store.noteOpened(doc("via"), window: window)
        store.remove(doc("via"))
        XCTAssertEqual(store.documents, [doc("other")])
        let reads = system.canonicalReads
        system.appKitOpensAgain(via)
        XCTAssertEqual(store.documents, [doc("via"), doc("other")], "listed at once")
        XCTAssertEqual(store.removedKeyCount, 0)
        XCTAssertTrue(store.shownSystemRecents().contains(doc("via")))
        XCTAssertTrue(store.notePolicy.allowsNote(for: via), "released")
        XCTAssertEqual(system.canonicalReads, reads, "by identity: no path resolved")
        store.documentMoved(window: window, to: doc("via2"))
        XCTAssertEqual(store.documents.first, doc("via2"), "the row is its window's")
        system.close(via)
        XCTAssertEqual(system.urls.first, doc("via"), "its close is noted again")
    }

    func testAnOpenFromOutsideOfAClearedOpenDocumentListsItAgain() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        let b = system.openDocument(doc("b"))
        store.noteOpened(doc("b"), window: UUID())
        store.clear()
        system.appKitOpensAgain(a)
        XCTAssertEqual(store.documents, [doc("a")])
        XCTAssertEqual(system.urls, [doc("a")])
        XCTAssertFalse(store.notePolicy.allowsNote(for: b), "only the one opened")
        system.close(b)
        XCTAssertEqual(system.urls, [doc("a")], "b stays off")
    }

    func testAnOpenFromOutsideOfADocumentThatIsNotRefusedChangesNothing() {
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        store.noteOpened(doc("b"), window: UUID())
        let noted = system.noted
        system.appKitOpensAgain(a)
        XCTAssertEqual(store.documents, [doc("b"), doc("a")], "as before 1.17: AppKit only selects its tab")
        XCTAssertEqual(system.noted, noted)
    }

    // MARK: - Two spellings of one file (review N1): the canonical path, resolved off the main thread

    /// `/RDST/link` is a symlink of the reader's to `/RDST/real` (in the fake:
    /// a canonical-path table; nothing exists on disk).
    private func link(_ name: String) -> URL {
        URL(fileURLWithPath: "/RecentDocumentsStoreTests/link/\(name).md", isDirectory: false)
    }

    private func real(_ name: String) -> URL {
        URL(fileURLWithPath: "/RecentDocumentsStoreTests/real/\(name).md", isDirectory: false)
    }

    private func linkTheFolders(_ names: [String]) {
        for name in names {
            system.canonical[link(name).path] = real(name).path
            system.canonical[real(name).path] = real(name).path
        }
    }

    func testARowRemovedThroughASymlinkHidesAppKitsEntryOfTheRealPath() {
        linkTheFolders(["x"])
        system.urls = [real("x"), doc("y")]
        let store = makeStore()
        store.noteOpened(link("x"), window: UUID())
        system.resolvePending()
        XCTAssertEqual(store.documents, [link("x"), doc("y")], "the opening's canonical spelling replaces the seeded row")
        let reads = system.canonicalReads
        store.remove(link("x"))
        XCTAssertEqual(system.canonicalReads, reads, "an open file's spellings are known: no read at the click")
        XCTAssertEqual(store.documents, [doc("y")], "both rows go")
        XCTAssertEqual(store.shownSystemRecents(), [doc("y")])
        XCTAssertEqual(makeStore().documents, [doc("y")], "hidden after a relaunch")
    }

    func testARowRemovedInAnotherLetterCaseHidesAppKitsEntryOnceResolved() {
        let upper = URL(fileURLWithPath: "/RecentDocumentsStoreTests/Notes.MD", isDirectory: false)
        let onDisk = URL(fileURLWithPath: "/RecentDocumentsStoreTests/notes.md", isDirectory: false)
        system.canonical[upper.path] = onDisk.path
        system.urls = [onDisk, upper]
        let store = makeStore()
        store.remove(upper)
        // At once, without touching the file: the clicked spelling.
        XCTAssertEqual(store.shownSystemRecents(), [onDisk])
        system.resolvePending()
        XCTAssertEqual(store.shownSystemRecents(), [])
    }

    func testALateAnswerAfterTheFileWasOpenedAgainAddsNothing() {
        let upper = URL(fileURLWithPath: "/RecentDocumentsStoreTests/Notes.MD", isDirectory: false)
        let onDisk = URL(fileURLWithPath: "/RecentDocumentsStoreTests/notes.md", isDirectory: false)
        system.canonical[upper.path] = onDisk.path
        system.urls = [onDisk]
        let store = makeStore()
        store.remove(upper)
        store.noteOpened(upper, window: UUID())
        system.resolvePending()
        XCTAssertEqual(store.removedKeyCount, 0)
        XCTAssertTrue(store.shownSystemRecents().contains(onDisk))
    }

    func testAnOpeningInTheOtherSpellingBeforeTheAnswerWins() {
        let upper = URL(fileURLWithPath: "/RecentDocumentsStoreTests/Notes.MD", isDirectory: false)
        let onDisk = URL(fileURLWithPath: "/RecentDocumentsStoreTests/notes.md", isDirectory: false)
        system.canonical[upper.path] = onDisk.path
        system.urls = [onDisk]
        let store = makeStore()
        store.remove(upper)
        store.noteOpened(onDisk, window: UUID())
        system.resolvePending()
        XCTAssertEqual(store.documents.first, onDisk)
        XCTAssertTrue(store.shownSystemRecents().contains(onDisk), "the late answer does not hide what was opened")
    }

    func testReopeningThroughTheOtherSpellingShowsTheEntryAgain() {
        linkTheFolders(["x"])
        system.urls = [real("x")]
        let store = makeStore()
        store.remove(real("x"))
        system.resolvePending()
        XCTAssertEqual(store.shownSystemRecents(), [])
        store.noteOpened(link("x"), window: UUID())
        system.resolvePending()
        XCTAssertEqual(store.removedKeyCount, 0)
        XCTAssertTrue(store.shownSystemRecents().contains(real("x")))
    }

    func testAnExplicitOpenThroughTheOtherSpellingReleasesTheRefusedDocument() {
        linkTheFolders(["x"])
        let store = makeStore()
        let x = system.openDocument(real("x"))
        store.noteOpened(real("x"), window: UUID())
        system.resolvePending()
        store.clear()
        store.noteOpenedAgain(link("x"))
        system.resolvePending()
        XCTAssertEqual(store.notePolicy.refusedCount, 0)
        XCTAssertEqual(store.documents.count, 1)
        system.close(x)
        XCTAssertTrue(system.urls.contains(real("x")), "its close is noted again")
    }

    func testADocumentOpenedThroughTheLinkIsReleasedByAnExplicitOpenOfTheRealPath() {
        linkTheFolders(["x"])
        let store = makeStore()
        _ = system.openDocument(link("x"))
        store.noteOpened(link("x"), window: UUID())
        system.resolvePending()
        store.clear()
        let reads = system.canonicalReads
        store.noteOpenedAgain(real("x"))
        XCTAssertEqual(system.canonicalReads, reads, "matched by the keys its window resolved")
        XCTAssertEqual(store.notePolicy.refusedCount, 0, "the document's own spelling counts too")
        XCTAssertEqual(store.documents.count, 1)
    }

    /// Review H1: a click resolves at most the clicked URL, never every open
    /// document (one of them may sit on a share that went away).
    func testAClickWithManyOpenDocumentsReadsAtMostOnePath() {
        let store = makeStore()
        for index in 0..<5 {
            _ = system.openDocument(doc("o\(index)"))
            store.noteOpened(doc("o\(index)"), window: UUID())
        }
        system.resolvePending()
        var reads = system.canonicalReads
        XCTAssertEqual(reads, 5, "one per opening")
        store.remove(doc("z"))
        XCTAssertEqual(system.canonicalReads, reads + 1, "a file that is not open: the clicked URL only")
        reads = system.canonicalReads
        store.remove(doc("o1"))
        XCTAssertEqual(system.canonicalReads, reads, "an open file: known")
        store.clear()
        reads = system.canonicalReads
        store.noteOpenedAgain(doc("o2"))
        XCTAssertEqual(system.canonicalReads, reads)
        XCTAssertTrue(store.documents.contains(doc("o2")))
        store.noteOpenedAgain(doc("q"))
        XCTAssertLessThanOrEqual(system.canonicalReads, reads + 1)
    }

    func testAMoveToAnotherSpellingOfTheSameNameResolvesAgain() {
        let tmp = URL(fileURLWithPath: "/tmp/RecentDocumentsStoreTests/link/x.md", isDirectory: false)
        let privateTmp = URL(fileURLWithPath: "/private/tmp/RecentDocumentsStoreTests/link/x.md", isDirectory: false)
        system.canonical[tmp.path] = real("x").path
        system.canonical[privateTmp.path] = real("x").path
        let store = makeStore()
        let window = UUID()
        _ = system.openDocument(tmp)
        store.noteOpened(tmp, window: window)
        system.resolvePending()
        store.documentMoved(window: window, to: privateTmp)
        system.resolvePending()
        let reads = system.canonicalReads
        store.remove(tmp)
        XCTAssertEqual(system.canonicalReads, reads, "the window's canonical key is known again")
        XCTAssertEqual(store.removedKeyCount, 2, "both spellings at once")
    }

    func testAnExplicitOpenWithNothingRefusedReadsNothing() {
        let store = makeStore()
        store.noteOpenedAgain(doc("x"))
        XCTAssertEqual(system.canonicalReads, 0)
    }

    /// Review N2 (H3): a link's target that still has `..` names, across a
    /// symlinked folder, another file than its lexical form. It is never
    /// keyed as written: only its resolved spelling counts.
    func testALinkTargetWithDotDotIsMatchedOnlyByItsResolvedPath() {
        let decoy = doc("x")  // what `link/../x.md` reads as text
        let target = real("x")  // what it is on disk
        let dotdot = URL(fileURLWithPath: "/RecentDocumentsStoreTests/link/../x.md", isDirectory: false)
        XCTAssertNotEqual(RecentDocumentsStore.fileKey(dotdot), RecentDocumentsStore.fileKey(decoy))
        system.canonical[dotdot.path] = target.path
        let store = makeStore()
        let decoyDocument = system.openDocument(decoy)
        store.noteOpened(decoy, window: UUID())
        let targetDocument = system.openDocument(target)
        store.noteOpened(target, window: UUID())
        system.resolvePending()
        store.clear()
        store.noteOpenedAgain(dotdot)
        XCTAssertEqual(store.notePolicy.refusedCount, 2, "nothing released by the text of the path")
        system.resolvePending()
        XCTAssertFalse(store.notePolicy.allowsNote(for: decoyDocument), "the decoy stays refused")
        XCTAssertTrue(store.notePolicy.allowsNote(for: targetDocument))
        XCTAssertEqual(store.documents.map(\.lastPathComponent), ["x.md"])
    }

    func testTheFilterTheMenuAndTheSeedNeverTouchAFile() {
        linkTheFolders(["x"])
        system.urls = [real("x"), doc("y")]
        let store = makeStore()
        store.remove(link("x"))
        system.resolvePending()
        let reads = system.canonicalReads
        XCTAssertGreaterThan(reads, 0, "the remove click resolves the canonical path")
        _ = store.shownSystemRecents()
        let menu = OpenRecentMenu(mainMenu: { nil },
                                  environment: store.openRecentMenuEnvironment(open: { _, _ in }, reportFailure: { _ in }))
        menu.menuNeedsUpdate(NSMenu(title: "Open Recent"))
        _ = makeStore(installingGates: false)
        XCTAssertEqual(system.canonicalReads, reads)
    }

    func testAFileThatCannotBeReadIsRemovedByItsOwnSpelling() {
        // No canonical path (gone, unmounted, no access): the row's key only.
        system.urls = [doc("x")]
        let store = makeStore()
        store.remove(doc("x"))
        system.resolvePending()
        XCTAssertEqual(store.removedKeyCount, 1)
        XCTAssertEqual(store.shownSystemRecents(), [])
    }

    // MARK: - Each window owns its row (review N1 of the delta, H2)

    func testAReplacedDocumentFollowingItsFileToTheTrashLeavesTheOtherWindowsRowAlone() {
        let store = makeStore()
        let a = UUID()
        let b = UUID()
        store.noteOpened(doc("x"), window: a)
        store.noteOpened(doc("y"), window: b)
        // Finder "Replace": a's x is moved onto y; b's y is replaced and
        // follows its file to the Trash.
        store.documentMoved(window: a, to: doc("y"))
        XCTAssertEqual(store.documents, [doc("y")])
        store.documentMoved(window: b, to: URL(fileURLWithPath: "/RecentDocumentsStoreTests/.Trash/y.md", isDirectory: false))
        XCTAssertEqual(store.documents, [doc("y")], "the row is a's: b's move renames nothing")
        store.documentMoved(window: a, to: doc("y2"))
        XCTAssertEqual(store.documents, [doc("y2")], "a's row still follows a")
    }

    func testAnExplicitReopenGivesTheRowToTheWindowThatShowsTheFileNow() {
        let store = makeStore()
        let renamed = UUID()
        let closed = UUID()
        store.noteOpened(doc("z"), window: renamed)
        store.noteOpened(doc("y"), window: closed)  // then closed: its token stays
        store.documentMoved(window: renamed, to: doc("y"))
        _ = system.openDocument(doc("y"))  // the renamed window's document
        store.clear()
        store.noteOpenedAgain(doc("y"))
        XCTAssertEqual(store.documents, [doc("y")])
        store.documentMoved(window: renamed, to: doc("y3"))
        XCTAssertEqual(store.documents, [doc("y3")], "not the closed window's older token of that name")
    }

    /// Review J3: the window shows the file in another spelling than the one
    /// re-opened; it still owns the row, and its rename follows.
    func testAnExplicitReopenInTheOtherSpellingGivesTheRowToItsWindow() {
        linkTheFolders(["x"])
        let store = makeStore()
        let window = UUID()
        _ = system.openDocument(link("x"))
        store.noteOpened(link("x"), window: window)
        system.resolvePending()
        store.clear()
        store.noteOpenedAgain(real("x"))
        XCTAssertEqual(store.documents, [real("x")])
        store.documentMoved(window: window, to: link("y"))
        XCTAssertEqual(store.documents, [link("y")], "the row follows its window")
    }

    func testAnExplicitReopenInTheOtherSpellingForgetsBothRemovedKeys() {
        linkTheFolders(["x"])
        let store = makeStore()
        _ = system.openDocument(link("x"))
        store.noteOpened(link("x"), window: UUID())
        system.resolvePending()
        store.remove(link("x"))
        XCTAssertEqual(store.removedKeyCount, 2)
        store.noteOpenedAgain(real("x"))
        XCTAssertEqual(store.removedKeyCount, 0, "the window's spelling is the same file")
        XCTAssertEqual(store.documents, [real("x")])
    }

    // MARK: - One rule for every late answer (review J1)

    func testALateCanonicalAnswerDoesNotUndoARemoveOfTheOtherSpelling() {
        linkTheFolders(["x"])
        system.urls = [real("x")]
        let store = makeStore()
        store.noteOpened(link("x"), window: UUID())
        XCTAssertEqual(store.documents, [link("x"), real("x")], "not resolved yet")
        store.remove(real("x"))
        system.resolvePending()
        XCTAssertEqual(store.documents, [link("x")])
        XCTAssertFalse(store.shownSystemRecents().contains(real("x")), "the remove came after the opening: it stands")
    }


    /// A refused document opened again through a link whose path keeps
    /// `..` (always resolved off the main thread).
    private func refusedDocumentReopenedThroughALink() -> (RecentDocumentsStore, AnyObject) {
        let dotdot = URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../a.md", isDirectory: false)
        system.canonical[dotdot.path] = doc("a").path
        let store = makeStore()
        let a = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        system.resolvePending()
        store.clear()
        store.noteOpenedAgain(dotdot)
        return (store, a)
    }

    func testALateReopenAnswerWithNothingInBetweenReleasesAndLists() {
        let (store, a) = refusedDocumentReopenedThroughALink()
        XCTAssertFalse(store.notePolicy.allowsNote(for: a), "not before the answer")
        system.resolvePending()
        XCTAssertTrue(store.notePolicy.allowsNote(for: a))
        XCTAssertEqual(store.documents, [doc("a")])
        XCTAssertEqual(system.urls, [doc("a")])
    }

    func testALateReopenAnswerAfterAClearListsNothing() {
        let (store, a) = refusedDocumentReopenedThroughALink()
        store.clear()
        system.resolvePending()
        XCTAssertFalse(store.notePolicy.allowsNote(for: a), "the clear came after the open: it wins")
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
    }

    func testALateReopenAnswerAfterARemoveListsNothing() {
        let (store, a) = refusedDocumentReopenedThroughALink()
        system.urls = [doc("a")]
        store.remove(doc("a"))
        system.resolvePending()
        XCTAssertFalse(store.notePolicy.allowsNote(for: a), "the remove came after the open: it wins")
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(store.shownSystemRecents(), [])
    }

    // MARK: - `..` is never folded as text at an entry point (review J2)

    /// A document whose file URL keeps a link's `..`: neither the row of the
    /// file its text names (a decoy) nor that file's removed key is touched.
    func testAWindowWhoseURLKeepsDotDotNeverTouchesTheDecoysRowOrKey() {
        let listedDecoy = doc("x")
        let removedDecoy = doc("w")
        let toX = URL(fileURLWithPath: "/RecentDocumentsStoreTests/link/../x.md", isDirectory: false)
        let toW = URL(fileURLWithPath: "/RecentDocumentsStoreTests/link/../w.md", isDirectory: false)
        system.canonical[toX.path] = real("x").path
        system.canonical[toW.path] = real("w").path
        system.urls = [listedDecoy, removedDecoy]
        let store = makeStore()
        store.remove(removedDecoy)
        _ = system.openDocument(toX)
        store.noteOpened(toX, window: UUID())
        _ = system.openDocument(toW)
        store.noteOpened(toW, window: UUID())
        system.resolvePending()
        XCTAssertTrue(store.documents.contains(listedDecoy), "the decoy's row stays")
        XCTAssertFalse(store.shownSystemRecents().contains(removedDecoy), "the decoy's removed key stays")
        XCTAssertEqual(store.documents.count, 3)
    }

    // MARK: - fileKey is pure text (H4)

    /// By construction `fileKey` uses the path text only. Proven on what a
    /// file-system call would answer differently: `..` across a REAL
    /// symlinked folder (the file system resolves it to the link's target,
    /// the text does not), a file before and after it is deleted (the
    /// "/private" rule of `standardizedFileURL`), and paths on a volume and
    /// under a folder that do not exist.
    func testTheFileKeyIsPureText() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("RecentDocumentsStoreTests-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("real/inner"), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: root.appendingPathComponent("link"),
                                  withDestinationURL: root.appendingPathComponent("real/inner"))
        let file = root.appendingPathComponent("real/x.md")
        try Data("x".utf8).write(to: file)
        let dotdot = URL(fileURLWithPath: root.path + "/link/../x.md", isDirectory: false)
        XCTAssertEqual(dotdot.standardizedFileURL.lastPathComponent, "x.md")
        let dotdotKey = RecentDocumentsStore.fileKey(dotdot)
        XCTAssertTrue(dotdotKey.hasSuffix("/link/../x.md"), "kept as written")
        XCTAssertNotEqual(dotdotKey, RecentDocumentsStore.fileKey(path: root.path + "/x.md"), "not folded as text")
        XCTAssertNotEqual(dotdotKey, RecentDocumentsStore.fileKey(file), "not resolved on disk (real/x.md)")

        let otherSpelling = file.path.hasPrefix("/private/")
            ? String(file.path.dropFirst("/private".count)) : "/private" + file.path
        let whileItExists = RecentDocumentsStore.fileKey(file)
        XCTAssertEqual(RecentDocumentsStore.fileKey(path: otherSpelling), whileItExists)
        try fm.removeItem(at: file)
        XCTAssertEqual(RecentDocumentsStore.fileKey(file), whileItExists)
        XCTAssertEqual(RecentDocumentsStore.fileKey(path: otherSpelling), whileItExists)

        let volume = "/Volumes/QuickMD-unreachable-\(UUID().uuidString)"
        XCTAssertEqual(RecentDocumentsStore.fileKey(path: volume + "/notes/./a/../b.md"), volume + "/notes/a/../b.md")
        XCTAssertEqual(RecentDocumentsStore.entryURL(URL(fileURLWithPath: volume + "//notes/./b.md", isDirectory: false)),
                       URL(fileURLWithPath: volume + "/notes/b.md", isDirectory: false))
        XCTAssertEqual(RecentDocumentsStore.fileKey(path: "/private/tmp/" + volume.dropFirst(9) + "/missing/c.md"),
                       "/tmp/" + volume.dropFirst(9) + "/missing/c.md")
    }

    // MARK: - A document inside the app's bundle (Help ▸ Acknowledgements, spec T8)

    /// Inside the running bundle (`BundledDocuments.contains`): the test
    /// runner's bundle here, the app's in the app.
    private var bundledDocument: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Acknowledgements.md", isDirectory: false)
    }

    /// Opened, shown again, closed, opened again after a clear, opened again
    /// through our own open: never on the session list, never told to the
    /// system, and AppKit's own notes for it (open, close) are refused at the
    /// gate. Other documents around it are listed as always. Negative
    /// controls: without the `register` guard the session and system lists
    /// get it; without the gate's check AppKit's close puts it on the system
    /// list.
    func testADocumentInsideTheAppNeverJoinsEitherList() {
        system.urls = [doc("seed")]
        let store = makeStore()
        let acknowledgements = system.openDocument(bundledDocument)
        XCTAssertEqual(system.urls, [doc("seed")], "AppKit's note at its opening is refused")
        let window = UUID()
        store.noteOpened(bundledDocument, window: window)
        store.noteOpened(bundledDocument, window: UUID())
        XCTAssertEqual(store.documents, [doc("seed")])
        XCTAssertEqual(system.noted, [], "the system is never told")

        _ = system.openDocument(doc("other"))
        store.noteOpened(doc("other"), window: UUID())
        XCTAssertEqual(store.documents, [doc("other"), doc("seed")], "another document is listed as always")

        store.clear()
        system.appKitOpensAgain(acknowledgements)
        store.noteOpenedAgain(bundledDocument)
        XCTAssertEqual(store.documents, [], "an explicit open again after a clear lists nothing")
        system.close(acknowledgements)
        XCTAssertEqual(system.urls, [], "its close is refused")
        XCTAssertFalse(system.noted.contains(bundledDocument))
    }

    /// Without the note gate (AppKit's method not found) the store still
    /// never lists it; AppKit's own notes then stand, as for every document.
    func testWithoutTheGateTheStoreStillNeverListsABundledDocument() {
        system.gatesAnswer = .init(notes: false, clears: true, opens: true)
        let store = makeStore()
        store.noteOpened(bundledDocument, window: UUID())
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.noted, [])
    }

    // MARK: - Reading places (T2c, O2): "Clear Menu" and "Clear list" forget all, a removed row its own
    //
    // Negative controls (each checked by breaking the code on purpose):
    // no forgetting in the clear policy → `testEveryClearForgetsEveryReadingPlace`;
    // none in `hide` → `testRemovingARowForgetsThatDocumentsPlaceOnly` and
    // `testRemovingTheRealPathForgetsThePlaceStoredUnderTheLink`; only the
    // clicked spelling forgotten → the latter; the list's "opened again" not
    // releasing the window → `testAWindowOpenAtAClearStoresNoPlaceUntilItsDocumentIsOpenedAgain`.

    /// A remembered place for each of `names`, as a reader leaves them.
    private func rememberPlaces(_ names: [String], in places: ReadingPlacesStore) {
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
            .parse((0..<10).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
        for name in names {
            places.save(NavigationPlace(block: blocks[4], row: 4, offset: 20, blockHeight: 80), for: doc(name),
                        key: ReadingPlaces.key(for: doc(name), canonicalPath: nil))
        }
    }

    private func makeReadingPlaces() -> ReadingPlacesStore {
        let places = ReadingPlacesStore(defaults: suite.defaults, mayRemember: { _ in true })
        system.readingPlaces = places
        return places
    }

    /// Every clear forgets every place, whoever asks: the sidebar's "Clear
    /// list" and our Open Recent's "Clear Menu" (both `clear()`), AppKit's
    /// own Clear Menu where the system's Open Recent is healthy (through the
    /// clear gate), and a clear in a process whose gate is not installed.
    func testEveryClearForgetsEveryReadingPlace() {
        let places = makeReadingPlaces()
        let store = makeStore()
        let key = ReadingPlacesStore.defaultsKey

        rememberPlaces(["a", "b"], in: places)
        XCTAssertEqual(places.entries.count, 2)
        store.clear()
        XCTAssertEqual(places.entries, [], "Clear list")
        XCTAssertNil(suite.defaults.object(forKey: key))

        rememberPlaces(["a", "b"], in: places)
        store.openRecentMenuEnvironment(open: { _, _ in }, reportFailure: { _ in }).clear()
        XCTAssertEqual(places.entries, [], "our Open Recent's Clear Menu")

        rememberPlaces(["a", "b"], in: places)
        system.appKitClears()
        XCTAssertEqual(places.entries, [], "AppKit's own Clear Menu, through the gate")

        rememberPlaces(["a"], in: places)
        // A process where the clear gate could not be installed.
        system.clearGate = nil
        let ungated = makeStore(installingGates: false)
        ungated.clear()
        XCTAssertEqual(places.entries, [], "no gate: the clear policy runs after the system clear")
        XCTAssertNil(suite.defaults.object(forKey: key))
    }

    /// What the preferences FILE holds of the reading places right now, read
    /// from disk (not through the defaults' in-process cache): what a crash,
    /// a force quit or a second copy of the app would find.
    private func placesOnDisk() -> [ReadingPlaces.Entry] {
        guard let stored = NSDictionary(contentsOf: suite.plistURL),
              let data = stored[ReadingPlacesStore.defaultsKey] as? Data else { return [] }
        return ReadingPlaces.decoded(from: data).entries
    }

    /// Places remembered and on disk (the precondition of every clear below).
    private func rememberPlacesOnDisk(_ names: [String], in places: ReadingPlacesStore) {
        rememberPlaces(names, in: places)
        XCTAssertTrue(CFPreferencesAppSynchronize(suite.suiteName as CFString))
        XCTAssertEqual(placesOnDisk().count, names.count, "on disk before the clear")
    }

    /// Every clear reaches the DISK at once (review round 4 G1: the system's
    /// Clear Menu left the places in the preferences file until the next
    /// quit): Clear list, our Open Recent's Clear Menu, AppKit's own Clear
    /// Menu through the gate, a process without the gate — and a row's
    /// remove for its document's place. Each is written and handed to the
    /// preferences daemon before the action returns (`flushes`), and the
    /// file read from disk right after holds nothing of it. (The daemon
    /// writes a test suite's file promptly either way; the flush count is
    /// what fails without the fix.)
    func testEveryClearForgetsTheReadingPlacesOnDiskAtOnce() {
        let places = makeReadingPlaces()
        system.urls = [doc("a"), doc("b")]
        let store = makeStore()
        var flushes = 0
        func flushedOnce(_ label: String, file: StaticString = #filePath, line: UInt = #line) {
            #if DEBUG
            XCTAssertEqual(places.flushes, flushes + 1, label, file: file, line: line)
            flushes = places.flushes
            #endif
        }
        rememberPlacesOnDisk(["a", "b"], in: places)
        store.clear()
        flushedOnce("Clear list")
        XCTAssertEqual(placesOnDisk(), [], "Clear list")

        rememberPlacesOnDisk(["a", "b"], in: places)
        store.openRecentMenuEnvironment(open: { _, _ in }, reportFailure: { _ in }).clear()
        flushedOnce("our Open Recent's Clear Menu")
        XCTAssertEqual(placesOnDisk(), [], "our Open Recent's Clear Menu")

        rememberPlacesOnDisk(["a", "b"], in: places)
        system.appKitClears()
        flushedOnce("AppKit's own Clear Menu")
        XCTAssertEqual(placesOnDisk(), [], "AppKit's own Clear Menu")

        rememberPlacesOnDisk(["a", "b"], in: places)
        system.clearGate = nil
        makeStore(installingGates: false).clear()
        flushedOnce("no gate")
        XCTAssertEqual(placesOnDisk(), [], "no gate")

        rememberPlacesOnDisk(["a", "b"], in: places)
        system.urls = [doc("a"), doc("b")]
        makeStore().remove(doc("a"))
        flushedOnce("a row's remove")
        XCTAssertEqual(placesOnDisk().map(\.path), [ReadingPlaces.key(for: doc("b"), canonicalPath: nil)],
                       "a row's remove")

        // A clear while this process holds no place at all still removes
        // what the file holds (another copy of the app wrote it).
        places.forgetAll()
        let other = ReadingPlacesStore(defaults: suite.defaults, mayRemember: { _ in true })
        rememberPlacesOnDisk(["a", "b"], in: other)
        places.forgetAll()
        XCTAssertEqual(placesOnDisk(), [], "the other copy's places")
    }

    /// Removing one document's row forgets that document's place only — in
    /// the spelling the row has, and in another spelling of the same file.
    func testRemovingARowForgetsThatDocumentsPlaceOnly() {
        let places = makeReadingPlaces()
        system.urls = [doc("a"), doc("b"), doc("c")]
        let store = makeStore()
        rememberPlaces(["a", "b", "c"], in: places)
        store.remove(doc("b"))
        XCTAssertEqual(places.entries.map(\.path), [doc("c").path, doc("a").path])
        store.remove(URL(fileURLWithPath: "/RecentDocumentsStoreTests/./a.md", isDirectory: false))
        XCTAssertEqual(places.entries.map(\.path), [doc("c").path])
    }

    /// A window on `link/x` stored its place under that spelling; the row
    /// removed is the real path: the place goes too (the window's known
    /// spellings, no file touched at the click).
    func testRemovingTheRealPathForgetsThePlaceStoredUnderTheLink() {
        linkTheFolders(["x"])
        let places = makeReadingPlaces()
        let store = makeStore()
        store.noteOpened(link("x"), window: UUID())
        system.resolvePending()
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
            .parse("One.\n\nTwo.\n\nThree.")
        // The window on link/x stores under its canonical key (resolved
        // once at its opening).
        places.save(NavigationPlace(block: blocks[2], row: 2, offset: 5, blockHeight: 20), for: link("x"),
                    key: ReadingPlaces.key(for: link("x"), canonicalPath: system.canonical[link("x").path]))
        XCTAssertEqual(places.entries.count, 1)
        store.remove(real("x"))
        XCTAssertEqual(places.entries, [])
    }

    /// A place stored in an EARLIER launch by a window on a symlinked folder,
    /// or in another letter case, is forgotten by a remove of the row in any
    /// spelling (review C2): it was stored under the canonical key, which the
    /// list's remove forgets at once (the real path) or once resolved (the
    /// link, the other case). No window of this launch shows the file.
    func testARemoveInAnySpellingForgetsAPlaceStoredInAnEarlierLaunch() {
        linkTheFolders(["x"])
        let upper = URL(fileURLWithPath: "/RecentDocumentsStoreTests/Notes.MD", isDirectory: false)
        let onDisk = URL(fileURLWithPath: "/RecentDocumentsStoreTests/notes.md", isDirectory: false)
        system.canonical[upper.path] = onDisk.path
        system.canonical[onDisk.path] = onDisk.path
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
            .parse("One.\n\nTwo.\n\nThree.")
        let place = NavigationPlace(block: blocks[2], row: 2, offset: 5, blockHeight: 20)
        for (opened, removed) in [(link("x"), real("x")), (real("x"), link("x")), (upper, onDisk), (onDisk, upper)] {
            // The earlier launch: its window resolved the canonical path.
            let places = makeReadingPlaces()
            places.save(place, for: opened, key: ReadingPlaces.key(for: opened, canonicalPath: system.canonical[opened.path]))
            XCTAssertEqual(places.entries.count, 1)
            // This launch: the row is removed; nothing of it is open.
            system.urls = [removed]
            let store = makeStore()
            store.remove(removed)
            system.resolvePending()
            XCTAssertEqual(places.entries, [], "stored through \(opened.path), removed as \(removed.path)")
        }
    }

    /// A window open at a clear (or at its row's remove) stores no place
    /// at any save point until its document is opened again — the flag is
    /// set by the clear itself (review C4), so it holds whether or not
    /// AppKit still lists the document when the window closes — and the
    /// list's own "opened again" releases it.
    func testAWindowOpenAtAClearStoresNoPlaceUntilItsDocumentIsOpenedAgain() {
        let places = makeReadingPlaces()
        let store = makeStore()
        let document = system.openDocument(doc("a"))
        store.noteOpened(doc("a"), window: UUID())
        let window = UUID()
        places.windowOpened(window)
        places.window(window, hasKey: ReadingPlaces.key(for: doc("a"), canonicalPath: nil))
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: 1)
            .parse((0..<10).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
        func leave(_ row: Int, at point: ReadingPlacesStore.SavePoint = .appResignsActive) {
            places.readerLeaves(window, url: doc("a"),
                                place: NavigationPlace(block: blocks[row], row: row, offset: 5, blockHeight: 20), at: point)
        }
        leave(3)
        XCTAssertEqual(places.entries.map(\.line), [blocks[3].sourceLine])

        store.clear()
        XCTAssertTrue(places.isRefused(window))
        do {
            // AppKit no longer lists the document as its window closes.
            system.open.removeAll()
            for point in ReadingPlacesStore.SavePoint.allCases where point != .windowCloses { leave(5, at: point) }
            XCTAssertEqual(places.entries, [])
            system.open = [document]
        }
        system.appKitOpensAgain(document)
        XCTAssertFalse(places.isRefused(window), "opened again: its place is remembered again")
        leave(6)
        XCTAssertEqual(places.entries.map(\.line), [blocks[6].sourceLine])

        store.remove(doc("a"))
        XCTAssertTrue(places.isRefused(window))
        leave(7)
        XCTAssertEqual(places.entries, [])
        store.noteOpenedAgain(doc("a"))
        leave(8)
        XCTAssertEqual(places.entries.map(\.line), [blocks[8].sourceLine])
    }
}
