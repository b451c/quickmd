import XCTest
import AppKit

/// `RecentDocumentsStore`: a document joins the recent lists when its window
/// opens, once per window token, never again when the same window's tab is
/// shown; Clear Menu / "Clear list" therefore stay cleared while the cleared
/// documents are still open. Every test builds its own store over a fake
/// system list: nothing here touches `NSDocumentController.shared`, the real
/// recent list, `RecentDocumentsStore.shared` or the file system (the URLs
/// are only names). No waits, no clock.
@MainActor
final class RecentDocumentsStoreTests: XCTestCase {

    /// A stand-in for the system's list with AppKit's shape: a noted URL
    /// moves to the top, clear empties it.
    @MainActor
    private final class SystemList {
        var urls: [URL] = []
        var reads = 0
        var noted: [URL] = []
        var clears = 0

        var environment: RecentDocumentsStore.Environment {
            .init(
                systemRecents: { [unowned self] in reads += 1; return urls },
                noteSystem: { [unowned self] url in
                    noted.append(url)
                    urls.removeAll { $0 == url }
                    urls.insert(url, at: 0)
                },
                clearSystem: { [unowned self] in clears += 1; urls.removeAll() })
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

    func testRemoveTakesTheDocumentOffTheSessionListOnly() {
        system.urls = [doc("a")]
        let store = makeStore()
        let windowX = UUID()
        store.noteOpened(doc("x"), window: windowX)
        store.noteOpened(doc("y"), window: UUID())
        store.remove(URL(fileURLWithPath: "/RecentDocumentsStoreTests/sub/../x.md", isDirectory: false))
        XCTAssertEqual(store.documents, [doc("y"), doc("a")])
        XCTAssertEqual(system.urls, [doc("y"), doc("x"), doc("a")],
                       "the system list keeps it (File ▸ Open Recent, the seed at the next launch)")
        XCTAssertEqual(system.clears, 0)
        // Its tab shown again does not bring it back either.
        store.noteOpened(doc("x"), window: windowX)
        XCTAssertEqual(store.documents, [doc("y"), doc("a")])
        XCTAssertEqual(system.noted, [doc("x"), doc("y")])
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
}
