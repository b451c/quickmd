import Foundation
import CoreGraphics

// MARK: - A document reopens where the reader stopped (v1.17 T2c)
//
// When a document is opened, it is shown at the place the reader left it.
// What is kept for that is exactly what the privacy policy says, and
// nothing else (owner's sentence, PRIVACY.md "File Access"): for each of the
// 200 documents read most recently — kept by ORDER, most recent first, with
// no date of reading — the file's path and the position in it: a line
// number, how far into that paragraph (the share of the block, `fraction`)
// and a short fingerprint of the text at that line (FNV-1a 64 of the
// block's `anchorSignature`, never the text itself). Exactly those four
// fields, one defaults key, JSON. The sentence is the contract: a field
// more needs the owner's new sentence first. Not the block's row (review
// C5: it follows from the line), not the file's size or modification date
// (review C1: the fingerprint is checked at every opening, so they would
// decide nothing).
//
// The place is the one Go ▸ Back uses (`NavigationPlace`), read from the list
// on demand at the moments a reader leaves a document (the window resigns
// key, the app resigns active or hides, the window closes, the app
// terminates) — never per scroll, never on a timer — and written only when
// it changed. It is found again by the one resolver (`AnchorResolver`) and
// put back by an ordinary scroll request.
//
// "Clear Menu" / "Clear list" forget every place and the sidebar's per-row
// remove forgets that document's (`RecentDocumentsStore`, O2).
//
// Compiled into the app and the test target (no view code).

/// The remembered places, a pure value: what is stored, in what order, and
/// the rules for saving and finding a place again. `ReadingPlacesStore`
/// keeps it in the defaults; the view only wires the two.
struct ReadingPlaces: Equatable {

    /// One document's place — the fields the privacy sentence names, and
    /// no other.
    struct Entry: Codable, Equatable {
        /// The file's key (`key(for:canonicalPath:)`): its canonical path in
        /// the recent list's spelling — one key per FILE, the lookup key.
        let path: String
        /// The 0-based line the block starts on (`MarkdownBlock.sourceLine`).
        let line: Int
        /// FNV-1a 64 of the block's `anchorSignature`, as a signed bit
        /// pattern (exact in JSON): a fingerprint, never the text.
        let fingerprint: Int64
        /// Where the reader was, as a share: of the block's height inside it
        /// (0 to 1), of the space above it above the block (-1 to 0).
        let fraction: Double
    }

    /// What a save does with a document's entry.
    enum Saving: Equatable {
        case remember(Entry)
        /// The reader is at the very top: the document opens there anyway.
        case forget
        /// Nothing can be said (the block's height is not known): the
        /// stored place stands.
        case keep
    }

    /// Documents remembered at most; the least recently read goes first.
    static let capacity = 200
    /// The largest line a stored place may name: a Markdown file of
    /// more lines (at least 20 MB of bare newlines) is not a document
    /// anyone reads here; past it an entry is foreign or corrupt.
    static let maxLine = 10_000_000
    /// The longest stored key, in UTF-8 bytes (`PATH_MAX` is 1 024 on
    /// macOS; room for any canonical path, not for garbage).
    static let maxPathBytes = 4_096

    /// Paths, most recently read first.
    private(set) var order: [String] = []
    /// The entries by path: the lookup at an opening is one read.
    private var byPath: [String: Entry] = [:]

    var count: Int { order.count }
    /// The entries in their stored order.
    var entries: [Entry] { order.compactMap { byPath[$0] } }

    init(entries: [Entry] = []) {
        for entry in entries where Self.isValid(entry) && byPath[entry.path] == nil && order.count < Self.capacity {
            order.append(entry.path)
            byPath[entry.path] = entry
        }
    }

    // MARK: Keys and fingerprints

    /// THE key of a document (review C2: one key per FILE): its CANONICAL
    /// path — symlinks resolved, the volume's own letter case
    /// (`RecentDocumentsStore.resolveCanonicalPath`, the resolution the
    /// recent list's remove uses, asked once per opening and per rename,
    /// off the main thread) — in the recent list's spelling
    /// (`RecentDocumentsStore.fileKey(path:)`). A row removed in any
    /// spelling reaches the one entry: the list's remove forgets the keys
    /// it knows at once and the canonical one when it is resolved. `url`'s
    /// own spelling only when the canonical path cannot be read.
    static func key(for url: URL, canonicalPath: String?) -> String {
        RecentDocumentsStore.fileKey(path: canonicalPath ?? url.path)
    }

