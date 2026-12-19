import XCTest
import AppKit

/// Window restoration in the sandboxed build without a read-write bookmark
/// (`DocumentWindowRestoration`, 1.18.1): what a document window's state
/// carries, what a restore does with it (AppKit and the file system through
/// injected seams: fake documents and windows, synchronous queues), the
/// balance of the access it starts, the sandbox switch, and AppKit's own
/// behaviour the design rests on. No clock, no waits on load.
///
/// The one replacement of AppKit's method (`RestorableStateGate`) lasts for
/// the test process; it runs AppKit's implementation unless `isActive`
/// answers true, which only these tests switch on, and set back in
/// `tearDown`.
final class DocumentWindowRestorationTests: XCTestCase {

    private var folder: URL!
    private var savedIsActive: (() -> Bool)!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("DocumentWindowRestorationTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        savedIsActive = RestorableStateGate.isActive
    }

    override func tearDownWithError() throws {
        RestorableStateGate.isActive = savedIsActive
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Fakes

    /// A keyed coder that records what is encoded into it, by key.
    private final class RecordingCoder: NSCoder {
        private let lock = NSLock()
        private var recorded: [(key: String, value: Any?)] = []
        var entries: [(key: String, value: Any?)] {
            lock.lock()
            defer { lock.unlock() }
            return recorded
        }
        var keys: [String] { entries.map(\.key) }
        private func record(_ key: String, _ value: Any?) {
            lock.lock()
            recorded.append((key, value))
            lock.unlock()
        }
        override var allowsKeyedCoding: Bool { true }
        override func encode(_ object: Any?, forKey key: String) { record(key, object) }
        override func encodeConditionalObject(_ object: Any?, forKey key: String) { record(key, object) }
        override func encode(_ value: Bool, forKey key: String) { record(key, value) }
        override func encode(_ value: Int, forKey key: String) { record(key, value) }
        override func encode(_ value: Int32, forKey key: String) { record(key, value) }
        override func encode(_ value: Int64, forKey key: String) { record(key, value) }
        override func encode(_ value: Float, forKey key: String) { record(key, value) }
        override func encode(_ value: Double, forKey key: String) { record(key, value) }
    }

    /// The smallest document AppKit can encode the state of.
    private final class TextDocument: NSDocument {
        override func read(from data: Data, ofType typeName: String) throws {}
    }

    private final class FakeDocument {}
    private final class FakeWindow {}
    private struct OpenFailed: Error {}

    /// Counts the access a restore starts and stops (no real bookmarks).
    private final class AccessCounter {
        var started: [URL] = []
        var stopped: [URL] = []
        var grants = true
        lazy var access = RestoredDocumentAccess(environment: .init(
            start: { [unowned self] url in
                started.append(url)
                return grants
            },
            stop: { [unowned self] in stopped.append($0) }))
    }

    /// What a restore asked of AppKit, and what AppKit answers.
    private final class FakeAppKit {
        var resolved: URL?
        var reopenAnswer: (FakeDocument?, Bool, Error?) = (FakeDocument(), false, nil)
        var window: FakeWindow? = FakeWindow()
        var reopened: [URL] = []
        var windowsAsked = 0
        var closed: [FakeDocument] = []
        var events: [String] = []
        private var offMain = false

        var environment: DocumentWindowRestoration.Environment<FakeDocument, FakeWindow> {
            .init(
                resolve: { [unowned self] _ in
                    events.append(offMain ? "resolve off main" : "resolve ON MAIN")
                    return resolved
                },
                reopen: { [unowned self] url, done in
                    events.append(offMain ? "reopen OFF MAIN" : "reopen on main")
                    reopened.append(url)
                    done(reopenAnswer.0, reopenAnswer.1, reopenAnswer.2)
                },
                restoreWindow: { [unowned self] _, done in
                    windowsAsked += 1
                    done(window, nil)
                },
                close: { [unowned self] in closed.append($0) },
                offMain: { [unowned self] work in
                    offMain = true
                    work()
                    offMain = false
                },
                onMain: { [unowned self] work in
                    let was = offMain
                    offMain = false
                    work()
                    offMain = was
                })
        }
    }

    private func restore(_ appKit: FakeAppKit, _ counter: AccessCounter) -> (window: FakeWindow?, error: Error?, calls: Int) {
        var result: (FakeWindow?, Error?) = (nil, nil)
        var calls = 0
        DocumentWindowRestoration.restore(bookmark: Data([1, 2, 3]), access: counter.access,
                                          environment: appKit.environment) { window, error in
            result = (window, error)
            calls += 1
        }
        return (result.0, result.1, calls)
    }

    private func file(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data("# \(name)\n".utf8).write(to: url)
        return url
    }

    // MARK: - What the state carries

    /// The document's part of its window's state is its read-only bookmark,
    /// as Data, and nothing else: AppKit's restorable-state archiver turns a
    /// URL it is given into a READ-WRITE bookmark, which marks the file.
    func testTheStateCarriesTheReadOnlyBookmarkAsDataAndNeverAURL() throws {
        let url = try file("a.md")
        let coder = RecordingCoder()
        var madeFor: [URL] = []
        DocumentRestorationState.encode(fileURL: url, into: coder, queue: nil) { url in
            madeFor.append(url)
            return Data("bookmark".utf8)
        }
        XCTAssertEqual(madeFor, [url])
        XCTAssertEqual(coder.keys, [DocumentRestorationState.bookmarkKey])
        XCTAssertEqual(coder.entries.first?.value as? Data, Data("bookmark".utf8))
        XCTAssertFalse(coder.entries.contains { $0.value is URL || $0.value is NSURL }, "a URL is never encoded")
    }

    /// The bookmark is the one `ReadOnlyBookmark` makes (the only way a
    /// document's file is bookmarked; read access only).
    func testTheBookmarkIsTheReadOnlyOne() throws {
        XCTAssertTrue(ReadOnlyBookmark.creationOptions.contains(.securityScopeAllowOnlyReadAccess))
        let url = try file("a.md")
        let coder = RecordingCoder()
        DocumentRestorationState.encode(fileURL: url, into: coder, queue: nil)
        // Made for real outside the sandbox too; resolved, it is the file.
        let bookmark = try XCTUnwrap(coder.entries.first?.value as? Data)
        XCTAssertEqual(try ReadOnlyBookmark.resolve(bookmark).url.standardizedFileURL.resolvingSymlinksInPath(),
                       url.standardizedFileURL.resolvingSymlinksInPath())
    }

    /// Made on AppKit's background queue (it touches the file system), not
    /// while AppKit waits on the main thread: nothing is in the state before
    /// the queue runs.
    func testTheBookmarkIsMadeOnAppKitsBackgroundQueue() throws {
        let url = try file("a.md")
        let coder = RecordingCoder()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        queue.isSuspended = true
        var madeOnQueue = false
        DocumentRestorationState.encode(fileURL: url, into: coder, queue: queue) { _ in
            madeOnQueue = OperationQueue.current === queue
            return Data("bookmark".utf8)
        }
        XCTAssertEqual(coder.keys, [], "nothing before AppKit's queue runs")
        queue.isSuspended = false
        queue.waitUntilAllOperationsAreFinished()
        XCTAssertTrue(madeOnQueue)
        XCTAssertEqual(coder.keys, [DocumentRestorationState.bookmarkKey])
    }

    /// A document without a file, or a bookmark that cannot be made: nothing
    /// is written, so that window is not restored (no state of AppKit's
    /// either).
    func testNoFileOrNoBookmarkWritesNothing() throws {
        let none = RecordingCoder()
        DocumentRestorationState.encode(fileURL: nil, into: none, queue: nil) { _ in
            XCTFail("no file, no bookmark")
            return Data()
        }
        XCTAssertEqual(none.keys, [])
        let failed = RecordingCoder()
        DocumentRestorationState.encode(fileURL: try file("a.md"), into: failed, queue: nil) { _ in
            throw OpenFailed()
        }
        XCTAssertEqual(failed.keys, [])
    }

    /// Written and read back through a real keyed archive (secure coding):
    /// the same bytes; a state without it has none.
    func testTheBookmarkIsReadBackFromTheSavedState() throws {
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        DocumentRestorationState.encode(Data([7, 8, 9]), into: archiver)
        archiver.finishEncoding()
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: archiver.encodedData)
        XCTAssertEqual(DocumentRestorationState.bookmark(in: unarchiver), Data([7, 8, 9]))

        let empty = NSKeyedArchiver(requiringSecureCoding: true)
        empty.finishEncoding()
        XCTAssertNil(DocumentRestorationState.bookmark(in: try NSKeyedUnarchiver(forReadingFrom: empty.encodedData)))
    }

