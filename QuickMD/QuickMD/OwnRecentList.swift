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
/// - A row the reader removes takes its entry with it, path and bookmark
///   (`remove(keys:)`); the store keeps only a hash of the path.
/// - An entry whose file is GONE (`RecentFilePresence`: deleted, not on a
///   volume that is merely away) leaves the list, as the system's list let
///   it go in 1.18.0: once at launch for the startup volume
///   (`dropGoneEntriesAtLaunch`) and after a failed open (`dropIfGone`).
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
        /// Judges `entries` OFF the main thread (`RecentFilePresence`) and
        /// answers on the main actor, later, with the paths of those whose
        /// file is GONE. `atLaunch`: only entries on the startup volume are
        /// judged (no other volume is touched without a reader's click).
        /// TOUCHES THE FILES. Default: never answers (tests that are not
        /// about it).
        var findGone: @MainActor (_ entries: [Entry], _ atLaunch: Bool,
                                  _ answer: @escaping @MainActor (_ gonePaths: [String]) -> Void) -> Void = { _, _, _ in }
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
    /// Gone-file checks still to answer (`dropGone`), each with the files
    /// noted, moved or found again since it was asked: an answer never drops
    /// those (the file may be back). A clear empties it (THE rule for late
    /// answers, as for bookmarks).
    private var goneChecks: [UUID: Set<String>] = [:]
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
        touchedSinceChecks([key])
        if existing?.bookmark == nil, tickets[key] == nil {
            askBookmark(of: url, key: key)
        }
    }

    /// Makes the bookmark of a listed file again (the opener found it stale).
    func refreshBookmark(for url: URL) {
        let key = RecentDocumentsStore.fileKey(url)
        guard index(of: key) != nil else { return }
        touchedSinceChecks([key])
        askBookmark(of: url, key: key)
    }

    /// Empties the list; every bookmark and gone-file answer still to come
    /// is dropped.
    func removeAll() {
        tickets.removeAll()
        goneChecks.removeAll()
        guard !entries.isEmpty else { return }
        entries.removeAll()
        write()
    }

    /// The reader removed these files' rows (`RecentDocumentsStore.remove`,
    /// every spelling known, the late canonical one included): their entries
    /// go, path AND bookmark, at once, and a bookmark still to come for them
    /// joins nothing. What stays of a removed file is the store's removed
    /// key, a hash of its path (PRIVACY.md: "a fingerprint of its path, not
    /// the path"). Opening the file again lists it again (a note).
    func remove(keys: [String]) {
        for key in keys { tickets[key] = nil }
        let count = entries.count
        entries.removeAll { keys.contains(Self.key(of: $0)) }
        guard entries.count != count else { return }
        write()
    }

    /// Once at launch (`RecentDocumentsStore.dropGoneEntries`): every entry
    /// on the startup volume whose file is gone leaves the list
    /// (`Environment.findGone`, off the main thread; an entry on another
    /// volume waits for a click, `dropIfGone`), except an entry whose file
    /// a document shows when the answer is applied (`shown`: the open
    /// documents' files, compared by `RecentDocumentsStore.fileKey` as the
    /// click's `RecentFileOpening.plan(shown:)` does). Why: a document whose
    /// file went to the Trash while it was open keeps its row at the Trash
    /// path, and its window is restored from there at the next launch; the
    /// row belongs to that window, as a click on it brings that window
    /// forward. `dropped` gets the URLs that went, for the session list.
    func dropGoneEntriesAtLaunch(sparing shown: @escaping @MainActor () -> [URL],
                                 _ dropped: @escaping @MainActor ([URL]) -> Void) {
        dropGone(entries, atLaunch: true, sparing: shown, dropped)
    }

    /// The open of `url` failed (`DocumentOpener`): if it is listed and its
    /// file is gone, its entry leaves the list and `dropped` gets its URL.
    /// Nothing for a file that is not listed.
    func dropIfGone(_ url: URL, _ dropped: @escaping @MainActor ([URL]) -> Void) {
        guard let index = index(of: RecentDocumentsStore.fileKey(url)) else { return }
        dropGone([entries[index]], atLaunch: false, dropped)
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
        touchedSinceChecks(oldKeys + [newKey])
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
    ///
    /// A file whose row the reader removed (`isRemoved`: the store's removed
    /// keys) does not move at all: no path stored, no bookmark made, its file
    /// not touched. Why: 1.17 and 1.18.0 left a removed row on the system's
    /// list by design (hidden by the store's filter only), and a row removed
    /// in 1.18.1 while a migration was still waiting for its bookmarks is on
    /// the system's list again at the next launch; moving them would store
    /// the path and a fresh bookmark of a file the reader took off the list,
    /// where only a hash of its path may stay (PRIVACY.md). The system's list
    /// is still emptied, so nothing of them is left there either.
    func migrateOnce(from systemList: @MainActor () -> [URL],
                     skipping isRemoved: @MainActor (URL) -> Bool,
                     clearSystemList: @escaping @MainActor () -> Void,
                     listed: @MainActor () -> Void) {
        guard !environment.defaults.bool(forKey: Self.migratedDefaultsKey) else { return }
        let system = systemList().filter { !isRemoved($0) }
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

    /// Asks which of `asked` are gone; the answer drops those still listed,
    /// not noted, moved or found again since (`goneChecks`) and not shown by
    /// a document at that moment (`shown`, when given).
    private func dropGone(_ asked: [Entry], atLaunch: Bool, sparing shown: (@MainActor () -> [URL])? = nil,
                          _ dropped: @escaping @MainActor ([URL]) -> Void) {
        guard !asked.isEmpty else { return }
        let check = UUID()
        goneChecks[check] = []
        environment.findGone(asked, atLaunch) { [weak self] gonePaths in
            guard let self, let touched = self.goneChecks.removeValue(forKey: check) else { return }
            let shownKeys = Set((gonePaths.isEmpty ? [] : shown?() ?? []).map(RecentDocumentsStore.fileKey))
            var keys: [String] = []
            var urls: [URL] = []
            for path in gonePaths {
                let key = RecentDocumentsStore.fileKey(path: path)
                guard !touched.contains(key), !shownKeys.contains(key), !keys.contains(key),
                      let index = self.index(of: key) else { continue }
                keys.append(key)
                urls.append(URL(fileURLWithPath: self.entries[index].path, isDirectory: false))
            }
            guard !keys.isEmpty else { return }
            self.remove(keys: keys)
            dropped(urls)
        }
    }

    private func touchedSinceChecks(_ keys: [String]) {
        for check in goneChecks.keys { goneChecks[check]?.formUnion(keys) }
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
    /// and gone files judged on the recent list's own queue
    /// (`RecentDocumentsStore.resolutionQueue`: a volume that went away
    /// holds that queue, never the main thread).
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
            },
            findGone: { entries, atLaunch, answer in
                // The same queue: a launch check runs after the migration's
                // bookmarks, and a volume that hangs holds this queue only.
                RecentDocumentsStore.resolutionQueue.async {
                    let probe = RecentFilePresence.Probe.live
                    let gone = entries.filter { entry in
                        (!atLaunch || RecentFilePresence.isOnStartupVolume(path: entry.path, bookmark: entry.bookmark,
                                                                            probe: probe))
                            && RecentFilePresence.judge(path: entry.path, bookmark: entry.bookmark, probe: probe) == .gone
                    }.map(\.path)
                    Task { @MainActor in answer(gone) }
                }
            })
    }
}