    /// The stored fingerprint of a block: FNV-1a 64 of its
    /// `anchorSignature` (`StableHash`, the same in every launch — never
    /// `hashValue`, which is seeded per process).
    static func fingerprint(of block: MarkdownBlock) -> Int64 {
        fingerprint(signature: block.anchorSignature)
    }

    static func fingerprint(signature: String) -> Int64 {
        Int64(bitPattern: StableHash.fnv1a64(signature))
    }

    /// Whether a document's place may be remembered at all: not a document
    /// inside the app itself (Help ▸ Acknowledgements opens one, spec T8:
    /// it never joins the recent list or the remembered places). THE hook:
    /// when `BundledDocuments.contains(_:)` (feat/acknowledgements) is
    /// merged, this asks it instead.
    static func isRemembered(_ url: URL) -> Bool {
        isRemembered(url, appBundle: Bundle.main.bundleURL)
    }

    static func isRemembered(_ url: URL, appBundle: URL) -> Bool {
        guard url.isFileURL else { return false }
        let bundle = appBundle.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        return !(path == bundle || path.hasPrefix(bundle + "/"))
    }

    // MARK: Saving

    /// The reader is at the very top of the document (its first block,
    /// within a point of its top): there is nothing to remember.
    static func isAtTheVeryTop(_ place: NavigationPlace) -> Bool {
        place.rowHint <= 0 && place.offset < 1
    }

    /// What saving `place` of the file at `path` does to its entry.
    static func saving(_ place: NavigationPlace, path: String) -> Saving {
        if isAtTheVeryTop(place) { return .forget }
        guard let fraction = place.fraction, fraction.isFinite else { return .keep }
        // Past the last row's bottom (the list's bottom inset) is its end.
        return .remember(Entry(path: path, line: place.sourceLine, fingerprint: fingerprint(signature: place.signature),
                               fraction: Double(min(max(fraction, -1), 1))))
    }

    /// Saves `place`; true when anything changed (and must be written). An
    /// unchanged place changes nothing — not even the order: a document only
    /// looked at again moves nothing and writes nothing.
    @discardableResult
    mutating func save(_ place: NavigationPlace, path: String) -> Bool {
        switch Self.saving(place, path: path) {
        case .remember(let entry): return remember(entry)
        case .forget: return forget(path: path)
        case .keep: return false
        }
    }

    /// `entry` as the most recently read; true when it changed anything.
    /// An entry that could not be read back (`isValid`) is never stored.
    @discardableResult
    mutating func remember(_ entry: Entry) -> Bool {
        guard Self.isValid(entry), byPath[entry.path] != entry else { return false }
        if byPath[entry.path] != nil { order.removeAll { $0 == entry.path } }
        order.insert(entry.path, at: 0)
        byPath[entry.path] = entry
        while order.count > Self.capacity {
            byPath[order.removeLast()] = nil
        }
        return true
    }

    // MARK: Forgetting

    @discardableResult
    mutating func forget(path: String) -> Bool {
        guard byPath.removeValue(forKey: path) != nil else { return false }
        order.removeAll { $0 == path }
        return true
    }

    /// The document's file was renamed or moved while it was open: its
    /// place follows it to the new key (one key per file: the old name's
    /// entry goes); a place another file had under the new name is
    /// replaced. True when anything changed.
    @discardableResult
    mutating func move(from old: String, to new: String) -> Bool {
        guard old != new, let entry = byPath[old] else { return false }
        forget(path: old)
        return remember(Entry(path: new, line: entry.line, fingerprint: entry.fingerprint,
                              fraction: entry.fraction))
    }

    /// Forgets every entry whose path `matches`; true when any went.
    @discardableResult
    mutating func forget(where matches: (String) -> Bool) -> Bool {
        let gone = order.filter(matches)
        for path in gone { byPath[path] = nil }
        order.removeAll { byPath[$0] == nil }
        return !gone.isEmpty
    }

    @discardableResult
    mutating func forgetAll() -> Bool {
        guard !order.isEmpty else { return false }
        order = []
        byPath = [:]
        return true
    }

    // MARK: Reopening

