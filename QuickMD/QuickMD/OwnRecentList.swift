import AppKit

/// The SANDBOXED build's recent list (1.18.1): its own, with read-only
/// bookmarks, in place of the system's.
///
/// Why: in the sandboxed (App Store) build every note on the SYSTEM's recent
/// list — AppKit's own `noteNewRecentDocument:` at open, close and quit, our
/// `noteNewRecentDocumentURL` — makes the system keep a read-write
/// security-scoped bookmark of the file, and macOS marks the file with
/// `com.apple.quarantine` for it; some programs then refuse to open it, and
/// the sandbox may not take the mark off (measured 2026-12-19, record: the
/// 1.18.1 spec). With every note off and the file remembered through a
/// READ-ONLY bookmark (`ReadOnlyBookmark`) nothing is marked.
///
/// The list sits behind `RecentDocumentsStore.Environment` (composed in
/// `Environment.forBuild`), where the system's list sat: the store's rules —
/// clears stay cleared, removed rows, the note policy, late answers — read
/// it exactly as they read the system's. The unsandboxed (GitHub / Homebrew)
/// build never creates it.
///
/// - Entries, newest first: the file's path text and, once made, its
///   read-only bookmark; persisted in the app's defaults (`defaultsKey`), one
///   entry per file (`RecentDocumentsStore.fileKey`).
/// - `urls` (the menu, the seed of the session list) are the stored path
///   texts: no file touched, no bookmark resolved.
/// - A note puts the row there at once; the bookmark is made off the main
///   thread and joins later, only the entry it was asked for (a ticket per
///   file: a clear, a newer ask or a rename since the call wins). An entry
///   whose bookmark could not be made is kept with none (it opens by its path,
///   as in 1.18.0).
/// - Capped at the system's own number (`maximumRecentDocumentCount`), asked
///   only from `launchDidEnd()` on (constraint 32); before that nothing is
///   trimmed.
/// - Once, at launch: the system's list moves here (`migrateOnce`), then the
///   system's list is emptied without the store's clear policy
///   (`isMigrating`, read by the clear gate).
@MainActor
final class OwnRecentList {
    struct Entry: Equatable {
        /// The file's path, in the store's entry form (`RecentDocumentsStore.entryURL`).
        var path: String
        /// `ReadOnlyBookmark` of the file; nil until made, or when it could not be.
        var bookmark: Data?
    }

    /// What the list needs from the system, injected so tests touch nothing
    /// process-wide (the live one is `Environment.live`).
    struct Environment {
        /// Where the list and the migration flag are kept.
        var defaults: UserDefaults
        /// The system's number of recent documents
        /// (`NSDocumentController.maximumRecentDocumentCount`, the reader's
        /// setting). Asked only from `launchDidEnd()` on.
        var maximumCount: @MainActor () -> Int
        /// Makes the file's `ReadOnlyBookmark` OFF the main thread and
        /// answers on the main actor, later; nil when it cannot be made.
        /// TOUCHES THE FILE.
        var makeBookmark: @MainActor (URL, @escaping @MainActor (Data?) -> Void) -> Void
    }

    /// The defaults key of the list: an array of dictionaries, `path` (a
    /// string) and `bookmark` (data, absent until made), newest first.
    static let defaultsKey = "ownRecentDocuments"
    /// Set once the system's list moved here (`migrateOnce`).
    static let migratedDefaultsKey = "ownRecentDocumentsMigrated"

    private let environment: Environment
    private(set) var entries: [Entry]
    /// The bookmark asked last for each listed file (by `fileKey`): an answer
    /// joins only while its ticket is still the file's.
    private var tickets: [String: UUID] = [:]
    /// The system's number, once launch ended; nil before (nothing trimmed).
    private var cap: Int?
    /// True only while the migration empties the system's list: the clear
    /// gate then runs no clear policy (`Environment.forBuild`).
    private(set) var isMigrating = false
    #if DEBUG
    /// Bookmarks asked so far (tests: a file is touched only when needed).
    private(set) var bookmarksAsked = 0
    #endif