/// Whether a listed file is GONE (deleted), PURE over an injected
/// `Probe`, so the rule is tested without a file, a volume or a bookmark.
///
/// Why: 1.18.0's list was the system's, which dropped an entry whose file
/// was deleted; the own list (1.18.1) must too, or a deleted file stays in
/// Open Recent, the Dock menu and the sidebar and fails at every click. But a
/// file on a volume that is merely NOT MOUNTED (an external disk, a server)
/// looks the same from its path, and its entry must stay.
///
/// A file in a Trash counts as DELETED (1.18.1): the reader threw it away,
/// and a bookmark follows a file into the Trash, so without this rule the
/// entry would stay listed (and open from the Trash) until it is emptied.
///
/// The rule, in this order (each step only when the one before did not
/// decide):
/// 0. an entry WITHOUT a bookmark whose stored path runs through a symbolic
///    link (`Probe.throughLink`): UNKNOWN, nothing else looked at. Its
///    volume can only be guessed from the path, and the guess is wrong
///    behind a link (`~/Work` → `/Volumes/Ext/Work` with the disk away is
///    "missing on the startup volume"); following the link could also wake
///    or mount the volume it points to. An entry with a bookmark is judged
///    by the volume the bookmark recorded, as below;
/// 1. the stored path exists: PRESENT, unless a Trash holds it (`isInTrash`:
///    the row followed an open document there): GONE. Only `ENOENT` /
///    `ENOTDIR` count as missing; any other answer (the sandbox refusing a
///    look) is UNKNOWN;
/// 2. the file's volume: the mount point and UUID the bookmark recorded
///    (read from its data; nothing resolved, nothing mounted), else from the
///    path: `/Volumes/<name>` for a path below it, none for a path below
///    `/net` or `/Network` (UNKNOWN), the startup volume `/` for any other.
///    A volume other than `/` must be mounted NOW (its mount point is a
///    folder on another device than its parent folder) and, when the
///    bookmark recorded a UUID, be that volume (not another disk under the
///    same name); otherwise UNKNOWN (the volume is away);
/// 3. the bookmark still resolves (the file was moved or renamed): PRESENT,
///    unless it resolves into a Trash: GONE;
/// 4. otherwise GONE.
/// Only GONE drops an entry; UNKNOWN keeps it.
enum RecentFilePresence {
    enum Answer: Equatable { case present, gone, unknown }

