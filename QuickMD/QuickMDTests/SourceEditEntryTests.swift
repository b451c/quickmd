import XCTest
import AppKit
import Darwin

/// Source Edit on a document the sandbox lets the app only READ (1.18.1): the
/// pure write decision (`WriteBarrier`), what follows a refusal and the folder
/// question (`SourceEditEntry`), the session's new refusal
/// (`.needsFolderAccess`), and whole presses driven exactly as
/// `MarkdownView.enterSourceEdit` drives them: a real session on temp files,
/// a real broker whose panel is a recording fake, the sandbox's answer
/// injected through `SourceEditSession.writeBarrierForEnter` (this process is
/// not sandboxed). No panel, no sandbox, no clock.
@MainActor
final class SourceEditEntryTests: XCTestCase {

    // MARK: - Fakes

    /// The panel and the bookmarks. `writable`: the folders whose grant makes
    /// a file writable (the sandbox's side, read by the seam).
    private final class World {
        var answer: (URL) -> URL? = { $0 }
        var prompts: [String] = []
        var purposes: [FolderAccessBroker.Purpose] = []
        var saved: [URL] = []
        var writable: [String] = []
        /// A grant that does NOT make the file writable (an ACL entry denies).
        var grantsHelp = true
    }

    private func broker(_ world: World, sandboxed: Bool = true) -> FolderAccessBroker {
        FolderAccessBroker(environment: .init(
            isSandboxed: sandboxed,
            savedFolders: { world.saved },
            restore: { folder in
                guard world.saved.contains(folder) else { return .notSaved }
                world.writable.append(FolderAccessBroker.canonicalPath(folder))
                return .restored
            },
            waitUntilReady: {},
            prompt: { folder, purpose in
                world.prompts.append(FolderAccessBroker.canonicalPath(folder))
                world.purposes.append(purpose)
                return world.answer(folder)
            },
            save: { _ in true },
            didGrant: { world.writable.append(FolderAccessBroker.canonicalPath($0)) }))
    }

    /// The sandbox as the seam sees it: writable under a granted folder.
    private func sandbox(_ world: World) -> (String) -> WriteBarrier? {
        { path in
            let file = FolderAccessBroker.canonicalPath(URL(fileURLWithPath: path))
            let covered = world.writable.contains { FolderAccessBroker.covers($0, file) }
            return covered && world.grantsHelp ? nil : .sandbox
        }
    }

    // MARK: - Set up