    init(environment: Environment) {
        self.environment = environment
        entries = Self.read(environment.defaults)
    }

    /// The listed files, newest first, from their stored paths: no file
    /// touched, no bookmark resolved.
    var urls: [URL] {
        entries.map { URL(fileURLWithPath: $0.path, isDirectory: false) }
    }

    /// The bookmark of `url`'s file when it is listed with one. Pure.
    func bookmark(for url: URL) -> Data? {
        index(of: RecentDocumentsStore.fileKey(url)).flatMap { entries[$0].bookmark }
    }

    /// Puts `url`'s file at the top. Its bookmark is kept when it has one
    /// (it follows the file; the opener makes it again when it is stale),
    /// otherwise asked for, once at a time per file.
    func note(_ url: URL) {
        let url = RecentDocumentsStore.entryURL(url)
        let key = RecentDocumentsStore.fileKey(url)
        let existing = index(of: key).map { entries.remove(at: $0) }
        entries.insert(Entry(path: url.path, bookmark: existing?.bookmark), at: 0)
        trim()
        write()
        if existing?.bookmark == nil, tickets[key] == nil {
            askBookmark(of: url, key: key)
        }
    }

    /// Makes the bookmark of a listed file again (the opener found it stale).
    func refreshBookmark(for url: URL) {
        let key = RecentDocumentsStore.fileKey(url)
        guard index(of: key) != nil else { return }
        askBookmark(of: url, key: key)
    }

    /// Empties the list; every bookmark still to come is dropped.
    func removeAll() {
        tickets.removeAll()
        guard !entries.isEmpty else { return }
        entries.removeAll()
        write()
    }

    /// A listed file was renamed or moved: its entry follows IN PLACE (the
    /// new path; a fresh bookmark is asked for, the old one stays until it
    /// joins). A listed entry of the new name goes (one entry per file). A
    /// file that is not listed is not added.
    func move(fromKeys oldKeys: [String], to new: URL) {
        let new = RecentDocumentsStore.entryURL(new)
        let newKey = RecentDocumentsStore.fileKey(new)
        guard let index = entries.firstIndex(where: { oldKeys.contains(Self.key(of: $0)) }) else { return }
        var moved = entries
        moved[index].path = new.path
        entries = moved.enumerated()
            .filter { $0.offset == index || Self.key(of: $0.element) != newKey }
            .map(\.element)
        for key in oldKeys { tickets[key] = nil }
        write()
        askBookmark(of: new, key: newKey)
    }

    /// Launch ended (`applicationDidFinishLaunching`): from now on the
    /// system's number may be asked, and the list is held to it.
    func launchDidEnd() {
        cap = max(0, environment.maximumCount())
        if trim() { write() }
    }

