import SwiftUI
import AppKit
import os

private let recentsLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "RecentDocuments")

/// Observable store tracking the list of documents opened in this app session.
/// Seeded from the system's recent list (`NSDocumentController.recentDocumentURLs`)
/// so the list survives relaunches (the system manages sandbox access for those
/// entries via the powerbox extension that ships with each recent document).
///
/// The rule: after a clear both lists STAY cleared. A document is
/// listed because it was OPENED after the clear, never because it was merely
/// still open and then closed.
///
/// - The session list: a document joins once per document window
///   (`noteOpened(_:window:)`, MarkdownView's per-window token). On macOS 27
///   SwiftUI does not call `onAppear` again when a native tab is shown
///   (measured); the token keeps a re-appearance from adding anything wherever
///   it does.
/// - The system list: AppKit notes a document BY ITSELF when it opens and
///   again when it closes (a tab closed, every open document at quit; see
///   `RecentNotePolicy`). A clear hands the documents open at that moment to
///   `notePolicy`, and the gate in front of AppKit's `noteNewRecentDocument:`
///   refuses their notes for as long as they live.
/// - Every clear goes through AppKit's `clearRecentDocuments:`, which the
///   second gate turns into `systemListWillClear()`: the sidebar's "Clear
///   list", our Open Recent repair's Clear Menu (macOS 27) AND AppKit's own
///   Clear Menu where the system's Open Recent is healthy (macOS 13 to 26: it
///   never calls our code). One clear, one run of the clear policy.
///
/// One gate, one policy: AppKit's own notes are refused there and nowhere
/// else. The sidebar's per-row `remove` hands an open document to the same
/// policy; the system list is never rebuilt. The gate also refuses every
/// note for a document inside the app's bundle (Help ▸ Acknowledgements,
/// `BundledDocuments`), which `register` never lists either.
///
/// A removed row stays removed through ONE filter, `shownSystemRecents()`:
/// the store keeps the removed files as hashes of their standardized paths
/// (`removalKey`, persisted, cap `maxRemovedKeys`), and everything of ours
/// that shows the system list reads it there (the seed, the Open Recent
/// repair's entries through `openRecentMenuEnvironment`). A key goes when its
/// file is opened again, every key at any clear. Recorded limit: AppKit's own
/// list keeps the entry, so the Dock menu and the system's own Open Recent
/// (where it is healthy, macOS 13 to 26) still show it until a clear.
///
/// AppKit is reached only through `Environment`, so tests never touch
/// `NSDocumentController.shared` (the live one is `Environment.appKit`).
///
/// "The system list" is the SYSTEM's only in the unsandboxed build. The
/// sandboxed (App Store) build keeps its own, with read-only bookmarks
/// (`OwnRecentList`, 1.18.1: a note on the system's list makes macOS mark the
/// file with `com.apple.quarantine`), composed behind the same seams
/// (`Environment.forBuild`): every rule above reads it unchanged. Two things
/// differ because the own list CAN do them: a removed row's entry leaves it
/// (`entriesRemoved`), and an entry whose file is gone leaves it as the
/// system's list let it go (`dropGoneEntries`, `dropIfGone`).
///
/// Originally contributed by COSMAX-JYP (https://github.com/COSMAX-JYP/quickmd).
@MainActor
final class RecentDocumentsStore: ObservableObject {
    /// The system's recent list (File ▸ Open Recent) and AppKit's documents, injected.
    struct Environment {
        /// The system's list, newest first: the seed of the session list.
        var systemRecents: @MainActor () -> [URL]
        /// Puts a document at the top of the system's list.
        var noteSystem: @MainActor (URL) -> Void
        /// Empties the system's list (AppKit's `clearRecentDocuments:`, so
        /// through the clear gate once it is installed).
        var clearSystem: @MainActor () -> Void
        /// The documents open right now (`NSDocument`s in the app).
        var openDocuments: @MainActor () -> [AnyObject]
        /// The file an open document shows (`NSDocument.fileURL`).
        var fileURL: @MainActor (AnyObject) -> URL?
        /// Puts the three steps on AppKit's funnels: `allowsNote` before
        /// every `noteNewRecentDocument:`, `willClear` before every
        /// `clearRecentDocuments:`, `openedAgain` with the document whenever
        /// `openDocumentWithContentsOfURL:display:completionHandler:` reports
        /// it was already open. Each false = that gate is not installed
        /// (AppKit behaves as before 1.17 there).
        var installGates: @MainActor (_ allowsNote: @escaping (AnyObject?) -> Bool,
                                      _ willClear: @escaping @MainActor () -> Void,
                                      _ openedAgain: @escaping @MainActor (AnyObject) -> Void) -> Gates
        /// Where the removed rows' keys are kept (`removedKeysDefaultsKey`).
        var defaults: UserDefaults
        /// Resolves the file's canonical path (symlinks and `..` resolved
        /// through the file system, the volume's own letter case;
        /// `URLResourceValues.canonicalPath`) OFF the main thread and calls
        /// back on the main actor, later; nil when it cannot be read. A file
        /// on a network share that went away blocks the resolution until
        /// the network timeout, never the main thread. TOUCHES THE FILE:
        /// asked once per opening or rename of a window's file and at most
        /// once per reader's click, never by the filter, the seed or the menu.
        var resolveCanonicalPath: @MainActor (URL, @escaping @MainActor (String?) -> Void) -> Void
        /// The remembered reading places: a clear forgets them all,
        /// a removed row that file's. Nil: none are kept (tests that are not
        /// about them).
        var readingPlaces: ReadingPlacesStore? = nil
        /// A window's file was renamed or moved (`documentMoved`, keys of its
        /// old spellings) or a listed file was found elsewhere
        /// (`entryMoved`). `entryFollows`: the system list's entry is this
        /// file's and follows it — the system's does by itself (a
        /// bookmark), so only the sandboxed build's own list needs it.
        var fileMoved: @MainActor (_ oldKeys: [String], _ new: URL, _ entryFollows: Bool) -> Void = { _, _, _ in }
        /// The sandboxed build's one-time move of the system's list to its
        /// own (`migrateSystemListOnce`); a file `isRemoved` names (a row the
        /// reader removed) does not move; `listed` runs once the rows are
        /// there. Nil: nothing to move (the unsandboxed build).
        var migrateSystemList: (@MainActor (_ isRemoved: @MainActor (URL) -> Bool,
                                            _ listed: @MainActor () -> Void) -> Void)? = nil
        /// The reader removed the rows of these files (`hide`, every key:
        /// at once and the late canonical one): the sandboxed build's own
        /// list drops their entries, path and bookmark. The system's list
        /// has no call for one entry (the unsandboxed build: nothing).
        var entriesRemoved: @MainActor (_ keys: [String]) -> Void = { _ in }
        /// The sandboxed build's own list drops the entries whose file is
        /// gone (`OwnRecentList.dropGoneEntriesAtLaunch` for `nil`,
        /// `dropIfGone` for a URL) and gives their URLs to `dropped`, later.
        /// Nil: the system's list drops them by itself (unsandboxed).
        var dropGone: (@MainActor (_ only: URL?, _ dropped: @escaping @MainActor ([URL]) -> Void) -> Void)? = nil
    }