    /// A look at a path (`stat`).
    enum PathState: Equatable { case exists, missing, unknown }

    /// A volume's mount point now: mounted (with its UUID when readable),
    /// absent (no such folder), or anything else (unknown).
    enum MountState: Equatable { case mounted(uuid: String?), absent, unknown }

    /// The file system, injected (the live one is `Probe.live`).
    struct Probe {
        var pathState: (String) -> PathState
        var mountState: (_ mountPoint: String) -> MountState
        /// The volume a bookmark recorded (mount point, UUID), read from its
        /// data alone; nil when it holds none.
        var recordedVolume: (Data) -> (mountPoint: String, uuid: String?)?
        /// Where the bookmark finds its file now; nil when it does not.
        /// TOUCHES THE FILE SYSTEM.
        var resolves: (Data) -> URL?
        /// A Trash holds this file (`RecentFilePresence.isInTrash`).
        /// TOUCHES THE FILE SYSTEM.
        var isInTrash: (URL) -> Bool
        /// Some component of the path is a symbolic link
        /// (`RecentFilePresence.passesThroughLink`). TOUCHES THE FILE SYSTEM.
        var throughLink: (String) -> Bool
    }

    /// The startup volume's mount point.
    static let startupVolume = "/"

    static func judge(path: String, bookmark: Data?, probe: Probe) -> Answer {
        if bookmark == nil, probe.throughLink(path) { return .unknown }
        switch probe.pathState(path) {
        case .exists: return probe.isInTrash(URL(fileURLWithPath: path, isDirectory: false)) ? .gone : .present
        case .unknown: return .unknown
        case .missing: break
        }
        guard let volume = volume(path: path, bookmark: bookmark, probe: probe) else { return .unknown }
        if volume.mountPoint != startupVolume {
            guard case .mounted(let uuid) = probe.mountState(volume.mountPoint) else { return .unknown }
            if let recorded = volume.uuid, uuid != recorded { return .unknown }
        }
        if let bookmark, let found = probe.resolves(bookmark) { return probe.isInTrash(found) ? .gone : .present }
        return .gone
    }

    /// A Trash holds `url`'s file: the Trash the system names for the file's
    /// volume (`FileManager.url(for: .trashDirectory, in: .userDomainMask,
    /// appropriateFor:create: false)`: `~/.Trash` on the startup volume, the
    /// volume's `.Trashes/<uid>` on another) contains it, as the file system
    /// compares them (`getRelationship(_:ofDirectoryAt:toItemAt:)`), never by
    /// the path's spelling. Measured on macOS 27.2.1: the shorter
    /// `getRelationship(_:of: .trashDirectory, in:toItemAt:)` answers "other"
    /// for a file in `/Volumes/<name>/.Trashes/<uid>`, so it is not used; the
    /// sandboxed build is given the reader's own `~/.Trash`, not its
    /// container's, and may look there. A missing file, or a volume without a
    /// Trash: false. Off the main thread only (it touches the file system).
    static func isInTrash(_ url: URL) -> Bool {
        let files = FileManager.default
        guard let trash = try? files.url(for: .trashDirectory, in: .userDomainMask, appropriateFor: url, create: false)
        else { return false }
        var relationship = FileManager.URLRelationship.other
        guard (try? files.getRelationship(&relationship, ofDirectoryAt: trash, toItemAt: url)) != nil else { return false }
        return relationship == .contains
    }

