import Foundation

/// What follows the reader's press to edit (⌥⌘E, ⌥⇧⌘E, the pills, the File
/// menu) once `SourceEditSession.enter` answered, and what follows the answer
/// to the folder question (1.18.1).
///
/// Why: from 1.18.1 the sandboxed build reaches a document of an earlier
/// session through a READ-ONLY bookmark (`ReadOnlyBookmark`), so the sandbox
/// lets the app read it but not save it (`WriteBarrier.sandbox`). Saying "…
/// is read-only." would be untrue; the reader is asked for the document's
/// FOLDER instead (`FolderAccessBroker.requestEditAccess`: a folder bookmark
/// marks nothing and lasts, so the next edit in that folder asks nothing),
/// and the editor opens exactly as asked (line, selection, side by side).
/// The rules, one press at a time:
/// - the folder is asked for at most once per press: an entry that still
///   fails after the question says why, never a second panel;
/// - the reader declined (or closed the panel): nothing at all, no toast;
/// - the reader granted another folder, or a grant that does not make the
///   file writable after all (an ACL entry that denies): the read-only
///   refusal, once.
/// Pure: the view (`MarkdownView.enterSourceEdit`) carries the steps out, the
/// tests drive the same steps with a real session and broker
/// (`SourceEditEntryTests`).
enum SourceEditEntry {
    enum Next: Equatable {
        /// The editor is open: the view finishes entering.
        case entered
        /// Show this toast and stop.
        case say(String)
        /// Ask for the document's folder, then decide with
        /// `next(after:refusal:)`.
        case askForFolder
        /// Enter again as the reader asked, the folder now asked for.
        case enterAgain
        /// Stop without a word: the reader said no.
        case nothing
    }

    /// After one attempt to enter. `folderAsked`: this press already asked
    /// for the folder, so a refusal now is said.
    static func next(after refusal: SourceEditSession.EnterRefusal?, folderAsked: Bool) -> Next {
        guard let refusal else { return .entered }
        if case .needsFolderAccess = refusal, !folderAsked { return .askForFolder }
        return .say(refusal.message)
    }

    /// After the folder question. `refusal`: the attempt that led to it
    /// (`.needsFolderAccess`, whose message is the read-only sentence).
    static func next(after answer: FolderAccessBroker.EditAccess,
                     refusal: SourceEditSession.EnterRefusal) -> Next {
        switch answer {
        case .granted: return .enterAgain
        case .declined: return .nothing
        case .grantedElsewhere: return .say(refusal.message)
        }
    }
}