    /// What the store knows of a window: the file it shows (in the entry
    /// form, `entryURL`), that file's `fileKey`, and the key of its canonical
    /// spelling once resolved (nil
    /// until the answer comes; the file's own key when it could not be read,
    /// so a click does not ask again).
    private struct WindowRecord {
        var url: URL
        var key: String
        var canonicalKey: String?
    }

    /// THE rule for every late answer (a canonical path resolved off the main
    /// thread): what happened to the lists between the call and the answer.
    /// Every list change of the store reports its file keys here
    /// (`noteChange`): an opening, a remove, a rename, a clear.
    struct LateAnswerCheck {
        fileprivate var opened: Set<String> = []
        fileprivate var removed: Set<String> = []
        fileprivate var cleared = false

        /// A late answer may SHOW the file (release a refused document,
        /// list it, forget a removed key) only if no clear ran and no
        /// spelling of it was removed or renamed since the call.
        func mayShow(_ keys: [String]) -> Bool { !cleared && removed.isDisjoint(with: keys) }
        /// A late answer may HIDE the file (add a removed key) only if no
        /// clear ran and no spelling of it was opened or renamed since.
        func mayHide(_ keys: [String]) -> Bool { !cleared && opened.isDisjoint(with: keys) }
    }

    /// Which gates are in place.
    struct Gates: Equatable {
        var notes: Bool
        var clears: Bool
        var opens: Bool
    }

    /// The app's store, created at its first use: a document view's body or
    /// the Documents sidebar, or `applicationDidFinishLaunching` (which
    /// installs the gates), whichever comes first. For a document opened at
    /// launch the view can come BEFORE our `applicationDidFinishLaunching` (as
    /// in 1.16); the seed read is then the only touch of the controller, and
    /// it is safe because SwiftUI installs its controller in its own
    /// `applicationWillFinishLaunching`. Never touch it from `App.init` or a
    /// command builder (constraint 32).
    static let shared = RecentDocumentsStore(environment: .appKit)

    /// Cap to prevent unbounded growth in long-running sessions.
    /// NSDocumentController itself caps recent docs to ~10 by default; the in-session
    /// list can grow as the user opens new files but should not become a memory hog.
    static let maxEntries = 50

    /// How many window tokens are remembered. A token is not dropped when its
    /// view disappears: where SwiftUI calls `onDisappear` / `onAppear` for a
    /// tab hidden and shown again, the re-appearance is exactly the call that
    /// must add nothing. So the token opened or renamed longest ago goes
    /// first once this many windows were opened in one session. A window whose token was dropped
    /// could register again at its next `onAppear`, but not a document a
    /// clear or a remove refused (`noteOpened` asks the policy too).
    static let maxRememberedWindows = 1_000

    /// The defaults key of the removed rows: an array of 64-bit integers
    /// (`removalKey` bit patterns), oldest first. Never a path.
    static let removedKeysDefaultsKey = "recentDocumentsRemovedKeys"
    /// Removed rows remembered at most; the oldest goes first. An entry this
    /// old has long left the system's own list (10 by default, 50 at most).
    static let maxRemovedKeys = 200

    @Published private(set) var documents: [URL] = []

    /// What AppKit may put on the system list by itself.
    let notePolicy = RecentNotePolicy()

    private let environment: Environment
    /// Windows that already registered their document (MarkdownView's
    /// per-window token) and what the store knows of their file, with their
    /// order for the cap. A rename finds its row through this record
    /// (`documentMoved`); an open document's keys come from it (no file
    /// touched at a click). Deliberately NOT emptied by a clear: an open
    /// window does not re-add what was cleared.
    private var rememberedWindows: [UUID: WindowRecord] = [:]
    private var rememberedOrder: [UUID] = []
    /// The window that owns each listed row (row `fileKey` → token): the one
    /// that registered it or renamed it last. A move renames only the row
    /// its own window owns (two windows can show one name after a Finder
    /// "Replace"). Pruned to the listed rows at every registration.
    private var rowOwners: [String: UUID] = [:]
    /// Canonical paths still being resolved (`resolveLater`), each with what
    /// happened to the lists since it was asked. Emptied by a clear (an
    /// answer then finds none: `LateAnswerCheck.cleared`).
    private var pendingAnswers: [UUID: LateAnswerCheck] = [:]
    /// nil until `installGates()` ran, then what it installed.
    private(set) var gates: Gates?
    /// Clears that ran the clear policy (tests: one clear = one run).
    private(set) var clearsHandled = 0
    /// The removed rows' keys, oldest first, and as a set for the filter.
    /// Read once (init), written only when they change.
    private var removedOrder: [UInt64] = []
    private var removedKeys: Set<UInt64> = []
    #if DEBUG
    /// Writes of the removed keys so far (tests: only on a change).
    private(set) var removedKeysWrites = 0
    #endif

    init(environment: Environment) {
        self.environment = environment
        let stored = environment.defaults.array(forKey: Self.removedKeysDefaultsKey) ?? []
        removedOrder = Array(stored.compactMap { ($0 as? NSNumber).map { UInt64(bitPattern: $0.int64Value) } }
            .suffix(Self.maxRemovedKeys))
        removedKeys = Set(removedOrder)
        documents = Self.seed(shownSystemRecents())
    }

    /// THE "same file" spelling of the store: every comparison of two URLs in
    /// the store, and the removed keys, go through it. It never depends on
    /// the file existing: `URL.standardizedFileURL` drops "/private" only
    /// while the file exists (measured: `/private/tmp/x.md` gives `/tmp/x.md`
    /// while it exists and stays as it is once it is gone), so a renamed
    /// file's old URL stopped matching its row.
    ///
    /// PURE by construction: string operations on the URL's path text and
    /// nothing else — no `FileManager`, no URL resource value, no
    /// `standardizedFileURL` / `resolvingSymlinksInPath` — so it can never
    /// block on a file or a volume (pinned by a test on paths under a
    /// missing directory and an unreachable volume). The rule:
    /// 1. empty and `.` segments dropped (no symlink is ever involved in
    ///    them); `..` is KEPT as written: across a symlinked folder it names
    ///    another file than its lexical parent, so a path with `..` is its
    ///    own spelling, never another file's key, and its file is found only
    ///    through its canonical path (resolved off the main thread, like any
    ///    other spelling);
    /// 2. the three `/private` links mapped textually: `/private/tmp`,
    ///    `/private/var`, `/private/etc` become `/tmp`, `/var`, `/etc` (the
    ///    spelling `standardizedFileURL` gives an existing file);
    /// 3. decomposed Unicode (NFD) by our own call, so a name's two Unicode
    ///    forms are one key on every macOS.
    ///
    /// Not `FolderAccessBroker.bookmarkKeyPath`: that is the bookmark key
    /// (constraint 26) and stays as it is.
    nonisolated static func fileKey(_ url: URL) -> String {
        fileKey(path: url.path)
    }

