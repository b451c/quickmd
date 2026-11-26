import XCTest
import AppKit

/// `RecentDocumentsStore`: a document joins the recent lists when its window
/// opens, once per window token, never again when the same window's tab is
/// shown; Clear Menu / "Clear list" stay cleared while the cleared documents
/// are still open — also when AppKit notes them by itself as they close
/// (`notePolicy`, asked by the gate in front of `noteNewRecentDocument:`).
/// Every test builds its own store over a fake AppKit: nothing here touches
/// `NSDocumentController.shared`, the real recent list,
/// `RecentDocumentsStore.shared`, the runtime or the file system (the URLs
/// are only names). No waits, no clock.
@MainActor
final class RecentDocumentsStoreTests: XCTestCase {

    /// An open document as AppKit holds it: an object with a file URL.
    private final class FakeDocument: NSObject {
        let url: URL
        init(_ url: URL) { self.url = url }
    }

    /// A stand-in for AppKit with its shape: a noted URL moves to the top,
    /// clear empties the list; AppKit's own notes for a document (open,
    /// close, quit) go through the installed gate, as
    /// `noteNewRecentDocument:` does.
    @MainActor
    private final class SystemList {
        var urls: [URL] = []
        var reads = 0
        /// Our own registrations (`noteSystem`).
        var noted: [URL] = []
        var clears = 0
        var open: [FakeDocument] = []
        var gateInstalls = 0
        var gateAnswer = true
        var gate: RecentNotePolicy?
        /// The system's own cap (`maximumRecentDocumentCount`); nil = none.
        var cap: Int?

        var environment: RecentDocumentsStore.Environment {
            .init(
                systemRecents: { [unowned self] in reads += 1; return urls },
                noteSystem: { [unowned self] url in
                    noted.append(url)
                    put(url)
                },
                clearSystem: { [unowned self] in clears += 1; urls.removeAll() },
                openDocuments: { [unowned self] in open },
                fileURL: { ($0 as? FakeDocument)?.url },
                installGate: { [unowned self] policy in
                    gateInstalls += 1
                    if gateAnswer { gate = policy }
                    return gateAnswer
                })
        }

        private func put(_ url: URL) {
            urls.removeAll { $0 == url }
            urls.insert(url, at: 0)
            if let cap, urls.count > cap { urls.removeLast(urls.count - cap) }
        }

        /// AppKit's own note (`addDocument:` / `removeDocument:`), through
        /// the gate when one is installed.
        func appKitNotes(_ document: FakeDocument) {
            if gate?.allowsNote(for: document) ?? true { put(document.url) }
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

    private func makeStore() -> RecentDocumentsStore {
        RecentDocumentsStore(environment: system.environment)
    }

    // MARK: - Seed

    func testTheStoreStartsWithTheSystemListAndWritesNothing() {
        system.urls = [doc("b"), doc("a")]
        let store = makeStore()
        XCTAssertEqual(store.documents, [doc("b"), doc("a")])
        XCTAssertEqual(system.reads, 1)
        XCTAssertEqual(system.noted, [])
        XCTAssertEqual(system.clears, 0)
        XCTAssertEqual(store.rememberedWindowCount, 0)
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
        XCTAssertEqual(system.gateInstalls, 0)
    }

    func testARemovedDocumentThatIsOpenStaysOffWhenItCloses() {
        let store = makeStore()
        let x = system.openDocument(doc("x"))
        store.noteOpened(doc("x"), window: UUID())
        let y = system.openDocument(doc("y"))
        store.noteOpened(doc("y"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(system.gateInstalls, 1, "the gate goes in with the first refusal")
        XCTAssertEqual(system.urls, [doc("y")])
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

    // MARK: - AppKit's own notes after a clear (the gate)

    func testTheGateIsInstalledAtTheFirstClearAndOnlyThen() {
        let store = makeStore()
        store.noteOpened(doc("x"), window: UUID())
        store.remove(doc("x"))
        XCTAssertEqual(system.gateInstalls, 0, "nothing to refuse yet: AppKit stays untouched")
        XCTAssertNil(store.isGateInstalled)
        store.clear()
        XCTAssertEqual(system.gateInstalls, 1)
        XCTAssertEqual(store.isGateInstalled, true)
        XCTAssertTrue(system.gate === store.notePolicy)
        store.clear()
        XCTAssertEqual(system.gateInstalls, 1, "installed once")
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

    func testAFailedGateStillClearsBothListsAndIsNotRetried() {
        system.gateAnswer = false
        system.urls = [doc("a")]
        let store = makeStore()
        store.clear()
        XCTAssertEqual(store.isGateInstalled, false)
        XCTAssertEqual(store.documents, [])
        XCTAssertEqual(system.urls, [])
        store.clear()
        XCTAssertEqual(system.gateInstalls, 1)
    }
}