    /// What a window does with the place it found for its document.
    enum ReopenStep: Equatable {
        /// Put the reader there now.
        case apply
        /// Not yet: no height table for these blocks, or the window is not
        /// visible (a background tab restored at launch).
        case wait
        /// Never: the place is forgotten for this window.
        case drop
    }

    /// THE precedence at an opening (D9.2, D9.4), in this order:
    /// 1. `overruled` — a cross-document `#fragment` or a Source Edit
    ///    landing decided where the document shows: they win;
    /// 2. `isEditing` — Source Edit is active: the list is not what the
    ///    reader reads, and leaving it lands where the editor was;
    /// 3. not `isReady` (the first height table in a VISIBLE window) → wait;
    /// 4. `readerMoved` (asked last, only when the place would apply: one
    ///    capture of the list) — the reader is no longer at the top: a
    ///    remembered place never moves a reader who already moved.
    static func reopenStep(overruled: Bool, isEditing: Bool, isReady: Bool,
                           readerMoved: () -> Bool) -> ReopenStep {
        if overruled || isEditing { return .drop }
        guard isReady else { return .wait }
        return readerMoved() ? .drop : .apply
    }

    // MARK: Looking up and finding again

    /// The entry of the file at `path`: one dictionary read.
    func entry(forPath path: String) -> Entry? {
        byPath[path]
    }

    /// Where the stored place is in `blocks` (the file's parse now), D9.2
    /// as amended by review C1, C5 and E1: the row is the first block
    /// starting at or after the stored line (the last block when the
    /// document now ends before it); the fingerprint is ALWAYS checked —
    /// first there (one hash), then outward from it, nearest first, over the
    /// whole document (the row a LINE names drifts by the lines inserted
    /// above, not by the blocks, so no window of rows around it is safe:
    /// a 120-line code block added at the top moves the block 1 row and the
    /// line's row 60); found nowhere → nil, the document opens at the TOP
    /// (review round 4 G2: never the old line — a file regenerated at the
    /// same path is not the document the reader left; the entry goes at
    /// the next save as usual). The fingerprint is the block's first 80
    /// characters: an edit further into the reader's paragraph keeps the
    /// place, one at its start does not. Among equal fingerprints the one nearest
    /// to the line's row wins: the line is the only evidence left of which
    /// one the reader was on, and the nearest is the one that moved least
    /// (for an unchanged document, the block itself). Never the stored row on trust: an equal size and
    /// modification date do not mean equal rows (another version of the app
    /// parses differently; a same-size rewrite within a coarse timestamp,
    /// 1 s on HFS+ and SMB, 2 s on FAT). `work`: fingerprints compared (test
    /// seam).
    static func resolve(_ entry: Entry, in blocks: [MarkdownBlock], work: inout Int) -> AnchorResolver.Resolution? {
        guard !blocks.isEmpty else { return nil }
        let row = blocks.firstIndex { $0.sourceLine >= entry.line } ?? blocks.count - 1
        return AnchorResolver.resolve(rowHint: row, sourceLine: entry.line, in: blocks,
                               sameRows: false, fallsBackToSourceLine: false, work: &work,
                               matches: { fingerprint(of: $0) == entry.fingerprint })
    }

    /// The offset below its block's top that puts the reader back: the
    /// stored share of the block's height now, or — for a place in the
    /// space above the block (a negative share) — of that space now
    /// (`NavigationPlace.fraction`), never further up than the space.
    static func offset(of entry: Entry, inBlockOfHeight height: CGFloat, gapAbove gap: CGFloat) -> CGFloat {
        switch target(of: entry, gapAbove: gap) {
        case .share(let share): return PlaceShare.offset(share, inBlockOfHeight: height)
        case .offset(let offset): return offset
        }
    }

    /// What the scroll request carries (review C6): a place inside the
    /// block as its SHARE, which the list puts against its own height of
    /// the block and keeps while that height is an estimate; a place above
    /// the block as points of the space above it now.
    static func target(of entry: Entry, gapAbove gap: CGFloat) -> PlaceTarget {
        let fraction = CGFloat(entry.fraction)
        guard fraction.isFinite else { return .offset(0) }
        return fraction < 0 ? .offset(max(fraction, -1) * gap) : .share(min(fraction, 1))
    }

