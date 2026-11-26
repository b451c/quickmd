import XCTest
import AppKit

/// A document reopens where the reader stopped (`ReadingPlaces.swift`, v1.17
/// T2c): what is stored (exactly the privacy sentence's fields), the order
/// and the cap, the very top storing nothing, writes only on a change, a
/// corrupt store, the ±50-row rule for a changed file, the precedence at an
/// opening (a `#fragment`, a Source Edit landing, a reader who moved), the
/// files inside the app, and the cost of an opening in a 10 000-block
/// document (work counters, never the clock). Forgetting at Clear Menu /
/// Clear list / a removed row is tested where those live
/// (`RecentDocumentsStoreTests`, "Reading places").
///
/// Every store here is built over `TemporaryDefaults`, never the app's.
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - no distance limit in the stored place's resolve (`maxDistance` nil) →
///   `testAChangedFileLooksForTheFingerprintOnlyFiftyRowsAround` and
///   `testAnOpeningCostsTheSameAtTwoHundredAndTenThousandBlocks`;
/// - the stamp ignored (`sameRows` false) →
///   `testTheSameFileTakesTheStoredRowAsItIs` and the cost test;
/// - the very top remembered like any place →
///   `testTheVeryTopStoresNothingAndForgetsTheEntry`;
/// - an unchanged place written again (no "changed?" check in `remember`) →
///   `testAPlaceIsWrittenOnlyWhenItChanged`;
/// - the oldest kept at the cap instead of the most recent →
///   `testTheTwoHundredMostRecentlyReadAreKeptInOrder`;
/// - the precedence without `overruled` →
///   `testAFragmentOrASourceEditLandingWinsOverTheRememberedPlace`;
/// - files inside the app remembered → `testADocumentInsideTheAppIsNeverRemembered`;
/// - a place above a block stored or restored as a share of the BLOCK →
///   `testAPlaceInTheSpaceAboveABlockIsStoredAsAShareOfThatSpace`.
final class ReadingPlacesTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)
    private var suite: TemporaryDefaults!

    override func setUpWithError() throws {
        try super.setUpWithError()
        suite = try TemporaryDefaults("ReadingPlacesTests")
    }

    override func tearDown() {
        suite?.remove()
        suite = nil
        super.tearDown()
    }

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
    }

    private func paragraphs(_ count: Int, from first: Int = 0) -> [String] {
        (first..<(first + count)).map { "Paragraph \($0) of the document." }
    }

    private func store() -> ReadingPlacesStore {
        ReadingPlacesStore(defaults: suite.defaults, mayRemember: { _ in true })
    }

    private func url(_ name: String) -> URL {
        URL(fileURLWithPath: "/ReadingPlacesTests/\(name).md", isDirectory: false)
    }

    private let stamp = FileStamp(size: 1_234, modified: 1_700_000_000_123_456_789)
    private let otherStamp = FileStamp(size: 1_240, modified: 1_700_000_100_000_000_000)

    private func entry(_ path: String, row: Int = 3, fraction: Double = 0.25) -> ReadingPlaces.Entry {
        .init(path: path, line: row * 2, fingerprint: Int64(row), fraction: fraction, row: row,
              size: stamp.size, modified: stamp.modified)
    }

    /// The place of `row` in `blocks`, `offset` points into a block `height` tall.
    private func place(_ row: Int, in blocks: [MarkdownBlock], offset: CGFloat = 40,
                       height: CGFloat = 160) -> NavigationPlace {
        NavigationPlace(block: blocks[row], row: row, offset: offset, blockHeight: height)
    }

    // MARK: - What is stored

    /// The privacy sentence names the file's path, a line number, a short
    /// fingerprint of the text at that line (never the text), the file's
    /// size and modification date; the place inside the block and its row
    /// are positions too. Nothing else is in the JSON — no text of the
    /// document, no date of reading.
    func testWhatIsStoredIsWhatThePrivacySentenceSaysAndNothingElse() throws {
        let blocks = parse("# Guide\n\nZebra crossing at the secret harbour.\n\nMore.")
        let reader = 1
        var places = ReadingPlaces()
        XCTAssertTrue(places.save(place(reader, in: blocks), path: "/a/notes.md", stamp: stamp))
        let data = try XCTUnwrap(places.encoded())
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(json.count, 1)
        XCTAssertEqual(Set(json[0].keys), ["path", "line", "fingerprint", "fraction", "row", "size", "modified"])
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        for word in ["Zebra", "crossing", "secret", "harbour", "Guide"] {
            XCTAssertFalse(text.contains(word), "the document's text is never stored: \(word)")
        }
        let stored = try XCTUnwrap(places.entry(forPath: "/a/notes.md"))
        XCTAssertEqual(stored.line, blocks[reader].sourceLine)
        XCTAssertEqual(stored.row, reader)
        XCTAssertEqual(stored.fraction, 0.25)
        XCTAssertEqual(stored.stamp, stamp)
        // The fingerprint is FNV-1a 64 of the block's signature: a fixed
        // function, the same in every launch (never `hashValue`).
        XCTAssertEqual(stored.fingerprint, Int64(bitPattern: StableHash.fnv1a64(blocks[reader].anchorSignature)))
        XCTAssertEqual(ReadingPlaces.fingerprint(signature: ""), Int64(bitPattern: 0xcbf2_9ce4_8422_2325))
        XCTAssertEqual(ReadingPlaces.fingerprint(signature: "a"), Int64(bitPattern: 0xaf63_dc4c_8601_ec8c))
    }

    /// The key is the bookmark key's rule (`FolderAccessBroker.bookmarkKeyPath`),
    /// called, not copied: two spellings of one path are one entry.
    func testTheKeyIsTheStandardizedPath() {
        let plain = URL(fileURLWithPath: "/ReadingPlacesTests/folder/notes.md")
        let dotted = URL(fileURLWithPath: "/ReadingPlacesTests/folder/./sub/../notes.md")
        XCTAssertEqual(ReadingPlaces.key(for: plain), FolderAccessBroker.bookmarkKeyPath(plain))
        XCTAssertEqual(ReadingPlaces.key(for: dotted), ReadingPlaces.key(for: plain))
    }

    func testTheStoredFormRoundTripsEveryFieldInOrder() {
        let entries = (0..<5).map { entry("/doc\($0).md", row: $0 + 1, fraction: Double($0) / 7) }
        let places = ReadingPlaces(entries: entries)
        let back = ReadingPlaces.decoded(from: places.encoded())
        XCTAssertEqual(back.entries, entries)
        XCTAssertEqual(back, places)
    }

    /// A path is any text a file name can hold: quotes, backslashes, a tab,
    /// a newline, non-ASCII and emoji survive the JSON exactly, and the
    /// document is found again by its URL.
    func testAPathWithCharactersJSONEscapesIsFoundAgain() {
        let odd = URL(fileURLWithPath: "/ReadingPlacesTests/\"quoted\" \\back\\slash/tab\there\nnew line/zażółć 🚀 \u{2028}.md")
        let key = ReadingPlaces.key(for: odd)
        var places = ReadingPlaces()
        places.remember(entry(key))
        let back = ReadingPlaces.decoded(from: places.encoded())
        XCTAssertEqual(back.entry(forPath: ReadingPlaces.key(for: odd)), entry(key))
        XCTAssertEqual(back.entries.map(\.path), [key])
    }

    /// Garbage, another shape, a field missing or of another type, an empty
    /// value: an EMPTY store, never a crash — the places are a convenience.
    func testAnythingButTheStoredFormIsAnEmptyStore() {
        let bad: [Data?] = [
            nil,
            Data(),
            Data("not json at all".utf8),
            Data("{\"path\": \"/a.md\"}".utf8),
            Data("[{\"path\": \"/a.md\", \"line\": 1}]".utf8),
            Data("[{\"path\": \"/a.md\", \"line\": \"one\", \"fingerprint\": 1, \"fraction\": 0.5, \"row\": 1, \"size\": 1, \"modified\": 1}]".utf8),
            Data([0xFF, 0xFE, 0x00, 0x7B]),
        ]
        for data in bad {
            XCTAssertEqual(ReadingPlaces.decoded(from: data).count, 0)
        }
        // And the store over such defaults: it opens, finds nothing, and the
        // next save replaces the garbage.
        suite.defaults.set(Data("garbage".utf8), forKey: ReadingPlacesStore.defaultsKey)
        let places = store()
        XCTAssertNil(places.entry(for: url("a")))
        let blocks = parse(paragraphs(5).joined(separator: "\n\n"))
        places.save(place(2, in: blocks), for: url("a"), stamp: stamp)
        XCTAssertEqual(ReadingPlaces.decoded(from: suite.defaults.data(forKey: ReadingPlacesStore.defaultsKey)).count, 1)
    }

    /// Stored data that holds a path twice keeps its first (most recent)
    /// entry, and never more than the cap.
    func testStoredDuplicatesAndOverflowAreTrimmed() {
        let entries = [entry("/a.md", row: 1), entry("/b.md", row: 2), entry("/a.md", row: 9)]
            + (0..<(ReadingPlaces.capacity + 20)).map { entry("/n\($0).md") }
        let places = ReadingPlaces.decoded(from: try? JSONEncoder().encode(entries))
        XCTAssertEqual(places.count, ReadingPlaces.capacity)
        XCTAssertEqual(places.entry(forPath: "/a.md")?.row, 1)
        XCTAssertEqual(places.entries.prefix(2).map(\.path), ["/a.md", "/b.md"])
    }

    // MARK: - Order, cap, changes

    /// The 200 documents read most recently, kept by ORDER (no date is
    /// stored): a document read again moves to the front; the 201st pushes
    /// out the one read longest ago.
    func testTheTwoHundredMostRecentlyReadAreKeptInOrder() {
        var places = ReadingPlaces()
        for index in 0..<ReadingPlaces.capacity {
            places.remember(entry("/doc\(index).md", fraction: 0.5))
        }
        XCTAssertEqual(places.count, 200)
        XCTAssertEqual(places.order.first, "/doc199.md")
        // doc0 is read again (another place): it is the most recent now.
        XCTAssertTrue(places.remember(entry("/doc0.md", fraction: 0.75)))
        XCTAssertEqual(places.order.first, "/doc0.md")
        XCTAssertEqual(places.count, 200)
        // One more document: the one read longest ago (doc1) goes.
        XCTAssertTrue(places.remember(entry("/new.md")))
        XCTAssertEqual(places.count, 200)
        XCTAssertNil(places.entry(forPath: "/doc1.md"))
        XCTAssertNotNil(places.entry(forPath: "/doc0.md"))
        XCTAssertNotNil(places.entry(forPath: "/doc2.md"))
        XCTAssertEqual(places.order.prefix(2), ["/new.md", "/doc0.md"])
        XCTAssertEqual(Set(places.order).count, 200)
    }

    /// The save moments come often (every switch to another app); a place
    /// that did not change writes nothing and moves nothing.
    func testAPlaceIsWrittenOnlyWhenItChanged() {
        let blocks = parse(paragraphs(20).joined(separator: "\n\n"))
        let places = store()
        for _ in 0..<500 {
            places.save(place(7, in: blocks), for: url("a"), stamp: stamp)
        }
        places.save(place(3, in: blocks), for: url("b"), stamp: stamp)
        #if DEBUG
        XCTAssertEqual(places.writes, 2)
        #endif
        // a again, unchanged: b stays the most recent.
        places.save(place(7, in: blocks), for: url("a"), stamp: stamp)
        XCTAssertEqual(places.entries.map(\.path), [url("b").path, url("a").path])
        // a moved on: written, and in front.
        places.save(place(8, in: blocks), for: url("a"), stamp: stamp)
        XCTAssertEqual(places.entries.map(\.path), [url("a").path, url("b").path])
        #if DEBUG
        XCTAssertEqual(places.writes, 3)
        #endif
    }

    /// The very top (the first block, within a point of its top) is where
    /// a document opens anyway: nothing is stored, and a stored place goes.
    func testTheVeryTopStoresNothingAndForgetsTheEntry() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        XCTAssertEqual(ReadingPlaces.saving(place(0, in: blocks, offset: 0), path: "/a.md", stamp: stamp), .forget)
        XCTAssertEqual(ReadingPlaces.saving(place(0, in: blocks, offset: 0.5), path: "/a.md", stamp: stamp), .forget)
        XCTAssertEqual(ReadingPlaces.saving(place(0, in: blocks, offset: -14), path: "/a.md", stamp: stamp), .forget,
                       "the air above the first block")
        guard case .remember = ReadingPlaces.saving(place(0, in: blocks, offset: 30), path: "/a.md", stamp: stamp) else {
            return XCTFail("inside the first block is a place")
        }
        guard case .remember = ReadingPlaces.saving(place(1, in: blocks, offset: 0), path: "/a.md", stamp: stamp) else {
            return XCTFail("the second block is a place")
        }

        let places = store()
        places.save(place(0, in: blocks, offset: 0), for: url("a"), stamp: stamp)
        XCTAssertNil(suite.defaults.object(forKey: ReadingPlacesStore.defaultsKey), "nothing written for the top")
        places.save(place(5, in: blocks), for: url("a"), stamp: stamp)
        XCTAssertNotNil(places.entry(for: url("a")))
        places.save(place(0, in: blocks, offset: 0), for: url("a"), stamp: stamp)
        XCTAssertNil(places.entry(for: url("a")))
        XCTAssertNil(suite.defaults.object(forKey: ReadingPlacesStore.defaultsKey), "the last entry gone = the key gone")
        #if DEBUG
        XCTAssertEqual(places.writes, 2)
        #endif
    }

    /// A place whose block height is not known cannot say where inside the
    /// block the reader is: the stored place stands.
    func testAPlaceWithoutItsBlockHeightKeepsTheStoredOne() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        let places = store()
        places.save(place(4, in: blocks), for: url("a"), stamp: stamp)
        places.save(place(6, in: blocks, height: 0), for: url("a"), stamp: stamp)
        XCTAssertEqual(places.entry(for: url("a"))?.row, 4)
    }

    func testForgettingOneDocumentOrAll() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        let places = store()
        for name in ["a", "b", "c"] { places.save(place(4, in: blocks), for: url(name), stamp: stamp) }
        places.forget(fileKeys: [RecentDocumentsStore.fileKey(url("b"))])
        XCTAssertEqual(places.entries.map(\.path), [url("c").path, url("a").path])
        places.forgetAll()
        XCTAssertEqual(places.entries, [])
        XCTAssertNil(suite.defaults.object(forKey: ReadingPlacesStore.defaultsKey))
        #if DEBUG
        let writes = places.writes
        places.forgetAll()
        places.forget(fileKeys: [RecentDocumentsStore.fileKey(url("a"))])
        XCTAssertEqual(places.writes, writes, "nothing to forget writes nothing")
        #endif
    }

    /// The places live in the defaults: a later launch (a new store over the
    /// same defaults) reads them.
    func testThePlacesSurviveARelaunch() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        store().save(place(6, in: blocks, offset: 80), for: url("a"), stamp: stamp)
        let relaunched = store()
        XCTAssertEqual(relaunched.entry(for: url("a"))?.row, 6)
        XCTAssertEqual(relaunched.entry(for: url("a"))?.fraction, 0.5)
    }

    // MARK: - Finding the place again (D9.2)

    /// Size and modification date unchanged: the same text, the same parse —
    /// the stored row is taken as it is, no block compared.
    func testTheSameFileTakesTheStoredRowAsItIs() throws {
        let blocks = parse(paragraphs(30).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(12, in: blocks, offset: 40, height: 160), path: "/a.md", stamp: stamp)
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: blocks, stamp: stamp, work: &work), .init(row: 12, match: .hint))
        XCTAssertEqual(work, 0)
        // Even where the row's text reads otherwise now (a theme that
        // renders differently is still the same file): the stamp decides.
        let edited = parse((paragraphs(12) + ["Rewritten."] + paragraphs(17, from: 13)).joined(separator: "\n\n"))
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: edited, stamp: stamp, work: &work)?.row, 12)
    }

    /// The file changed (another stamp) and three paragraphs were added
    /// above: the block is found by its fingerprint, three rows down.
    func testAChangedFileFindsTheBlockByItsFingerprint() throws {
        let before = parse(paragraphs(30).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(12, in: before), path: "/a.md", stamp: stamp)
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        let after = parse((["New A.", "New B.", "New C."] + paragraphs(30)).joined(separator: "\n\n"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: after, stamp: otherStamp, work: &work),
                       .init(row: 15, match: .signature))
    }

    /// The block was edited (its fingerprint is gone): the first block at or
    /// after its line. The document now ends before it: nil, the top.
    func testAnEditedBlockIsFoundByItsLineAndAShorterFileOpensAtTheTop() throws {
        let before = parse(paragraphs(30).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(12, in: before), path: "/a.md", stamp: stamp)
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        let edited = parse((paragraphs(12) + ["Rewritten."] + paragraphs(17, from: 13)).joined(separator: "\n\n"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: edited, stamp: otherStamp, work: &work),
                       .init(row: 12, match: .sourceLine))
        let shorter = parse(paragraphs(5).joined(separator: "\n\n"))
        XCTAssertNil(ReadingPlaces.resolve(stored, in: shorter, stamp: otherStamp, work: &work))
    }

    /// The fingerprint counts only within 50 rows of the stored row: a
    /// block further away that reads the same is another block (D9.2).
    func testAChangedFileLooksForTheFingerprintOnlyFiftyRowsAround() throws {
        let before = parse(paragraphs(200).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        let reader = 20
        places.save(place(reader, in: before), path: "/a.md", stamp: stamp)
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        for added in [50, 51] {
            let after = parse((paragraphs(added, from: 1_000) + paragraphs(200)).joined(separator: "\n\n"))
            var work = 0
            let found = try XCTUnwrap(ReadingPlaces.resolve(stored, in: after, stamp: otherStamp, work: &work))
            if added == ReadingPlaces.searchDistance {
                XCTAssertEqual(found, .init(row: reader + added, match: .signature))
            } else {
                XCTAssertEqual(found.match, .sourceLine, "\(added) rows away is not the block")
                XCTAssertNotEqual(found.row, reader + added)
            }
            XCTAssertLessThanOrEqual(work, 2 * ReadingPlaces.searchDistance + 1)
        }
    }

    /// Zoom, theme and width change a block's height, not where in it the
    /// reader was: the stored fraction of the height now.
    func testTheOffsetIsTheStoredShareOfTheBlockNow() throws {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(4, in: blocks, offset: 60, height: 240), path: "/a.md", stamp: stamp)
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 240, gapAbove: 14), 60)
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 360, gapAbove: 21), 90, "zoomed in")
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 120, gapAbove: 14), 30, "a wider window")
    }

    /// A place in the space ABOVE a block is stored as a share of that
    /// space (a negative fraction), never of the block: the space comes
    /// from the pair of blocks and the zoom, not from the width or the
    /// block's height (constraint 18). Same field, no new one: the
    /// privacy sentence fixes what is stored.
    func testAPlaceInTheSpaceAboveABlockIsStoredAsAShareOfThatSpace() throws {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        // 20 pt into the 24.5 pt space above a one-line paragraph (20 pt).
        places.save(NavigationPlace(block: blocks[4], row: 4, offset: -20, blockHeight: 20, gapAbove: 24.5),
                    path: "/a.md", stamp: stamp)
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        XCTAssertEqual(stored.fraction, -20 / 24.5, accuracy: 1e-12)
        // Narrower: the paragraph wraps to four lines, the space is the same.
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 80, gapAbove: 24.5), -20, accuracy: 1e-9)
        // Zoomed to 150 %: the space grows with the zoom, the block's wrap
        // does not matter.
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 30, gapAbove: 36.75), -30, accuracy: 1e-9)
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 120, gapAbove: 36.75), -30, accuracy: 1e-9)
        // A stored share beyond the space (edited defaults) never lands
        // inside the block before.
        let beyond = ReadingPlaces.Entry(path: "/a.md", line: stored.line, fingerprint: stored.fingerprint, fraction: -5,
                                         row: stored.row, size: stored.size, modified: stored.modified)
        XCTAssertEqual(ReadingPlaces.offset(of: beyond, inBlockOfHeight: 80, gapAbove: 24.5), -24.5)
        // The space above not known when the place was read: nothing to say,
        // the stored place stands.
        XCTAssertEqual(ReadingPlaces.saving(NavigationPlace(block: blocks[4], row: 4, offset: -20, blockHeight: 20),
                                            path: "/a.md", stamp: stamp), .keep)
    }

    // MARK: - Precedence at an opening (D9.2, D9.4)

    func testAFragmentOrASourceEditLandingWinsOverTheRememberedPlace() {
        var asked = 0
        let moved: () -> Bool = { asked += 1; return false }
        XCTAssertEqual(ReadingPlaces.reopenStep(overruled: true, isEditing: false, isReady: true, readerMoved: moved), .drop)
        XCTAssertEqual(ReadingPlaces.reopenStep(overruled: true, isEditing: false, isReady: false, readerMoved: moved), .drop,
                       "a #fragment taken before the window is ready still wins")
        XCTAssertEqual(ReadingPlaces.reopenStep(overruled: false, isEditing: true, isReady: true, readerMoved: moved), .drop)
        XCTAssertEqual(asked, 0)
        XCTAssertEqual(ReadingPlaces.reopenStep(overruled: false, isEditing: false, isReady: true, readerMoved: moved), .apply)
        XCTAssertEqual(asked, 1)
    }

    /// A background tab restored at launch has no visible, laid-out list:
    /// the place waits, and the list is not even asked.
    func testThePlaceWaitsForTheFirstTableInAVisibleWindow() {
        var asked = 0
        XCTAssertEqual(ReadingPlaces.reopenStep(overruled: false, isEditing: false, isReady: false,
                                                readerMoved: { asked += 1; return false }), .wait)
        XCTAssertEqual(asked, 0)
    }

    /// When the tab is shown at last and the reader has already moved, the
    /// remembered place never pulls them back.
    func testAReaderWhoMovedIsNotMovedBack() {
        XCTAssertEqual(ReadingPlaces.reopenStep(overruled: false, isEditing: false, isReady: true, readerMoved: { true }),
                       .drop)
    }

    // MARK: - Files that are never remembered

    /// A document inside the app (Help ▸ Acknowledgements) is never
    /// remembered: no lookup, no save.
    func testADocumentInsideTheAppIsNeverRemembered() {
        let app = URL(fileURLWithPath: "/Applications/QuickMD.app", isDirectory: true)
        XCTAssertFalse(ReadingPlaces.isRemembered(URL(fileURLWithPath: "/Applications/QuickMD.app/Contents/Resources/Acknowledgements.md"),
                                                  appBundle: app))
        XCTAssertFalse(ReadingPlaces.isRemembered(URL(fileURLWithPath: "/Applications/QuickMD.app/Contents/../Contents/x.md"),
                                                  appBundle: app))
        XCTAssertTrue(ReadingPlaces.isRemembered(URL(fileURLWithPath: "/Applications/QuickMD.app2/notes.md"), appBundle: app),
                      "a sibling whose name only starts the same")
        XCTAssertTrue(ReadingPlaces.isRemembered(URL(fileURLWithPath: "/Users/someone/notes.md"), appBundle: app))
        XCTAssertFalse(ReadingPlaces.isRemembered(URL(string: "https://example.com/notes.md")!, appBundle: app))
        // The app's own hook asks the running bundle.
        XCTAssertFalse(ReadingPlaces.isRemembered(Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/x.md")))

        let bundled = URL(fileURLWithPath: "/Applications/QuickMD.app/Contents/Resources/Acknowledgements.md")
        let places = ReadingPlacesStore(defaults: suite.defaults,
                                        mayRemember: { ReadingPlaces.isRemembered($0, appBundle: app) })
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        places.save(place(5, in: blocks), for: bundled, stamp: stamp)
        XCTAssertNil(places.entry(for: bundled))
        XCTAssertNil(suite.defaults.object(forKey: ReadingPlacesStore.defaultsKey))
    }

    // MARK: - The cost of an opening

    /// Opening a document does not get slower with its size: the defaults
    /// are decoded once per process, each opening is one dictionary read,
    /// the same file's place is taken with no block compared, a changed
    /// file's place compares at most the ±50 rows around it — the same work
    /// at 200 and at 10 000 blocks. Work counters, never the clock.
    func testAnOpeningCostsTheSameAtTwoHundredAndTenThousandBlocks() throws {
        let base = parse(paragraphs(200).joined(separator: "\n\n"))
        XCTAssertEqual(base.count, 200)
        // 10 000 rows: the 200 repeated (the resolver reads rows, not ids).
        let tenThousand = Array(repeating: base, count: 50).flatMap { $0 }
        XCTAssertEqual(tenThousand.count, 10_000)
        let places = store()
        for index in 0..<ReadingPlaces.capacity {
            places.save(place(index % 90 + 1, in: base), for: url("doc\(index)"), stamp: stamp)
        }
        let reader = 70
        places.save(place(reader, in: base), for: url("target"), stamp: stamp)
        let relaunched = store()
        for _ in 0..<1_000 { _ = relaunched.entry(for: url("doc5")) }
        let stored = try XCTUnwrap(relaunched.entry(for: url("target")))
        #if DEBUG
        XCTAssertEqual(relaunched.decodes, 1)
        XCTAssertEqual(relaunched.writes, 0, "looking up writes nothing")
        #endif

        var costs: [[Int]] = []
        for blocks in [base, tenThousand] {
            var same = 0, atHint = 0, gone = 0
            XCTAssertEqual(ReadingPlaces.resolve(stored, in: blocks, stamp: stamp, work: &same)?.row, reader)
            XCTAssertEqual(ReadingPlaces.resolve(stored, in: blocks, stamp: otherStamp, work: &atHint)?.row, reader)
            var missing = stored
            missing = .init(path: missing.path, line: missing.line, fingerprint: 42, fraction: missing.fraction,
                            row: missing.row, size: missing.size, modified: missing.modified)
            _ = ReadingPlaces.resolve(missing, in: blocks, stamp: otherStamp, work: &gone)
            costs.append([same, atHint, gone])
        }
        XCTAssertEqual(costs[0], [0, 1, costs[0][2]])
        XCTAssertEqual(costs[0], costs[1], "the same work at 200 and 10 000 blocks")
        XCTAssertLessThanOrEqual(costs[1][2], 2 * ReadingPlaces.searchDistance + 1)
    }
}
