import SwiftUI
import AppKit

/// Observable store tracking the list of documents opened in this app session.
/// Seeded from the system's recent list (`NSDocumentController.recentDocumentURLs`)
/// so the list survives relaunches (the system manages sandbox access for those
/// entries via the powerbox extension that ships with each recent document).
///
/// A document joins the list when it is OPENED, i.e. once per document window
/// (`noteOpened(_:window:)`), never when its tab is shown again. Before 1.17 the
/// view's `onAppear` registered on every appearance: showing a tab, and the tabs
/// that come forward one after another while windows close at quit, put a
/// cleared document straight back on both lists, so after Clear Menu / the
/// sidebar's "Clear list" it was back after a relaunch.
///
/// The system list is reached only through `Environment`, so tests never touch
/// `NSDocumentController.shared` (the live one is `Environment.appKit`).
///
/// Originally contributed by COSMAX-JYP (https://github.com/COSMAX-JYP/quickmd).
@MainActor
final class RecentDocumentsStore: ObservableObject {
    /// The system's recent list (File ▸ Open Recent), injected.
    struct Environment {
        /// The system's list, newest first: the seed of the session list.
        var systemRecents: @MainActor () -> [URL]
        /// Puts a document at the top of the system's list.
        var noteSystem: @MainActor (URL) -> Void
        /// Empties the system's list.
        var clearSystem: @MainActor () -> Void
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

    /// How many window tokens are remembered. Tokens cannot be dropped when a
    /// window's view disappears: SwiftUI reports a hidden tab as disappeared
    /// and the same view appears again when the tab is shown, which is exactly
    /// the call that must add nothing. So the oldest token goes first once
    /// this many windows were opened in one session. A window whose token was
    /// dropped registers again the next time its tab is shown (the pre-1.17
    /// behaviour, for that one window), and only after a thousand newer windows.
    static let maxRememberedWindows = 1_000

    @Published private(set) var documents: [URL] = []

    private let environment: Environment
    /// Windows that already registered their document (MarkdownView's
    /// per-window token), with their order for the cap. Deliberately NOT
    /// emptied by `clear()`: an open window does not re-add what was cleared.
    private var rememberedWindows: Set<UUID> = []
    private var rememberedOrder: [UUID] = []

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

    /// Takes a document off the SESSION list only (the sidebar's per-row
    /// remove). The system list keeps it, so File ▸ Open Recent still shows
    /// it and the sidebar lists it again after a relaunch (seeded from the
    /// system list); AppKit offers no public call to remove one entry.
    func remove(_ url: URL) {
        let std = url.standardizedFileURL
        documents.removeAll { $0.standardizedFileURL == std }
        // Spec T2c (O2): forget this file's remembered reading position here.
    }

    /// Clear Menu and the sidebar's "Clear list": both lists. Windows already
    /// open stay remembered, so their documents do not come back.
    func clear() {
        documents.removeAll()
        environment.clearSystem()
        // Spec T2c (O2): forget every remembered reading position here.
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
    /// The system's list through the document controller SwiftUI installs.
    static var appKit: Self {
        Self(
            systemRecents: { NSDocumentController.shared.recentDocumentURLs },
            noteSystem: { NSDocumentController.shared.noteNewRecentDocumentURL($0) },
            clearSystem: { NSDocumentController.shared.clearRecentDocuments(nil) })
    }
}
