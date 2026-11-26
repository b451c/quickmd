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
/// else. The sidebar's per-row `remove` takes one entry off the system list (a
/// rebuild) and hands an open document to the same policy.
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
    /// Set while `remove` rebuilds the system list: its `clearSystem` is not
    /// a reader's clear.
    private var isRebuildingSystemList = false
    /// Clears that ran the clear policy (tests: one clear = one run).
    private(set) var clearsHandled = 0

    /// Windows remembered right now (tests read it to prove the cap).
    var rememberedWindowCount: Int { rememberedWindows.count }

    init(environment: Environment) {
        self.environment = environment
        documents = Self.seed(environment.systemRecents())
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
    /// file by itself (measured).
    func documentMoved(from old: URL, to new: URL) {
        let oldStd = old.standardizedFileURL
        let newStd = new.standardizedFileURL
        guard oldStd != newStd,
              let index = documents.firstIndex(where: { $0.standardizedFileURL == oldStd }) else { return }
        var moved = documents
        moved[index] = newStd
        // The new name listed before (another file had it): no duplicate.
        documents = moved.enumerated()
            .filter { $0.offset == index || $0.element.standardizedFileURL != newStd }
            .map(\.element)
    }

    /// The sidebar's per-row remove: off BOTH lists, and it stays off (before
    /// 1.17 only the sidebar forgot it: File ▸ Open Recent kept it and the
    /// sidebar listed it again after a relaunch).
    /// - AppKit has no call that removes one entry, so the system list is
    ///   rebuilt without it: emptied, then the remaining entries noted again
    ///   OLDEST first (each note puts its entry on top, so the order is kept;
    ///   fewer entries than before, so the system's cap drops none). Only
    ///   when the system list holds the file. The emptying is not a clear
    ///   (no clear policy).
    /// - If the file is open, its close must not put it back: that document
    ///   goes to the same policy a clear uses. A later opening of the file
    ///   lists it again.
    func remove(_ url: URL) {
        let std = url.standardizedFileURL
        documents.removeAll { $0.standardizedFileURL == std }
        notePolicy.refuse(openDocuments(at: std))
        let system = environment.systemRecents()
        let remaining = system.filter { $0.standardizedFileURL != std }
        if remaining.count < system.count {
            isRebuildingSystemList = true
            environment.clearSystem()
            isRebuildingSystemList = false
            for entry in remaining.reversed() { environment.noteSystem(entry) }
        }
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
    /// remembered, so the session list does not take them back either.
    func systemListWillClear() {
        guard !isRebuildingSystemList else { return }
        clearsHandled += 1
        notePolicy.refuse(environment.openDocuments())
        documents.removeAll()
        // Spec T2c (O2): forget every remembered reading position here.
    }

    /// The open documents that show the file `std` (standardized).
    private func openDocuments(at std: URL) -> [AnyObject] {
        environment.openDocuments().filter { environment.fileURL($0)?.standardizedFileURL == std }
    }

    /// Duplicates are moved to the top; the list is capped at `maxEntries`.
    private func register(_ url: URL) {
        let std = url.standardizedFileURL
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
            })
    }
}
