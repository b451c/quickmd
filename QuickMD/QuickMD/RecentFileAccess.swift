import AppKit

/// How `DocumentOpener` opens a file in the sandboxed build (1.18.1): PURE,
/// so the choice is tested without a file, a bookmark or the sandbox.
///
/// Why: the sandboxed build no longer notes anything on the system's recent
/// list (`OwnRecentList`), so the system no longer hands the app access to a
/// listed file at the next launch. The own list's READ-ONLY bookmark is that
/// access: resolved (off the main thread), access started, the RESOLVED file
/// opened — it follows a file moved or renamed since. No bookmark, or one
/// that does not resolve: the stored path, as 1.18.0 opens it (a file in an
/// allowed folder still opens; anything else fails with the existing toast).
/// A file in a Trash counts as deleted (`RecentFilePresence.isInTrash`):
/// never followed there, never opened from there.
enum RecentFileOpening {
    /// What to do before the open.
    enum Route: Equatable {
        /// Open the path as it is (1.18.0).
        case path
        /// Resolve this bookmark first, then follow `plan`.
        case bookmark(Data)
    }

    /// The open after a resolution.
    struct Plan: Equatable {
        /// The file to open: the bookmark's file, or the stored path.
        var target: URL
        /// Access to `target` is started (`RecentFileAccess.begin`).
        var startsAccess: Bool
        /// The bookmark is made again (it resolved but is stale).
        var remakesBookmark: Bool
        /// The file is no longer at the stored path: the list's entry follows
        /// it (`RecentDocumentsStore.entryMoved`, which makes a fresh bookmark).
        /// Never into a Trash.
        var moved: Bool
        /// False: nothing is opened. The file is in a Trash at its stored
        /// path and no window shows it: it counts as deleted, so the opener
        /// shows the one failure message and the entry and its row go
        /// (`RecentDocumentsStore.dropIfGone`).
        var opens = true
    }

    /// Where a Trash holds the file (`RecentFilePresence.isInTrash`, looked
    /// at off the main thread, before the plan).
    struct TrashLook: Equatable {
        /// At its stored path (a row that followed an open document there).
        var stored = false
        /// Where its bookmark resolved.
        var resolved = false
    }

    /// Only the sandboxed build, and only for a file the own list holds a
    /// bookmark for, resolves. The unsandboxed build always opens the path.
    static func route(isSandboxed: Bool, bookmark: Data?) -> Route {
        guard isSandboxed, let bookmark else { return .path }
        return .bookmark(bookmark)
    }

    /// `resolved`: where the bookmark points now, nil when it did not
    /// resolve (then the stored path, no access, nothing remade).
    /// A bookmark that resolved into a Trash counts as one that did not: the
    /// file counts as deleted, the entry never follows it there (a move into
    /// a Trash is a removal, never a rename) and the stored path is tried as
    /// for a deleted file — its failure drops the entry. A stored path a
    /// Trash holds is not opened (`Plan.opens`). Either way a file an open
    /// window shows (`shown`: the open documents' files) is not refused: the
    /// click brings that window forward, as before, and nothing moves.
    static func plan(stored: URL, resolved: URL?, isStale: Bool,
                     trash: TrashLook = TrashLook(), shown: [URL] = []) -> Plan {
        let shownKeys = Set(shown.map(RecentDocumentsStore.fileKey))
        func isShown(_ url: URL) -> Bool { shownKeys.contains(RecentDocumentsStore.fileKey(url)) }
        var resolved = resolved
        if let found = resolved, trash.resolved {
            if isShown(found) { return Plan(target: found, startsAccess: false, remakesBookmark: false, moved: false) }
            resolved = nil
        }
        guard let resolved else {
            return Plan(target: stored, startsAccess: false, remakesBookmark: false, moved: false,
                        opens: !trash.stored || isShown(stored))
        }
        let moved = RecentDocumentsStore.fileKey(resolved) != RecentDocumentsStore.fileKey(stored)
        return Plan(target: resolved, startsAccess: true, remakesBookmark: isStale && !moved, moved: moved)
    }

    /// Where the opener resolves bookmarks: off the main thread (a volume
    /// that went away blocks the resolution, never the app), and not on the
    /// recent list's own queue, so a click never waits behind its work.
    static let resolutionQueue = DispatchQueue(label: "pl.falami.studio.QuickMD.recent-open", qos: .userInitiated)
}

