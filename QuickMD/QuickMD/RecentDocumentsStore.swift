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
    /// must add nothing. So the oldest token goes first once this many
    /// windows were opened in one session. A window whose token was dropped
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
    /// per-window token), with their order for the cap. Deliberately NOT
    /// emptied by a clear: an open window does not re-add what was cleared.
    private var rememberedWindows: Set<UUID> = []
    private var rememberedOrder: [UUID] = []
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

    /// The key of a removed row: FNV-1a 64 of the standardized path (the
    /// `FolderAccessBroker.bookmarkKeyPath` rule), so two spellings of one
    /// path are one key. A file URL's path is already the file system's
    /// decomposed form, so a name's two Unicode forms are one key too
    /// (measured; pinned by a test). From the URL alone (the
    /// `standardizedFileURL` the store uses everywhere): no file is opened or
    /// read.
    nonisolated static func removalKey(for url: URL) -> UInt64 {
        StableHash.fnv1a64(FolderAccessBroker.bookmarkKeyPath(url))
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
    /// entry per file (the first, i.e. the newest), capped.
    private static func seed(_ urls: [URL]) -> [URL] {
        var seen = Set<URL>()
        var result: [URL] = []
        for url in urls {
            let std = url.standardizedFileURL
            guard seen.insert(std).inserted else { continue }
            result.append(std)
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
    func noteOpened(_ url: URL, window: UUID) {
        guard remember(window) else { return }
        let open = openDocuments(at: url.standardizedFileURL)
        if !open.isEmpty, open.allSatisfy({ !notePolicy.allowsNote(for: $0) }) { return }
        register(url)
    }

    /// Our own code opened `url` (`DocumentOpener`: sidebar rows, the Open
    /// Recent repair, local links, Open Folder) and the open succeeded. A new
    /// document needs nothing here (AppKit notes it, its view registers). An
    /// ALREADY open one only has its tab selected: no note, no new view. If
    /// a clear or a remove refused it, this explicit open counts as an
    /// opening: released, and listed on both lists. (The same open from
    /// Finder or `open` never reaches our code: a recorded limit.)
    func noteOpenedAgain(_ url: URL) {
        let std = url.standardizedFileURL
        let refused = openDocuments(at: std).filter { !notePolicy.allowsNote(for: $0) }
        guard !refused.isEmpty else { return }
        notePolicy.release(refused)
        register(std)
    }

    /// An open document's file was renamed or moved (its view's
    /// `documentURL` changed). The listed entry follows IN PLACE; a file that
    /// is not listed (a cleared one included) is not added, and the window's
    /// token is left alone. The system's entry is a bookmark and follows the
    /// file by itself (measured), so a REMOVED file's key follows it too:
    /// otherwise its entry would come back under the new name.
    func documentMoved(from old: URL, to new: URL) {
        let oldStd = old.standardizedFileURL
        let newStd = new.standardizedFileURL
        guard oldStd != newStd else { return }
        let oldKey = Self.removalKey(for: oldStd)
        if removedKeys.contains(oldKey) {
            // In place; the new key once.
            let newKey = Self.removalKey(for: newStd)
            setRemovedKeys(removedOrder.compactMap { key in
                key == oldKey ? newKey : (key == newKey ? nil : key)
            })
        }
        guard let index = documents.firstIndex(where: { $0.standardizedFileURL == oldStd }) else { return }
        var moved = documents
        moved[index] = newStd
        // The new name listed before (another file had it): no duplicate.
        documents = moved.enumerated()
            .filter { $0.offset == index || $0.element.standardizedFileURL != newStd }
            .map(\.element)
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
    func remove(_ url: URL) {
        let std = url.standardizedFileURL
        documents.removeAll { $0.standardizedFileURL == std }
        notePolicy.refuse(openDocuments(at: std))
        let key = Self.removalKey(for: std)
        setRemovedKeys(removedOrder.filter { $0 != key } + [key])
        // Spec T2c (O2): forget this file's remembered reading position here.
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

    /// The open documents that show the file `std` (standardized).
    private func openDocuments(at std: URL) -> [AnyObject] {
        environment.openDocuments().filter { environment.fileURL($0)?.standardizedFileURL == std }
    }

    /// An opening. Duplicates are moved to the top; the list is capped at
    /// `maxEntries`. A removed file opened again is shown again (its key
    /// goes).
    private func register(_ url: URL) {
        let std = url.standardizedFileURL
        let key = Self.removalKey(for: std)
        if removedKeys.contains(key) {
            setRemovedKeys(removedOrder.filter { $0 != key })
        }
        documents.removeAll { $0.standardizedFileURL == std }
        documents.insert(std, at: 0)
        if documents.count > Self.maxEntries {
            documents = Array(documents.prefix(Self.maxEntries))
        }
        environment.noteSystem(std)
    }

    /// True when `window` was not remembered yet (and is now).
    private func remember(_ window: UUID) -> Bool {
        guard rememberedWindows.insert(window).inserted else { return false }
        rememberedOrder.append(window)
        if rememberedOrder.count > Self.maxRememberedWindows {
            rememberedWindows.remove(rememberedOrder.removeFirst())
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
            defaults: .standard)
    }
}