    /// `fileKey` of a path text (see there).
    nonisolated static func fileKey(path text: String) -> String {
        lexicalPath(text).decomposedStringWithCanonicalMapping
    }

    /// THE entry normalisation: every URL that enters the store (a view's
    /// document URL, a reader's action, the system list, a resolved path) is
    /// held in this form — steps 1 and 2 of `fileKey`, pure text, no file
    /// touched. It replaces `standardizedFileURL`, which resolves `..` and
    /// checks a `/private` path on disk, on the main thread.
    nonisolated static func entryURL(_ url: URL) -> URL {
        URL(fileURLWithPath: lexicalPath(url.path), isDirectory: false)
    }

    /// The window's document is this row's: by standardized PATH, not URL
    /// equality, which also compares a trailing slash (AppKit may hand a
    /// TextBundle package's `fileURL` with one; the rows have none). The
    /// sidebar's test, as it compared before #73 apart from the slash.
    nonisolated static func isSameDocument(_ current: URL?, _ row: URL) -> Bool {
        guard let current else { return false }
        return current.standardizedFileURL.path == row.standardizedFileURL.path
    }

    /// Steps 1 and 2 of `fileKey`.
    private nonisolated static func lexicalPath(_ text: String) -> String {
        let segments = text.split(separator: "/", omittingEmptySubsequences: true).filter { $0 != "." }
        var path = "/" + segments.joined(separator: "/")
        for link in ["/tmp", "/var", "/etc"] {
            let target = "/private" + link
            if path == target || path.hasPrefix(target + "/") {
                path.removeFirst("/private".count)
                break
            }
        }
        return path
    }

    /// THE resolution of a file's canonical path (symlinks resolved, the
    /// volume's letter case), for the live store and for the reading places'
    /// key (`ReadingPlaces.key`, on its OWN queue,
    /// `ReadingPlacesStore.resolutionQueue`): off the main thread, the
    /// answer on the main actor, later; nil when it cannot be read. One
    /// serial utility queue per user: a share that went away holds that
    /// queue until its timeout, never the main thread, never the other
    /// user's queue, and never more than one thread of the pool each.
    /// Answers are only hints (each completion checks the state again).
    nonisolated static func resolveCanonicalPath(_ url: URL, on queue: DispatchQueue = resolutionQueue,
                                                 _ done: @escaping @MainActor (String?) -> Void) {
        queue.async {
            let path = try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
            Task { @MainActor in done(path) }
        }
    }

    /// The stored key of a removed row: FNV-1a 64 of `fileKey`.
    nonisolated static func removalKey(for url: URL) -> UInt64 {
        StableHash.fnv1a64(fileKey(url))
    }

    /// THE filter: the system's list without the rows the reader removed.
    /// Everything of ours that shows the system list reads it here — the
    /// seed of the session list and the Open Recent repair's entries
    /// (`openRecentMenuEnvironment`). With nothing removed the list is
    /// returned as AppKit gave it, untouched.
    func shownSystemRecents() -> [URL] {
        let system = environment.systemRecents()
        guard !removedKeys.isEmpty else { return system }
        return system.filter { !isRemovedRow($0) }
    }

    /// The reader removed `url`'s row (its `removalKey` is stored): the one
    /// test behind the filter above and the sandboxed build's migration
    /// (`migrateSystemListOnce`), so both hide exactly the same files.
    private func isRemovedRow(_ url: URL) -> Bool {
        removedKeys.contains(Self.removalKey(for: url))
    }

    /// The Open Recent repair's environment: its entries come through
    /// `shownSystemRecents()`, its Clear Menu is `clear()`. The one place
    /// that wires the menu to the store, so the menu cannot read the system
    /// list past the filter.
    func openRecentMenuEnvironment(open: @escaping @MainActor (URL, _ onFailure: @escaping (String) -> Void) -> Void,
                                   reportFailure: @escaping @MainActor (String) -> Void) -> OpenRecentMenu.Environment {
        .init(
            recents: { [weak self] in self?.shownSystemRecents() ?? [] },
            open: open,
            reportFailure: reportFailure,
            clear: { [weak self] in self?.clear() })
    }