    private var directory: URL!
    private var windows: [NSWindow] = []
    private var savedBarrier: ((String) -> WriteBarrier?)!
    private var savedHasAttachedSheet: ((NSWindow) -> Bool)!
    private var savedDisable: ((String) -> Void)!
    private var savedEnable: ((String) -> Void)!
    private var savedBeep: (() -> Void)!

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SourceEditEntryTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("docs"),
                                                withIntermediateDirectories: true)
        savedBarrier = SourceEditSession.writeBarrierForEnter
        savedHasAttachedSheet = EditCloseGuard.hasAttachedSheet
        savedDisable = EditCloseGuard.disableAutomaticTermination
        savedEnable = EditCloseGuard.enableAutomaticTermination
        savedBeep = SourceEditSession.beep
        EditCloseGuard.hasAttachedSheet = { _ in false }
        EditCloseGuard.disableAutomaticTermination = { _ in }
        EditCloseGuard.enableAutomaticTermination = { _ in }
        SourceEditSession.beep = {}
    }

    override func tearDownWithError() throws {
        windows.forEach { $0.close() }
        windows.removeAll()
        SourceEditSession.writeBarrierForEnter = savedBarrier
        EditCloseGuard.hasAttachedSheet = savedHasAttachedSheet
        EditCloseGuard.disableAutomaticTermination = savedDisable
        EditCloseGuard.enableAutomaticTermination = savedEnable
        SourceEditSession.beep = savedBeep
        if let enumerator = FileManager.default.enumerator(atPath: directory.path) {
            for case let path as String in enumerator {
                let full = directory.appendingPathComponent(path).path
                chflags(full, 0)
                chmod(full, 0o755)
            }
        }
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    private func file(_ path: String, _ text: String = "text\n") throws -> URL {
        let url = directory.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: url)
        return url
    }

    /// A session whose editor is hosted in an offscreen window; toasts recorded.
    private final class Toasts { var said: [String] = [] }

    private func session(_ location: DocumentLocation, toasts: Toasts = Toasts()) -> SourceEditSession {
        let session = SourceEditSession()
        let style = SourceEditorController.Style(theme: MarkdownTheme.cached(for: .light),
                                                 fontScale: 1, isReadingLayout: false)
        let scrollView = session.editor.makeScrollView(style: style)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scrollView.frame = window.contentView!.bounds
        window.contentView!.addSubview(scrollView)
        windows.append(window)
        session.environment = SourceEditSession.Environment(
            location: location, window: { [weak window] in window }, toast: { toasts.said.append($0) })
        return session
    }

    /// One press of ⌥⌘E, step for step as `MarkdownView.enterSourceEdit` and
    /// `askForFolderThenEnter` take it. The toasts the view would show.
    private func press(_ session: SourceEditSession, at location: DocumentLocation, through broker: FolderAccessBroker,
                       line: Int? = nil,
                       selection: (() -> SourceEditSession.SelectionHint?)? = nil) async -> [String] {
        var said: [String] = []
        var folderAsked = false
        for attempt in 1... {
            // The view enters at most twice per press; a third attempt is a
            // rule broken (a second question), failed here instead of looping.
            guard attempt <= 2 else {
                XCTFail("more than two attempts in one press")
                return said
            }
            let refusal = session.enter(atLine: line, selection: selection)
            switch SourceEditEntry.next(after: refusal, folderAsked: folderAsked) {
            case .entered:
                return said
            case .say(let message):
                said.append(message)
                return said
            case .askForFolder:
                guard let refusal else { XCTFail("asked without a refusal"); return said }
                let answer = await broker.requestEditAccess(forFileAt: location.contentURL,
                                                            documentName: location.documentURL.lastPathComponent)
                switch SourceEditEntry.next(after: answer, refusal: refusal) {
                case .enterAgain:
                    folderAsked = true
                case .say(let message):
                    said.append(message)
                    return said
                default:
                    return said
                }
            case .enterAgain, .nothing:
                XCTFail("not an answer to an attempt")
                return said
            }
        }
        return said
    }

    private func readOnly(_ name: SavedFileName) -> String {
        SourceEditSession.EnterRefusal.readOnly(fileName: name).message
    }

    // MARK: - WriteBarrier: the pure decision

    private let me = WriteBarrier.User(uid: 501, isMember: { $0 == 20 || $0 == 12 })

    private func facts(_ mode: mode_t, owner: uid_t = 501, group: gid_t = 20, flags: Int32 = 0,
                       readOnlyVolume: Bool = false, acl: Bool = false) -> WriteBarrier.Facts {
        WriteBarrier.Facts(mode: S_IFREG | mode, owner: owner, group: group, flags: UInt32(flags),
                           volumeIsReadOnly: readOnlyVolume, hasACLEntries: acl)
    }

    private func barrier(_ facts: WriteBarrier.Facts?, user: WriteBarrier.User? = nil,
                         sandboxed: Bool = true) -> WriteBarrier? {
        WriteBarrier.barrier(isWritable: false, isSandboxed: sandboxed, facts: facts, user: user ?? me)
    }

    /// Writable is writable: no fact is looked at, in either build.
    func testAWritableFileHasNoBarrier() {
        for sandboxed in [true, false] {
            for shape in [facts(0o444), facts(0o644, flags: UF_IMMUTABLE), facts(0o644, readOnlyVolume: true)] {
                XCTAssertNil(WriteBarrier.barrier(isWritable: true, isSandboxed: sandboxed, facts: shape, user: me))
            }
            XCTAssertNil(WriteBarrier.barrier(isWritable: true, isSandboxed: sandboxed, facts: nil, user: me))
        }
    }

    /// The GitHub / Homebrew build: every refusal is the file system's, as in
    /// 1.18.0, even for facts that look like the sandbox case.
    func testUnsandboxedEveryRefusalIsTheFileSystems() {
        for shape in [facts(0o644), facts(0o666, owner: 0, group: 0), facts(0o444, acl: true)] {
            XCTAssertEqual(barrier(shape, sandboxed: false), .fileSystem)
        }
        XCTAssertEqual(barrier(nil, sandboxed: false), .fileSystem)
    }

    /// The owner's class decides for the owner, even when the group's or the
    /// others' bits would allow writing (as the kernel decides).
    func testTheOwnersBits() {
        XCTAssertEqual(barrier(facts(0o644)), .sandbox)
        XCTAssertEqual(barrier(facts(0o600)), .sandbox)
        XCTAssertEqual(barrier(facts(0o200)), .sandbox, "write-only bits still allow writing")
        XCTAssertEqual(barrier(facts(0o444)), .fileSystem)
        XCTAssertEqual(barrier(facts(0o464)), .fileSystem, "group write does not help the owner")
        XCTAssertEqual(barrier(facts(0o446)), .fileSystem, "others' write does not help the owner")
    }

    /// Not the owner: the group's bits for a member, else the others'.
    func testTheGroupsAndTheOthersBits() {
        XCTAssertEqual(barrier(facts(0o664, owner: 0, group: 20)), .sandbox, "a member, group write")
        XCTAssertEqual(barrier(facts(0o644, owner: 0, group: 20)), .fileSystem)
        XCTAssertEqual(barrier(facts(0o646, owner: 0, group: 20)), .fileSystem, "a member gets the GROUP's bits")
        XCTAssertEqual(barrier(facts(0o664, owner: 0, group: 80)), .fileSystem, "not a member: the others' bits")
        XCTAssertEqual(barrier(facts(0o646, owner: 0, group: 80)), .sandbox)
        XCTAssertEqual(barrier(facts(0o644, owner: 0, group: 80)), .fileSystem)
        // The superuser writes whatever the bits say.
        let root = WriteBarrier.User(uid: 0, isMember: { _ in false })
        XCTAssertEqual(barrier(facts(0o444, owner: 501), user: root), .sandbox)
    }

    /// An immutable or append-only flag, or a read-only volume: the file
    /// system's refusal whatever the bits and ACL say. Other flags do not count.
    func testFlagsAndTheVolume() {
        for flag in [UF_IMMUTABLE, SF_IMMUTABLE, UF_APPEND, SF_APPEND] {
            XCTAssertEqual(barrier(facts(0o644, flags: flag)), .fileSystem, "flag \(flag)")
            XCTAssertEqual(barrier(facts(0o644, flags: flag, acl: true)), .fileSystem, "flag \(flag) with an ACL")
        }
        XCTAssertEqual(barrier(facts(0o644, flags: UF_HIDDEN | UF_NODUMP)), .sandbox, "harmless flags")
        XCTAssertEqual(barrier(facts(0o644, readOnlyVolume: true)), .fileSystem)
        XCTAssertEqual(barrier(facts(0o644, readOnlyVolume: true, acl: true)), .fileSystem)
    }

    /// ACLs are not evaluated: bits that forbid writing with an ACL entry
    /// present are in doubt, so the sandbox case (the grant settles it).
    func testAnACLEntryAgainstTheBitsIsInDoubt() {
        XCTAssertEqual(barrier(facts(0o444, acl: true)), .sandbox)
        XCTAssertEqual(barrier(facts(0o644, owner: 0, group: 80, acl: true)), .sandbox)
        XCTAssertEqual(barrier(facts(0o644, acl: true)), .sandbox, "bits allow: sandbox anyway")
    }

    /// `stat` failed: the refusal of 1.18.0.
    func testNoFactsKeepTheReadOnlyRefusal() {
        XCTAssertEqual(barrier(nil), .fileSystem)
    }

    /// The effects on real files: `stat` / `statfs` / the ACL read as the
    /// probe read them in the sandbox (`build/agents/r3-edit/probe/`).
    func testTheFactsOfRealFiles() throws {
        let plain = try file("docs/plain.md")
        chmod(plain.path, 0o644)
        let read = try XCTUnwrap(WriteBarrier.facts(atPath: plain.path))
        XCTAssertEqual(read.mode & 0o777, 0o644)
        XCTAssertEqual(read.mode & S_IFMT, S_IFREG)
        XCTAssertEqual(read.owner, geteuid())
        XCTAssertEqual(read.flags & WriteBarrier.protectingFlags, 0)
        XCTAssertFalse(read.volumeIsReadOnly)
        XCTAssertFalse(read.hasACLEntries)
        XCTAssertNil(WriteBarrier.barrier(forFileAt: plain.path, isSandboxed: true), "writable here")

        let locked = try file("docs/locked.md")
        XCTAssertEqual(chflags(locked.path, UInt32(UF_IMMUTABLE)), 0)
        XCTAssertEqual((WriteBarrier.facts(atPath: locked.path)?.flags ?? 0) & UInt32(UF_IMMUTABLE), UInt32(UF_IMMUTABLE))
        XCTAssertEqual(WriteBarrier.barrier(forFileAt: locked.path, isSandboxed: true), .fileSystem)

        let readOnly = try file("docs/ro.md")
        chmod(readOnly.path, 0o444)
        XCTAssertEqual(WriteBarrier.barrier(forFileAt: readOnly.path, isSandboxed: true), .fileSystem)
        XCTAssertEqual(WriteBarrier.barrier(forFileAt: readOnly.path, isSandboxed: false), .fileSystem)

        // Any ACL entry is seen (here "everyone allow read", harmless).
        let text = "!#acl 1\ngroup:ABCDEFAB-CDEF-ABCD-EFAB-CDEF0000000C:everyone:12:allow:read\n"
        let acl = try XCTUnwrap(acl_from_text(text), "the ACL text parses")
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        XCTAssertEqual(acl_set_file(readOnly.path, ACL_TYPE_EXTENDED, acl), 0)
        XCTAssertTrue(WriteBarrier.hasACLEntries(atPath: readOnly.path))
        XCTAssertEqual(WriteBarrier.facts(atPath: readOnly.path).flatMap { barrier($0, user: .current) }, .sandbox,
                       "0444 with an ACL entry: in doubt")
        XCTAssertNil(WriteBarrier.facts(atPath: directory.appendingPathComponent("gone.md").path))
    }

    // MARK: - SourceEditEntry: what follows

    func testWhatFollowsAnAttempt() {
        let plain: SavedFileName = "doc.md"
        XCTAssertEqual(SourceEditEntry.next(after: nil, folderAsked: false), .entered)
        XCTAssertEqual(SourceEditEntry.next(after: nil, folderAsked: true), .entered)
        XCTAssertEqual(SourceEditEntry.next(after: .needsFolderAccess(fileName: plain), folderAsked: false),
                       .askForFolder)
        XCTAssertEqual(SourceEditEntry.next(after: .needsFolderAccess(fileName: plain), folderAsked: true),
                       .say(readOnly(plain)), "asked once per press: never a second panel")
        let others: [SourceEditSession.EnterRefusal] = [
            .alreadyEditing, .noFile, .missing(fileName: plain), .unreadable(fileName: plain),
            .tooLarge(fileName: plain), .readOnly(fileName: plain), .unsafe(fileName: plain)]
        for refusal in others {
            for asked in [false, true] {
                XCTAssertEqual(SourceEditEntry.next(after: refusal, folderAsked: asked), .say(refusal.message))
            }
        }
    }

    func testWhatFollowsTheFolderQuestion() {
        let refusal = SourceEditSession.EnterRefusal.needsFolderAccess(fileName: "doc.md")
        XCTAssertEqual(SourceEditEntry.next(after: .granted, refusal: refusal), .enterAgain)
        XCTAssertEqual(SourceEditEntry.next(after: .declined, refusal: refusal), .nothing, "the reader said no")
        XCTAssertEqual(SourceEditEntry.next(after: .grantedElsewhere, refusal: refusal), .say(readOnly("doc.md")))
    }

    /// The new refusal says, if ever, the read-only sentence, in both forms.
    func testTheNewRefusalSaysTheReadOnlySentence() {
        let inBundle = SavedFileName(textFileAt: URL(fileURLWithPath: "/r/X.textbundle/text.md"))
        XCTAssertEqual(SourceEditSession.EnterRefusal.needsFolderAccess(fileName: "notes.md").message,
                       "\u{201C}notes.md\u{201D} is read-only.")
        XCTAssertEqual(SourceEditSession.EnterRefusal.needsFolderAccess(fileName: inBundle).message,
                       "\u{201C}text.md\u{201D} in \u{201C}X.textbundle\u{201D} is read-only.")
    }

    // MARK: - The session

    /// The sandbox case passes every other check first (no panel for a file
    /// refused anyway), reads the file, builds no selection hint, changes
    /// nothing. The file system's case is today's refusal, before any read.
    func testOnlyTheSandboxsRefusalComesAfterEveryOtherCheck() throws {
        let doc = try file("docs/doc.md", "# Title\n")
        var reads: [String] = []
        let savedRead = SourceEditSession.readForEnter
        defer { SourceEditSession.readForEnter = savedRead }
        SourceEditSession.readForEnter = { reads.append($0.lastPathComponent); return try savedRead($0) }
        SourceEditSession.writeBarrierForEnter = { _ in .sandbox }
        let toasts = Toasts()
        let edit = session(DocumentLocation(documentURL: doc), toasts: toasts)
        var hints = 0
        XCTAssertEqual(edit.enter(atLine: 0, selection: { hints += 1; return nil }),
                       .needsFolderAccess(fileName: "doc.md"))
        XCTAssertEqual(reads, ["doc.md"], "every check ran, the read included")
        XCTAssertEqual(hints, 0)
        XCTAssertFalse(edit.isActive)
        XCTAssertEqual(edit.editor.text, "")
        XCTAssertTrue(toasts.said.isEmpty, "the session itself says nothing")

        // Refused anyway: that refusal, never the folder question.
        let big = try file("docs/big.md", String(repeating: "a", count: SourceEditSession.maximumEditableBytes + 1))
        XCTAssertEqual(session(DocumentLocation(documentURL: big)).enter(atLine: 0), .tooLarge(fileName: "big.md"))
        let folder = directory.appendingPathComponent("docs/folder.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        XCTAssertEqual(session(DocumentLocation(documentURL: folder)).enter(atLine: 0),
                       .unreadable(fileName: "folder.md"))

        // The file system's refusal: as in 1.18.0, before the file is read.
        reads.removeAll()
        SourceEditSession.writeBarrierForEnter = { _ in .fileSystem }
        XCTAssertEqual(session(DocumentLocation(documentURL: doc)).enter(atLine: 0), .readOnly(fileName: "doc.md"))
        XCTAssertTrue(reads.isEmpty)
    }

    /// The seam's default is the write barrier of THIS build: the switch is
    /// `SandboxAccessManager.isSandboxed`, nothing else (pinned on the source;
    /// the effect itself is `testTheFactsOfRealFiles`).
    func testTheSeamAsksTheWriteBarrierWithTheBuildsSwitch() throws {
        let source = try String(contentsOf: sourceURL("SourceEditSession.swift"), encoding: .utf8)
        XCTAssertTrue(source.contains(
            "WriteBarrier.barrier(forFileAt: $0, isSandboxed: SandboxAccessManager.isSandboxed)"))
        XCTAssertFalse(source.contains("isWritableFile(atPath: path) else { return .readOnly"),
                       "the old check is gone: one decision")
    }

    // MARK: - Whole presses

    private func numbered(_ count: Int) -> String {
        (1...count).map { "line \($0)\n" }.joined()
    }

    /// Granted: the editor opens exactly as asked (line, selection), after
    /// ONE panel for the document's folder that names the document.
    func testGrantedEntersAsTheReaderAsked() async throws {
        let world = World()
        let access = broker(world)
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let doc = try file("docs/doc.md", numbered(20))
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        let said = await press(edit, at: location, through: access, line: 3, selection: {
            SourceEditSession.SelectionHint(text: "line 7", lines: 6..<7)
        })
        XCTAssertEqual(said, [])
        XCTAssertTrue(edit.isActive)
        XCTAssertEqual(edit.editor.textView.selectedRange(), NSRange(location: 42, length: 6), "the selection carried")
        XCTAssertEqual(world.prompts, [FolderAccessBroker.canonicalPath(directory.appendingPathComponent("docs"))])
        XCTAssertEqual(world.purposes, [.editing(documentName: "doc.md")])

        // Without a selection: the line.
        let other = try file("docs/other.md", numbered(20))
        let otherLocation = DocumentLocation(documentURL: other)
        let second = session(otherLocation)
        let quiet = await press(second, at: otherLocation, through: access, line: 6)
        XCTAssertEqual(quiet, [])
        XCTAssertTrue(second.isActive)
        XCTAssertEqual(second.editor.caretLine, 6)
        XCTAssertEqual(world.prompts.count, 1, "a second document in the granted folder asks nothing")
    }

    /// A folder granted in an earlier launch (its bookmark saved) answers
    /// without a panel.
    func testAGrantOfAnEarlierLaunchAsksNothing() async throws {
        let world = World()
        world.saved = [directory.appendingPathComponent("docs", isDirectory: true)]
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let doc = try file("docs/doc.md")
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        let said = await press(edit, at: location, through: broker(world))
        XCTAssertEqual(said, [])
        XCTAssertTrue(edit.isActive)
        XCTAssertTrue(world.prompts.isEmpty)
    }

    /// Declined (or the panel closed): nothing at all, no toast. The next
    /// press is a new question (explicit), so it asks again.
    func testDeclinedDoesNothing() async throws {
        let world = World()
        world.answer = { _ in nil }
        let access = broker(world)
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let doc = try file("docs/doc.md")
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        let said = await press(edit, at: location, through: access)
        XCTAssertEqual(said, [], "no read-only toast: the reader said no")
        XCTAssertFalse(edit.isActive)
        XCTAssertEqual(world.prompts.count, 1)
        // A picture of that folder does not ask by itself after the decline.
        let picture = await access.requestAccess(forFileAt: directory.appendingPathComponent("docs/a.png"),
                                                 documentURL: doc, explicit: false)
        XCTAssertFalse(picture)
        XCTAssertEqual(world.prompts.count, 1)
        // The reader presses again: asked again, now granted.
        world.answer = { $0 }
        let again = await press(edit, at: location, through: access)
        XCTAssertEqual(again, [])
        XCTAssertTrue(edit.isActive)
        XCTAssertEqual(world.prompts.count, 2)
    }

    /// The reader granted ANOTHER folder: the read-only refusal, once, and no
    /// second panel.
    func testAnotherFolderIsTheReadOnlyRefusalOnce() async throws {
        let world = World()
        let elsewhere = directory.appendingPathComponent("elsewhere", isDirectory: true)
        try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
        world.answer = { _ in elsewhere }
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let doc = try file("docs/doc.md")
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        let said = await press(edit, at: location, through: broker(world))
        XCTAssertEqual(said, [readOnly("doc.md")])
        XCTAssertFalse(edit.isActive)
        XCTAssertEqual(world.prompts.count, 1)
    }

    /// A grant that covers the file but does not make it writable (an ACL
    /// entry that denies writing, measured in the probe): the read-only
    /// refusal once; the next press asks nothing (the folder is granted) and
    /// says it again.
    func testAGrantThatLeavesTheFileUnwritableIsSaidOnce() async throws {
        let world = World()
        world.grantsHelp = false
        let access = broker(world)
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let doc = try file("docs/doc.md")
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        let first = await press(edit, at: location, through: access)
        XCTAssertEqual(first, [readOnly("doc.md")])
        XCTAssertEqual(world.prompts.count, 1)
        let second = await press(edit, at: location, through: access)
        XCTAssertEqual(second, [readOnly("doc.md")])
        XCTAssertEqual(world.prompts.count, 1, "covered: no panel")
        XCTAssertFalse(edit.isActive)
    }

    /// A TextBundle: the folder that HOLDS the package is asked for (a panel
    /// cannot select inside one), although the app reads the package; the
    /// panel names the bundle, the refusal its text file.
    func testATextBundleAsksForTheFolderHoldingIt() async throws {
        let world = World()
        let access = broker(world)
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let text = try file("docs/Notes.textbundle/text.md", "# Notes\n")
        try FileManager.default.createDirectory(at: directory.appendingPathComponent("docs/Notes.textbundle/assets"),
                                                withIntermediateDirectories: true)
        let location = DocumentLocation(documentURL: text.deletingLastPathComponent(), textFileName: "text.md")
        XCTAssertNil(FolderAccessBroker.folderToAsk(forFileAt: location.contentURL, documentURL: location.contentURL),
                     "precondition: for READING nothing would be asked (the package is readable)")
        let edit = session(location)
        let said = await press(edit, at: location, through: access)
        XCTAssertEqual(said, [])
        XCTAssertTrue(edit.isActive)
        XCTAssertEqual(world.prompts, [FolderAccessBroker.canonicalPath(directory.appendingPathComponent("docs"))])
        XCTAssertEqual(world.purposes, [.editing(documentName: "Notes.textbundle")])

        // Another folder granted: the refusal names the text file in its bundle.
        let other = World()
        let assets = directory.appendingPathComponent("docs/Notes.textbundle/assets", isDirectory: true)
        other.answer = { _ in assets }
        SourceEditSession.writeBarrierForEnter = sandbox(other)
        let refused = session(location)
        let message = await press(refused, at: location, through: broker(other))
        XCTAssertEqual(message, [readOnly(location.savedFileName)])
    }

    /// The folder rule for writing: the file's folder, lifted out of the
    /// OUTERMOST package; never nil.
    func testTheFolderToEditIsNeverInsideAPackage() {
        let byName: (URL) -> Bool = { ["app", "rtfd"].contains($0.pathExtension) }
        func folder(_ path: String) -> String {
            FolderAccessBroker.folderToEdit(fileAt: URL(fileURLWithPath: path), isPackage: byName).path
        }
        XCTAssertEqual(folder("/Users/r/Notes/doc.md"), "/Users/r/Notes")
        XCTAssertEqual(folder("/Users/r/Notes/X.textbundle/text.md"), "/Users/r/Notes")
        XCTAssertEqual(folder("/Users/r/Notes/X.TEXTBUNDLE/text.markdown"), "/Users/r/Notes")
        XCTAssertEqual(folder("/A/Tool.app/Contents/Resources/Help.textbundle/text.md"), "/A", "the outermost")
        XCTAssertEqual(folder("/A/Letter.rtfd/notes.md"), "/A")
        XCTAssertEqual(folder("/A/v1.2/doc.md"), "/A/v1.2", "a dotted folder is a folder")
        XCTAssertEqual(folder("/doc.md"), "/")
    }

    /// The unsandboxed build never asks: the file system's refusal, as in
    /// 1.18.0; and its broker would not ask either.
    func testUnsandboxedNeverAsks() async throws {
        let world = World()
        SourceEditSession.writeBarrierForEnter = { WriteBarrier.barrier(forFileAt: $0, isSandboxed: false) }
        let doc = try file("docs/ro.md")
        chmod(doc.path, 0o444)
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        let said = await press(edit, at: location, through: broker(world, sandboxed: false))
        XCTAssertEqual(said, [readOnly("ro.md")])
        XCTAssertTrue(world.prompts.isEmpty)
        let direct = await broker(world, sandboxed: false).requestEditAccess(forFileAt: doc, documentName: "ro.md")
        XCTAssertEqual(direct, .declined)
        XCTAssertTrue(world.prompts.isEmpty)
    }

    /// A file the FILE SYSTEM protects keeps today's refusal in the sandbox
    /// too, with no panel.
    func testAFileSystemRefusalNeverAsks() async throws {
        let world = World()
        SourceEditSession.writeBarrierForEnter = { _ in .fileSystem }
        let doc = try file("docs/doc.md")
        let location = DocumentLocation(documentURL: doc)
        let said = await press(session(location), at: location, through: broker(world))
        XCTAssertEqual(said, [readOnly("doc.md")])
        XCTAssertTrue(world.prompts.isEmpty)
    }

    /// While this window edits nothing is asked (`enter` answers first). The
    /// question is the reader's press (explicit), so it is asked while ANOTHER
    /// window edits, as every explicit request is (constraint 26 rules out
    /// only automatic ones then).
    func testTheQuestionIsOnlyEverThePress() async throws {
        let world = World()
        let access = broker(world)
        SourceEditSession.writeBarrierForEnter = sandbox(world)
        let doc = try file("docs/doc.md")
        let location = DocumentLocation(documentURL: doc)
        let edit = session(location)
        _ = await press(edit, at: location, through: access)
        XCTAssertTrue(edit.isActive)
        XCTAssertEqual(world.prompts.count, 1)
        let again = await press(edit, at: location, through: access)
        XCTAssertEqual(again, [SourceEditSession.EnterRefusal.alreadyEditing.message])
        XCTAssertEqual(world.prompts.count, 1)
        XCTAssertTrue(SandboxAccessManager.shared.mayRaisePanel(explicit: true))
        let manager = try String(contentsOf: sourceURL("SandboxAccessManager.swift"), encoding: .utf8)
        XCTAssertTrue(manager.contains("await broker.requestEditAccess(forFileAt: file, documentName: documentName)"),
                      "no editing gate in front of the press")
    }

    // MARK: - Texts and the view

    func testThePanelSaysWhyAndNamesTheDocument() {
        XCTAssertEqual(SandboxAccessManager.panelMessage(for: .editing(documentName: "Notes.textbundle")),
                       "QuickMD needs access to this folder to edit \u{201C}Notes.textbundle\u{201D}. "
                       + "This is a one-time prompt per folder.")
        XCTAssertEqual(SandboxAccessManager.panelMessage(for: .localFiles),
                       "QuickMD needs access to this folder to display local images and open linked files. "
                       + "This is a one-time prompt per folder.", "the pictures' panel as in 1.18.0")
    }

    /// The view enters at ONE place and follows `SourceEditEntry` (the view
    /// cannot run in a test; pinned on its source).
    func testTheViewEntersThroughTheEntryRules() throws {
        let view = try String(contentsOf: sourceURL("MarkdownView.swift"), encoding: .utf8)
        XCTAssertEqual(view.components(separatedBy: "editSession.enter(").count - 1, 1, "one entry point")
        XCTAssertTrue(view.contains("SourceEditEntry.next(after: refusal, folderAsked: folderAsked)"))
        XCTAssertTrue(view.contains("SourceEditEntry.next(after: answer, refusal: refusal)"))
        XCTAssertTrue(view.contains("""
            SandboxAccessManager.shared.requestEditAccess(
                            forFileAt: location.contentURL, documentName: location.documentURL.lastPathComponent)
            """))
        XCTAssertTrue(view.contains("enterSourceEdit(atLine: line, sideBySide: sideBySide, folderAsked: true)"))
    }

    private func sourceURL(_ name: String) -> URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD/\(name)")
    }
}
