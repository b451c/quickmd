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
        var gatesAnswer = RecentDocumentsStore.Gates(notes: true, clears: true)
        var noteGate: ((AnyObject?) -> Bool)?
        var clearGate: (@MainActor () -> Void)?
        /// The system's own cap (`maximumRecentDocumentCount`); nil = none.
        var cap: Int?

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
                installGates: { [unowned self] allowsNote, willClear in
                    gateInstalls += 1
                    if gatesAnswer.notes { noteGate = allowsNote }
                    if gatesAnswer.clears { clearGate = willClear }
                    return gatesAnswer
                })
        }

        private func put(_ url: URL) {
            urls.removeAll { $0 == url }
            urls.insert(url, at: 0)
            if let cap, urls.count > cap { urls.removeLast(urls.count - cap) }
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

    override func setUp() {
        super.setUp()
        system = SystemList()
    }

    override func tearDown() {
        system = nil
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
        system.urls = [URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../x.md", isDirectory: false),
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
        store.noteOpened(URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../x.md", isDirectory: false), window: UUID())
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

    func testRemoveTakesTheDocumentOffBothListsInTheirOrder() {
        system.urls = [doc("a")]
        let store = makeStore()
        let windowX = UUID()
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("y"), window: UUID())
        XCTAssertEqual(system.urls, [doc("y"), doc("x"), doc("a")])
        store.remove(URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../x.md", isDirectory: false))
        XCTAssertEqual(store.documents, [doc("y"), doc("a")])
        XCTAssertEqual(system.urls, [doc("y"), doc("a")],
                       "off File ▸ Open Recent and off the seed of the next launch, the others in their order")
        XCTAssertEqual(system.clears, 1)
        XCTAssertEqual(Array(system.noted.suffix(2)), [doc("a"), doc("y")], "noted again oldest first")
        // Its tab shown again does not bring it back either.
        store.noteOpened(doc("x"), window: windowX)
        XCTAssertEqual(store.documents, [doc("y"), doc("a")])
        XCTAssertEqual(system.urls, [doc("y"), doc("a")])
    }

    func testRemoveFromAFullSystemListDropsExactlyThatEntry() {
        system.cap = 10
        system.urls = (0..<10).map { doc("s\($0)") }
        let store = makeStore()
        store.remove(doc("s4"))
        XCTAssertEqual(system.urls, (0..<10).filter { $0 != 4 }.map { doc("s\($0)") })
        XCTAssertEqual(store.documents, system.urls)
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

    func testARemovedDocumentThatIsOpenStaysOffWhenItCloses() {
        let store = makeStore()
        let x = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        let y = system.openDocument(doc("y"))
        store.noteOpened(doc("y"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(store.documents, [doc("y")])
        XCTAssertEqual(system.urls, [doc("y")])
        XCTAssertEqual(store.clearsHandled, 0, "the rebuild's emptying is not a clear")
        system.close(x)
        XCTAssertEqual(system.urls, [doc("y")], "its close does not put it back")
        system.close(y)
        XCTAssertEqual(system.urls, [doc("y")])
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
        XCTAssertEqual(store.gates, .init(notes: true, clears: true))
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
        system.gatesAnswer = .init(notes: false, clears: false)
        system.urls = [doc("a")]
        let store = makeStore()
        _ = system.openDocument(doc("a"))
        let reads = system.openReads
        store.clear()
        XCTAssertEqual(store.gates, .init(notes: false, clears: false))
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

    func testTheRebuildAfterARemoveIsNotAClear() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        let y = system.openDocument(doc("y"))
        store.noteOpened(doc("y"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(store.clearsHandled, 0)
        XCTAssertEqual(store.documents, [doc("y")])
        XCTAssertEqual(store.notePolicy.refusedCount, 1, "only the removed file's document")
        system.close(y)
        XCTAssertEqual(system.urls, [doc("y")])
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
        // selects its tab.
        store.noteOpenedAgain(URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../a.md", isDirectory: false))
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

    func testAMovedDocumentKeepsItsPlaceUnderItsNewName() {
        let store = makeStore()
        for name in ["y", "x", "z"] { store.noteOpened(doc(name), window: UUID()) }
        let noted = system.noted
        store.documentMoved(from: doc("x"), to: doc("x2"))
        XCTAssertEqual(store.documents, [doc("z"), doc("x2"), doc("y")])
        XCTAssertEqual(system.noted, noted, "the system's entry is a bookmark and follows the file")
    }

    func testAMovedDocumentThatIsNotListedIsNotAdded() {
        let store = makeStore()
        store.noteOpened(doc("y"), window: UUID())
        store.documentMoved(from: doc("x"), to: doc("x2"))
        XCTAssertEqual(store.documents, [doc("y")])
    }

    func testAfterClearAMovedDocumentIsNotAdded() {
        let store = makeStore()
        _ = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        store.clear()
        store.documentMoved(from: doc("x"), to: doc("x2"))
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
    }

    func testAMoveOntoAListedNameLeavesOneEntry() {
        let store = makeStore()
        for name in ["n", "x", "y"] { store.noteOpened(doc(name), window: UUID()) }
        store.documentMoved(from: doc("x"), to: doc("n"))
        XCTAssertEqual(store.documents, [doc("y"), doc("n")])
        store.documentMoved(from: URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../y.md", isDirectory: false),
                            to: doc("y"))
        XCTAssertEqual(store.documents, [doc("y"), doc("n")], "another spelling is not a move")
    }
}
