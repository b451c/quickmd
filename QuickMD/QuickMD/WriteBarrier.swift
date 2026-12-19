import Foundation
// `mbr_check_membership` (`User.directoryMembership`): an explicit submodule of Darwin.
import Darwin.membership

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
/// entries name users and groups by UUID; resolving who an entry names is a
/// directory lookup per entry, and the kernel's own answer is `access(2)`
/// anyway): only whether an entry COULD allow writing (an allow entry for
/// writing data, whoever it names) is read, and only on this refusal path.
/// When in doubt it is the sandbox case: permission bits that allow writing,
/// bits whose class cannot be told (membership in the file's group the
/// system cannot answer), or bits that forbid it while an ACL entry might
/// allow it, ask for the folder; if the grant then still leaves the file
/// unwritable (an entry that denies, a group the reader is not in after all),
/// `isWritableFile` (the kernel's answer) says so and the reader gets the
/// read-only refusal once, never a second panel (`SourceEditEntry`).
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
        /// The file's ACL has an entry that ALLOWS writing its data
        /// (`ACL_WRITE_DATA`), whoever it names, or it could not be told.
        /// Only such an entry can make writable a file whose bits forbid it;
        /// one that denies, or allows reading only, cannot.
        var aclMayAllowWriting: Bool
    }

    /// The user the app runs as: the permission class is chosen as the
    /// kernel chooses it (owner, else group, else others).
    struct User {
        var uid: uid_t
        /// Membership in a group: true or false as the system answers it,
        /// nil when it cannot tell (then either class may apply: a doubt).
        var isMember: (gid_t) -> Bool?

        /// The process's effective user. Membership as the kernel decides
        /// it: the credential's groups first, then the directory, which the
        /// kernel also asks (for groups beyond the credential's 16 and for
        /// nested ones: `getgroups` alone missed the 17th group of a real
        /// account). Asked only for a group the decision needs.
        static var current: User {
            let uid = geteuid()
            return User(uid: uid, isMember: { group in
                credentialGroups().contains(group) ? true : directoryMembership(uid: uid, group: group)
            })
        }

        /// The effective group and the supplementary groups of the
        /// process's credential (`getgroups`: at most 16).
        static func credentialGroups() -> Set<gid_t> {
            let count = getgroups(0, nil)
            var groups = [gid_t](repeating: 0, count: Int(max(count, 0)))
            let filled = count > 0 ? getgroups(count, &groups) : 0
            return Set(groups.prefix(Int(max(filled, 0)))).union([getegid()])
        }

        /// The directory's answer (`mbr_check_membership`, nested groups
        /// included); nil when it gives none. An id with no record gets a
        /// synthesized UUID (membership.h), so an unknown group is "no".
        static func directoryMembership(uid: uid_t, group: gid_t) -> Bool? {
            var userID = [UInt8](repeating: 0, count: 16)
            var groupID = [UInt8](repeating: 0, count: 16)
            var isMember: Int32 = 0
            guard mbr_uid_to_uuid(uid, &userID) == 0, mbr_gid_to_uuid(group, &groupID) == 0,
                  mbr_check_membership(userID, groupID, &isMember) == 0 else { return nil }
            return isMember != 0
        }
    }

    /// Flags that keep an in-place save from writing: `uchg` / `schg` (no
    /// write at all) and `uappnd` / `sappnd` (only appends; a save seeks to
    /// the start).
    static let protectingFlags = UInt32(UF_IMMUTABLE | SF_IMMUTABLE | UF_APPEND | SF_APPEND)

    /// THE decision, pure. Nil: the app may write the file. Unsandboxed (the
    /// GitHub / Homebrew build) every refusal is the file system's, exactly
    /// as in 1.18.0, and no fact is looked at. Facts that could not be read
    /// (`stat` failed) keep the refusal of 1.18.0 too. `user` is evaluated
    /// only when the bits are read (sandboxed, refused, no flag, writable
    /// volume).
    static func barrier(isWritable: Bool, isSandboxed: Bool, facts: Facts?,
                        user: @autoclosure () -> User) -> WriteBarrier? {
        if isWritable { return nil }
        guard isSandboxed, let facts else { return .fileSystem }
        if facts.volumeIsReadOnly || facts.flags & protectingFlags != 0 { return .fileSystem }
        if permissionBitsAllowWriting(facts, user: user()) { return .sandbox }
        // The bits forbid it, but an ACL entry may allow it: in doubt, the
        // folder grant settles it (`isWritableFile` honours ACLs).
        return facts.aclMayAllowWriting ? .sandbox : .fileSystem
    }

    /// The write bit of the class the kernel applies to `user`: the owner's
    /// bits for the owner (even when the group's would allow), else the
    /// group's for a member, else the others'. The superuser writes anyway.
    /// Membership the system cannot tell: either class may apply, so the
    /// bits allow writing (in doubt) when the group's OR the others' do.
    static func permissionBitsAllowWriting(_ facts: Facts, user: User) -> Bool {
        if user.uid == 0 { return true }
        if user.uid == facts.owner { return facts.mode & S_IWUSR != 0 }
        switch user.isMember(facts.group) {
        case true?: return facts.mode & S_IWGRP != 0
        case false?: return facts.mode & S_IWOTH != 0
        case nil: return facts.mode & (S_IWGRP | S_IWOTH) != 0
        }
    }

    // MARK: Effects

    /// The app's answer for the file at `path`: nil when it may write it.
    /// Unsandboxed: one `isWritableFile`, as 1.18.0 asked (nothing else is
    /// read, no user is looked up). Sandboxed and refused: the facts, read
    /// only then.
    static func barrier(forFileAt path: String, isSandboxed: Bool) -> WriteBarrier? {
        guard !FileManager.default.isWritableFile(atPath: path) else { return nil }
        guard isSandboxed else { return .fileSystem }
        return barrier(isWritable: false, isSandboxed: true, facts: facts(atPath: path), user: .current)
    }

    /// `stat` (the target of a symbolic link, as `DocumentFileWriter` writes
    /// it), `statfs` for the volume (unknown = not read-only: in doubt, the
    /// sandbox case) and whether an ACL entry may allow writing. Nil when
    /// `stat` fails.
    static func facts(atPath path: String) -> Facts? {
        var info = stat()
        guard stat(path, &info) == 0 else { return nil }
        var volume = statfs()
        let readOnlyVolume = statfs(path, &volume) == 0 && volume.f_flags & UInt32(MNT_RDONLY) != 0
        return Facts(mode: info.st_mode, owner: info.st_uid, group: info.st_gid, flags: info.st_flags,
                     volumeIsReadOnly: readOnlyVolume, aclMayAllowWriting: aclMayAllowWriting(atPath: path))
    }

    /// The file's extended ACL has an ALLOW entry with `ACL_WRITE_DATA`,
    /// whoever it names (never resolved). No ACL (`ENOENT`), a volume
    /// without ACLs, or only entries that deny or allow something else:
    /// false. Any other failure, or an entry that cannot be read: true (in
    /// doubt).
    static func aclMayAllowWriting(atPath path: String) -> Bool {
        guard let acl = acl_get_file(path, ACL_TYPE_EXTENDED) else {
            return errno != ENOENT && errno != EOPNOTSUPP && errno != ENOTSUP
        }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var which = ACL_FIRST_ENTRY.rawValue
        while acl_get_entry(acl, which, &entry) == 0 {
            which = ACL_NEXT_ENTRY.rawValue
            var tag = ACL_UNDEFINED_TAG
            var permissions: acl_permset_t?
            guard acl_get_tag_type(entry, &tag) == 0, acl_get_permset(entry, &permissions) == 0 else { return true }
            if tag == ACL_EXTENDED_ALLOW, acl_get_perm_np(permissions, ACL_WRITE_DATA) == 1 { return true }
        }
        return false
    }
}