    /// The system's list as the session list holds it: in the entry form,
    /// one entry per file (`fileKey`; the first, i.e. the newest), capped.
    private static func seed(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            guard seen.insert(fileKey(url)).inserted else { continue }
            result.append(entryURL(url))
            if result.count == maxEntries { break }
        }
        return result
    }

    /// Installs both gates, once. Called from `applicationDidFinishLaunching`
    /// (the controller may be touched from there on, constraint 32). Nothing
    /// can clear before it: every clear is a reader's action (a menu item, a
    /// sidebar button), dispatched by the event loop that starts after
    /// `finishLaunching`, which posts `applicationDidFinishLaunching`. For a
    /// reader who never clears the note gate is a pass-through (an empty
    /// policy).
    func installGates() {
        guard gates == nil else { return }
        let policy = notePolicy
        let fileURL = environment.fileURL
        gates = environment.installGates(
            { policy.allowsNote(for: $0) && !Self.isBundled($0, fileURL: fileURL) },
            { [weak self] in self?.systemListWillClear() },
            { [weak self] in self?.documentOpenedAgain($0) })
    }

    /// The sandboxed build, once per installation, at
    /// `applicationDidFinishLaunching` (after `installGates`): the system's
    /// list moves to the own list (`OwnRecentList.migrateOnce`) and the
    /// session list shows the moved entries at once, after its own rows
    /// (they are older), capped. A row the reader removed (in 1.17, 1.18.0,
    /// or in 1.18.1 before an earlier migration finished) does not move: its
    /// fingerprint stays the only trace. No clear policy runs. A no-op in the
    /// unsandboxed build (`Environment.migrateSystemList` nil).
    func migrateSystemListOnce() {
        environment.migrateSystemList?({ [weak self] in self?.isRemovedRow($0) ?? false }) { [weak self] in
            self?.adoptSystemList()
        }
    }

    /// The sandboxed build, once at launch (`applicationDidFinishLaunching`,
    /// a main-queue turn after the migration, and once window restoration is
    /// over): the own list's entries on the startup volume whose file is
    /// gone leave it, judged off the main thread
    /// (`OwnRecentList.dropGoneEntriesAtLaunch`), except those whose file an
    /// open document shows (a window restored from the Trash keeps its row),
    /// and their rows leave the session list. A no-op in the unsandboxed
    /// build (the system's list does this by itself).
    func dropGoneEntries() {
        environment.dropGone?(nil) { [weak self] in self?.dropRows($0) }
    }

    /// The sandboxed build, after a failed open of `url` (`DocumentOpener`,
    /// after its message): if the file is listed and gone, its entry and its
    /// row go. A fact about the file, like `entryMoved`: no removed key.
    func dropIfGone(_ url: URL) {
        environment.dropGone?(url) { [weak self] in self?.dropRows($0) }
    }

    /// The rows of files that are gone leave the session list (no removed
    /// key: nothing to hide, the file is not there).
    private func dropRows(_ urls: [URL]) {
        let keys = urls.map(Self.fileKey)
        noteChange(removed: keys)
        documents.removeAll { keys.contains(Self.fileKey($0)) }
        for key in keys { rowOwners[key] = nil }
    }

    /// The list's entries the session list does not show yet join it at the
    /// end (the removed rows' filter applies, `shownSystemRecents`).
    private func adoptSystemList() {
        var listed = Set(documents.map(Self.fileKey))
        var merged = documents
        for url in shownSystemRecents() where listed.insert(Self.fileKey(url)).inserted {
            merged.append(Self.entryURL(url))
        }
        guard merged.count != documents.count else { return }
        documents = Array(merged.prefix(Self.maxEntries))
    }

    /// A document inside the app's bundle (Help ▸ Acknowledgements,
    /// `BundledDocuments`): AppKit's own notes for it are refused at the note
    /// gate, so it never reaches the system's list or the Dock's. Judged on
    /// the main thread, where AppKit notes (measured); a note from another
    /// thread is not judged here (AppKit's behaviour stands, as without the
    /// gate).
    private nonisolated static func isBundled(_ document: AnyObject?,
                                              fileURL: @escaping @MainActor (AnyObject) -> URL?) -> Bool {
        guard let document, Thread.isMainThread else { return false }
        return MainActor.assumeIsolated { BundledDocuments.contains(fileURL(document)) }
    }

    /// AppKit opened a document that was ALREADY open: its open funnel
    /// (`openDocumentWithContentsOfURL:display:completionHandler:`) reported
    /// `documentWasAlreadyOpen` for it. Every explicit open passes there —
    /// Finder, `open`, the Dock, File ▸ Open…, the system's own Open Recent,
    /// our `DocumentOpener` (through LaunchServices) — and AppKit notes
    /// nothing for such a document (measured, macOS 27), so this is the
    /// reader opening it again. A document a clear or a remove refused is
    /// released and listed, exactly as `noteOpenedAgain` does, but matched by
    /// IDENTITY: no path, no file touched. A document that is not refused
    /// changes nothing (as before 1.17: AppKit only selects its tab).
    func documentOpenedAgain(_ document: AnyObject) {
        guard !notePolicy.allowsNote(for: document), let fileURL = environment.fileURL(document) else { return }
        let url = Self.entryURL(fileURL)
        reopen([document], as: url, keys: knownKeys(url))
    }

    /// A document window shows `url`. Registers it the FIRST time this window
    /// token is seen and does nothing on every later call with that token —
    /// a tab shown again, tabs closing at quit, a call after a clear. A new
    /// window (a new token) registers, even for a document listed before,
    /// unless every open document of that file was refused by a clear or a
    /// remove (a window whose token the cap dropped, an `onAppear` again).
    /// The file's canonical spelling is resolved once, off the main thread
    /// (`resolveCanonical(of:)`).
    func noteOpened(_ url: URL, window: UUID) {
        let url = Self.entryURL(url)
        guard remember(window, showing: url) else { return }
        defer { resolveCanonical(of: window) }
        let open = openDocuments(at: url)
        if !open.isEmpty, open.allSatisfy({ !notePolicy.allowsNote(for: $0) }) { return }
        register(url, owner: window)
    }

    /// Our own code opened `url` (`DocumentOpener`: sidebar rows, the Open
    /// Recent repair, local links, Open Folder) and the open succeeded. A new
    /// document needs nothing here (AppKit notes it, its view registers). An
    /// ALREADY open one only has its tab selected: no note, no new view. If
    /// a clear or a remove refused it, this explicit open counts as an
    /// opening: released, and listed on both lists. With the open gate in
    /// place `documentOpenedAgain` has already done that by identity (our
    /// open passes AppKit's open funnel too) and this finds nothing; it stays
    /// for a process where that gate could not be installed.
    ///
    /// The open documents are matched by the keys their windows resolved
    /// when they opened (`knownKeys`: no file touched). Only when that finds
    /// nothing is the clicked URL itself resolved, once and off the main
    /// thread (a link's `..` always is: `fileKey` never folds it). The late
    /// answer obeys THE rule (`LateAnswerCheck.mayShow`): a clear, or a
    /// remove of the file, since the call wins. This step was never part of
    /// the click: it runs when LaunchServices reports the open back, so the
    /// hop adds no new kind of delay.
    func noteOpenedAgain(_ url: URL) {
        guard notePolicy.refusedCount > 0 else { return }
        let url = Self.entryURL(url)
        let keys = knownKeys(url)
        let refused = refusedDocuments(matching: keys)
        guard refused.isEmpty else {
            reopen(refused, as: url, keys: keys)
            return
        }
        resolveLater(url) { [weak self] path, since in
            guard let self, let path else { return }
            let resolved = Self.entryURL(URL(fileURLWithPath: path, isDirectory: false))
            let keys = self.knownKeys(resolved)
            let refused = self.refusedDocuments(matching: keys)
            let touched = keys + self.knownKeys(url) + refused.flatMap(self.documentKeys)
            guard !refused.isEmpty, since.mayShow(touched) else { return }
            self.reopen(refused, as: resolved, keys: keys)
        }
    }

    /// The file of `window`'s document was renamed or moved (its view's
    /// `documentURL` changed to `new`). The row is found through what the
    /// store knows of that window, never by standardizing the old path (it
    /// no longer exists), and only the row THIS window owns is renamed
    /// (`rowOwners`, under either of the window's spellings): after a Finder
    /// "Replace" two windows may have shown one name, and the replaced one
    /// following its file to the Trash must not rename the other's row. The
    /// listed entry follows IN PLACE; a file that is not listed (a cleared
    /// one included) is not added, and the window's token is left alone.
    /// The system's entry is a bookmark and follows the file by itself
    /// (measured), so the removed keys follow too:
    /// - a REMOVED file's key moves to the new name (else its entry would
    ///   come back under that name);
    /// - a file that was not removed takes the new name's key out of the
    ///   removed rows (the reader's open file now has that name).
    /// A rename is a fact about the file, not a reader's choice, so it is
    /// never a late answer: it runs at once, whatever ran before.
    func documentMoved(window: UUID, to new: URL) {
        let new = Self.entryURL(new)
        guard let old = rememberedWindows[window] else { return }
        let oldKeys = [old.key] + (old.canonicalKey.map { [$0] } ?? [])
        let newKey = Self.fileKey(new)
        rememberedWindows[window] = WindowRecord(url: new, key: newKey, canonicalKey: nil)
        // Also for another spelling of the same name (the early return below).
        defer { resolveCanonical(of: window) }
        if let index = rememberedOrder.firstIndex(of: window) {
            rememberedOrder.append(rememberedOrder.remove(at: index))
        }
        guard old.key != newKey else { return }
        noteChange(opened: oldKeys + [newKey], removed: oldKeys + [newKey])
        let wasRemoved = followRemovedKey(from: old.key, to: newKey)
        let ownedKey = oldKeys.first(where: { rowOwners[$0] == window })
        if let ownedKey {
            renameRow(ownedKey, to: new, owner: window)
        }
        // The sandboxed build's own entry follows only where the system's
        // bookmark would: the file of this window's row, or a removed one
        // (its key moved above). The access the opener holds always does.
        environment.fileMoved(oldKeys, new, ownedKey != nil || wasRemoved)
    }

    /// The opener found a listed file elsewhere (its bookmark resolved to
    /// another path; `RecentFileOpening.Plan.moved`): the row follows IN
    /// PLACE, as `documentMoved` renames a window's row, and so do the
    /// removed key and the list's entry. A fact about the file, never a late
    /// answer. Never a move into a Trash: the plan treats a file there as
    /// deleted (`RecentFileOpening.plan`), so it is dropped, not renamed.
    func entryMoved(from stored: URL, to new: URL) {
        let new = Self.entryURL(new)
        let oldKey = Self.fileKey(stored)
        let newKey = Self.fileKey(new)
        guard oldKey != newKey else { return }
        noteChange(opened: [oldKey, newKey], removed: [oldKey, newKey])
        followRemovedKey(from: oldKey, to: newKey)
        renameRow(oldKey, to: new, owner: rowOwners[oldKey])
        environment.fileMoved([oldKey], new, true)
    }

    /// A renamed file's removed key: a REMOVED file's key moves to the new
    /// name in place (else its entry would come back under that name); a file
    /// that was not removed takes the new name's key out of the removed rows
    /// (the reader's file now has that name). True when it was removed.
    @discardableResult
    private func followRemovedKey(from oldKey: String, to newKey: String) -> Bool {
        let oldHash = StableHash.fnv1a64(oldKey)
        let newHash = StableHash.fnv1a64(newKey)
        if removedKeys.contains(oldHash) {
            // In place; the new key once.
            setRemovedKeys(removedOrder.compactMap { key in
                key == oldHash ? newHash : (key == newHash ? nil : key)
            })
            return true
        }
        setRemovedKeys(removedOrder.filter { $0 != newHash })
        return false
    }

    /// The row of `oldKey` shows `new` in place, owned by `owner`.
    private func renameRow(_ oldKey: String, to new: URL, owner: UUID?) {
        guard let index = documents.firstIndex(where: { Self.fileKey($0) == oldKey }) else { return }
        let newKey = Self.fileKey(new)
        var moved = documents
        moved[index] = new
        // The new name listed before (another file had it): no duplicate.
        documents = moved.enumerated()
            .filter { $0.offset == index || Self.fileKey($0.element) != newKey }
            .map(\.element)
        rowOwners[oldKey] = nil
        rowOwners[newKey] = owner
    }

    /// The sidebar's per-row remove: off the session list, and its key goes
    /// to the removed rows, so the one filter hides it from the seed of
    /// every later launch and from our Open Recent until the file is opened
    /// again or the list is cleared. The system list itself is never rebuilt
    /// (`remove` never calls `clearSystem`): AppKit has no call that removes
    /// one entry, and emptying it and noting the rest again lost entries in
    /// the GUI (the oldest re-noted one, both builds; a standalone AppKit
    /// probe confirmed the sequence is not reliable). The sandboxed build's
    /// OWN list can drop one entry, and does (`entriesRemoved`): no path and
    /// no bookmark of a removed file stays in its defaults. If the file is
    /// open, its document goes to the same policy a clear uses, so its close
    /// does not move it to the top of the list.
    ///
    /// Both spellings of the file count (a symlinked folder, another letter
    /// case). Everything known without touching the file happens at once:
    /// the row's key and the spellings a window resolved. Otherwise the
    /// clicked URL is resolved once, off the main thread, and its canonical
    /// key is added when the answer comes, under THE rule
    /// (`LateAnswerCheck.mayHide`: a clear, or an opening of the file in
    /// either spelling, since the click wins).
    func remove(_ url: URL) {
        let url = Self.entryURL(url)
        let keys = knownKeys(url)
        hide(keys)
        guard keys.count == 1, !isCanonicalKnown(keys[0]) else { return }
        resolveLater(url) { [weak self] path, since in
            guard let self, let path else { return }
            let canonicalKey = Self.fileKey(path: path)
            guard canonicalKey != keys[0], since.mayHide([keys[0], canonicalKey]) else { return }
            self.hide([canonicalKey])
        }
    }

    /// The sidebar's "Clear list" and the Open Recent repair's Clear Menu:
    /// asks AppKit to clear, which runs `systemListWillClear()` through the
    /// clear gate. Without the gate (or if AppKit's clear did not pass
    /// through it) the policy runs here instead, after the system clear: one
    /// clear, one run.
    func clear() {
        let handled = clearsHandled
        environment.clearSystem()
        if clearsHandled == handled {
            systemListWillClear()
        }
    }

    /// THE clear policy, for every clear of the system list whoever asked:
    /// the session list is emptied and the documents open now are never noted
    /// again by AppKit (their close, a quit). Windows already open stay
    /// remembered, so the session list does not take them back either. The
    /// removed rows are forgotten: there is nothing left to hide. Every
    /// answer still to come is outdated (THE rule).
    func systemListWillClear() {
        clearsHandled += 1
        notePolicy.refuse(environment.openDocuments())
        documents.removeAll()
        rowOwners.removeAll()
        pendingAnswers.removeAll()
        setRemovedKeys([])
        // Every remembered reading place too, for every clear: the
        // sidebar's, Clear Menu's, AppKit's own through the gate.
        environment.readingPlaces?.forgetAll()
    }

    /// The only writer of the removed rows: capped oldest first, persisted
    /// only when the keys change (an empty list removes the defaults key).
    private func setRemovedKeys(_ keys: [UInt64]) {
        let capped = Array(keys.suffix(Self.maxRemovedKeys))
        guard capped != removedOrder else { return }
        removedOrder = capped
        removedKeys = Set(capped)
        #if DEBUG
        removedKeysWrites += 1
        #endif
        if capped.isEmpty {
            environment.defaults.removeObject(forKey: Self.removedKeysDefaultsKey)
        } else {
            environment.defaults.set(capped.map { Int64(bitPattern: $0) }, forKey: Self.removedKeysDefaultsKey)
        }
    }

    /// Asks for `url`'s canonical path off the main thread. `answer` gets
    /// the path and what happened to the lists since this call (THE rule
    /// for every late answer, `LateAnswerCheck`); after a clear it gets a
    /// check that allows nothing.
    private func resolveLater(_ url: URL,
                              _ answer: @escaping @MainActor (_ path: String?, _ since: LateAnswerCheck) -> Void) {
        let ticket = UUID()
        pendingAnswers[ticket] = LateAnswerCheck()
        environment.resolveCanonicalPath(url) { [weak self] path in
            guard let self else { return }
            answer(path, self.pendingAnswers.removeValue(forKey: ticket) ?? LateAnswerCheck(cleared: true))
        }
    }

    /// Reports a list change to every answer still to come.
    private func noteChange(opened: [String] = [], removed: [String] = []) {
        for ticket in pendingAnswers.keys {
            pendingAnswers[ticket]?.opened.formUnion(opened)
            pendingAnswers[ticket]?.removed.formUnion(removed)
        }
    }

    /// Off the session list and into the removed rows, for these keys: their
    /// rows (and their owners), the open documents showing them (refused),
    /// their hashes; the sandboxed build's own entries of them go, path and
    /// bookmark (`entriesRemoved`), so only the hash is kept.
    private func hide(_ keys: [String]) {
        noteChange(removed: keys)
        documents.removeAll { keys.contains(Self.fileKey($0)) }
        for key in keys { rowOwners[key] = nil }
        notePolicy.refuse(openDocuments(matching: keys))
        let hashes = keys.map(StableHash.fnv1a64)
        setRemovedKeys(removedOrder.filter { !hashes.contains($0) } + hashes)
        environment.entriesRemoved(keys)
        // And the file's remembered reading place, in every spelling known.
        environment.readingPlaces?.forget(fileKeys: keys)
    }

    /// The open documents that match `keys` and that the policy refuses.
    private func refusedDocuments(matching keys: [String]) -> [AnyObject] {
        openDocuments(matching: keys).filter { !notePolicy.allowsNote(for: $0) }
    }

    /// Releases these refused documents and lists their file as `url`. The
    /// row's owner is the newest window (opened or renamed last) that shows
    /// the file in any of its spellings: `keys` come from `knownKeys`, which
    /// holds a window's own key whenever its canonical key matches, so a
    /// window on `link/x` owns the row re-opened as `real/x`. AppKit opens a
    /// file once, so an older token of that name is a closed window.
    private func reopen(_ refused: [AnyObject], as url: URL, keys: [String]) {
        notePolicy.release(refused)
        // Its window may remember its reading place again.
        environment.readingPlaces?.release(fileKeys: keys)
        let owner = rememberedOrder.last { rememberedWindows[$0].map { keys.contains($0.key) } ?? false }
        register(url, owner: owner)
    }

    /// The open documents that show the file of `url` (any spelling known,
    /// no file touched: a view's own URL is its document's).
    private func openDocuments(at url: URL) -> [AnyObject] {
        let key = Self.fileKey(url)
        return environment.openDocuments().filter { documentKeys($0).contains(key) }
    }

    /// The open documents whose file matches one of `keys` in any of ITS
    /// known spellings. No file is touched.
    private func openDocuments(matching keys: [String]) -> [AnyObject] {
        environment.openDocuments().filter { document in
            documentKeys(document).contains { keys.contains($0) }
        }
    }

    /// An open document's known keys (`knownKeys` of its file URL).
    private func documentKeys(_ document: AnyObject) -> [String] {
        environment.fileURL(document).map(knownKeys) ?? []
    }

    /// The keys of a file known WITHOUT touching it: its `fileKey`, and every
    /// spelling a window resolved for it (a window that shows it in another
    /// spelling counts too: its own key and its canonical one).
    private func knownKeys(_ url: URL) -> [String] {
        let key = Self.fileKey(url)
        var keys = [key]
        for record in rememberedWindows.values where record.key == key || record.canonicalKey == key {
            for spelling in [record.key, record.canonicalKey].compactMap({ $0 }) where !keys.contains(spelling) {
                keys.append(spelling)
            }
        }
        return keys
    }

    /// A window that shows this file has resolved its canonical spelling.
    private func isCanonicalKnown(_ key: String) -> Bool {
        rememberedWindows.values.contains { $0.canonicalKey != nil && ($0.key == key || $0.canonicalKey == key) }
    }

    /// Resolves the canonical spelling of `window`'s file once, off the main
    /// thread. The answer is a fact about the file and is always kept while
    /// the window still shows that URL (a rename meanwhile resolves again).
    /// When it differs and the window owns its row, the row stands for the
    /// file in both spellings: the other spelling's removed key goes (an
    /// opening forgets both) and a second row of the same file goes — under
    /// THE rule (`mayShow`: not after a clear or a remove since).
    private func resolveCanonical(of window: UUID) {
        guard let url = rememberedWindows[window]?.url else { return }
        resolveLater(url) { [weak self] path, since in
            guard let self, var record = self.rememberedWindows[window], record.url == url else { return }
            // Unreadable: no other spelling is known, and a click will not ask again.
            let canonicalKey = path.map { Self.fileKey(path: $0) } ?? record.key
            record.canonicalKey = canonicalKey
            self.rememberedWindows[window] = record
            guard canonicalKey != record.key, self.rowOwners[record.key] == window,
                  since.mayShow([record.key, canonicalKey]) else { return }
            self.noteChange(opened: [canonicalKey])
            self.setRemovedKeys(self.removedOrder.filter { $0 != StableHash.fnv1a64(canonicalKey) })
            self.documents.removeAll { Self.fileKey($0) == canonicalKey }
            self.rowOwners[canonicalKey] = nil
        }
    }

    /// An opening of `url` (in the entry form). Duplicates are moved to the
    /// top; the list is capped at `maxEntries`. A removed file opened again
    /// is shown again (its keys go, in every spelling known now; the
    /// canonical one also when it is resolved). The row's owner is the
    /// window that shows it. A document inside the app's bundle (Help ▸
    /// Acknowledgements, `BundledDocuments`) is never listed: this is the one
    /// place a row is added and the system list is told, for a window's
    /// opening and for an explicit open again alike.
    private func register(_ url: URL, owner: UUID?) {
        guard !BundledDocuments.contains(url) else { return }
        let keys = knownKeys(url)
        noteChange(opened: keys)
        let hashes = keys.map(StableHash.fnv1a64)
        setRemovedKeys(removedOrder.filter { !hashes.contains($0) })
        documents.removeAll { keys.contains(Self.fileKey($0)) }
        documents.insert(url, at: 0)
        if documents.count > Self.maxEntries {
            documents = Array(documents.prefix(Self.maxEntries))
        }
        for key in keys { rowOwners[key] = nil }
        if let owner { rowOwners[Self.fileKey(url)] = owner }
        let listed = Set(documents.map(Self.fileKey))
        rowOwners = rowOwners.filter { listed.contains($0.key) }
        environment.noteSystem(url)
    }

    /// True when `window` was not remembered yet (and is now, with the file
    /// its view shows, in the entry form).
    private func remember(_ window: UUID, showing url: URL) -> Bool {
        guard rememberedWindows[window] == nil else { return false }
        rememberedWindows[window] = WindowRecord(url: url, key: Self.fileKey(url), canonicalKey: nil)
        rememberedOrder.append(window)
        if rememberedOrder.count > Self.maxRememberedWindows {
            rememberedWindows.removeValue(forKey: rememberedOrder.removeFirst())
        }
        return true
    }
}

