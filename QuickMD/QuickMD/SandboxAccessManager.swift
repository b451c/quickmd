import Foundation
import AppKit

// MARK: - Sandbox Access Manager

/// Manages Security-Scoped Bookmarks for granting read access to directories
/// containing local resources (images, linked files) referenced by markdown documents.
///
/// When a user opens a `.md` file, the sandbox only grants access to that specific file.
/// This manager asks the user via `NSOpenPanel` to grant access to a folder,
/// then persists the bookmark so future launches restore access silently.
/// WHEN to ask, for WHICH folder, and when not to ask again is decided by
/// `FolderAccessBroker` (`broker`); this type provides its effects: the
/// panel, the bookmarks, the grant notification.
@MainActor
final class SandboxAccessManager {
    static let shared = SandboxAccessManager()

    /// UserDefaults key prefix for stored bookmarks
    private static let bookmarkKeyPrefix = "SandboxBookmark_"

    /// Posted (main thread) when the reader granted a folder; `object` is
    /// the folder URL. Pictures denied under it reload (`PictureView`), in
    /// every window.
    static let folderAccessGranted = Notification.Name("QuickMDFolderAccessGranted")

    /// The App Sandbox is on (App Store build). The GitHub/Homebrew build
    /// runs without it and never asks.
    nonisolated static var isSandboxed: Bool {
        ProcessInfo.processInfo.environment["APP_SANDBOX_CONTAINER_ID"] != nil
    }

    /// Directories currently being accessed (need to stop on cleanup)
    private var activeAccessURLs: [URL] = []

    /// Folders with a saved bookmark in the defaults. The broker reads this
    /// once and keeps its own list from then on (`broker.savedFolders`).
    private static func bookmarkedFolders() -> [URL] {
        UserDefaults.standard.dictionaryRepresentation().keys
            .filter { $0.hasPrefix(bookmarkKeyPrefix) }
            .map { URL(fileURLWithPath: String($0.dropFirst(bookmarkKeyPrefix.count)), isDirectory: true) }
    }

    /// The decisions (see `FolderAccessBroker`), with this manager's effects.
    private(set) lazy var broker = FolderAccessBroker(environment: .init(
        isSandboxed: Self.isSandboxed,
        savedFolders: { Self.bookmarkedFolders() },
        restore: { [unowned self] in self.startAccessThroughBookmark(of: $0) },
        waitUntilReady: { await Self.waitUntilAppIsActive() },
        prompt: { [unowned self] in self.promptForFolder(at: $0, purpose: $1) },
        save: { [unowned self] in self.saveGrant($0) },
        didGrant: { NotificationCenter.default.post(name: Self.folderAccessGranted, object: $0) }))

    private init() {}

    /// A panel for a background app would pop up over whatever the reader is
    /// doing (a tab opened with `open -g`): wait until QuickMD is active.
    private static func waitUntilAppIsActive() async {
        guard !NSApp.isActive else { return }
        for await _ in NotificationCenter.default.notifications(named: NSApplication.didBecomeActiveNotification) {
            return
        }
    }

    // MARK: - Public API

    /// Try to restore a previously saved bookmark for the given directory.
    /// Returns `true` if access was successfully restored. Through the
    /// broker (`FolderAccessBroker.restore`), which forgets a bookmark that
    /// failed, for this session.
    @discardableResult
    func restoreAccess(for directoryURL: URL) -> Bool {
        broker.restore(directoryURL)
    }