    /// Once per installation: the system's list (`systemList`, newest first)
    /// joins this list after what is on it (it is older than anything noted
    /// here), one entry per file, capped. Each moved file whose entry has no
    /// bookmark gets one made from the system's URL (the files that do not
    /// let themselves be bookmarked are kept by path). `listed` runs at once
    /// (the rows are there). When every bookmark answered, the system's list
    /// is emptied through `clearSystemList` while `isMigrating` is set — the
    /// clear gate then runs NO clear policy (it would empty this list, the
    /// removed rows and the reading places) — and the flag is set. A launch
    /// that ends before that migrates again (nothing is listed twice).
    func migrateOnce(from systemList: @MainActor () -> [URL],
                     clearSystemList: @escaping @MainActor () -> Void,
                     listed: @MainActor () -> Void) {
        guard !environment.defaults.bool(forKey: Self.migratedDefaultsKey) else { return }
        let system = systemList()
        for url in system {
            let key = RecentDocumentsStore.fileKey(url)
            guard index(of: key) == nil else { continue }
            entries.append(Entry(path: RecentDocumentsStore.entryURL(url).path, bookmark: nil))
        }
        trim()
        write()
        listed()
        // The system's URL itself: it may carry the system's access.
        var waiting: [(url: URL, key: String)] = []
        for url in system {
            let key = RecentDocumentsStore.fileKey(url)
            guard let index = index(of: key), entries[index].bookmark == nil, tickets[key] == nil,
                  !waiting.contains(where: { $0.key == key }) else { continue }
            waiting.append((url, key))
        }
        let finish: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.isMigrating = true
            clearSystemList()
            self.isMigrating = false
            self.environment.defaults.set(true, forKey: Self.migratedDefaultsKey)
        }
        guard !waiting.isEmpty else { return finish() }
        var remaining = waiting.count
        for (url, key) in waiting {
            askBookmark(of: url, key: key) {
                remaining -= 1
                if remaining == 0 { finish() }
            }
        }
    }

    // MARK: - Private

    private static func key(of entry: Entry) -> String {
        RecentDocumentsStore.fileKey(path: entry.path)
    }

    private func index(of key: String) -> Int? {
        entries.firstIndex { Self.key(of: $0) == key }
    }

    /// Asks the file's bookmark; it joins the entry of `key` only while this
    /// ask is the file's latest (THE rule for late answers: a clear, a newer
    /// ask or a rename since wins). `then` runs after every answer.
    private func askBookmark(of url: URL, key: String, then: (@MainActor () -> Void)? = nil) {
        let ticket = UUID()
        tickets[key] = ticket
        #if DEBUG
        bookmarksAsked += 1
        #endif
        environment.makeBookmark(url) { [weak self] data in
            defer { then?() }
            guard let self, self.tickets[key] == ticket else { return }
            self.tickets[key] = nil
            guard let data, let index = self.index(of: key) else { return }
            self.entries[index].bookmark = data
            self.write()
        }
    }

    /// Holds the list to the cap; true when entries went.
    @discardableResult
    private func trim() -> Bool {
        guard let cap, entries.count > cap else { return false }
        for entry in entries[cap...] { tickets[Self.key(of: entry)] = nil }
        entries = Array(entries.prefix(cap))
        return true
    }

    private static func read(_ defaults: UserDefaults) -> [Entry] {
        var seen = Set<String>()
        return (defaults.array(forKey: defaultsKey) ?? []).compactMap { item -> Entry? in
            guard let fields = item as? [String: Any], let path = fields["path"] as? String,
                  path.hasPrefix("/"), seen.insert(RecentDocumentsStore.fileKey(path: path)).inserted else { return nil }
            return Entry(path: path, bookmark: fields["bookmark"] as? Data)
        }
    }

    /// The only writer of the list (an empty list removes the key).
    private func write() {
        guard !entries.isEmpty else {
            environment.defaults.removeObject(forKey: Self.defaultsKey)
            return
        }
        environment.defaults.set(entries.map { entry -> [String: Any] in
            var fields: [String: Any] = ["path": entry.path]
            if let bookmark = entry.bookmark { fields["bookmark"] = bookmark }
            return fields
        }, forKey: Self.defaultsKey)
    }
}

extension OwnRecentList {
    /// The sandboxed build's list (`Environment.forBuild`, `DocumentOpener`).
    /// Created at its first use; never in the unsandboxed build.
    static let shared = OwnRecentList(environment: .live)
}

extension OwnRecentList.Environment {
    /// The app's defaults, the document controller's number, bookmarks made
    /// on the recent list's own queue (`RecentDocumentsStore.resolutionQueue`:
    /// a volume that went away holds that queue, never the main thread).
    static var live: Self {
        Self(
            defaults: .standard,
            maximumCount: { NSDocumentController.shared.maximumRecentDocumentCount },
            makeBookmark: { url, done in
                RecentDocumentsStore.resolutionQueue.async {
                    // A URL from the system's list may carry the system's
                    // access (migration); an open document's needs none.
                    let scoped = url.startAccessingSecurityScopedResource()
                    let data = try? ReadOnlyBookmark.make(for: url)
                    if scoped { url.stopAccessingSecurityScopedResource() }
                    Task { @MainActor in done(data) }
                }
            })
    }
}