    // MARK: Stored form

    /// The JSON of the entries, most recently read first.
    func encoded() -> Data? {
        try? JSONEncoder().encode(entries)
    }

    /// Whether a stored entry can be used as it is (review C3): a key that
    /// is an absolute path of sane length, a line from 0 to `maxLine`, a
    /// finite fraction from -1 to 1. Anything else is foreign
    /// or corrupt and is DROPPED, never repaired.
    static func isValid(_ entry: Entry) -> Bool {
        entry.path.hasPrefix("/") && entry.path.utf8.count <= maxPathBytes
            && (0...maxLine).contains(entry.line)
            && entry.fraction.isFinite && (-1...1).contains(entry.fraction)
    }

    /// One element of the stored array: an entry, or nothing when it is not
    /// one (a field missing or of another type, not an object at all).
    private struct StoredElement: Decodable {
        let entry: Entry?
        init(from decoder: Decoder) throws {
            entry = try? Entry(from: decoder)
        }
    }

    /// The entries in `data`. Not a JSON array at all (garbage, another
    /// shape): an EMPTY store — the places are a convenience, never a
    /// reason to fail. In the array, every element that is not a valid
    /// entry (`isValid`) is dropped and the rest kept. Duplicated paths keep
    /// their first (most recent) entry; past `capacity` the rest is dropped.
    static func decoded(from data: Data?) -> ReadingPlaces {
        guard let data, let elements = try? JSONDecoder().decode([StoredElement].self, from: data) else {
            return ReadingPlaces()
        }
        return ReadingPlaces(entries: elements.compactMap(\.entry))
    }
}

/// One window's reopen, as the events that reach it (review round 3 E2) —
/// pure, so their order is tested without a window:
/// - `opened`: the place is looked up AT ONCE under the file's own
///   spelling, touching no file (for a path without a symlink in it, in its
///   own letter case — what Finder, the Dock, Open… and Open Recent hand
///   over — that IS the canonical key in the recent list's spelling);
/// - `keyResolved`: the canonical key comes later, off the main thread; it
///   confirms the key (saves need it) or names an alias, whose place may
///   still be put back — only before the reader was shown content and
///   while nothing spoke for this open;
/// - `navigated`: an explicit navigation (a `#fragment`, a Source Edit
///   landing, a search, Contents, a link, Back / Forward) speaks for this
///   open — STICKY: no remembered place applies after it, however late;
/// - `contentShown`: the list shows the document's content (its first
///   height table in a visible window) — the one moment a place is put
///   back; after it nothing is applied for this open (the entry stays
///   stored).
/// No clock anywhere: the order of the events decides.
struct ReopenSession: Equatable {
    /// The place waiting to be put back.
    private(set) var pending: ReadingPlaces.Entry?
    /// The key the place was looked up under.
    private(set) var lookupKey: String?
    /// The canonical key, as resolved; nil until it comes, and again after
    /// a rename until the new one comes. Saves need it.
    private(set) var confirmedKey: String?
    private(set) var isSpokenFor = false
    private(set) var hasShownContent = false

    mutating func opened(fastKey: String, entry: ReadingPlaces.Entry?) {
        lookupKey = fastKey
        pending = isSpokenFor || hasShownContent ? nil : entry
    }

    mutating func navigated() {
        isSpokenFor = true
        pending = nil
    }

    /// The key is being resolved again (a rename): unconfirmed until it
    /// comes. Returns the key confirmed so far (its place follows the file).
    mutating func awaitKey() -> String? {
        defer { confirmedKey = nil }
        return confirmedKey
    }

    mutating func keyResolved(_ key: String, entry: (String) -> ReadingPlaces.Entry?) {
        confirmedKey = key
        guard key != lookupKey else { return }
        lookupKey = key
        pending = isSpokenFor || hasShownContent ? nil : entry(key)
    }

    /// The place to put back now, if any (`ReadingPlaces.reopenStep` with
    /// the sticky `isSpokenFor`); asked once — later calls answer nil.
    mutating func contentShown(isEditing: Bool, readerMoved: () -> Bool) -> ReadingPlaces.Entry? {
        guard !hasShownContent else { return nil }
        hasShownContent = true
        guard let entry = pending else { return nil }
        pending = nil
        let step = ReadingPlaces.reopenStep(overruled: isSpokenFor, isEditing: isEditing, isReady: true,
                                            readerMoved: readerMoved)
        return step == .apply ? entry : nil
    }

