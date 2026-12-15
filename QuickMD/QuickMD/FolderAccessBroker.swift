import Foundation

// MARK: - Folder access decisions (sandboxed build)

/// Decides, for a local picture the sandbox will not let us read, whether
/// access is already there, was declined, or must be asked for — and asks
/// at most ONCE per folder per session, for the most useful folder.
///
/// Why (E2E, 1.15 App Store build): every picture that failed with
/// `.unreadable` ran its own `NSOpenPanel` (`runModal`, app-modal). Badge
/// rows made that N pictures; Cancel brought the panel back for the next
/// one and again on every re-layout (nine panels in a row), and a grant of
/// the document's folder did not cover `badges/` (exact-path match only).
///
/// The rules:
/// - Access to a folder covers everything below it — active grants and
///   saved bookmarks alike. Paths are compared standardized with symlinks
///   resolved (`/tmp` = `/private/tmp`).
/// - The panel asks for the DOCUMENT's folder when the picture lies in its
///   subtree (one grant covers `badges/`, `images/`…), else for the
///   picture's own folder.
/// - A declined folder (and anything below it) is not asked for again this
///   session: its pictures show the denied placeholder at once. The
///   explicit actions (the card's Grant button, the chip's menu item) always
///   ask, and a grant clears the declined marks it covers. Nothing about
///   "declined" is persisted.
/// - Requests while a panel is up wait for its answer (one panel at a time)
///   and are decided again with it — an explicit one too: a click that
///   lands while an automatic panel for the same folder is up (the app was
///   in the background, the click activated it) takes that panel's answer
///   and never raises a second one.
/// - An AUTOMATIC request (a picture loading) may be told not to ask at
///   all (`mayAsk: false`): while ANY window is in Source Edit
///   (`SandboxAccessManager.mayRaisePanel`; the app-modal panel would take
///   that window's keyboard, and its preview re-renders half-typed paths
///   every pause), and always for a look again. The picture shows its
///   denied placeholder, nothing is marked declined, and its Grant button
///   (explicit) still asks.
/// - Not sandboxed (GitHub/Homebrew build): never asks — an unreadable file
///   there is a POSIX permission, which a folder panel cannot fix.
///
/// Every effect is injected (`Environment`), so the decisions are unit-
/// tested without panels or bookmarks (`FolderAccessBrokerTests`).
@MainActor
final class FolderAccessBroker {
    struct Environment {
        var isSandboxed: Bool
        /// Folders with a saved security-scoped bookmark, as the defaults
        /// hold them. Read ONCE: from then on the broker keeps the list
        /// (`savedFolders`): a save adds to it, a bookmark that failed
        /// (`restore`) leaves it.
        var savedFolders: () -> [URL]
        /// Starts access through the saved bookmark of `folder`
        /// (`restoreBookmark`: an unresolvable bookmark is deleted from the
        /// defaults, one that does not start is kept).
        var restore: (URL) -> RestoreOutcome
        /// Waits until asking is appropriate (the app is active).
        var waitUntilReady: () async -> Void
        /// The panel, opened at the folder; the folder the reader granted,
        /// or nil when they cancelled.
        var prompt: (URL) -> URL?
        /// Saves the bookmark of a granted folder and starts access.
        var save: (URL) -> Bool
        /// A folder was granted: pictures waiting for it reload.
        var didGrant: (URL) -> Void
    }

    enum Decision: Equatable {
        case granted
        case declined
        case ask(folder: URL)
    }

    /// What restoring a saved bookmark did (`Environment.restore`,
    /// `restoreBookmark`).
    enum RestoreOutcome: Equatable {
        /// Access started through the bookmark.
        case restored
        /// No bookmark is saved under the folder's key.
        case notSaved
        /// The bookmark no longer resolves: deleted from the defaults, as in
        /// 1.16. `restore` forgets it in memory too.
        case unresolvable
        /// The bookmark resolves but access does not start: KEPT in the
        /// defaults (a passing failure must not lose a working grant for
        /// good); `restore` forgets it for this session only.
        case notStarted
    }