    /// The width a window owes side by side (`TabAwareView`'s value in the
    /// same window's state) travels beside our bookmark: each is read back.
    func testTheWidthOwedToSideBySideTravelsBesideTheBookmark() throws {
        XCTAssertNotEqual(DocumentRestorationState.bookmarkKey, WindowSizeMemory.widthToGiveBackKey)
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        DocumentRestorationState.encode(Data([1]), into: archiver)
        archiver.encode(Double(800), forKey: WindowSizeMemory.widthToGiveBackKey)
        archiver.finishEncoding()
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: archiver.encodedData)
        XCTAssertEqual(DocumentRestorationState.bookmark(in: unarchiver), Data([1]))
        XCTAssertEqual(unarchiver.decodeDouble(forKey: WindowSizeMemory.widthToGiveBackKey), 800)
    }

    // MARK: - AppKit's method, replaced

    private func encodedState(of document: NSDocument) -> RecordingCoder {
        let coder = RecordingCoder()
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        document.encodeRestorableState(with: coder, backgroundQueue: queue)
        queue.waitUntilAllOperationsAreFinished()
        return coder
    }

    private func document(at url: URL) -> NSDocument {
        let document = TextDocument()
        document.fileURL = url
        document.fileType = "net.daringfireball.markdown"
        return document
    }

    /// While active (the sandboxed build) the document's state is our
    /// bookmark alone — AppKit's implementation, which hands the archiver the
    /// file URL, does not run. Switched off it runs as before (the
    /// unsandboxed build, and every other test of this process).
    func testTheReplacedMethodWritesOnlyOurBookmarkWhileActiveAndAppKitsStateOtherwise() throws {
        XCTAssertTrue(RestorableStateGate.install())
        XCTAssertTrue(RestorableStateGate.install(), "installed once; a second call finds it")
        let document = document(at: try file("a.md"))

        RestorableStateGate.isActive = { false }
        let appKits = encodedState(of: document)
        XCTAssertTrue(appKits.keys.contains("NSDocumentType"), "AppKit's own state: \(appKits.keys)")
        XCTAssertFalse(appKits.keys.contains(DocumentRestorationState.bookmarkKey))

        RestorableStateGate.isActive = { true }
        let ours = encodedState(of: document)
        XCTAssertEqual(ours.keys, [DocumentRestorationState.bookmarkKey])
        XCTAssertTrue(ours.entries.first?.value is Data)
    }

    /// The plain variant, which stays AppKit's, writes no object at all on
    /// this macOS (measured in the sandboxed app as well): the file URL is
    /// written only by the replaced variant. If AppKit ever moves it there,
    /// this fails.
    func testAppKitsPlainVariantWritesNothing() throws {
        let coder = RecordingCoder()
        document(at: try file("a.md")).encodeRestorableState(with: coder)
        XCTAssertEqual(coder.keys, [])
    }

    // MARK: - The sandbox switch

    /// The unsandboxed build keeps AppKit's restoration class and AppKit's
    /// state exactly as 1.18.0; the sandboxed one gets ours.
    func testOnlyTheSandboxedBuildChangesAnything() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                              styleMask: [.titled], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        window.restorationClass = NSDocumentController.self

        DocumentWindowRestoration.adopt(window, isSandboxed: false)
        XCTAssertTrue(window.restorationClass == NSDocumentController.self, "unsandboxed: AppKit's class")
        XCTAssertNil(DocumentWindowRestoration.restorationClass(isSandboxed: false))
        RestorableStateGate.isActive = { false }
        DocumentWindowRestoration.install(isSandboxed: false)
        XCTAssertFalse(RestorableStateGate.isActive(), "unsandboxed: AppKit's state")

        DocumentWindowRestoration.adopt(window, isSandboxed: true)
        XCTAssertTrue(window.restorationClass == DocumentWindowRestorer.self)
        DocumentWindowRestoration.install(isSandboxed: true)
        XCTAssertTrue(RestorableStateGate.isActive())
    }

    /// AppKit stores the class by its name and looks it up by name at the
    /// next launch: the name is fixed.
    func testTheRestorationClassHasAFixedName() {
        XCTAssertEqual(NSStringFromClass(DocumentWindowRestorer.self), "QMDDocumentWindowRestorer")
        XCTAssertTrue(NSClassFromString("QMDDocumentWindowRestorer") == DocumentWindowRestorer.self)
    }

    // MARK: - A restore

    /// The bookmark is resolved (off the main thread: it touches the file
    /// system) to where the file is NOW — it follows a moved file — and that
    /// file is reopened (on the main thread), with access held for the
    /// document until its window closes.
    func testARestoreReopensTheResolvedFileAndHoldsItsAccessUntilTheClose() {
        let appKit = FakeAppKit()
        let counter = AccessCounter()
        let moved = URL(fileURLWithPath: "/Users/reader/Moved/a.md")
        appKit.resolved = moved
        let document = FakeDocument()
        appKit.reopenAnswer = (document, false, nil)

        let result = restore(appKit, counter)
        XCTAssertEqual(result.calls, 1)
        XCTAssertNotNil(result.window)
        XCTAssertEqual(appKit.reopened, [moved])
        XCTAssertEqual(appKit.windowsAsked, 1)
        XCTAssertEqual(appKit.events, ["resolve off main", "reopen on main"])
        XCTAssertEqual(counter.started, [moved])
        XCTAssertEqual(counter.stopped, [], "never while the document is open")
        XCTAssertEqual(counter.access.heldCount, 1)

        counter.access.documentClosed(FakeDocument())
        XCTAssertEqual(counter.stopped, [], "another document's close")
        counter.access.documentClosed(document)
        XCTAssertEqual(counter.stopped, [moved])
        XCTAssertEqual(counter.access.heldCount, 0)
        counter.access.documentClosed(document)
        XCTAssertEqual(counter.stopped, [moved], "stopped once")
    }

    /// A bookmark that does not resolve (the file was deleted, its volume is
    /// gone): that window is not restored, nothing is opened or started.
    func testABookmarkThatDoesNotResolveRestoresNoWindowAndStartsNothing() {
        let appKit = FakeAppKit()
        let counter = AccessCounter()
        appKit.resolved = nil
        let result = restore(appKit, counter)
        XCTAssertEqual(result.calls, 1)
        XCTAssertNil(result.window)
        XCTAssertEqual(appKit.reopened, [])
        XCTAssertEqual(counter.started, [])
    }

    /// The document does not open: no window, the access stopped at once,
    /// AppKit's error handed on.
    func testADocumentThatDoesNotOpenStopsItsAccessAtOnce() {
        let appKit = FakeAppKit()
        let counter = AccessCounter()
        let url = URL(fileURLWithPath: "/Users/reader/a.md")
        appKit.resolved = url
        appKit.reopenAnswer = (nil, false, OpenFailed())
        let result = restore(appKit, counter)
        XCTAssertNil(result.window)
        XCTAssertTrue(result.error is OpenFailed)
        XCTAssertEqual(appKit.windowsAsked, 0)
        XCTAssertEqual(counter.started, [url])
        XCTAssertEqual(counter.stopped, [url])
        XCTAssertEqual(counter.access.heldCount, 0)
    }

    /// The same launch opened the file already: its window is still the
    /// one AppKit gets, and the access of the open serves it — ours stops.
    func testADocumentAlreadyOpenKeepsItsOwnAccess() {
        let appKit = FakeAppKit()
        let counter = AccessCounter()
        let url = URL(fileURLWithPath: "/Users/reader/a.md")
        appKit.resolved = url
        appKit.reopenAnswer = (FakeDocument(), true, nil)
        let result = restore(appKit, counter)
        XCTAssertNotNil(result.window)
        XCTAssertEqual(counter.stopped, [url])
        XCTAssertEqual(counter.access.heldCount, 0)
        XCTAssertEqual(appKit.closed.count, 0, "an open document is never closed by a restore")
    }

    /// The document opened but gave no window: it is closed again (no
    /// invisible open document) and its access stopped.
    func testADocumentThatGivesNoWindowIsClosedAndItsAccessStopped() {
        let appKit = FakeAppKit()
        let counter = AccessCounter()
        let url = URL(fileURLWithPath: "/Users/reader/a.md")
        appKit.resolved = url
        let document = FakeDocument()
        appKit.reopenAnswer = (document, false, nil)
        appKit.window = nil
        let result = restore(appKit, counter)
        XCTAssertEqual(result.calls, 1)
        XCTAssertNil(result.window)
        XCTAssertEqual(appKit.closed.count, 1)
        XCTAssertTrue(appKit.closed.first === document)
        XCTAssertEqual(counter.stopped, [url])
        XCTAssertEqual(counter.access.heldCount, 0)
    }

    /// Access the system did not grant (no security scope) has nothing to
    /// balance: never held, never stopped.
    func testAccessNotGrantedIsNeitherHeldNorStopped() {
        let appKit = FakeAppKit()
        let counter = AccessCounter()
        counter.grants = false
        appKit.resolved = URL(fileURLWithPath: "/Users/reader/a.md")
        XCTAssertNotNil(restore(appKit, counter).window)
        XCTAssertEqual(counter.access.heldCount, 0)
        XCTAssertEqual(counter.stopped, [])
    }

    /// AppKit asks for each window on its own: one that cannot come back
    /// leaves the others restored, and their access held.
    func testOneWindowThatCannotComeBackLeavesTheOthers() {
        let counter = AccessCounter()
        let gone = FakeAppKit()
        gone.resolved = nil
        let here = FakeAppKit()
        here.resolved = URL(fileURLWithPath: "/Users/reader/b.md")
        XCTAssertNil(restore(gone, counter).window)
        XCTAssertNotNil(restore(here, counter).window)
        XCTAssertEqual(counter.access.heldCount, 1)
    }

    // MARK: - The balance

    /// A document that went away without its window's close (never seen,
    /// but nothing may stay started): its access stops at the next close of
    /// any document window.
    func testTheAccessOfADocumentThatWentAwayStopsAtTheNextClose() {
        let counter = AccessCounter()
        let url = URL(fileURLWithPath: "/Users/reader/a.md")
        autoreleasepool {
            let document = FakeDocument()
            XCTAssertTrue(counter.access.start(url))
            counter.access.hold(url, for: document)
        }
        XCTAssertEqual(counter.stopped, [])
        counter.access.documentClosed(nil)
        XCTAssertEqual(counter.stopped, [url])
        XCTAssertEqual(counter.access.heldCount, 0)
    }
}