    /// The reader's place may be saved: the canonical key is known and no
    /// remembered place is still waiting to be put back.
    var maySave: Bool { confirmedKey != nil && pending == nil }
}

/// The remembered places in the defaults (one key, `defaultsKey`): read once
/// per process at the first opening, written only when a place changed.
///
/// A window open when the places are forgotten (Clear Menu / Clear list:
/// every window; a row's remove: the windows of that file) stores nothing
/// more until its document is opened again (review C4): the flag is SET by
/// the forgetting itself, per window token, and read at every save point —
/// never inferred from which documents AppKit still lists (at a window's
/// close it may no longer list it). The recent list's "opened again"
/// releases it (`release(fileKeys:)`), as it lists the document again.
///
/// Main thread by convention, deliberately not `@MainActor` (the views call
/// it from helpers, which are nonisolated on the older SDK CI builds with).
final class ReadingPlacesStore {
    static let defaultsKey = "readingPositions"
    static let shared = ReadingPlacesStore(defaults: .standard)

    /// Where the reading places' keys are resolved: their OWN serial queue,
    /// never the recent list's (`RecentDocumentsStore.resolutionQueue`), so
    /// a share that went away holds neither behind the other. While a
    /// resolution hangs, the document is shown and its place put back all
    /// the same (`ReopenSession`: the fast key); only the saving of places
    /// whose key waits behind it waits too.
    static let resolutionQueue = DispatchQueue(label: "pl.falami.studio.QuickMD.reading-place-key", qos: .utility)

    /// THE key of `url` (`ReadingPlaces.key`), its canonical path resolved
    /// on `resolutionQueue`; the answer on the main actor, later.
    static func resolveKey(of url: URL, _ done: @escaping @MainActor (String) -> Void) {
        RecentDocumentsStore.resolveCanonicalPath(url, on: resolutionQueue) { path in
            done(ReadingPlaces.key(for: url, canonicalPath: path))
        }
    }

    /// The moments a reader leaves a document (D9.3), each a save; `close`
    /// also ends the window's registration.
    enum SavePoint: CaseIterable {
        case windowResignsKey, appResignsActive, appHides, windowCloses, appTerminates
    }

    /// Windows remembered at most (a window that never reported its close
    /// goes first, oldest first).
    static let maxWindows = 1_000

    private let defaults: UserDefaults
    private let mayRemember: (URL) -> Bool
    private var loaded: ReadingPlaces?
    /// The document windows by token (MarkdownView's per-window token):
    /// their file's key once resolved, nil until then.
    private var windows: [UUID: String?] = [:]
    private var windowOrder: [UUID] = []
    /// Windows that store nothing until their document is opened again.
    private var refused: Set<UUID> = []
    #if DEBUG
    /// Test seams: decodes of the defaults (once per process), writes (only
    /// when a place changed, and at every clear) and flushes (every
    /// forgetting).
    private(set) var decodes = 0
    private(set) var writes = 0
    private(set) var flushes = 0
    #endif

    /// `mayRemember`: THE hook for files that are never remembered
    /// (`ReadingPlaces.isRemembered`), asked at every opening and save.
    init(defaults: UserDefaults, mayRemember: @escaping (URL) -> Bool = ReadingPlaces.isRemembered) {
        self.defaults = defaults
        self.mayRemember = mayRemember
    }

    private var places: ReadingPlaces {
        get {
            if let loaded { return loaded }
            #if DEBUG
            decodes += 1
            #endif
            let decoded = ReadingPlaces.decoded(from: defaults.data(forKey: Self.defaultsKey))
            loaded = decoded
            return decoded
        }
        set { loaded = newValue }
    }

    /// The remembered entries, most recently read first (tests).
    var entries: [ReadingPlaces.Entry] { places.entries }

    /// The place the file `url`, keyed `key` (`ReadingPlaces.key`), was
    /// left at (one dictionary read; nil for a file never read before, or
    /// never remembered).
    func entry(for url: URL, key: String) -> ReadingPlaces.Entry? {
        guard mayRemember(url) else { return nil }
        return places.entry(forPath: key)
    }

