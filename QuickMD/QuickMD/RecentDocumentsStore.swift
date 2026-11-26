import SwiftUI
import AppKit
import os

private let recentsLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "RecentDocuments")

/// Observable store tracking the list of documents opened in this app session.
/// Seeded from the system's recent list (`NSDocumentController.recentDocumentURLs`)
/// so the list survives relaunches (the system manages sandbox access for those
/// entries via the powerbox extension that ships with each recent document).
///
/// The rule (owner, D17): after Clear Menu / the sidebar's "Clear list" both
/// lists STAY cleared. A document is listed because it was OPENED after the
/// clear, never because it was merely still open and then closed.
///
/// - The session list: a document joins once per document window
///   (`noteOpened(_:window:)`, MarkdownView's per-window token). On macOS 27
///   SwiftUI does not call `onAppear` again when a native tab is shown
///   (measured); the token keeps a re-appearance from adding anything wherever
///   it does.
/// - The system list: AppKit notes a document BY ITSELF when it opens and
///   again when it closes (a tab closed, every open document at quit; see
///   `RecentNotePolicy`). `clear()` hands the documents open at that moment to
///   `notePolicy`, and the gate in front of AppKit's
///   `noteNewRecentDocument:` refuses their notes for as long as they live.
///   One gate, one policy: AppKit's own notes are refused there and nowhere
///   else. The sidebar's per-row `remove` takes one entry off the system
///   list (a rebuild) and hands an open document to the same policy.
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
        /// Empties the system's list.
        var clearSystem: @MainActor () -> Void
        /// The documents open right now (`NSDocument`s in the app).
        var openDocuments: @MainActor () -> [AnyObject]
        /// The file an open document shows (`NSDocument.fileURL`).
        var fileURL: @MainActor (AnyObject) -> URL?
        /// Puts the policy in front of AppKit's own notes
        /// (`noteNewRecentDocument:`); false = no gate, AppKit notes as before.
        var installGate: @MainActor (RecentNotePolicy) -> Bool
    }

    /// The app's store. First used by a document view or the Documents
    /// sidebar (both live in a document window, so SwiftUI's document
    /// controller is installed by then) or by Clear Menu. Never touch it from
    /// `App.init` or a command builder (constraint 32).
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
    /// registers again at its next `onAppear` (the pre-1.17 behaviour, for
    /// that one window), and only after a thousand newer windows.
    static let maxRememberedWindows = 1_000

    @Published private(set) var documents: [URL] = []

    /// What AppKit may put on the system list by itself.
    let notePolicy = RecentNotePolicy()

    private let environment: Environment
    /// Windows that already registered their document (MarkdownView's
    /// per-window token), with their order for the cap. Deliberately NOT
    /// emptied by `clear()`: an open window does not re-add what was cleared.
    private var rememberedWindows: Set<UUID> = []
    private var rememberedOrder: [UUID] = []
    /// nil until the first clear tried to install the gate, then its answer.
    private(set) var isGateInstalled: Bool?

    /// Windows remembered right now (tests read it to prove the cap).
    var rememberedWindowCount: Int { rememberedWindows.count }

    init(environment: Environment) {
        self.environment = environment
        documents = environment.systemRecents()
    }

    /// A document window shows `url`. Registers it the FIRST time this window
    /// token is seen and does nothing on every later call with that token —
    /// a tab shown again, tabs closing at quit, a call after `clear()`. A new
    /// window (a new token) registers, even for a document listed before.
    /// Every way of opening a document creates exactly one new view, so this
    /// covers them all without code per open path.
    func noteOpened(_ url: URL, window: UUID) {
        guard remember(window) else { return }
        register(url)
    }

    /// The sidebar's per-row remove: off BOTH lists, and it stays off (before
    /// 1.17 only the sidebar forgot it: File ▸ Open Recent kept it and the
    /// sidebar listed it again after a relaunch).
    /// - AppKit has no call that removes one entry, so the system list is
    ///   rebuilt without it: emptied, then the remaining entries noted again
    ///   OLDEST first (each note puts its entry on top, so the order is kept;
    ///   fewer entries than before, so the system's cap drops none). Only
    ///   when the system list holds the file.
    /// - If the file is open, its close must not put it back: that document
    ///   goes to the same policy a clear uses. A later opening of the file
    ///   lists it again.
    func remove(_ url: URL) {
        let std = url.standardizedFileURL
        documents.removeAll { $0.standardizedFileURL == std }
        let open = environment.openDocuments().filter {
            environment.fileURL($0)?.standardizedFileURL == std
        }
        if !open.isEmpty { refuseNotes(for: open) }
        let system = environment.systemRecents()
        let remaining = system.filter { $0.standardizedFileURL != std }
        if remaining.count < system.count {
            environment.clearSystem()
            for entry in remaining.reversed() { environment.noteSystem(entry) }
        }
        // Spec T2c (O2): forget this file's remembered reading position here.
    }

    /// Clear Menu and the sidebar's "Clear list": both lists, and the
    /// documents open now are never noted again by AppKit (their close, a
    /// quit). Windows already open stay remembered, so the session list does
    /// not take them back either.
    func clear() {
        refuseNotes(for: environment.openDocuments())
        documents.removeAll()
        environment.clearSystem()
        // Spec T2c (O2): forget every remembered reading position here.
    }

    /// The gate goes in the FIRST time anything is refused (a clear, or the
    /// remove of an open file), synchronously, before the refusal: until then
    /// the policy refuses nothing, so a gate would only pass notes through,
    /// and no note made after a clear can reach AppKit before the clear that
    /// installs it. Both are a reader's action, so this is long after
    /// `applicationDidFinishLaunching` (constraint 32), and AppKit's method
    /// stays untouched for readers who never clear. One try: a missing
    /// method stays missing.
    private func refuseNotes(for openDocuments: [AnyObject]) {
        if isGateInstalled == nil {
            isGateInstalled = environment.installGate(notePolicy)
        }
        notePolicy.refuse(openDocuments)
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
            installGate: { policy in
                // The class that implements it is NSDocumentController
                // (SwiftUI's PlatformDocumentController does not override it).
                let installed = object_getClass(NSDocumentController.shared).map { controllerClass in
                    ObjCMethodGate.install(#selector(NSDocumentController.noteNewRecentDocument(_:)),
                                           on: controllerClass) { policy.allowsNote(for: $0) }
                } ?? false
                if !installed {
                    // Cold path, once per process: Release logs it too.
                    recentsLog.error("Recent list gate not installed: noteNewRecentDocument: not found or of another shape; documents open at a clear are listed again when they close")
                }
                return installed
            })
    }
}