#if DEBUG
extension RecentDocumentsStore {
    /// Windows remembered right now (tests read it to prove the cap).
    var rememberedWindowCount: Int { rememberedWindows.count }
    /// Removed rows remembered right now (tests).
    var removedKeyCount: Int { removedOrder.count }
}
#endif

extension RecentDocumentsStore.Environment {
    /// The app's environment: the system's list in the unsandboxed build
    /// (exactly as 1.18.0), the own list in the sandboxed one. The process
    /// is asked here once; tests pass the switch to `forBuild`.
    @MainActor
    static var appKit: Self {
        forBuild(isSandboxed: SandboxAccessManager.isSandboxed, system: .systemList,
                 ownList: .shared, access: .shared, launchGate: .shared, restoration: .shared)
    }

    /// THE switch between the two builds' recent lists (1.18.1).
    ///
    /// Unsandboxed: `system`, untouched (the own list and the access ledger
    /// are never created).
    ///
    /// Sandboxed: the own list stands where the system's list stood —
    /// - `systemRecents` = its stored paths (no file touched);
    /// - `noteSystem` = a note on it;
    /// - `clearSystem` = it emptied AND AppKit's clear still sent (that runs
    ///   the clear gate, the ONE clear policy, and empties whatever an older
    ///   version left on the system's list);
    /// - the note gate: a note the store's policy allows (not refused, not
    ///   bundled) goes on the own list with the document's file, and AppKit's
    ///   ORIGINAL `noteNewRecentDocument:` never runs (its note would make the
    ///   system's read-write bookmark: the mark). A refused note stays
    ///   refused. The gate itself is in place from `QuickMDApp.init` on
    ///   (`launchGate`, installed by `installLaunchNoteGate`): the notes it
    ///   held until now (a document opened or restored at launch) go through
    ///   this step first, then every later one;
    /// - the clear gate empties the own list too (AppKit's own Clear Menu,
    ///   wherever one is left), except while the migration empties the
    ///   system's list (`OwnRecentList.isMigrating`): no clear policy then;
    /// - `fileMoved` moves the own entry (when it is the file's) and the
    ///   opener's access; `migrateSystemList` ends the launch for the own
    ///   list (its cap) and moves the system's list once;
    /// - `entriesRemoved` drops a removed row's own entry, `dropGone` the
    ///   entries whose file is gone: after a failed open at once; at launch
    ///   once window restoration is over (`restoration`, observed from
    ///   `QuickMDApp.init`; nil: at once), sparing the files the open
    ///   documents show when its answer comes.
    @MainActor
    static func forBuild(isSandboxed: Bool, system: Self,
                         ownList: @autoclosure () -> OwnRecentList,
                         access: @autoclosure () -> RecentFileAccess,
                         launchGate: @autoclosure () -> LaunchNoteGate? = nil,
                         restoration: @autoclosure () -> RestoredWindowsWait? = nil) -> Self {
        guard isSandboxed else { return system }
        let own = ownList()
        let access = access()
        let launchGate = launchGate()
        let restoration = restoration()
        let fileURL = system.fileURL
        let noteOnOwnList: @MainActor (AnyObject) -> Void = { document in
            if let url = fileURL(document) { own.note(url) }
        }
        var environment = system
        environment.systemRecents = { own.urls }
        environment.noteSystem = { own.note($0) }
        environment.clearSystem = {
            own.removeAll()
            system.clearSystem()
        }
        environment.installGates = { allowsNote, willClear, openedAgain in
            let noteStep: (AnyObject?) -> Bool = { document in
                guard let document, allowsNote(document) else { return false }
                // AppKit notes on the main thread (measured); anything
                // else catches up there.
                if Thread.isMainThread {
                    MainActor.assumeIsolated { noteOnOwnList(document) }
                } else {
                    Task { @MainActor in noteOnOwnList(document) }
                }
                return false
            }
            // The gate in place since launch now asks this step. The
            // install below then finds the method replaced already and
            // keeps that gate (`ObjCMethodGate` replaces a method once);
            // without it (not installed at launch), it installs this step.
            launchGate?.adopt(noteStep)
            return system.installGates(
                noteStep,
                {
                    guard !own.isMigrating else { return }
                    own.removeAll()
                    willClear()
                },
                openedAgain)
        }
        environment.fileMoved = { oldKeys, new, entryFollows in
            access.fileMoved(fromKeys: oldKeys, to: new)
            if entryFollows { own.move(fromKeys: oldKeys, to: new) }
        }
        environment.migrateSystemList = { isRemoved, listed in
            own.launchDidEnd()
            own.migrateOnce(from: system.systemRecents, skipping: isRemoved, clearSystemList: system.clearSystem,
                            listed: listed)
        }
        environment.entriesRemoved = { own.remove(keys: $0) }
        environment.dropGone = { url, dropped in
            if let url {
                own.dropIfGone(url, dropped)
            } else {
                // The documents open when the answer comes (a restored
                // window among them) keep their entries.
                let pass: @MainActor () -> Void = {
                    own.dropGoneEntriesAtLaunch(sparing: { system.openDocuments().compactMap { fileURL($0) } }, dropped)
                }
                guard let restoration else { return pass() }
                restoration.whenOver {
                    // AppKit posts the end of restoration on the main thread
                    // (measured); anything else catches up there.
                    if Thread.isMainThread {
                        MainActor.assumeIsolated { pass() }
                    } else {
                        Task { @MainActor in pass() }
                    }
                }
            }
        }
        return environment
    }