    /// The reader leaves `url` (keyed `key`) at `place`. Written only when
    /// that changed the entry; nothing for a file that is never remembered.
    /// The view goes through `readerLeaves`, which asks the window's flag.
    func save(_ place: NavigationPlace, for url: URL, key: String) {
        guard mayRemember(url) else { return }
        var next = places
        guard next.save(place, path: key) else { return }
        places = next
        write(next)
    }

    // MARK: Windows

    /// A document window opened (before its key is known: a clear meanwhile
    /// refuses it too).
    func windowOpened(_ window: UUID) {
        guard windows[window] == nil else { return }
        windows[window] = .some(nil)
        windowOrder.append(window)
        if windowOrder.count > Self.maxWindows {
            let gone = windowOrder.removeFirst()
            windows[gone] = nil
            refused.remove(gone)
        }
    }

    /// The window's file key, resolved (at its opening, after a rename).
    func window(_ window: UUID, hasKey key: String) {
        guard windows[window] != nil else { return }
        windows[window] = .some(key)
    }

    /// Whether `window` would store its place now (tests).
    func isRefused(_ window: UUID) -> Bool { refused.contains(window) }

    /// The reader leaves `window`'s document `url` at `point`, at `place`
    /// (nil: the list could not answer). Stored only for a known window
    /// with a key that no clear or remove refused since its opening.
    func readerLeaves(_ window: UUID, url: URL, place: NavigationPlace?, at point: SavePoint) {
        defer {
            if point == .windowCloses {
                windows[window] = nil
                windowOrder.removeAll { $0 == window }
                refused.remove(window)
            }
        }
        guard let known = windows[window], let key = known, !refused.contains(window), let place else { return }
        save(place, for: url, key: key)
    }

    /// The recent list took the file under one of `fileKeys` back (it was
    /// opened again): its windows may store their place again.
    func release(fileKeys: [String]) {
        let keys = Set(fileKeys)
        refused = refused.filter { window in !(windows[window].flatMap { $0 }.map(keys.contains) ?? false) }
    }

    /// The windows whose file has one of `keys` (all with `nil`).
    private func windows(matching keys: Set<String>?) -> [UUID] {
        windows.compactMap { window, key in
            guard let keys else { return window }
            return key.map(keys.contains) == true ? window : nil
        }
    }

    /// A rename while open (`ReadingPlaces.move`).
    func move(from old: String, to new: String) {
        var next = places
        guard next.move(from: old, to: new) else { return }
        places = next
        write(next)
    }

    /// Clear Menu / Clear list: every place, and every window open now
    /// stores nothing more until its document is opened again. ALWAYS
    /// written and flushed (review round 4 G1), even when this process holds
    /// nothing: the key may hold what another copy of the app wrote.
    func forgetAll() {
        refused.formUnion(windows(matching: nil))
        var next = places
        next.forgetAll()
        places = next
        write(next, flushing: true)
    }

    /// The sidebar's per-row remove: the place of the file under any of
    /// these keys, and its windows store nothing more until it is opened
    /// again (`RecentDocumentsStore.fileKey`s: the stored keys are in
    /// that spelling, `ReadingPlaces.key`).
    func forget(fileKeys: [String]) {
        guard !fileKeys.isEmpty else { return }
        let keys = Set(fileKeys)
        refused.formUnion(windows(matching: keys))
        var next = places
        guard next.forget(where: { keys.contains($0) }) else { return }
        places = next
        write(next, flushing: true)
    }

    /// `flushing`: a forgetting (a clear, a row's remove) is handed to the
    /// preferences daemon before this returns (`synchronize`), not whenever
    /// the process gets round to it — the in-process cache answers at once
    /// either way, but the file kept a cleared place until the next quit
    /// (review round 4 G1), which a crash, a force quit or a second copy of
    /// the app would have found. A save is not flushed: losing one to a
    /// crash only reopens the document a little further up.
    private func write(_ places: ReadingPlaces, flushing: Bool = false) {
        #if DEBUG
        writes += 1
        #endif
        if places.count == 0 {
            defaults.removeObject(forKey: Self.defaultsKey)
        } else if let data = places.encoded() {
            defaults.set(data, forKey: Self.defaultsKey)
        }
        guard flushing else { return }
        defaults.synchronize()
        #if DEBUG
        flushes += 1
        #endif
    }
}
