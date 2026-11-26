import SwiftUI
import AppKit
import os

private let recentsLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "RecentDocuments")

/// Observable store tracking the list of documents opened in this app session.
/// Seeded from the system's recent list (`NSDocumentController.recentDocumentURLs`)
/// so the list survives relaunches (the system manages sandbox access for those
/// entries via the powerbox extension that ships with each recent document).
///
/// The rule (owner, D17): after a clear both lists STAY cleared. A document is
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
/// policy; the system list is never rebuilt.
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
        /// Puts the two steps in front of AppKit's funnels: `allowsNote`
        /// before every `noteNewRecentDocument:`, `willClear` before every
        /// `clearRecentDocuments:`. Each false = that gate is not installed
        /// (AppKit behaves as before 1.17 there).
        var installGates: @MainActor (_ allowsNote: @escaping (AnyObject?) -> Bool,
                                      _ willClear: @escaping @MainActor () -> Void) -> Gates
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
    }

    /// What the store knows of a window: the file it shows, that file's
    /// `fileKey`, and the key of its canonical spelling once resolved (nil
    /// until the answer comes; the file's own key when it could not be read,
    /// so a click does not ask again).
    private struct WindowRecord {
        var url: URL
        var key: String
        var canonicalKey: String?
    }

    /// Which gates are in place.
    struct Gates: Equatable {
        var notes: Bool
        var clears: Bool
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
    /// Remove clicks whose canonical path is still being resolved, each with
    /// the keys opened since the click: an opening meanwhile (in either
    /// spelling) wins over the late answer. Emptied by a clear (a late answer
    /// then adds nothing).
    private var pendingRemovals: [UUID: Set<String>] = [:]
    /// nil until `installGates()` ran, then what it installed.
    private(set) var gates: Gates?
    /// Clears that ran the clear policy (tests: one clear = one run).
    private(set) var clearsHandled = 0
    /// The removed rows' keys, oldest first, and as a set for the filter.
    /// Read once (init), written only when they change.
    private var removedOrder: [UInt64] = []
    private var removedKeys: Set<UInt64> = []
    /// Writes of the removed keys so far (tests: only on a change).
    private(set) var removedKeysWrites = 0

    /// Windows remembered right now (tests read it to prove the cap).
    var rememberedWindowCount: Int { rememberedWindows.count }
    /// Removed rows remembered right now (tests).
    var removedKeyCount: Int { removedOrder.count }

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
    /// 1. `.` and `..` segments removed as written (lexically; across a
    ///    symlinked folder `..` can name another file, so a URL that still
    ///    has `..` is resolved at the reader's action instead, see
    ///    `noteOpenedAgain`);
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
        var segments: [Substring] = []
        for segment in text.split(separator: "/", omittingEmptySubsequences: true) {
            switch segment {
            case ".": continue
            case "..": if !segments.isEmpty { segments.removeLast() }
            default: segments.append(segment)
            }
        }
        var path = "/" + segments.joined(separator: "/")
        for link in ["/tmp", "/var", "/etc"] {
            let target = "/private" + link
            if path == target || path.hasPrefix(target + "/") {
                path.removeFirst("/private".count)
                break
            }
        }
        return path.decomposedStringWithCanonicalMapping
    }

    /// The path still has a `..` segment (a link's target can).
    nonisolated static func hasParentSegment(_ url: URL) -> Bool {
        url.path.split(separator: "/").contains("..")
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
        return system.filter { !removedKeys.contains(Self.removalKey(for: $0)) }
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

    /// The system's list as the session list holds it: standardized, one
    /// entry per file (`fileKey`; the first, i.e. the newest), capped.
    private static func seed(_ urls: [URL]) -> [URL] {
        var seen = Set<String>()
        var result: [URL] = []
        for url in urls {
            guard seen.insert(fileKey(url)).inserted else { continue }
            result.append(url.standardizedFileURL)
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
        gates = environment.installGates(
            { policy.allowsNote(for: $0) },
            { [weak self] in self?.systemListWillClear() })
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
    /// opening: released, and listed on both lists. (The same open from
    /// Finder or `open` never reaches our code: a recorded limit.)
    ///
    /// The open documents are matched by the keys their windows resolved
    /// when they opened (`knownKeys`: no file touched). Only when that finds
    /// nothing is the clicked URL itself resolved, once and off the main
    /// thread. A URL with a `..` segment (a link's target) is never keyed as
    /// written: across a symlinked folder `..` names another file than its
    /// lexical form, so only its resolved spelling counts. This step was
    /// never part of the click: it runs when LaunchServices reports the open
    /// back, so the hop adds no new kind of delay.
    func noteOpenedAgain(_ url: URL) {
        guard notePolicy.refusedCount > 0 else { return }
        if !Self.hasParentSegment(url), reopenRefused(matching: knownKeys(url), as: url) { return }
        environment.resolveCanonicalPath(url) { [weak self] path in
            guard let self, let path else { return }
            let resolved = URL(fileURLWithPath: path, isDirectory: false)
            _ = self.reopenRefused(matching: self.knownKeys(resolved), as: resolved)
        }
    }

    /// The file of `window`'s document was renamed or moved (its view's
    /// `documentURL` changed to `new`). The row is found through what the
    /// store knows of that window, never by standardizing the old path (it
    /// no longer exists), and only the row THIS window owns is renamed
    /// (`rowOwners`): after a Finder "Replace" two windows may have shown one
    /// name, and the replaced one following its file to the Trash must not
    /// rename the other's row. The listed entry follows IN PLACE; a file that
    /// is not listed (a cleared one included) is not added, and the window's
    /// token is left alone.
    /// The system's entry is a bookmark and follows the file by itself
    /// (measured), so the removed keys follow too:
    /// - a REMOVED file's key moves to the new name (else its entry would
    ///   come back under that name);
    /// - a file that was not removed takes the new name's key out of the
    ///   removed rows (the reader's open file now has that name).
    func documentMoved(window: UUID, to new: URL) {
        guard var record = rememberedWindows[window] else { return }
        let oldKey = record.key
        let newKey = Self.fileKey(new)
        record.url = new
        record.key = newKey
        record.canonicalKey = nil
        rememberedWindows[window] = record
        // Also for another spelling of the same name (the early return below).
        defer { resolveCanonical(of: window) }
        if let index = rememberedOrder.firstIndex(of: window) {
            rememberedOrder.append(rememberedOrder.remove(at: index))
        }
        guard oldKey != newKey else { return }
        let oldHash = StableHash.fnv1a64(oldKey)
        let newHash = StableHash.fnv1a64(newKey)
        if removedKeys.contains(oldHash) {
            // In place; the new key once.
            setRemovedKeys(removedOrder.compactMap { key in
                key == oldHash ? newHash : (key == newHash ? nil : key)
            })
        } else {
            setRemovedKeys(removedOrder.filter { $0 != newHash })
        }
        if rowOwners[oldKey] == window,
           let index = documents.firstIndex(where: { Self.fileKey($0) == oldKey }) {
            var moved = documents
            moved[index] = new.standardizedFileURL
            // The new name listed before (another file had it): no duplicate.
            documents = moved.enumerated()
                .filter { $0.offset == index || Self.fileKey($0.element) != newKey }
                .map(\.element)
            rowOwners[oldKey] = nil
            rowOwners[newKey] = window
        }
    }

    /// The sidebar's per-row remove: off the session list, and its key goes
    /// to the removed rows, so the one filter hides it from the seed of
    /// every later launch and from our Open Recent until the file is opened
    /// again or the list is cleared. The system list itself is never rebuilt
    /// (`remove` never calls `clearSystem`): AppKit has no call that removes
    /// one entry, and emptying it and noting the rest again lost entries in
    /// the GUI (the oldest re-noted one, both builds; a standalone AppKit
    /// probe confirmed the sequence is not reliable). If the file is open,
    /// its document goes to the same policy a clear uses, so its close does
    /// not move it to the top of the system list.
    ///
    /// Both spellings of the file count (a symlinked folder, another letter
    /// case). Everything known without touching the file happens at once:
    /// the row's key and, for an open file, the canonical key its window
    /// resolved. Otherwise the clicked URL is resolved once, off the main
    /// thread, and its canonical key is added when the answer comes, unless
    /// the file was opened again or the list cleared meanwhile.
    func remove(_ url: URL) {
        let keys = knownKeys(url)
        hide(keys)
        // Spec T2c (O2): forget this file's remembered reading position here.
        guard keys.count == 1, !isCanonicalKnown(keys[0]) else { return }
        let rowHash = StableHash.fnv1a64(keys[0])
        let click = UUID()
        pendingRemovals[click] = []
        environment.resolveCanonicalPath(url) { [weak self] path in
            guard let self, let openedSince = self.pendingRemovals.removeValue(forKey: click),
                  let path, self.removedKeys.contains(rowHash) else { return }
            let canonicalKey = Self.fileKey(URL(fileURLWithPath: path, isDirectory: false))
            guard canonicalKey != keys[0], !openedSince.contains(canonicalKey) else { return }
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
    /// removed rows are forgotten: there is nothing left to hide.
    func systemListWillClear() {
        clearsHandled += 1
        notePolicy.refuse(environment.openDocuments())
        documents.removeAll()
        rowOwners.removeAll()
        pendingRemovals.removeAll()
        setRemovedKeys([])
        // Spec T2c (O2): forget every remembered reading position here.
    }

    /// The only writer of the removed rows: capped oldest first, persisted
    /// only when the keys change (an empty list removes the defaults key).
    private func setRemovedKeys(_ keys: [UInt64]) {
        let capped = Array(keys.suffix(Self.maxRemovedKeys))
        guard capped != removedOrder else { return }
        removedOrder = capped
        removedKeys = Set(capped)
        removedKeysWrites += 1
        if capped.isEmpty {
            environment.defaults.removeObject(forKey: Self.removedKeysDefaultsKey)
        } else {
            environment.defaults.set(capped.map { Int64(bitPattern: $0) }, forKey: Self.removedKeysDefaultsKey)
        }
    }

    /// Off the session list and into the removed rows, for these keys: their
    /// rows (and their owners), the open documents showing them (refused),
    /// their hashes.
    private func hide(_ keys: [String]) {
        documents.removeAll { keys.contains(Self.fileKey($0)) }
        for key in keys { rowOwners[key] = nil }
        notePolicy.refuse(openDocuments(matching: keys))
        let hashes = keys.map(StableHash.fnv1a64)
        setRemovedKeys(removedOrder.filter { !hashes.contains($0) } + hashes)
    }

    /// Releases and lists the refused open documents that match `keys`;
    /// true when there was one. The window showing it owns the row.
    private func reopenRefused(matching keys: [String], as url: URL) -> Bool {
        let refused = openDocuments(matching: keys).filter { !notePolicy.allowsNote(for: $0) }
        guard !refused.isEmpty else { return false }
        notePolicy.release(refused)
        // The newest window (opened or renamed last) showing the file: AppKit
        // opens a file once, so an older token of that name is a closed window.
        let owner = rememberedOrder.last { rememberedWindows[$0].map { keys.contains($0.key) } ?? false }
        register(url, owner: owner)
        return true
    }

    /// The open documents that show the file of `url` (`fileKey`, no file
    /// touched: a view's own URL is its document's).
    private func openDocuments(at url: URL) -> [AnyObject] {
        let key = Self.fileKey(url)
        return environment.openDocuments().filter { environment.fileURL($0).map(Self.fileKey) == key }
    }

    /// The open documents whose file matches one of `keys` in either of ITS
    /// known spellings (`knownKeys`). No file is touched.
    private func openDocuments(matching keys: [String]) -> [AnyObject] {
        environment.openDocuments().filter { document in
            guard let url = environment.fileURL(document) else { return false }
            return knownKeys(url).contains { keys.contains($0) }
        }
    }

    /// The keys of a file known WITHOUT touching it: its `fileKey`, and the
    /// canonical key a window resolved when it opened (or renamed) that
    /// file.
    private func knownKeys(_ url: URL) -> [String] {
        let key = Self.fileKey(url)
        guard let canonical = rememberedWindows.values.first(where: { $0.key == key && $0.canonicalKey != nil })?
            .canonicalKey, canonical != key else { return [key] }
        return [key, canonical]
    }

    /// A window that shows this file has resolved its canonical spelling.
    private func isCanonicalKnown(_ key: String) -> Bool {
        rememberedWindows.values.contains { $0.key == key && $0.canonicalKey != nil }
    }

    /// Resolves the canonical spelling of `window`'s file once, off the main
    /// thread. When it differs and the window still shows that file and owns
    /// its row, the row stands for the file in both spellings: the other
    /// spelling's removed key goes (an opening forgets both) and a second row
    /// of the same file goes. A rename meanwhile resolves again.
    private func resolveCanonical(of window: UUID) {
        guard let url = rememberedWindows[window]?.url else { return }
        environment.resolveCanonicalPath(url) { [weak self] path in
            guard let self, var record = self.rememberedWindows[window], record.url == url else { return }
            // Unreadable: no other spelling is known, and a click will not ask again.
            let canonicalKey = path.map { Self.fileKey(URL(fileURLWithPath: $0, isDirectory: false)) } ?? record.key
            record.canonicalKey = canonicalKey
            self.rememberedWindows[window] = record
            guard canonicalKey != record.key, self.rowOwners[record.key] == window else { return }
            self.setRemovedKeys(self.removedOrder.filter { $0 != StableHash.fnv1a64(canonicalKey) })
            self.documents.removeAll { Self.fileKey($0) == canonicalKey }
            self.rowOwners[canonicalKey] = nil
        }
    }

    /// An opening. Duplicates are moved to the top; the list is capped at
    /// `maxEntries`. A removed file opened again is shown again (its keys
    /// go, in every spelling known now; the canonical one also when it is
    /// resolved). The row's owner is the window that shows it.
    private func register(_ url: URL, owner: UUID?) {
        let std = url.standardizedFileURL
        let keys = knownKeys(url)
        let hashes = keys.map(StableHash.fnv1a64)
        setRemovedKeys(removedOrder.filter { !hashes.contains($0) })
        documents.removeAll { keys.contains(Self.fileKey($0)) }
        documents.insert(std, at: 0)
        if documents.count > Self.maxEntries {
            documents = Array(documents.prefix(Self.maxEntries))
        }
        for click in pendingRemovals.keys { pendingRemovals[click]?.formUnion(keys) }
        for key in keys { rowOwners[key] = nil }
        if let owner { rowOwners[Self.fileKey(std)] = owner }
        let listed = Set(documents.map(Self.fileKey))
        rowOwners = rowOwners.filter { listed.contains($0.key) }
        environment.noteSystem(std)
    }

    /// True when `window` was not remembered yet (and is now, with the file
    /// its view shows).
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

extension RecentDocumentsStore.Environment {
    /// The system's list and documents through the document controller
    /// SwiftUI installs.
    static var appKit: Self {
        Self(
            systemRecents: { NSDocumentController.shared.recentDocumentURLs },
            noteSystem: { NSDocumentController.shared.noteNewRecentDocumentURL($0) },
            clearSystem: { NSDocumentController.shared.clearRecentDocuments(nil) },
            openDocuments: { NSDocumentController.shared.documents },
            fileURL: { ($0 as? NSDocument)?.fileURL },
            installGates: { allowsNote, willClear in
                // On the class that implements each method, found from the
                // controller's own class (today NSDocumentController itself:
                // SwiftUI's PlatformDocumentController overrides neither).
                guard let controllerClass = object_getClass(NSDocumentController.shared) else {
                    recentsLog.error("Recent list gates not installed: no document controller class")
                    return .init(notes: false, clears: false)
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
                // Cold path, once per process: Release logs it too.
                if !notes {
                    recentsLog.error("Recent list note gate not installed: noteNewRecentDocument: not found or of another shape; documents open at a clear are listed again when they close")
                }
                if !clears {
                    recentsLog.error("Recent list clear gate not installed: clearRecentDocuments: not found or of another shape; the system's own Clear Menu does not clear the sidebar")
                }
                return .init(notes: notes, clears: clears)
            },
            defaults: .standard,
            resolveCanonicalPath: { url, done in
                // One serial utility queue: a share that went away holds
                // this queue until its timeout, never the main thread, and
                // never more than one thread of the pool. Answers are only
                // hints (each completion checks the state again).
                canonicalPathQueue.async {
                    let path = try? url.resourceValues(forKeys: [.canonicalPathKey]).canonicalPath
                    Task { @MainActor in done(path) }
                }
            })
    }
}

/// Where `Environment.appKit` resolves canonical paths (see there).
private let canonicalPathQueue = DispatchQueue(label: "pl.falami.studio.QuickMD.recent-canonical-path", qos: .utility)
