import Foundation

/// Who keeps the app from writing a document's file, when it may not
/// (Source Edit's entry, 1.18.1).
///
/// Why two answers: from 1.18.1 the sandboxed (App Store) build reaches a
/// document of an earlier session (Open Recent, a sidebar row, a restored
/// window) through a READ-ONLY bookmark (`ReadOnlyBookmark`: a read-write one
/// makes macOS mark the file with `com.apple.quarantine`). `isWritableFile`
/// (`access(2)`, which the sandbox answers) is then false although nothing
/// about the FILE forbids writing: "… is read-only." would be untrue, and a
/// grant of its folder (`FolderAccessBroker`: a read-write folder bookmark,
/// which marks nothing and lasts across launches) makes it writable. A file
/// the file system itself protects keeps the refusal of 1.18.0: no folder
/// grant changes its bits, its flags or its volume.
///
/// Decided from `stat(2)` / `statfs(2)` fields (`Facts`), which the sandbox
/// reports for any file the app can read. ACLs are not EVALUATED (their
/// entries name users and groups by UUID; resolving them is a directory
/// lookup per entry, and the kernel's own answer is `access(2)` anyway):
/// only whether the file has any entry is read, and only on this refusal
/// path. When in doubt it is the sandbox case: permission bits that allow
/// writing, or bits that forbid it while an ACL entry might allow it, ask for
/// the folder; if the grant then still leaves the file unwritable (an entry
/// that denies), `isWritableFile` (which honours ACLs) says so and the reader
/// gets the read-only refusal once, never a second panel (`SourceEditEntry`).
/// Self-contained (Foundation only): the measurement probe compiles this file
/// as it is (`build/agents/r3-edit/probe/`).
enum WriteBarrier: Equatable {
    /// The file system refuses: the permission bits for this user, an
    /// immutable or append-only flag (an in-place save rewrites from the
    /// start), or a read-only volume. "… is read-only.", as in 1.18.0.
    case fileSystem
    /// Only the App Sandbox refuses: the file system would let this user
    /// write. A grant of the document's folder fixes it.
    case sandbox

    /// What the kernel says about the file (`stat`, following a symbolic link
    /// as the writer does) and its volume (`statfs`).
    struct Facts: Equatable {
        var mode: mode_t
        var owner: uid_t
        var group: gid_t
        /// `st_flags` (`chflags`).
        var flags: UInt32
        var volumeIsReadOnly: Bool
        /// The file has at least one ACL entry (or it could not be told).
        var hasACLEntries: Bool
    }

    /// The user the app runs as: the permission class is chosen as the
    /// kernel chooses it (owner, else group, else others).
    struct User {
        var uid: uid_t
        var isMember: (gid_t) -> Bool

        /// The process's effective user and groups.
        static var current: User {
            let count = getgroups(0, nil)
            var groups = [gid_t](repeating: 0, count: Int(max(count, 0)))
            let filled = count > 0 ? getgroups(count, &groups) : 0
            let all = Set(groups.prefix(Int(max(filled, 0)))).union([getegid()])
            return User(uid: geteuid(), isMember: { all.contains($0) })
        }
    }

    /// Flags that keep an in-place save from writing: `uchg` / `schg` (no
    /// write at all) and `uappnd` / `sappnd` (only appends; a save seeks to
    /// the start).
    static let protectingFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)

    /// THE decision, pure. Nil: the app may write the file. Unsandboxed (the
    /// GitHub / Homebrew build) every refusal is the file system's, exactly
    /// as in 1.18.0, and no fact is looked at. Facts that could not be read
    /// (`stat` failed) keep the refusal of 1.18.0 too.
    static func barrier(isWritable: Bool, isSandboxed: Bool, facts: Facts?, user: User) -> WriteBarrier? {
        if isWritable { return nil }
        guard isSandboxed, let facts else { return .fileSystem }
        if facts.volumeIsReadOnly || facts.flags & protectingFlags != 0 { return .fileSystem }
        if permissionBitsAllowWriting(facts, user: user) { return .sandbox }
        // The bits forbid it, but an ACL entry may allow it: in doubt, the
        // folder grant settles it (`isWritableFile` honours ACLs).
        return facts.hasACLEntries ? .sandbox : .fileSystem
    }

    /// The write bit of the class the kernel applies to `user`: the owner's
    /// bits for the owner (even when the group's would allow), else the
    /// group's for a member, else the others'. The superuser writes anyway.
    static func permissionBitsAllowWriting(_ facts: Facts, user: User) -> Bool {
        if user.uid == 0 { return true }
        if user.uid == facts.owner { return facts.mode & S_IWUSR != 0 }
        if user.isMember(facts.group) { return facts.mode & S_IWGRP != 0 }
        return facts.mode & S_IWOTH != 0
    }

    // MARK: Effects

    /// The app's answer for the file at `path`: nil when it may write it.
    /// Unsandboxed: one `isWritableFile`, as 1.18.0 asked (nothing else is
    /// read). Sandboxed and refused: the facts, read only then.
    static func barrier(forFileAt path: String, isSandboxed: Bool) -> WriteBarrier? {
        guard !FileManager.default.isWritableFile(atPath: path) else { return nil }
        return barrier(isWritable: false, isSandboxed: isSandboxed,
                       facts: isSandboxed ? facts(atPath: path) : nil, user: .current)
    }

    /// `stat` (the target of a symbolic link, as `DocumentFileWriter` writes
    /// it), `statfs` for the volume (unknown = not read-only: in doubt, the
    /// sandbox case) and whether an ACL has entries. Nil when `stat` fails.
    static func facts(atPath path: String) -> Facts? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        var volume = statfs()
        let readOnlyVolume = statfs(path, &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) != 0
        return Facts(mode: info.st_mode, owner: info.st_uid, group: info.st_gid, flags: info.st_flags,
                     volumeIsReadOnly: readOnlyVolume, hasACLEntries: hasACLEntries(atPath: path))
    }

    /// The file's extended ACL has at least one entry. No ACL (`ENOENT`) or a
    /// volume without ACLs: false. Any other failure: true (in doubt).
    static func hasACLEntries(atPath path: String) -> Bool {
        guard let acl = acl_get_file(path, ACL_TYPE_EXTENDED) else {
            return errno != ENOENT && errno != EOPNOTSUPP && errno != ENOTSUP
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        return acl_get_entry(acl, ACL_FIRST_ENTRY.rawValue, &entry) == 0
    }
}