    /// The system's list and documents through the document controller
    /// SwiftUI installs (the unsandboxed build's whole environment, and the
    /// AppKit side of the sandboxed one).
    static var systemList: Self {
        Self(
            systemRecents: { NSDocumentController.shared.recentDocumentURLs },
            noteSystem: { NSDocumentController.shared.noteNewRecentDocumentURL($0) },
            clearSystem: { NSDocumentController.shared.clearRecentDocuments(nil) },
            openDocuments: { NSDocumentController.shared.documents },
            fileURL: { ($0 as? NSDocument)?.fileURL },
            installGates: { allowsNote, willClear, openedAgain in
                // On the class that implements each method, found from the
                // controller's own class (for the two recent-list methods
                // NSDocumentController itself: SwiftUI's
                // PlatformDocumentController overrides neither; the open
                // funnel is observed wherever the chain implements it).
                guard let controllerClass = object_getClass(NSDocumentController.shared) else {
                    recentsLog.error("Recent list gates not installed: no document controller class")
                    return .init(notes: false, clears: false, opens: false)
                }
                let notes = ObjCMethodGate.install(
                    #selector(NSDocumentController.noteNewRecentDocument(_:)),
                    on: controllerClass, before: allowsNote)
                let clears = ObjCMethodGate.install(
                    #selector(NSDocumentController.clearRecentDocuments(_:)),
                    on: controllerClass) { _ in
                        // AppKit clears on the main thread (a menu action,
                        // our own call); anything else catches up there.
                        if Thread.isMainThread {
                            MainActor.assumeIsolated { willClear() }
                        } else {
                            Task { @MainActor in willClear() }
                        }
                        return true
                    }
                let opens = ObjCMethodGate.installAlreadyOpenObserver(
                    #selector(NSDocumentController.openDocument(withContentsOf:display:completionHandler:)),
                    on: controllerClass) { document in
                        // AppKit completes an open on the main thread.
                        if Thread.isMainThread {
                            MainActor.assumeIsolated { openedAgain(document) }
                        } else {
                            Task { @MainActor in openedAgain(document) }
                        }
                    }
                // Cold path, once per process: Release logs it too.
                if !opens {
                    recentsLog.error("Recent list open gate not installed: openDocumentWithContentsOfURL:display:completionHandler: not found or of another shape; a removed or cleared open document opened again from outside is not listed")
                }
                if !notes {
                    recentsLog.error("Recent list note gate not installed: noteNewRecentDocument: not found or of another shape; documents open at a clear are listed again when they close, and the sandboxed (App Store) build lets AppKit note every document on the system's recent list, which makes macOS mark the file with com.apple.quarantine again")
                }
                if !clears {
                    recentsLog.error("Recent list clear gate not installed: clearRecentDocuments: not found or of another shape; the system's own Clear Menu does not clear the sidebar")
                }
                return .init(notes: notes, clears: clears, opens: opens)
            },
            defaults: .standard,
            resolveCanonicalPath: { url, done in RecentDocumentsStore.resolveCanonicalPath(url, done) },
            readingPlaces: .shared)
    }
}