/// The security-scoped access the opener started through the own list's
/// bookmarks, held while a document shows the file and BALANCED: at most one
/// started access per file whatever the number of opens (an open of a file
/// already held starts nothing), stopped when no open document shows that
/// file any more — checked at the one close point (`DocumentWindowClosing`'s
/// release, `documentClosed`), never while one does — or at once when the
/// open failed and nothing shows it. A document renamed while open keeps its
/// access under its new name (`fileMoved`, from the store's `documentMoved`).
/// Files are compared by `RecentDocumentsStore.fileKey` (pure).
///
/// An open IN FLIGHT keeps its access: between `begin` and its document
/// joining the controller (the open goes through LaunchServices) no open
/// document shows the file yet, so another window closing then must not
/// stop it. Such a file is "unshown" until the open's own answer: a failure
/// releases it at once (`openFailed`); a success keeps it until a document
/// of that file closes (`documentClosed(_:)` with its URL: it was shown),
/// from then on the rule above. The one cost: an open that LaunchServices
/// accepted but whose document never appears (AppKit failed to read it)
/// keeps one access until the app quits.
@MainActor
final class RecentFileAccess {
    struct Environment {
        /// `startAccessingSecurityScopedResource`.
        var start: @MainActor (URL) -> Bool
        /// `stopAccessingSecurityScopedResource`, on the URL that started.
        var stop: @MainActor (URL) -> Void
        /// The files the open documents show (`NSDocument.fileURL`).
        var openFiles: @MainActor () -> [URL]
    }

    private let environment: Environment
    /// Started accesses by file key; more than one only when a renamed
    /// document took the name of another held file.
    private var held: [String: [URL]] = [:]
    /// Held files whose open is still in flight: begun, and no document of
    /// the file has closed since (see the type's comment).
    private var unshown: Set<String> = []

    init(environment: Environment) {
        self.environment = environment
    }

    /// Files whose access is held (tests).
    var heldCount: Int { held.count }

    /// Starts access to `url` unless one is held for its file already. True
    /// when THIS call started it (the caller then reports a failed open).
    /// The file stays held through other windows' closes until the open
    /// answers (`openFailed`) or a document of it closes.
    func begin(_ url: URL) -> Bool {
        let key = RecentDocumentsStore.fileKey(url)
        guard held[key] == nil, environment.start(url) else { return false }
        held[key] = [url]
        unshown.insert(key)
        return true
    }

    /// The open of `url` failed: the access this open started goes at once,
    /// unless a document shows the file.
    func openFailed(_ url: URL, begun: Bool) {
        guard begun else { return }
        let key = RecentDocumentsStore.fileKey(url)
        unshown.remove(key)
        releaseUnshown([key])
    }

    /// A document window closed (after its document went), the document
    /// showing `closing`: every held access whose file no open document
    /// shows goes, except a file whose open is still in flight — unless it
    /// is the closing document's own (it was shown). Nothing held: nothing
    /// asked (the unsandboxed build).
    func documentClosed(_ closing: URL?) {
        guard !held.isEmpty else { return }
        if let closing { unshown.remove(RecentDocumentsStore.fileKey(closing)) }
        releaseUnshown(held.keys.filter { !unshown.contains($0) })
    }

    /// An open document's file was renamed or moved: its access follows.
    func fileMoved(fromKeys oldKeys: [String], to new: URL) {
        guard let key = oldKeys.first(where: { held[$0] != nil }),
              let urls = held.removeValue(forKey: key) else { return }
        let newKey = RecentDocumentsStore.fileKey(new)
        held[newKey, default: []].append(contentsOf: urls)
        if unshown.remove(key) != nil { unshown.insert(newKey) }
    }

    private func releaseUnshown(_ keys: [String]) {
        let shown = Set(environment.openFiles().map(RecentDocumentsStore.fileKey))
        for key in keys where !shown.contains(key) {
            for url in held.removeValue(forKey: key) ?? [] { environment.stop(url) }
        }
    }
}

extension RecentFileAccess {
    /// The app's ledger (`DocumentOpener`, `MarkdownView`'s close, the
    /// store's `documentMoved` in the sandboxed build).
    static let shared = RecentFileAccess(environment: .init(
        start: { $0.startAccessingSecurityScopedResource() },
        stop: { $0.stopAccessingSecurityScopedResource() },
        openFiles: { NSDocumentController.shared.documents.compactMap(\.fileURL) }))
}