    /// One restore of a saved bookmark, its effects injected
    /// (`SandboxAccessManager` passes the defaults and the security-scoped
    /// URL calls; tests pass fakes):
    /// - no bookmark data: `.notSaved`;
    /// - resolution throws: the bookmark is deleted (`delete`),
    ///   `.unresolvable`. As in 1.16. Measured (macOS 27, a folder on a
    ///   disk image): resolution mounts a volume it can find by itself, even
    ///   with the image moved (then `isStale`); it throws ("The file doesn't
    ///   exist", NSCocoaErrorDomain 4) only when the volume cannot be found
    ///   at all — so a folder on a disk that is not connected loses its
    ///   bookmark, as it did in 1.16;
    /// - resolved but stale: re-saved (`refresh`) before access starts, as
    ///   in 1.16;
    /// - resolved, access does not start: `.notStarted`, nothing deleted.
    static func restoreBookmark(_ data: Data?,
                                resolve: (Data) throws -> (url: URL, isStale: Bool),
                                refresh: (URL) -> Void,
                                start: (URL) -> Bool,
                                delete: () -> Void) -> RestoreOutcome {
        guard let data else { return .notSaved }
        let resolved: (url: URL, isStale: Bool)
        do {
            resolved = try resolve(data)
        } catch {
            delete()
            return .unresolvable
        }
        if resolved.isStale { refresh(resolved.url) }
        return start(resolved.url) ? .restored : .notStarted
    }

    private let environment: Environment
    private(set) var grantedFolders: [String] = []
    /// Folders with a saved bookmark in this session: the defaults' list,
    /// read once, plus every folder this broker saved, minus every bookmark
    /// whose restore failed this session (`restore`).
    /// `SandboxAccessManager.saveGrant` reads it too.
    private(set) lazy var savedFolders: [URL] = environment.savedFolders()
    private(set) var declinedFolders: Set<String> = []
    /// The panel being shown (or about to be): requests wait for it.
    private var pending: Task<Void, Never>?
    /// The folder `pending` asks for (canonical path).
    private var pendingFolder: String?

    init(environment: Environment) {
        self.environment = environment
    }

    // MARK: Paths

    /// The path as the disk spells it: standardized, symlinks resolved, in
    /// the on-disk CASE (`resolvingSymlinksInPath` is `realpath`, which on a
    /// case-insensitive volume returns the stored name: `../Docs/x.png` and a
    /// document in `/docs/` meet). Both need the path to EXIST — for a path
    /// that does not, Foundation returns it untouched (`/var/…` instead of
    /// `/private/var/…`, the case as written) — so the deepest existing
    /// ancestor is canonicalized and the rest appended as written. Metadata
    /// only (`stat`, `getattrlist`): the App Sandbox allows it everywhere
    /// (`application.sb`: `(allow file-read-metadata)`), so this holds for
    /// folders the app cannot read yet.
    nonisolated static func canonicalPath(_ url: URL) -> String {
        var existing = url.standardizedFileURL
        var rest: [String] = []
        while existing.path != "/", !FileManager.default.fileExists(atPath: existing.path) {
            rest.insert(existing.lastPathComponent, at: 0)
            existing.deleteLastPathComponent()
        }
        var path = existing.resolvingSymlinksInPath().path
        for component in rest { path = (path as NSString).appendingPathComponent(component) }
        return path
    }

    /// The path a bookmark of `folder` is stored and looked up under
    /// (`SandboxAccessManager.bookmarkKey` = prefix + this). EXACT, not
    /// canonical: `restoreAccess` looks a remembered folder up by the
    /// spelling it was remembered with (`/tmp/x` and `/private/tmp/x` are two
    /// keys).
    nonisolated static func bookmarkKeyPath(_ folder: URL) -> String {
        folder.standardizedFileURL.path
    }