    /// The effect behind `FolderAccessBroker.restore`: the defaults and the
    /// security-scoped calls for `FolderAccessBroker.restoreBookmark`, which
    /// decides (an unresolvable bookmark is deleted, a stale one re-saved,
    /// one whose access does not start kept).
    private func startAccessThroughBookmark(of directoryURL: URL) -> FolderAccessBroker.RestoreOutcome {
        let key = Self.bookmarkKey(for: directoryURL)
        return FolderAccessBroker.restoreBookmark(
            UserDefaults.standard.data(forKey: key),
            resolve: { data in
                var isStale = false
                let url = try URL(resolvingBookmarkData: data, options: .withSecurityScope,
                                  relativeTo: nil, bookmarkDataIsStale: &isStale)
                return (url, isStale)
            },
            refresh: { url in
                if let newData = try? url.bookmarkData(options: .withSecurityScope) {
                    UserDefaults.standard.set(newData, forKey: key)
                }
            },
            start: { url in
                guard url.startAccessingSecurityScopedResource() else { return false }
                activeAccessURLs.append(url)
                return true
            },
            delete: { UserDefaults.standard.removeObject(forKey: key) })
    }

    /// Access for a local picture (`file`) the sandbox would not read:
    /// granted, declined, or asked for — at most once per folder per session
    /// (`FolderAccessBroker`). `explicit`: the reader pressed a Grant
    /// button, so an earlier decline does not count.
    func requestAccess(forFileAt file: URL, documentURL: URL?, explicit: Bool) async -> Bool {
        await broker.requestAccess(forFileAt: file, documentURL: documentURL, explicit: explicit,
                                   mayAsk: mayRaisePanel(explicit: explicit))
    }

    /// The same request for a picture, with what it shows when refused
    /// (`FolderAccessBroker.pictureAccess`). `mayAsk` false: never a panel
    /// (a look again). `broker`: the one deciding, this manager's unless a
    /// test hands in one with a fake environment
    /// (`PictureView.folderAccessForTesting`), so the rule is the same line
    /// in the app and in its tests.
    func pictureAccess(forFileAt file: URL, documentURL: URL?, explicit: Bool, mayAsk: Bool = true,
                       broker: FolderAccessBroker? = nil) async -> FolderAccessBroker.PictureAccess {
        await (broker ?? self.broker).pictureAccess(forFileAt: file, documentURL: documentURL, explicit: explicit,
                                                    mayAsk: mayAsk && mayRaisePanel(explicit: explicit))
    }

    /// Source Edit of a document the sandbox lets the app read but not write
    /// (1.18.1: reached through a read-only bookmark): asks for its folder
    /// once, on the reader's press (`FolderAccessBroker.requestEditAccess`;
    /// what follows: `SourceEditEntry`). `documentName`: the document as the
    /// reader knows it, for the panel's message.
    func requestEditAccess(forFileAt file: URL, documentName: String) async -> FolderAccessBroker.EditAccess {
        await broker.requestEditAccess(forFileAt: file, documentName: documentName)
    }

    /// File ▸ Open Folder: the folder the reader picked in the chooser is
    /// also a folder grant — bookmark saved, access started, the broker's
    /// bookkeeping told, `folderAccessGranted` posted — so pictures and links
    /// of the documents in it never ask. Unsandboxed: nothing (no bookmark;
    /// the folder store keeps only the path).
    @discardableResult
    func registerUserChosenFolder(_ folder: URL) -> Bool {
        broker.registerUserChosenFolder(folder)
    }

    // MARK: - Source Edit

    /// Documents with an active Source Edit session, by the windows editing
    /// them (`MarkdownView` reports start and end with its own token, so a
    /// repeated report is harmless). While any is open no picture raises a
    /// panel by itself (`mayRaisePanel`). Remote pictures of an edited
    /// document wait until their URL stands still (`RemoteFetchGate`).
    /// Keyed by the path at activation, ended by the token
    /// (`SourceEditRegistry`).
    private var editing = SourceEditRegistry()

    func setEditing(_ documentURL: URL?, window: UUID, _ active: Bool) {
        editing.set(documentURL, window: window, active: active)
    }

    /// This document is being edited: its remote pictures wait for a URL
    /// that stands still (`RemoteFetchGate`; its preview re-parses
    /// half-typed URLs, another document's does not).
    func isEditing(_ documentURL: URL?) -> Bool {
        editing.isEditing(documentURL)
    }