extension RecentDocumentsStore {
    /// The sandboxed build's note gate, from `QuickMDApp.init` on (1.18.1):
    /// AppKit's `noteNewRecentDocument:` is replaced on
    /// `NSDocumentController` itself — the CLASS, so the shared controller is
    /// not touched before launch ends (constraint 32) — before any document
    /// can be opened. Why: Apple documents `application:openFiles:` (the
    /// launch document) before `applicationDidFinishLaunching:`, where the
    /// store's gates go in, and AppKit notes a document when it joins the
    /// controller; one note on the system's list is enough to mark the file.
    /// On macOS 27.2.1 no note came before it (measured: a document given at
    /// launch, a restored window); macOS 13 to 26 cannot be measured here,
    /// so the gate holds whatever comes earlier. Until the
    /// store adopts it (`Environment.forBuild`) the gate holds every note
    /// and AppKit's original never runs. The unsandboxed build installs
    /// nothing here (its gates go in at launch end, as in 1.18.0), and
    /// evaluates neither the class nor the gate: both are autoclosures, so a
    /// default argument is never evaluated before the check (`App.init` also
    /// calls this only in the sandboxed build). Returns whether the gate is
    /// in place.
    @discardableResult
    nonisolated static func installLaunchNoteGate(isSandboxed: Bool,
                                                  on cls: @autoclosure () -> AnyClass = NSDocumentController.self,
                                                  gate: @autoclosure () -> LaunchNoteGate = .shared) -> Bool {
        guard isSandboxed else { return false }
        let installed = gate().install(#selector(NSDocumentController.noteNewRecentDocument(_:)), on: cls())
        // Cold path, once per process: Release logs it too.
        if !installed {
            recentsLog.error("Recent list note gate not installed at launch: noteNewRecentDocument: not found or of another shape; this sandboxed (App Store) build would let AppKit note documents on the system's recent list, which makes macOS mark each file with com.apple.quarantine")
        }
        return installed
    }
}

/// The end of window restoration at launch, for the sandboxed build's launch
/// pass over the own recent list (`RecentDocumentsStore.dropGoneEntries`,
/// through `Environment.forBuild`), which spares the files the open
/// documents show: a restored window's document must be open by then.
///
/// Why it waits (measured on macOS 27.2.1, sandboxed copy, timeline): AppKit
/// asks a window's restoration class BEFORE `applicationDidFinishLaunching`,
/// but the document comes back asynchronously (`DocumentWindowRestorer`
/// resolves its bookmark off the main thread, then reopens it) and joined
/// the controller about 0.1 s after launch ended, AFTER the pass's answer
/// (which dropped the entry of a window restored from the Trash; the
/// document's own note then listed it again, a new bookmark made). AppKit posts
/// `NSApplication.didFinishRestoringWindowsNotification` once every
/// restoration answered (about 15 ms after the last), and BEFORE
/// `applicationDidFinishLaunching` when there is nothing to restore (no
/// saved state, the state ignored, windows not kept): measured in all four,
/// as `WindowTabbing.watchRestorationAtLaunch` found on 27.2. So it is
/// observed from `QuickMDApp.init`, before anything is restored, and the
/// pass runs once both happened. Were it never posted, the pass would not
/// run in that session: a gone entry would leave only after a failed click
/// (`dropIfGone`); nothing else depends on it. Thread-safe (a lock); the
/// work runs outside it.
final class RestoredWindowsWait: @unchecked Sendable {
    static let shared = RestoredWindowsWait()

