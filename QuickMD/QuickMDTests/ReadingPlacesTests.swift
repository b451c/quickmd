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
/// - the search limited to a window of rows around the line's row (round 2's
///   ±50) → `testAPlaceIsFoundHoweverFarTheRowItsLineNamesHasDrifted`;
/// - the search not nearest-first (from row 0) → `testTheHashesAnOpeningCosts`;
/// - the stored row taken on trust (`sameRows` true, the first draft's rule
///   for an unchanged-looking file) → `testTheStoredRowIsCheckedByItsFingerprintEveryTime`;
/// - the very top remembered like any place →
///   `testTheVeryTopStoresNothingAndForgetsTheEntry`;
/// - an unchanged place written again (no "changed?" check in `remember`) →
///   `testAPlaceIsWrittenOnlyWhenItChanged`;
/// - the oldest kept at the cap instead of the most recent →
///   `testTheTwoHundredMostRecentlyReadAreKeptInOrder`;
/// - the precedence without `overruled` →
///   `testAFragmentOrASourceEditLandingWinsOverTheRememberedPlace`;
/// - files inside the app remembered → `testADocumentInsideTheAppIsNeverRemembered`;
/// - the key in the URL's own spelling when the canonical path is known →
///   `testTheKeyIsTheCanonicalPathInTheRecentListsSpelling` (and, in the
///   recent list's suite, the place stored through a link surviving a
///   remove by the real path);
/// - a rename keeping the old name's entry → `testARenameMovesThePlaceToTheNewKey`;
/// - a clear or a remove not refusing the windows open then →
///   `testAWindowOpenAtAClearStoresNothingAtEverySavePointInEveryOrder`;
/// - `navigated` not sticky (a late key sets a place again) →
///   `testAFragmentToTheFirstBlockIsNeverOverriddenByALateKey`;
/// - a late key applied after the content was shown →
///   `testALateKeyAppliesOnlyBeforeTheReaderIsShownContent`;
/// - saving before the key is confirmed → `testADocumentNeverWaitsForItsKey`;
/// - the line fallback kept for a reopen →
///   `testAReopenAppliesOnlyWhereTheReadersBlockIsFound`;
/// - no validation at decode, or the outward search without saturating
///   arithmetic → `testAForeignOrCorruptEntryIsDroppedAndNothingTraps`
///   (the latter traps the test process, as it trapped the app);
/// - a reopen handing the list points of the estimated height instead of
///   the share → `testAReopenHandsTheListAShareOfTheBlock`;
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

    /// A file's key when its canonical path is its own (no symlink).
    private func key(_ url: URL) -> String {
        ReadingPlaces.key(for: url, canonicalPath: nil)
    }

    private func entry(_ path: String, line: Int = 6, fraction: Double = 0.25) -> ReadingPlaces.Entry {
        .init(path: path, line: line, fingerprint: Int64(line), fraction: fraction)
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
        XCTAssertTrue(places.save(place(reader, in: blocks), path: "/a/notes.md"))
        let data = try XCTUnwrap(places.encoded())
        let json = try XCTUnwrap(try JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        XCTAssertEqual(json.count, 1)
        XCTAssertEqual(Set(json[0].keys), ["path", "line", "fingerprint", "fraction"],
                       "no size, no modification date (C1: they would decide nothing), no row (C5: it follows from the line)")
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        for word in ["Zebra", "crossing", "secret", "harbour", "Guide"] {
            XCTAssertFalse(text.contains(word), "the document's text is never stored: \(word)")
        }
        let stored = try XCTUnwrap(places.entry(forPath: "/a/notes.md"))
        XCTAssertEqual(stored.line, blocks[reader].sourceLine)
        XCTAssertEqual(stored.fraction, 0.25)
        // The fingerprint is FNV-1a 64 of the block's signature: a fixed
        // function, the same in every launch (never `hashValue`).
        XCTAssertEqual(stored.fingerprint, Int64(bitPattern: StableHash.fnv1a64(blocks[reader].anchorSignature)))
        XCTAssertEqual(ReadingPlaces.fingerprint(signature: ""), Int64(bitPattern: 0xcbf2_9ce4_8422_2325))
        XCTAssertEqual(ReadingPlaces.fingerprint(signature: "a"), Int64(bitPattern: 0xaf63_dc4c_8601_ec8c))
    }

    /// One key per FILE (review C2): the canonical path in the recent
    /// list's spelling (`RecentDocumentsStore.fileKey`), so a window on a
    /// symlinked folder, or in another letter case, stores under the key a
    /// row removed by the real path forgets. The URL's own spelling only
    /// when the canonical path cannot be read.
    func testTheKeyIsTheCanonicalPathInTheRecentListsSpelling() {
        let link = URL(fileURLWithPath: "/ReadingPlacesTests/link/notes.md")
        XCTAssertEqual(ReadingPlaces.key(for: link, canonicalPath: "/ReadingPlacesTests/real/notes.md"),
                       RecentDocumentsStore.fileKey(path: "/ReadingPlacesTests/real/notes.md"))
        XCTAssertEqual(ReadingPlaces.key(for: link, canonicalPath: nil), RecentDocumentsStore.fileKey(link))
        // The two Unicode forms of a name, and /private/tmp: one key.
        XCTAssertEqual(ReadingPlaces.key(for: link, canonicalPath: "/private/tmp/za\u{017C}\u{00F3}\u{0142}\u{0107}.md"),
                       ReadingPlaces.key(for: link, canonicalPath: "/tmp/za\u{007A}\u{0307}o\u{0301}\u{0142}c\u{0301}.md"))
    }

    /// The document was renamed while open: its place follows it, the old
    /// name keeps nothing (one key per file), and a place another file had
    /// under the new name is replaced.
    func testARenameMovesThePlaceToTheNewKey() {
        var places = ReadingPlaces()
        places.remember(entry("/old.md", line: 4))
        places.remember(entry("/other.md", line: 2))
        places.remember(entry("/new.md", line: 9))
        XCTAssertTrue(places.move(from: "/old.md", to: "/new.md"))
        XCTAssertNil(places.entry(forPath: "/old.md"))
        XCTAssertEqual(places.entry(forPath: "/new.md")?.line, 4)
        XCTAssertEqual(places.order, ["/new.md", "/other.md"])
        XCTAssertFalse(places.move(from: "/missing.md", to: "/x.md"))
        XCTAssertFalse(places.move(from: "/new.md", to: "/new.md"))
    }

    func testTheStoredFormRoundTripsEveryFieldInOrder() {
        let entries = (0..<5).map { entry("/doc\($0).md", line: $0 + 1, fraction: Double($0) / 7) }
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
        let key = self.key(odd)
        var places = ReadingPlaces()
        places.remember(entry(key))
        let back = ReadingPlaces.decoded(from: places.encoded())
        XCTAssertEqual(back.entry(forPath: self.key(odd)), entry(key))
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
            Data("[{\"path\": \"/a.md\", \"line\": \"one\", \"fingerprint\": 1, \"fraction\": 0.5, \"row\": 1}]".utf8),
            Data([0xFF, 0xFE, 0x00, 0x7B]),
        ]
        for data in bad {
            XCTAssertEqual(ReadingPlaces.decoded(from: data).count, 0)
        }
        // And the store over such defaults: it opens, finds nothing, and the
        // next save replaces the garbage.
        suite.defaults.set(Data("garbage".utf8), forKey: ReadingPlacesStore.defaultsKey)
        let places = store()
        XCTAssertNil(places.entry(for: url("a"), key: key(url("a"))))
        let blocks = parse(paragraphs(5).joined(separator: "\n\n"))
        places.save(place(2, in: blocks), for: url("a"), key: key(url("a")))
        XCTAssertEqual(ReadingPlaces.decoded(from: suite.defaults.data(forKey: ReadingPlacesStore.defaultsKey)).count, 1)
    }

    /// A foreign or corrupt entry is DROPPED at decode, never repaired, and
    /// the good ones beside it are kept (review C3): a row or a line of
    /// `Int.max` / `Int.min` / below 0, a fraction that is not a finite
    /// number from -1 to 1, a wrong type, an empty, relative or 1 MB path,
    /// a missing fingerprint, an element that is not an object. Before, a
    /// stored `Int.max` row decoded and the ±50 window overflowed: the app
    /// trapped on every opening of that document until a clear.
    func testAForeignOrCorruptEntryIsDroppedAndNothingTraps() throws {
        func element(path: String = "/a.md", line: String = "4", fingerprint: String? = "7",
                     fraction: String = "0.5") -> String {
            var fields = ["\"path\": \"\(path)\"", "\"line\": \(line)", "\"fraction\": \(fraction)"]
            if let fingerprint { fields.append("\"fingerprint\": \(fingerprint)") }
            return "{" + fields.joined(separator: ", ") + "}"
        }
        let longPath = "/" + String(repeating: "a", count: 1_048_576)
        let bad = [
            element(path: "/bad1.md", line: "\(Int.min)"), element(path: "/bad2.md", line: "1.5"),
            element(path: "/bad3.md", line: "-1"), element(path: "/bad4.md", line: "\(Int.max)"),
            element(path: "/bad5.md", line: "-3"), element(path: "/bad6.md", line: "\(ReadingPlaces.maxLine + 1)"),
            element(path: "/bad7.md", fraction: "\"NaN\""), element(path: "/bad8.md", fraction: "\"infinity\""),
            element(path: "/bad9.md", fraction: "1.5"), element(path: "/bad10.md", fraction: "-1.01"),
            element(path: "/bad11.md", line: "\"four\""), element(path: "/bad12.md", fingerprint: nil),
            element(path: "/bad13.md", fingerprint: "\"seven\""), element(path: "/bad14.md", fingerprint: "1e30"),
            element(path: ""), element(path: "relative.md"), element(path: longPath),
            "42", "null", "\"text\"", "[]",
        ]
        let good = element(path: "/good.md")
        let json = "[" + ([good] + bad + [element(path: "/good2.md", line: "\(ReadingPlaces.maxLine)")]).joined(separator: ", ") + "]"
        let places = ReadingPlaces.decoded(from: Data(json.utf8))
        XCTAssertEqual(places.entries.map(\.path), ["/good.md", "/good2.md"])

        // A number no Double holds: the whole text is not JSON we can read —
        // an empty store, no trap.
        let huge = ReadingPlaces.decoded(from: Data(("[" + element(fraction: "1e400") + "]").utf8))
        XCTAssertTrue(huge.entries.allSatisfy { $0.fraction.isFinite && abs($0.fraction) <= 1 })

        // Through the store, from the defaults: the corrupt entry is not
        // there; its document opens at the top.
        suite.defaults.set(Data(("[" + element(path: "/bad1.md", line: "\(Int.max)") + "]").utf8),
                           forKey: ReadingPlacesStore.defaultsKey)
        XCTAssertNil(store().entry(for: URL(fileURLWithPath: "/bad1.md"), key: "/bad1.md"))

        // The resolver itself never traps on a hint at either end of Int.
        let blocks = parse(paragraphs(60).joined(separator: "\n\n"))
        for hint in [Int.max, Int.min, Int.max - 10, Int.min + 10] {
            for content in [true, false] {
                var work = 0
                let found = AnchorResolver.resolve(rowHint: hint, sourceLine: 10, in: blocks, sameRows: false,
                                                   work: &work, matches: { _ in content })
                XCTAssertNotNil(found)
            }
        }

        // An entry that could not be read back is never stored either.
        var fresh = ReadingPlaces()
        XCTAssertFalse(fresh.remember(.init(path: "/x.md", line: -1, fingerprint: 1, fraction: 0.5)))
        XCTAssertFalse(fresh.remember(.init(path: "/x.md", line: 1, fingerprint: 1, fraction: .nan)))
        XCTAssertEqual(fresh.count, 0)
        // A place past the last row's bottom is stored as the block's end.
        let saved = ReadingPlaces.saving(NavigationPlace(block: blocks[59], row: 59, offset: 300, blockHeight: 20),
                                         path: "/x.md")
        guard case .remember(let entry) = saved else { return XCTFail("a place below the last block is a place") }
        XCTAssertEqual(entry.fraction, 1)
    }

    /// Stored data that holds a path twice keeps its first (most recent)
    /// entry, and never more than the cap.
    func testStoredDuplicatesAndOverflowAreTrimmed() {
        let entries = [entry("/a.md", line: 1), entry("/b.md", line: 2), entry("/a.md", line: 9)]
            + (0..<(ReadingPlaces.capacity + 20)).map { entry("/n\($0).md") }
        let places = ReadingPlaces.decoded(from: try? JSONEncoder().encode(entries))
        XCTAssertEqual(places.count, ReadingPlaces.capacity)
        XCTAssertEqual(places.entry(forPath: "/a.md")?.line, 1)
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
            places.save(place(7, in: blocks), for: url("a"), key: key(url("a")))
        }
        places.save(place(3, in: blocks), for: url("b"), key: key(url("b")))
        #if DEBUG
        XCTAssertEqual(places.writes, 2)
        #endif
        // a again, unchanged: b stays the most recent.
        places.save(place(7, in: blocks), for: url("a"), key: key(url("a")))
        XCTAssertEqual(places.entries.map(\.path), [url("b").path, url("a").path])
        // a moved on: written, and in front.
        places.save(place(8, in: blocks), for: url("a"), key: key(url("a")))
        XCTAssertEqual(places.entries.map(\.path), [url("a").path, url("b").path])
        #if DEBUG
        XCTAssertEqual(places.writes, 3)
        #endif
    }

    /// The very top (the first block, within a point of its top) is where
    /// a document opens anyway: nothing is stored, and a stored place goes.
    func testTheVeryTopStoresNothingAndForgetsTheEntry() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        XCTAssertEqual(ReadingPlaces.saving(place(0, in: blocks, offset: 0), path: "/a.md"), .forget)
        XCTAssertEqual(ReadingPlaces.saving(place(0, in: blocks, offset: 0.5), path: "/a.md"), .forget)
        XCTAssertEqual(ReadingPlaces.saving(place(0, in: blocks, offset: -14), path: "/a.md"), .forget,
                       "the air above the first block")
        guard case .remember = ReadingPlaces.saving(place(0, in: blocks, offset: 30), path: "/a.md") else {
            return XCTFail("inside the first block is a place")
        }
        guard case .remember = ReadingPlaces.saving(place(1, in: blocks, offset: 0), path: "/a.md") else {
            return XCTFail("the second block is a place")
        }

        let places = store()
        places.save(place(0, in: blocks, offset: 0), for: url("a"), key: key(url("a")))
        XCTAssertNil(suite.defaults.object(forKey: ReadingPlacesStore.defaultsKey), "nothing written for the top")
        places.save(place(5, in: blocks), for: url("a"), key: key(url("a")))
        XCTAssertNotNil(places.entry(for: url("a"), key: key(url("a"))))
        places.save(place(0, in: blocks, offset: 0), for: url("a"), key: key(url("a")))
        XCTAssertNil(places.entry(for: url("a"), key: key(url("a"))))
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
        places.save(place(4, in: blocks), for: url("a"), key: key(url("a")))
        places.save(place(6, in: blocks, height: 0), for: url("a"), key: key(url("a")))
        XCTAssertEqual(places.entry(for: url("a"), key: key(url("a")))?.line, blocks[4].sourceLine)
    }

    func testForgettingOneDocumentOrAll() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        let places = store()
        for name in ["a", "b", "c"] { places.save(place(4, in: blocks), for: url(name), key: key(url(name))) }
        places.forget(fileKeys: [key(url("b"))])
        XCTAssertEqual(places.entries.map(\.path), [url("c").path, url("a").path])
        places.forgetAll()
        XCTAssertEqual(places.entries, [])
        XCTAssertNil(suite.defaults.object(forKey: ReadingPlacesStore.defaultsKey))
        #if DEBUG
        // A clear always reaches the disk (the key may hold another copy's
        // places); a row's remove with nothing to forget writes nothing.
        let writes = places.writes
        places.forgetAll()
        XCTAssertEqual(places.writes, writes + 1)
        places.forget(fileKeys: [key(url("a"))])
        XCTAssertEqual(places.writes, writes + 1, "nothing to forget writes nothing")
        #endif
    }

    /// The places live in the defaults: a later launch (a new store over the
    /// same defaults) reads them.
    func testThePlacesSurviveARelaunch() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        store().save(place(6, in: blocks, offset: 80), for: url("a"), key: key(url("a")))
        let relaunched = store()
        XCTAssertEqual(relaunched.entry(for: url("a"), key: key(url("a")))?.line, blocks[6].sourceLine)
        XCTAssertEqual(relaunched.entry(for: url("a"), key: key(url("a")))?.fraction, 0.5)
    }

    // MARK: - Windows open when the places are forgotten (review C4)

    /// After a clear, a window open at that moment stores nothing at ANY
    /// save point in ANY order (the flag is set by the clear itself, read at
    /// every save point); a window opened after the clear, for the same
    /// file too, stores normally. A row's remove refuses only that file's
    /// windows; "opened again" releases them.
    func testAWindowOpenAtAClearStoresNothingAtEverySavePointInEveryOrder() {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        let points = ReadingPlacesStore.SavePoint.allCases
        func permutations(_ items: [ReadingPlacesStore.SavePoint]) -> [[ReadingPlacesStore.SavePoint]] {
            guard items.count > 1 else { return [items] }
            return items.indices.flatMap { index -> [[ReadingPlacesStore.SavePoint]] in
                var rest = items
                let first = rest.remove(at: index)
                return permutations(rest).map { [first] + $0 }
            }
        }
        let orders = permutations(points)
        XCTAssertEqual(orders.count, 120)
        for order in orders {
            let places = store()
            places.forgetAll()
            let window = UUID()
            places.windowOpened(window)
            places.window(window, hasKey: key(url("a")))
            places.readerLeaves(window, url: url("a"), place: place(3, in: blocks), at: .windowResignsKey)
            XCTAssertEqual(places.entries.count, 1)
            places.forgetAll()
            for (index, point) in order.enumerated() {
                places.readerLeaves(window, url: url("a"), place: place(index + 4, in: blocks), at: point)
            }
            XCTAssertEqual(places.entries, [], "\(order)")
            // Opened after the clear: stores normally.
            let later = UUID()
            places.windowOpened(later)
            places.window(later, hasKey: key(url("a")))
            places.readerLeaves(later, url: url("a"), place: place(9, in: blocks), at: order[0])
            XCTAssertEqual(places.entries.map(\.line), [blocks[9].sourceLine], "\(order)")
            places.forgetAll()
        }

        // A clear before the window's key is known refuses it too.
        let places = store()
        let early = UUID()
        places.windowOpened(early)
        places.forgetAll()
        places.window(early, hasKey: key(url("a")))
        places.readerLeaves(early, url: url("a"), place: place(3, in: blocks), at: .appHides)
        XCTAssertEqual(places.entries, [])

        // A row's remove: only that file's windows; opened again: released.
        let a = UUID(), b = UUID()
        for (window, name) in [(a, "a"), (b, "b")] {
            places.windowOpened(window)
            places.window(window, hasKey: key(url(name)))
        }
        places.forget(fileKeys: [key(url("a"))])
        places.readerLeaves(a, url: url("a"), place: place(3, in: blocks), at: .appHides)
        places.readerLeaves(b, url: url("b"), place: place(3, in: blocks), at: .appHides)
        XCTAssertEqual(places.entries.map(\.path), [key(url("b"))])
        places.release(fileKeys: [key(url("a"))])
        places.readerLeaves(a, url: url("a"), place: place(4, in: blocks), at: .appHides)
        XCTAssertEqual(places.entries.map(\.path), [key(url("a")), key(url("b"))])
        // A closed window is gone: nothing more from it.
        places.readerLeaves(a, url: url("a"), place: place(5, in: blocks), at: .windowCloses)
        places.readerLeaves(a, url: url("a"), place: place(6, in: blocks), at: .appHides)
        XCTAssertEqual(places.entry(for: url("a"), key: key(url("a")))?.line, blocks[5].sourceLine)
    }

    // MARK: - One open, its events in any order (review round 3 E2)

    private let alias = "/ReadingPlacesTests/link/x.md"
    private let real = "/ReadingPlacesTests/real/x.md"

    /// `other.md#title` where `#title` is the FIRST block: the fragment lands
    /// at the very top, so "the reader moved" cannot tell; the canonical key
    /// then comes late and names a remembered place. The fragment spoke for
    /// this open (sticky): no place applies, however late the key, before or
    /// after the content was shown. Before, `overruled` reached only a place
    /// pending at that moment, and the late key set a new one.
    func testAFragmentToTheFirstBlockIsNeverOverriddenByALateKey() {
        let remembered = entry(real, line: 40)
        for keyBeforeContent in [true, false] {
            var session = ReopenSession()
            session.opened(fastKey: alias, entry: nil)
            session.navigated()
            if keyBeforeContent { session.keyResolved(real) { _ in remembered } }
            XCTAssertNil(session.contentShown(isEditing: false, readerMoved: { false }))
            if !keyBeforeContent { session.keyResolved(real) { _ in remembered } }
            XCTAssertNil(session.pending)
            XCTAssertNil(session.contentShown(isEditing: false, readerMoved: { false }))
        }
        // The place found at once under the file's own spelling yields too.
        var fast = ReopenSession()
        fast.opened(fastKey: real, entry: remembered)
        fast.navigated()
        fast.keyResolved(real) { _ in remembered }
        XCTAssertNil(fast.contentShown(isEditing: false, readerMoved: { false }))
    }

    /// The alias case: the place is found only under the canonical key. It
    /// is put back when that key comes BEFORE the reader is shown content;
    /// after it, it is dropped for this open (the entry stays stored).
    func testALateKeyAppliesOnlyBeforeTheReaderIsShownContent() {
        let remembered = entry(real, line: 40)
        var before = ReopenSession()
        before.opened(fastKey: alias, entry: nil)
        before.keyResolved(real) { $0 == self.real ? remembered : nil }
        XCTAssertEqual(before.contentShown(isEditing: false, readerMoved: { false }), remembered)

        var after = ReopenSession()
        after.opened(fastKey: alias, entry: nil)
        XCTAssertNil(after.contentShown(isEditing: false, readerMoved: { false }))
        var asked = 0
        after.keyResolved(real) { _ in asked += 1; return remembered }
        XCTAssertNil(after.pending)
        XCTAssertEqual(asked, 0, "not even looked up")
        XCTAssertNil(after.contentShown(isEditing: false, readerMoved: { false }))
    }

    /// The common case does not depend on the resolution at all: the place
    /// found at once under the file's own spelling is put back when the
    /// content is shown, while the key is still being resolved (a share that
    /// hangs). Only saving waits for the confirmed key; the confirmation
    /// re-applies nothing, and a rename hands the confirmed key over.
    func testADocumentNeverWaitsForItsKey() {
        let remembered = entry(real, line: 40)
        var session = ReopenSession()
        session.opened(fastKey: real, entry: remembered)
        XCTAssertFalse(session.maySave)
        XCTAssertEqual(session.contentShown(isEditing: false, readerMoved: { false }), remembered)
        XCTAssertFalse(session.maySave, "no key yet: nothing saved under a spelling that may be an alias")
        session.keyResolved(real) { _ in XCTFail("the same key is not looked up again"); return nil }
        XCTAssertTrue(session.maySave)
        XCTAssertNil(session.contentShown(isEditing: false, readerMoved: { false }))
        XCTAssertEqual(session.awaitKey(), real)
        XCTAssertFalse(session.maySave)
        session.keyResolved("/ReadingPlacesTests/real/y.md") { _ in remembered }
        XCTAssertNil(session.pending, "a rename after the content was shown applies nothing")
        XCTAssertTrue(session.maySave)
        // Editing when the content is shown, or a reader who moved: dropped.
        var editing = ReopenSession()
        editing.opened(fastKey: real, entry: remembered)
        XCTAssertNil(editing.contentShown(isEditing: true, readerMoved: { false }))
        var moved = ReopenSession()
        moved.opened(fastKey: real, entry: remembered)
        XCTAssertNil(moved.contentShown(isEditing: false, readerMoved: { true }))
    }

    /// The fast key IS the canonical key in the list's spelling for a path
    /// with no symlink in it, in its own letter case (checked on files made
    /// here: a plain one — the temporary folder is `/var/…`, whose
    /// canonical path is `/private/var/…` —, a name in precomposed Unicode);
    /// only an alias differs (a symlinked folder), which the resolution
    /// then names. And the key is resolved on its own queue, never behind
    /// the recent list's.
    func testTheFastKeyIsTheCanonicalKeyForAPathWithoutASymlink() throws {
        let fm = FileManager.default
        let folder = suite.directory.appendingPathComponent("files", isDirectory: true)
        let realFolder = folder.appendingPathComponent("real", isDirectory: true)
        try fm.createDirectory(at: realFolder, withIntermediateDirectories: true)
        let plain = realFolder.appendingPathComponent("notes.md")
        let composed = realFolder.appendingPathComponent("za\u{017C}\u{00F3}\u{0142}\u{0107}.md")
        for file in [plain, composed] { XCTAssertTrue(fm.createFile(atPath: file.path, contents: Data("x".utf8))) }
        let link = folder.appendingPathComponent("link", isDirectory: true)
        try fm.createSymbolicLink(at: link, withDestinationURL: realFolder)
        func canonical(_ url: URL) throws -> String {
            try XCTUnwrap(url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath)
        }
        for file in [plain, composed] {
            XCTAssertEqual(ReadingPlaces.key(for: file, canonicalPath: nil),
                           ReadingPlaces.key(for: file, canonicalPath: try canonical(file)), file.lastPathComponent)
        }
        let throughLink = link.appendingPathComponent("notes.md")
        XCTAssertNotEqual(ReadingPlaces.key(for: throughLink, canonicalPath: nil),
                          ReadingPlaces.key(for: throughLink, canonicalPath: try canonical(throughLink)))
        XCTAssertEqual(ReadingPlaces.key(for: throughLink, canonicalPath: try canonical(throughLink)),
                       ReadingPlaces.key(for: plain, canonicalPath: nil))

        XCTAssertFalse(ReadingPlacesStore.resolutionQueue === RecentDocumentsStore.resolutionQueue)
        XCTAssertNotEqual(ReadingPlacesStore.resolutionQueue.label, RecentDocumentsStore.resolutionQueue.label)
    }

    // MARK: - Finding the place again (D9.2)

    /// The stored row is never taken on trust (review C1): the fingerprint
    /// is checked there first. A file that looks unchanged (another version
    /// of the app parsing it differently; a same-size rewrite within a
    /// coarse timestamp) and now has two paragraphs above the place: the
    /// block is found two rows down, not the row it was on.
    func testTheStoredRowIsCheckedByItsFingerprintEveryTime() throws {
        let before = parse(paragraphs(30).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(4, in: before, offset: 40, height: 160), path: "/a.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: before, work: &work), .init(row: 4, match: .hint))
        XCTAssertEqual(work, 1, "one fingerprint compared where it is")
        let shifted = parse((["Inserted one.", "Inserted two."] + paragraphs(30)).joined(separator: "\n\n"))
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: shifted, work: &work), .init(row: 6, match: .signature))
    }

    /// The file changed and three paragraphs were added
    /// above: the block is found by its fingerprint, three rows down.
    func testAChangedFileFindsTheBlockByItsFingerprint() throws {
        let before = parse(paragraphs(30).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(12, in: before), path: "/a.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        let after = parse((["New A.", "New B.", "New C."] + paragraphs(30)).joined(separator: "\n\n"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: after, work: &work),
                       .init(row: 15, match: .signature))
    }

    /// A reopen applies a place only where the reader's block is found by
    /// its fingerprint (review round 4 G2): a file that is no longer that
    /// document — a report or a note regenerated at the same path — opens
    /// at the TOP, never at the old line in text the reader has never seen.
    /// The fingerprint is the block's first 80 characters, so an edit at
    /// the END of the reader's paragraph keeps the place, one at its START
    /// does not; text inserted above keeps it. (Back / Forward inside a
    /// session keep the line fallback: there the text is the reader's own,
    /// reloaded.)
    func testAReopenAppliesOnlyWhereTheReadersBlockIsFound() throws {
        let long = "The reader's paragraph is long enough that its first eighty characters are only a part of it, and it goes on."
        let document = (paragraphs(12) + [long] + paragraphs(17, from: 13))
        let before = parse(document.joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(12, in: before), path: "/a.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        var work = 0

        // Replaced by unrelated text (400 paragraphs): the top.
        let replaced = parse((0..<400).map { "Unrelated \($0) of a new report." }.joined(separator: "\n\n"))
        XCTAssertNil(ReadingPlaces.resolve(stored, in: replaced, work: &work))
        // The reader's paragraph edited at its END: the same place.
        var endEdited = document
        endEdited[12] = long + " Added at the end, past the fingerprint."
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: parse(endEdited.joined(separator: "\n\n")), work: &work),
                       .init(row: 12, match: .hint))
        // Edited at its START: not that block any more, the top.
        var startEdited = document
        startEdited[12] = "Changed: " + long
        XCTAssertNil(ReadingPlaces.resolve(stored, in: parse(startEdited.joined(separator: "\n\n")), work: &work))
        // Text inserted above: the same block, further down.
        let inserted = parse((["New first paragraph.", "New second paragraph."] + document).joined(separator: "\n\n"))
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: inserted, work: &work), .init(row: 14, match: .signature))
        // The document now ends before the place: the top.
        XCTAssertNil(ReadingPlaces.resolve(stored, in: parse(paragraphs(5).joined(separator: "\n\n")), work: &work))

        // Back / Forward keep the line fallback (a reload of the reader's
        // own text): the same edit lands on the block at the line.
        var history = NavigationHistory()
        history.record(from: NavigationPlace(block: before[12], row: 12, offset: 0),
                       to: NavigationPlace(block: before[20], row: 20))
        XCTAssertEqual(history.go(.back, in: parse(startEdited.joined(separator: "\n\n")))?.row, 12)
    }

    /// The row a stored LINE names now drifts by the lines inserted above,
    /// not by the blocks (review round 3 E1; the reviewer's probe): a
    /// 120-line code block added at the top of 200 one-line paragraphs moves
    /// the reader's paragraph ONE row (row 100 → 101) but the row at its old
    /// line sixty. The fingerprint is looked for outward from that row over
    /// the whole document, so the paragraph is found where it is.
    func testAPlaceIsFoundHoweverFarTheRowItsLineNamesHasDrifted() throws {
        let before = parse(paragraphs(200).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(100, in: before), path: "/a.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        let code = "```\n" + (0..<120).map { "code line \($0)" }.joined(separator: "\n") + "\n```"
        let after = parse(([code] + paragraphs(200)).joined(separator: "\n\n"))
        let lineRow = try XCTUnwrap(after.firstIndex { $0.sourceLine >= stored.line })
        XCTAssertGreaterThan(101 - lineRow, 50, "the row at the old line drifted by the lines, not the blocks")
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: after, work: &work), .init(row: 101, match: .signature))
        XCTAssertLessThanOrEqual(work, 2 * (101 - lineRow) + 1)
    }

    /// Zoom, theme and width change a block's height, not where in it the
    /// reader was: the stored fraction of the height now.
    func testTheOffsetIsTheStoredShareOfTheBlockNow() throws {
        let blocks = parse(paragraphs(10).joined(separator: "\n\n"))
        var places = ReadingPlaces()
        places.save(place(4, in: blocks, offset: 60, height: 240), path: "/a.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 240, gapAbove: 14), 60)
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 360, gapAbove: 21), 90, "zoomed in")
        XCTAssertEqual(ReadingPlaces.offset(of: stored, inBlockOfHeight: 120, gapAbove: 14), 30, "a wider window")
    }

    /// A reopen hands the list a place inside its block as a SHARE, which
    /// the list keeps until the block's real height is known (review C6: a
    /// place 3/4 down a picture that is a 100 pt placeholder at launch); a
    /// place above the block as points of the space above it now.
    func testAReopenHandsTheListAShareOfTheBlock() {
        let inside = ReadingPlaces.Entry(path: "/a.md", line: 8, fingerprint: 1, fraction: 0.75)
        XCTAssertEqual(ReadingPlaces.target(of: inside, gapAbove: 14), .share(0.75))
        XCTAssertEqual(ReadingPlaces.offset(of: inside, inBlockOfHeight: 100, gapAbove: 14), 75)
        let above = ReadingPlaces.Entry(path: "/a.md", line: 8, fingerprint: 1, fraction: -0.5)
        XCTAssertEqual(ReadingPlaces.target(of: above, gapAbove: 14), .offset(-7))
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
                    path: "/a.md")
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
        let beyond = ReadingPlaces.Entry(path: "/a.md", line: stored.line, fingerprint: stored.fingerprint, fraction: -5)
        XCTAssertEqual(ReadingPlaces.offset(of: beyond, inBlockOfHeight: 80, gapAbove: 24.5), -24.5)
        // The space above not known when the place was read: nothing to say,
        // the stored place stands.
        XCTAssertEqual(ReadingPlaces.saving(NavigationPlace(block: blocks[4], row: 4, offset: -20, blockHeight: 20),
                                            path: "/a.md"), .keep)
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

    /// Help ▸ Acknowledgements as the app opens it: inside the RUNNING
    /// bundle (`BundledDocuments.contains`: the test runner's bundle here,
    /// the app's in the app; the file need not exist).
    private var acknowledgements: URL {
        Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/Acknowledgements.md", isDirectory: false)
    }

    /// A document inside the app (Help ▸ Acknowledgements) is never
    /// remembered: the hook is THE gate the recent list asks,
    /// `BundledDocuments.contains` (its spellings — `..`, symlinks,
    /// firmlinks, letter case — are pinned in `AcknowledgementsTests`).
    func testADocumentInsideTheAppIsNeverRemembered() {
        let bundle = Bundle.main.bundleURL.path
        XCTAssertFalse(ReadingPlaces.isRemembered(acknowledgements))
        XCTAssertFalse(ReadingPlaces.isRemembered(URL(fileURLWithPath: bundle + "//Contents/./Resources/x.md")),
                       "another spelling of a file inside")
        XCTAssertTrue(ReadingPlaces.isRemembered(URL(fileURLWithPath: bundle + "2/notes.md")),
                      "a sibling whose name only starts the same")
        XCTAssertTrue(ReadingPlaces.isRemembered(url("notes")))
        XCTAssertFalse(ReadingPlaces.isRemembered(URL(string: "https://example.com/notes.md")!))
    }

    /// Help ▸ Acknowledgements opened, scrolled (the reader leaves it at
    /// every save point, each time further down) and closed, through the
    /// store as the app makes it (its default hook): the store holds no
    /// entry for it, and the places of two other documents read through the
    /// same store before it stay untouched — the same entries in the same
    /// order, the defaults as they wrote them, nothing written since, the
    /// same after a relaunch. Negative controls (each checked by breaking
    /// the code on purpose): `isRemembered` without its
    /// `BundledDocuments.contains` term, or `save` without its hook → an
    /// entry for it, first in the order.
    func testAcknowledgementsOpenedScrolledAndClosedStoresNoPlace() {
        let places = ReadingPlacesStore(defaults: suite.defaults)
        let blocks = parse(paragraphs(40).joined(separator: "\n\n"))
        func read(_ url: URL, leavingAt rows: [Int]) {
            let window = UUID()
            places.windowOpened(window)
            _ = places.entry(for: url, key: key(url))
            places.window(window, hasKey: key(url))
            let points = ReadingPlacesStore.SavePoint.allCases.filter { $0 != .windowCloses }
            for (point, row) in zip(points, rows) {
                places.readerLeaves(window, url: url, place: place(row, in: blocks), at: point)
            }
            places.readerLeaves(window, url: url, place: place(rows[rows.count - 1], in: blocks), at: .windowCloses)
        }
        read(url("a"), leavingAt: [5])
        read(url("b"), leavingAt: [3, 9])
        let before = places.entries
        XCTAssertEqual(before.map(\.path), [key(url("b")), key(url("a"))], "the others are remembered through the same hook")
        XCTAssertEqual(before.map(\.line), [blocks[9].sourceLine, blocks[5].sourceLine])
        let written = suite.defaults.data(forKey: ReadingPlacesStore.defaultsKey)
        XCTAssertNotNil(written)
        #if DEBUG
        let writes = places.writes
        #endif

        read(acknowledgements, leavingAt: [4, 12, 20, 31])

        XCTAssertNil(places.entry(for: acknowledgements, key: key(acknowledgements)))
        XCTAssertFalse(places.entries.contains { $0.path == key(acknowledgements) }, "no entry for it")
        XCTAssertEqual(places.entries, before, "the other documents' places are untouched")
        XCTAssertEqual(suite.defaults.data(forKey: ReadingPlacesStore.defaultsKey), written)
        #if DEBUG
        XCTAssertEqual(places.writes, writes, "nothing written for it")
        #endif
        XCTAssertEqual(ReadingPlacesStore(defaults: suite.defaults).entries, before, "relaunched: the same")
    }

    /// Never looked up: even with a place stored under its key (a build
    /// without the gate, a hand-edited preference), opening it finds none,
    /// while the other documents' places are found as always. Negative
    /// control: `entry(for:key:)` without its hook → the stored place.
    func testAcknowledgementsIsNeverLookedUp() {
        let stored = ReadingPlaces(entries: [entry(key(acknowledgements), line: 8), entry(key(url("a")), line: 4)])
        suite.defaults.set(stored.encoded(), forKey: ReadingPlacesStore.defaultsKey)
        let places = ReadingPlacesStore(defaults: suite.defaults)
        XCTAssertNil(places.entry(for: acknowledgements, key: key(acknowledgements)))
        XCTAssertEqual(places.entry(for: url("a"), key: key(url("a")))?.line, 4)
    }

    // MARK: - The cost of an opening

    /// Opening a document costs what the review asked for, counted in
    /// fingerprints compared (never the clock): the defaults are decoded
    /// once per process and each opening is one dictionary read; an
    /// unchanged document costs ONE hash; a block now 6 000 rows from the
    /// row its line names costs at most 2 × 6 000 + 1; no match anywhere
    /// costs each block once.
    func testTheHashesAnOpeningCosts() throws {
        let small = parse(paragraphs(10).joined(separator: "\n\n"))
        let places = store()
        for index in 0..<ReadingPlaces.capacity {
            places.save(place(index % 9 + 1, in: small), for: url("doc\(index)"), key: key(url("doc\(index)")))
        }
        let relaunched = store()
        for _ in 0..<1_000 { _ = relaunched.entry(for: url("doc5"), key: key(url("doc5"))) }
        #if DEBUG
        XCTAssertEqual(relaunched.decodes, 1)
        XCTAssertEqual(relaunched.writes, 0, "looking up writes nothing")
        #endif

        let blocks = parse(paragraphs(10_000).joined(separator: "\n\n"))
        XCTAssertEqual(blocks.count, 10_000)
        var table = ReadingPlaces()
        table.save(place(3_000, in: blocks), path: "/a.md")
        let stored = try XCTUnwrap(table.entry(forPath: "/a.md"))

        var unchanged = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: blocks, work: &unchanged), .init(row: 3_000, match: .hint))
        XCTAssertEqual(unchanged, 1)

        // The block with that fingerprint now 6 000 rows from the line's row.
        let far = ReadingPlaces.Entry(path: "/a.md", line: stored.line,
                                      fingerprint: ReadingPlaces.fingerprint(of: blocks[9_000]), fraction: 0.5)
        var farWork = 0
        XCTAssertEqual(ReadingPlaces.resolve(far, in: blocks, work: &farWork), .init(row: 9_000, match: .signature))
        XCTAssertLessThanOrEqual(farWork, 2 * 6_000 + 1)
        XCTAssertGreaterThanOrEqual(farWork, 6_000, "it had to look that far")

        // Five rows away: at most 2 × 5 + 1, whatever the document's size.
        let near = ReadingPlaces.Entry(path: "/a.md", line: stored.line,
                                       fingerprint: ReadingPlaces.fingerprint(of: blocks[3_005]), fraction: 0.5)
        var nearWork = 0
        XCTAssertEqual(ReadingPlaces.resolve(near, in: blocks, work: &nearWork), .init(row: 3_005, match: .signature))
        XCTAssertLessThanOrEqual(nearWork, 2 * 5 + 1)

        let none = ReadingPlaces.Entry(path: "/a.md", line: stored.line, fingerprint: 42, fraction: 0.5)
        var noneWork = 0
        XCTAssertNil(ReadingPlaces.resolve(none, in: blocks, work: &noneWork), "found nowhere: the top")
        XCTAssertEqual(noneWork, 10_000, "each block once")
    }

    /// 10 000 identical lines (one-line paragraphs): every fingerprint is
    /// the same, so the line decides. Unchanged, the reader's own block (one
    /// hash). With identical lines added above, the block now standing at
    /// the stored line: the nearest equal fingerprint to the line's row is
    /// that row itself — the same text at the same line of the file, which
    /// is all that tells such blocks apart.
    func testTenThousandIdenticalLinesReopenOnTheirLine() throws {
        let same = Array(repeating: "The same line.", count: 10_000)
        let blocks = parse(same.joined(separator: "\n\n"))
        XCTAssertEqual(blocks.count, 10_000)
        var places = ReadingPlaces()
        places.save(place(7_321, in: blocks), path: "/a.md")
        let stored = try XCTUnwrap(places.entry(forPath: "/a.md"))
        var work = 0
        XCTAssertEqual(ReadingPlaces.resolve(stored, in: blocks, work: &work), .init(row: 7_321, match: .hint))
        XCTAssertEqual(work, 1)
        let more = parse((Array(repeating: "The same line.", count: 3) + same).joined(separator: "\n\n"))
        let found = try XCTUnwrap(ReadingPlaces.resolve(stored, in: more, work: &work))
        XCTAssertEqual(more[found.row].sourceLine, stored.line)
    }
}