    /// `folder` already has a bookmark under ITS OWN key (the exact one a
    /// later `restoreAccess(folder)` looks up) AND an active access to the
    /// same folder (by canonical path: a restored bookmark resolves to its
    /// own spelling). Saving it again would only add a duplicate entry and
    /// an unbalanced `startAccessingSecurityScopedResource`. Another
    /// spelling of a granted folder is NOT a repeat: it gets its own key,
    /// or the folder remembered under it would be forgotten at relaunch.
    /// Used by `SandboxAccessManager.saveGrant`.
    nonisolated static func isActiveGrant(_ folder: URL, saved: [URL], active: [URL]) -> Bool {
        let key = bookmarkKeyPath(folder)
        let path = canonicalPath(folder)
        return saved.contains { bookmarkKeyPath($0) == key } && active.contains { canonicalPath($0) == path }
    }

    /// The saved folders without `stale`, whose restore failed (`restore`
    /// keeps the in-memory list in step through this). Matched by the
    /// bookmark key (`bookmarkKeyPath`), the key it was saved and looked up
    /// under: another spelling of the same folder has its own bookmark and
    /// stays. Why: a stale key left in memory made the folder look saved —
    /// `registerUserChosenFolder` and `isActiveGrant` returned early, no new
    /// bookmark was written, and the folder was forgotten at relaunch.
    nonisolated static func savedFolders(_ saved: [URL], forgetting stale: URL) -> [URL] {
        let key = bookmarkKeyPath(stale)
        return saved.filter { bookmarkKeyPath($0) != key }
    }

    /// `folder` is `path` or one of its ancestors.
    nonisolated static func covers(_ folder: String, _ path: String) -> Bool {
        folder == "/" || path == folder || path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/")
    }

    /// The folder the panel asks for: the document's when the file is in
    /// its subtree, else the file's own. Nil: no folder a panel could grant
    /// helps (see below), so nothing is asked.
    ///
    /// A TextBundle (#73) is a PACKAGE: an open panel shows it as a file, so
    /// neither it nor a folder inside it can be chosen ("Grant" would stay
    /// greyed). A folder in a bundle is lifted to the folder that holds the
    /// bundle (the outermost one: the answer is never inside a package):
    /// `../x.png` beside a bundle asks for that folder as for a `.md` there,
    /// a picture in ANOTHER bundle asks for the folder holding it, and a
    /// `text.md` opened on its own from inside a bundle (the app has only
    /// that file) asks for the bundle's folder. But when the app can already
    /// read the bundle (`isReadable`: `access(2)`, which the sandbox answers)
    /// it has the bundle, as it has every document it opened, and a file in
    /// it that still cannot be read is a POSIX permission no panel fixes:
    /// nil. ASSUMED, to be checked in the App Store build: the sandbox
    /// extension of an opened package covers everything inside it (as for a
    /// TextEdit `.rtfd`), so such pictures load with no question at all.
    ///
    /// The same holds for EVERY package, not only a TextBundle (rev-b2): a
    /// picture inside `Tool.app/Contents/Resources/` or an `.rtfd` asks for
    /// the folder that holds the app or the `.rtfd`, never a folder the
    /// panel would show greyed. `isPackage` is the system's answer for a
    /// path that exists (`.isPackageKey`: a registered package type or the
    /// bundle bit); a TextBundle is ALSO found by its name, so a Mac that
    /// does not know the type (a test host) decides it alike.
    nonisolated static func folderToAsk(forFileAt file: URL, documentURL: URL?,
                                        isReadable: (String) -> Bool = { access($0, R_OK) == 0 },
                                        isPackage: (URL) -> Bool = FolderAccessBroker.isPackage) -> URL? {
        let parent = file.deletingLastPathComponent()
        var folder = parent
        if let documentFolder = documentURL?.deletingLastPathComponent(),
           covers(canonicalPath(documentFolder), canonicalPath(file)) {
            folder = documentFolder
        }
        guard let package = outermostPackage(containing: folder, isPackage: isPackage) else { return folder }
        return isReadable(package.path) ? nil : package.deletingLastPathComponent()
    }

