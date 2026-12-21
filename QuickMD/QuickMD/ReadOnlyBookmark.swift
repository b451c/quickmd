import Foundation

/// The ONE way the sandboxed build remembers a FILE across sessions (the
/// own recent list, a restored window): a security-scoped bookmark that
/// allows reading only.
///
/// Why read-only (measured 2026-12-19, macOS 27.2.1, a sandboxed copy and
/// probes; record: the 1.18.1 spec): macOS puts `com.apple.quarantine` on a
/// file the moment a sandboxed app makes a READ-WRITE security-scoped
/// bookmark of it, and the system's recent list and AppKit's window
/// restoration both make one for every document. Some programs then refuse
/// to open the file, and the sandbox may not take the mark off again. A
/// bookmark made with `.securityScopeAllowOnlyReadAccess` leaves the file
/// as it was: created, resolved, access started, file read — no mark.
/// All of this holds WITHOUT the entitlement `user-selected.executable`,
/// which the App Store build has had since 1.18.2: with it a read-write
/// bookmark, a note on the system's recent list and a save leave no mark
/// either (measured 2026-12-21; `.github/scripts/write-mark-check.sh`).
///
/// So: never `.withSecurityScope` alone for a document's file. (Folders are
/// another matter: a folder bookmark of either kind marks neither the folder
/// nor its files, and `FolderAccessBroker`'s stays read-write, so a document
/// in an allowed folder can be saved.)
///
/// Both calls touch the file system: never on the main thread for a file
/// that may sit on a volume that went away.
enum ReadOnlyBookmark {
    /// Security scope, read access only. The second option is the
    /// load-bearing one (pinned by a test).
    static let creationOptions: URL.BookmarkCreationOptions = [.withSecurityScope, .securityScopeAllowOnlyReadAccess]

    /// The bookmark of `url`. Needs read access to the file now (an open
    /// document has it).
    static func make(for url: URL) throws -> Data {
        try url.bookmarkData(options: creationOptions, includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    /// Where a bookmark points now (it follows a moved or renamed file) and
    /// whether it should be made again. The caller starts and stops access
    /// (`startAccessingSecurityScopedResource`), balanced.
    static func resolve(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope],
                          relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }
}