    /// Some window, any document, has a Source Edit session open.
    var isEditingAnywhere: Bool {
        editing.isEditingAnywhere
    }

    /// Whether a request may raise the folder panel: the reader's click
    /// (`explicit`) always; an automatic one (a picture loading) only while
    /// NO window edits. The panel is app-modal, so a picture of any document
    /// (a row another program added to the document of a second window)
    /// took the keyboard from the window being edited
    /// (constraint 26: never while editing). Such a row shows its Grant card
    /// and the reader's click asks. When the last session ends nothing asks
    /// by itself: a card stays until it is clicked, a grant covers it, or
    /// its row is created anew (scrolled far out and back, the window
    /// opened again), whose first load may ask then; a reload's look passes
    /// a card by (`PictureView`).
    func mayRaisePanel(explicit: Bool) -> Bool {
        explicit || !isEditingAnywhere
    }

    /// A saved grant covering `file`, restored silently; never a panel
    /// (print/PDF).
    @discardableResult
    func restoreSavedAccess(covering file: URL) -> Bool {
        broker.restoreWithoutAsking(forFileAt: file)
    }

    // MARK: - Private

    /// Present an NSOpenPanel pre-navigated to the target directory.
    /// The user must click "Grant Access" to allow the app to read from that
    /// folder. The folder chosen (the reader may pick another), or nil. The
    /// one folder panel of the broker; its message says why it asks.
    private func promptForFolder(at directoryURL: URL, purpose: FolderAccessBroker.Purpose) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.directoryURL = directoryURL
        panel.prompt = L10n.tr("Grant Access")
        panel.message = Self.panelMessage(for: purpose)
        guard panel.runModal() == .OK, let selectedURL = panel.url else { return nil }
        return selectedURL
    }

    /// The folder panel's message: why it asks. One sentence per purpose;
    /// Source Edit names the document (1.18.1).
    static func panelMessage(for purpose: FolderAccessBroker.Purpose) -> String {
        switch purpose {
        case .localFiles:
            return L10n.tr("QuickMD needs access to this folder to display local images and open linked files. This is a one-time prompt per folder.")
        case .editing(let name):
            return L10n.tr("QuickMD needs access to this folder to edit \u{201C}\(name)\u{201D}. This is a one-time prompt per folder.")
        }
    }

    /// Saves the bookmark of a granted folder and starts access — once: a
    /// folder already saved AND active (restored at launch, or granted
    /// earlier this session) is left alone. Its bookmark needs no refresh
    /// then: it was either created this session or resolved by
    /// `restoreAccess`, which re-saves a stale one. A saved folder that is
    /// not active gets a fresh bookmark (that IS the refresh) and its access
    /// started; the broker lists a saved folder once (`savedFolders`).
    private func saveGrant(_ selectedURL: URL) -> Bool {
        if FolderAccessBroker.isActiveGrant(selectedURL, saved: broker.savedFolders, active: activeAccessURLs) {
            return true
        }
        do {
            let bookmarkData = try selectedURL.bookmarkData(options: .withSecurityScope)
            let key = Self.bookmarkKey(for: selectedURL)
            UserDefaults.standard.set(bookmarkData, forKey: key)
            if selectedURL.startAccessingSecurityScopedResource() {
                activeAccessURLs.append(selectedURL)
                return true
            }
        } catch {
            // Failed to create bookmark — access denied
        }
        return false
    }

    /// Stop accessing all security-scoped resources.
    func stopAllAccess() {
        for url in activeAccessURLs {
            url.stopAccessingSecurityScopedResource()
        }
        activeAccessURLs.removeAll()
    }

    /// Generate a UserDefaults key for a directory path.
    private static func bookmarkKey(for directoryURL: URL) -> String {
        // One definition of the key path, shared with the broker's dedupe.
        return bookmarkKeyPrefix + FolderAccessBroker.bookmarkKeyPath(directoryURL)
    }
}