    /// The system's package test (`.isPackageKey`); false for a path that
    /// does not exist or cannot be read.
    nonisolated static func isPackage(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    /// `folder` itself or its outermost ancestor that is a package (named
    /// `*.textbundle`, or `isPackage`), nil when there is none. Walked from
    /// the root down, so the first one found is the outermost: the answer is
    /// never inside a package. A TextBundle by name, lexically (the
    /// standardized path), as `TextBundle.isTextBundle` decides it everywhere.
    private nonisolated static func outermostPackage(containing folder: URL, isPackage: (URL) -> Bool) -> URL? {
        var current = URL(fileURLWithPath: "/", isDirectory: true)
        for component in folder.standardizedFileURL.pathComponents.dropFirst() {
            current.appendPathComponent(component, isDirectory: true)
            if TextBundle.isTextBundle(current) || isPackage(current) { return current }
        }
        return nil
    }

    // MARK: Decisions

    /// Starts access through `folder`'s saved bookmark. Every restore goes
    /// through here: the decisions below and
    /// `SandboxAccessManager.restoreAccess` (File ▸ Open Folder's
    /// remembered folder). A bookmark that failed is forgotten HERE, for
    /// this session: one that no longer resolves (also deleted
    /// from the defaults, `restoreBookmark`) and one that resolves but does
    /// not start access (kept in the defaults, so the next launch tries it
    /// again). Left in the list it made the folder look saved, so choosing
    /// it again wrote no new bookmark.
    @discardableResult
    func restore(_ folder: URL) -> Bool {
        switch environment.restore(folder) {
        case .restored:
            return true
        case .notSaved:
            return false
        case .unresolvable, .notStarted:
            savedFolders = Self.savedFolders(savedFolders, forgetting: folder)
            return false
        }
    }

    /// `folder` was saved: listed once, by its bookmark key.
    private func rememberSaved(_ folder: URL) {
        let key = Self.bookmarkKeyPath(folder)
        if !savedFolders.contains(where: { Self.bookmarkKeyPath($0) == key }) { savedFolders.append(folder) }
    }

    /// Without asking: access is there (granted, or restored from a saved
    /// bookmark that covers the file), declined, or to be asked for.
    /// `explicit` (a Grant button) ignores an earlier decline.
    func decision(forFileAt file: URL, documentURL: URL?, explicit: Bool) -> Decision {
        guard environment.isSandboxed else { return .declined }
        let path = Self.canonicalPath(file)
        if grantedFolders.contains(where: { Self.covers($0, path) }) { return .granted }
        for folder in savedFolders where Self.covers(Self.canonicalPath(folder), path) {
            if restore(folder) {
                grantedFolders.append(Self.canonicalPath(folder))
                return .granted
            }
        }
        if !explicit, declinedFolders.contains(where: { Self.covers($0, path) }) { return .declined }
        // Nothing a panel could grant: never asked, nothing marked declined.
        guard let folder = Self.folderToAsk(forFileAt: file, documentURL: documentURL) else { return .declined }
        return .ask(folder: folder)
    }

    /// The reader chose `folder` in File ▸ Open Folder's chooser. In the
    /// sandbox that answer IS a grant (the powerbox gave the process the
    /// folder): it is saved like a panel's grant, covers everything below it
    /// (pictures and links of documents in the folder never ask), clears the
    /// declines it covers and tells waiting pictures. Not a question — this
    /// broker still decides every ask. Unsandboxed: nothing to record
    /// (false). True when the grant was recorded.
    @discardableResult
    func registerUserChosenFolder(_ folder: URL) -> Bool {
        guard environment.isSandboxed else { return false }
        let granted = Self.canonicalPath(folder)
        let key = Self.bookmarkKeyPath(folder)
        // Chosen again IN THE SAME SPELLING: already granted and saved under
        // the key a restore will look up — no second bookmark, no second
        // access start. A different spelling of a granted folder is saved
        // (its own key), or Open Folder's remembered path would find no
        // bookmark at relaunch.
        if grantedFolders.contains(granted), savedFolders.contains(where: { Self.bookmarkKeyPath($0) == key }) {
            return true
        }
        guard environment.save(folder) else { return false }
        rememberSaved(folder)
        if !grantedFolders.contains(granted) { grantedFolders.append(granted) }
        declinedFolders = declinedFolders.filter { !Self.covers(granted, $0) }
        environment.didGrant(folder)
        return true
    }

    /// What a picture whose file exists but could not be read shows
    /// (`PictureView`): it loads (`granted`), the plain error (`plainError`:
    /// no folder a panel could grant helps), or the Grant card.
    enum PictureAccess: Equatable { case granted, plainError, grantCard }

    /// Access FIRST, always (rev-b2 finding 4): a saved grant covering the
    /// picture is restored even where no panel could help (`folderToAsk`
    /// nil, a picture in a bundle the app already reads); deciding the card
    /// before asking skipped that restore. Only a refusal is then told apart:
    /// nothing to ask for is the plain error, else the card.
    func pictureAccess(forFileAt file: URL, documentURL: URL?, explicit: Bool,
                       mayAsk: Bool = true) async -> PictureAccess {
        if await requestAccess(forFileAt: file, documentURL: documentURL, explicit: explicit, mayAsk: mayAsk) {
            return .granted
        }
        return Self.folderToAsk(forFileAt: file, documentURL: documentURL) == nil ? .plainError : .grantCard
    }

    /// Restores a saved grant covering `file`, never asks (print/PDF).
    func restoreWithoutAsking(forFileAt file: URL) -> Bool {
        if case .granted = decision(forFileAt: file, documentURL: nil, explicit: false) { return true }
        return false
    }

    /// Access for `file`, asking at most once per folder (see the type).
    /// True when `file` is covered afterwards. `mayAsk: false` (an automatic
    /// request during Source Edit) never shows a panel and marks nothing.
    func requestAccess(forFileAt file: URL, documentURL: URL?, explicit: Bool, mayAsk: Bool = true) async -> Bool {
        // One panel at a time: wait for the one up, then decide again with
        // its answer.
        // A panel that asked for a folder covering this file WAS this
        // request's question: its answer stands, explicit or not (one click
        // never shows two panels).
        let path = Self.canonicalPath(file)
        var explicit = explicit
        while let pending {
            if let pendingFolder, Self.covers(pendingFolder, path) { explicit = false }
            await pending.value
        }
        guard case .ask(let folder) = decision(forFileAt: file, documentURL: documentURL, explicit: explicit) else {
            return decision(forFileAt: file, documentURL: documentURL, explicit: false) == .granted
        }
        guard explicit || mayAsk else { return false }
        let task = Task { @MainActor in
            // Cleared by the task itself, before it completes: a waiter that
            // wakes up must never find a finished task still pending.
            defer {
                pending = nil
                pendingFolder = nil
            }
            await environment.waitUntilReady()
            guard let chosen = environment.prompt(folder), environment.save(chosen) else {
                declinedFolders.insert(Self.canonicalPath(folder))
                return
            }
            rememberSaved(chosen)
            let granted = Self.canonicalPath(chosen)
            grantedFolders.append(granted)
            declinedFolders = declinedFolders.filter { !Self.covers(granted, $0) }
            environment.didGrant(chosen)
        }
        pending = task
        pendingFolder = Self.canonicalPath(folder)
        await task.value
        return decision(forFileAt: file, documentURL: documentURL, explicit: false) == .granted
    }
}

/// Documents with an active Source Edit session, by the window token that
/// reported it (`SandboxAccessManager.setEditing`). The key is the document
/// path AT ACTIVATION and is removed by the token alone: a document renamed
/// or moved while editing (the view is re-created with the new URL and the
/// same token) never leaves its old path marked as editing — which would
/// keep every picture from asking for folder access by itself
/// (`isEditingAnywhere`) and make the remote pictures of a later document
/// there wait. Pure, unit-tested.
struct SourceEditRegistry {
    private var documents: [UUID: String] = [:]

    mutating func set(_ documentURL: URL?, window: UUID, active: Bool) {
        guard active else {
            documents[window] = nil
            return
        }
        guard let documentURL else { return }
        documents[window] = documentURL.standardizedFileURL.path
    }

    func isEditing(_ documentURL: URL?) -> Bool {
        guard let documentURL else { return false }
        let path = documentURL.standardizedFileURL.path
        return documents.values.contains(path)
    }

    /// Some window has a Source Edit session open, whatever its document.
    var isEditingAnywhere: Bool { !documents.isEmpty }
}