    /// Some component of `path` is a symbolic link: `lstat` of each prefix
    /// from the root, stopping at the first link, so no link is ever
    /// followed (nothing resolved, nothing mounted beyond real folders). The
    /// system's three `/private` links (`/tmp`, `/var`, `/etc`, the store's
    /// own spelling of `/private/tmp` …, `RecentDocumentsStore.fileKey`) are
    /// read in their `/private` form: they are fixed links on the startup
    /// volume and lead to no other volume. A prefix that does not exist ends
    /// the walk (false: no link before it); a look the system refuses counts
    /// as a link (true: the entry is kept, as for any doubt). Off the main
    /// thread only.
    static func passesThroughLink(_ path: String) -> Bool {
        var parts = path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        if let first = parts.first, ["tmp", "var", "etc"].contains(first) { parts.insert("private", at: 0) }
        var prefix = ""
        for part in parts {
            prefix += "/" + part
            var info = stat()
            guard lstat(prefix, &info) == 0 else { return !(errno == ENOENT || errno == ENOTDIR) }
            if info.st_mode & S_IFMT == S_IFLNK { return true }
        }
        return false
    }

    /// The entry's file is on the startup volume (by its bookmark's record,
    /// else by its path): the launch check judges only those, so no other
    /// volume is woken, mounted or asked for permission without a click.
    static func isOnStartupVolume(path: String, bookmark: Data?, probe: Probe) -> Bool {
        volume(path: path, bookmark: bookmark, probe: probe)?.mountPoint == startupVolume
    }

    /// Step 2's volume, before anything is looked at.
    private static func volume(path: String, bookmark: Data?,
                               probe: Probe) -> (mountPoint: String, uuid: String?)? {
        if let bookmark, let recorded = probe.recordedVolume(bookmark) { return recorded }
        let parts = path.split(separator: "/", omittingEmptySubsequences: true)
        guard let first = parts.first else { return nil }
        switch first {
        case "Volumes": return parts.count > 2 ? ("/Volumes/\(parts[1])", nil) : nil
        case "net", "Network": return nil
        default: return (startupVolume, nil)
        }
    }
}

extension RecentFilePresence.Probe {
    /// `stat`, the mount point against its parent folder's device, the
    /// bookmark's recorded volume (`URL.resourceValues(forKeys:fromBookmarkData:)`,
    /// measured: a read-only bookmark records `/` and the startup volume's
    /// UUID for a file there, `/Volumes/<name>` and that disk's UUID for one
    /// on an external disk, and keeps them after the file is deleted), and
    /// the bookmark resolved as `ReadOnlyBookmark.resolve` does but never
    /// mounting a volume or showing a dialog (a judgement is no click),
    /// `RecentFilePresence.isInTrash` and `RecentFilePresence.passesThroughLink`.
    /// Off the main thread only.
    static var live: Self {
        Self(
            pathState: { path in
                var info = stat()
                if stat(path, &info) == 0 { return .exists }
                return errno == ENOENT || errno == ENOTDIR ? .missing : .unknown
            },
            mountState: { mountPoint in
                var point = stat()
                guard stat(mountPoint, &point) == 0 else { return errno == ENOENT ? .absent : .unknown }
                var parent = stat()
                let parentPath = (mountPoint as NSString).deletingLastPathComponent
                guard stat(parentPath, &parent) == 0, point.st_dev != parent.st_dev else { return .unknown }
                let uuid = try? URL(fileURLWithPath: mountPoint, isDirectory: true)
                    .resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
                return .mounted(uuid: uuid)
            },
            recordedVolume: { data in
                let values = URL.resourceValues(forKeys: [.volumeURLKey, .volumeUUIDStringKey], fromBookmarkData: data)
                guard let mountPoint = values?.volume?.path else { return nil }
                return (mountPoint, values?.volumeUUIDString)
            },
            resolves: { data in
                var isStale = false
                return try? URL(resolvingBookmarkData: data, options: [.withSecurityScope, .withoutUI, .withoutMounting],
                                relativeTo: nil, bookmarkDataIsStale: &isStale)
            },
            isInTrash: RecentFilePresence.isInTrash,
            throughLink: RecentFilePresence.passesThroughLink)
    }
}