    private let lock = NSLock()
    private var isOver = false
    private var waiting: [() -> Void] = []
    private var token: NSObjectProtocol?

    /// Listens for the end of restoration, once (`QuickMDApp.init`, the
    /// sandboxed build only). `center`: the tests' seam.
    func observe(center: NotificationCenter = .default) {
        lock.lock()
        defer { lock.unlock() }
        guard token == nil, !isOver else { return }
        token = center.addObserver(forName: NSApplication.didFinishRestoringWindowsNotification, object: nil,
                                   queue: nil) { [weak self] _ in
            self?.restorationEnded(center: center)
        }
    }

    /// Runs `work` once restoration is over: at once when it is, otherwise
    /// right after the notification, on the thread that posts it.
    func whenOver(_ work: @escaping () -> Void) {
        lock.lock()
        guard isOver else {
            waiting.append(work)
            lock.unlock()
            return
        }
        lock.unlock()
        work()
    }

    private func restorationEnded(center: NotificationCenter) {
        lock.lock()
        guard !isOver else {
            lock.unlock()
            return
        }
        isOver = true
        let work = waiting
        waiting = []
        let token = self.token
        self.token = nil
        lock.unlock()
        if let token { center.removeObserver(token) }
        work.forEach { $0() }
    }
}

/// Where `Environment.appKit` resolves canonical paths (see there).
private let canonicalPathQueue = DispatchQueue(label: "pl.falami.studio.QuickMD.recent-canonical-path", qos: .utility)

extension RecentDocumentsStore {
    /// The recent list's resolution queue (`resolveCanonicalPath`).
    nonisolated static var resolutionQueue: DispatchQueue { canonicalPathQueue }
}
