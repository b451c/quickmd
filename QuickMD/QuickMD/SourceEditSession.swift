import AppKit
import Combine

// MARK: - Source Edit session (v1.12 S-D2, S-D3, S-D7–S-D11)
//
// One per document window: entering the editor, saving, external changes,
// leaving, and the answers the close guard needs. The view (T5b) owns it as a
// @StateObject, mounts `editor`, and feeds it an `Environment`.
//
// The invariant everything here protects (S-D2): the RENDERED text always
// equals what is on disk; unsaved text exists only in the editor's buffer.
// The session therefore never binds the buffer to the rendered text — it
// hands the view text through `commitText` only when that text is on disk.
//
// S-D1: nothing here calls `updateChangeCount`, touches `window.undoManager`
// or uses `performClose`. The window's NSDocument is SwiftUI's viewer
// document, which autosaves in place: if it ever became edited AppKit would
// write the ORIGINAL text over the file.
//
// Main-thread by convention, deliberately NOT @MainActor — the SwiftUI view
// code that creates and drives it is nonisolated on the older SDK the CI
// runner builds with (constraints "CI builds on an OLDER SDK"; same reasoning
// as `FileWatcher` and `EditCloseGuard`).

final class SourceEditSession: ObservableObject {

    /// Above this the editor refuses to open: entering at the end of a 5 MB
    /// buffer measured ~1.8 s of TextKit layout (the caret's exact line top
    /// needs everything above it laid out), and typing comforts scan lines.
    /// A file that big is not a "fix the typo you are reading" edit.
    static let maximumEditableBytes = 2 * 1024 * 1024

    // MARK: Published state

    /// The editor is showing (the view mounts it over the rendered list).
    @Published private(set) var isActive = false
    /// The buffer holds text that is not on disk. Set on the first edit and
    /// re-checked exactly (`buffer == savedText`) before every prompt or
    /// close decision, so "typed and undid" never asks.
    @Published private(set) var isDirty = false
    /// The file changed on disk while the buffer was dirty — drives the
    /// "changed on disk" banner (S-D9).
    @Published private(set) var externalChange = false
    /// Published once per leave: what the view needs for the landing scroll.
    @Published private(set) var lastLeave: LeaveInfo?

    /// The editing surface. Its text storage IS the buffer.
    let editor = SourceEditorController()

    // MARK: Environment

    /// What the view supplies. Closures, so the session holds neither the
    /// window nor the view: window → close guard → handlers → session must not
    /// lead back to the window (every closed document would stay alive).
    struct Environment {
        /// The document (#73): the session reads, writes and compares its
        /// TEXT FILE (`contentURL`: the file itself, or `X.textbundle/text.md`)
        /// and names it by `savedFileName` (“text.md” in “X.textbundle”). Save
        /// a Copy starts beside the document, never inside a package.
        var location: DocumentLocation?
        /// The document window (weakly held by whoever provides it).
        var window: () -> NSWindow? = { nil }
        /// The text the rendered view currently shows, so entering only
        /// re-parses when the disk moved on. Nil = unknown: always commit.
        var renderedText: () -> String? = { nil }
        /// Make the rendered document show this LF text. Called only with
        /// text that is on disk.
        var commitText: (String) -> Void = { _ in }
        var toast: (String) -> Void = { _ in }
        /// Every buffer change through the editor — typing, undo, the
        /// session's own `replaceAll` (Discard Changes, Load Disk Version) —
        /// for the side-by-side preview. Per keystroke: must stay O(1).
        var bufferChanged: () -> Void = {}
        /// The buffer was replaced without an edit (`load` on entry, `reload`
        /// for a clean external change or Don't Save on close / quit). The
        /// preview follows at once; nothing else changes.
        var bufferReplaced: () -> Void = {}
    }

    var environment = Environment()

    // MARK: Prompts

    enum ConflictChoice: Equatable { case saveAnyway, loadDiskVersion, cancel }
    enum SaveFailedChoice: Equatable { case saveCopy, ok }

    /// Every question the session asks. Injectable so the tests can answer;
    /// `.standard` shows real sheets on the window (NSAlert / NSSavePanel
    /// `beginSheetModal`), begun SYNCHRONOUSLY when called — the close guard
    /// treats "a sheet is attached" as "confirmation in progress", so each
    /// follow-up sheet must be up before the previous handler returns.
    /// A nil window (the view not in a window yet) falls back to app-modal.
    struct Prompts {
        var unsavedChanges: (_ window: NSWindow?, _ fileName: SavedFileName,
                             _ completion: @escaping (UnsavedChangesAlert.Choice) -> Void) -> Void
        /// No Cancel: the window is already closing. `.save` or `.discard`.
        var unsavedChangesModal: (_ fileName: SavedFileName) -> UnsavedChangesAlert.Choice
        var saveConflict: (_ window: NSWindow?, _ fileName: SavedFileName,
                           _ completion: @escaping (ConflictChoice) -> Void) -> Void
        /// True = save as UTF-8.
        var encodingFallback: (_ window: NSWindow?, _ fileName: SavedFileName, _ encodingName: String,
                               _ completion: @escaping (Bool) -> Void) -> Void
        var saveFailed: (_ window: NSWindow?, _ error: Error,
                         _ completion: @escaping (SaveFailedChoice) -> Void) -> Void
        /// Where to put "Save a Copy…"; nil = cancelled.
        var copyDestination: (_ window: NSWindow?, _ suggestedName: String, _ directory: URL?,
                              _ completion: @escaping (URL?) -> Void) -> Void
        /// App-modal variant for the closing-window path.
        var copyDestinationModal: (_ suggestedName: String, _ directory: URL?) -> URL?
    }

    var prompts = Prompts.standard

    // MARK: Leaving

    /// What leaving tells the view (S-D10).
    struct LeaveInfo: Equatable {
        /// The caret's 0-based line in the saved text.
        let caretLine: Int
        /// Scroll the rendered view to the block holding `caretLine`: the
        /// session saved at least once or the caret left the entry line.
        /// Otherwise the list stays exactly where the reader left it.
        let shouldLand: Bool
        /// Distinguishes two leaves with the same values (`onChange`).
        let sequence: Int
    }

    // MARK: Entering

    /// Why `enter` did not enter. `message` is what the view toasts.
    enum EnterRefusal: Equatable {
        case alreadyEditing
        case noFile
        case missing(fileName: SavedFileName)
        case unreadable(fileName: SavedFileName)
        case tooLarge(fileName: SavedFileName)
        case readOnly(fileName: SavedFileName)
        /// Only the App Sandbox keeps the app from writing the file (1.18.1:
        /// a document reached through a read-only bookmark; `WriteBarrier`),
        /// and every other check passed. The view asks for the document's
        /// folder and enters again (`SourceEditEntry`). Its message is
        /// `.readOnly`'s, said only when no folder grant made the file
        /// writable.
        case needsFolderAccess(fileName: SavedFileName)
        /// Re-encoding the unchanged text would not reproduce the file's
        /// bytes (the decoder repaired something): a save would rewrite bytes
        /// the user never touched (S-D8 entry check).
        case unsafe(fileName: SavedFileName)

        /// One key per sentence and per form of the name (`SavedFileName.says`).
        var message: String {
            switch self {
            case .alreadyEditing:
                return L10n.tr("Already editing the source.")
            case .noFile:
                return L10n.tr("This document has no file to edit.")
            case .missing(let name):
                return name.says(
                    { L10n.tr("\u{201C}\($0)\u{201D} no longer exists.") },
                    inBundle: { L10n.tr("\u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} no longer exists.") })
            case .unreadable(let name):
                return name.says(
                    { L10n.tr("\u{201C}\($0)\u{201D} could not be read.") },
                    inBundle: { L10n.tr("\u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} could not be read.") })
            case .tooLarge(let name):
                return name.says(
                    { L10n.tr("\u{201C}\($0)\u{201D} is too large to edit here (the limit is 2 MB).") },
                    inBundle: { L10n.tr("""
                        \u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} is too large to edit here (the limit is 2 MB).
                        """) })
            case .readOnly(let name), .needsFolderAccess(let name):
                return name.says(
                    { L10n.tr("\u{201C}\($0)\u{201D} is read-only.") },
                    inBundle: { L10n.tr("\u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} is read-only.") })
            case .unsafe(let name):
                return name.says(
                    { L10n.tr("""
                        \u{201C}\($0)\u{201D} can’t be edited safely: \
                        saving would change parts of the file you did not edit.
                        """) },
                    inBundle: { L10n.tr("""
                        \u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} can’t be edited safely: \
                        saving would change parts of the file you did not edit.
                        """) })
            }
        }
    }

    // MARK: Internal state

    /// How the file is stored; a save writes the buffer back in it.
    private(set) var format = DocumentFileFormat(encoding: .utf8, hasBOM: false, lineEnding: .lf)
    /// The file bytes the buffer is based on: as read on entry, as written by
    /// our last save, or as acknowledged by the user (Keep My Version). A disk
    /// that differs from these was changed by someone else. Moves only
    /// together with `savedText` and `format` — never ahead of a write.
    private(set) var baseBytes = Data()
    /// The LF text matching `baseBytes` — the clean state of the buffer.
    private(set) var savedText = ""
    /// A chain of prompts (unsaved changes → conflict → encoding → save
    /// failed → save panel) is on screen. While it is, nothing else may start
    /// a sheet or change the buffer: `save` / `requestLeave` / the guard's
    /// `confirm` report false at once, the banner and menu actions do nothing,
    /// and a disk change only keeps the rendered text in step with the disk.
    private(set) var isPrompting = false
    /// The caret's line right after entering (0-based).
    private var entryLine = 0
    private var hasSavedOnce = false
    /// The file had mixed line endings; the first save unifies them and says so.
    private var hasMixedLineEndings = false
    private var leaveSequence = 0
    /// Set while the session itself replaces the buffer (`replaceAll`), so
    /// the editor's `onChange` does not flip the dirty flag on and off.
    private var isApplyingOwnEdit = false
    private weak var closeGuard: EditCloseGuard?
    /// The second look at a file that became empty (see `handleDiskChange`).
    private var emptyFileRecheck: DispatchWorkItem?

    /// A file that suddenly reads EMPTY may be another program half-way
    /// through a non-atomic save (truncate, then write): adopting it at once
    /// would show a clean, empty buffer for a moment and lose the caret.
    /// Looked at again after this long.
    static let defaultEmptyFileRecheckDelay: TimeInterval = 0.3
    /// `defaultEmptyFileRecheckDelay`; tests set 0 so they do not depend on
    /// wall-clock time.
    var emptyFileRecheckDelay = SourceEditSession.defaultEmptyFileRecheckDelay

    /// What the session last asked the view to show (`commit`) — nil before
    /// the first entry. Lets a disk event that brings back the base bytes
    /// repair a rendered text that was left showing something else.
    private var lastCommittedText: String?

    /// The beep for a request that arrives while a prompt is up (a close or
    /// quit, a banner or menu action). Replaced in tests (no sound from a
    /// test run).
    static var beep: () -> Void = { NSSound.beep() }

    /// How `enter` reads the file. Replaced in tests to prove that a file of
    /// the wrong kind is refused UNREAD: on current macOS `Data(contentsOf:)`
    /// itself refuses a FIFO or a device, so only a recorded read shows that
    /// the session's own kind check ran first (it holds on every Foundation).
    static var readForEnter: (URL) throws -> Data = { try Data(contentsOf: $0) }

    /// Whether `enter` may write the file at the path, and if not who
    /// refuses (`WriteBarrier`; nil: writable). Replaced in tests: the test
    /// process is not sandboxed, so only a seam shows the sandbox's answer.
    static var writeBarrierForEnter: (String) -> WriteBarrier? = {
        WriteBarrier.barrier(forFileAt: $0, isSandboxed: SandboxAccessManager.isSandboxed)
    }

    init() {
        editor.onChange = { [weak self] in
            self?.bufferDidChange()
            self?.environment.bufferChanged()
        }
        editor.onReplace = { [weak self] in self?.environment.bufferReplaced() }
        editor.onEscape = { [weak self] in self?.escape() }
    }

    deinit {
        emptyFileRecheck?.cancel()
    }

    private var fileName: SavedFileName {
        environment.location?.savedFileName ?? SavedFileName(file: L10n.tr("Untitled"))
    }

    /// The file the session reads and writes (`DocumentLocation.contentURL`).
    private var fileURL: URL? { environment.location?.contentURL }

    private var window: NSWindow? {
        environment.window() ?? editor.textView.window
    }

    /// "The buffer equals the saved text", LITERALLY: UTF-16 code units, not
    /// Swift's `==` (canonical equivalence — "é" precomposed and decomposed
    /// compare equal, and a buffer differing only in normalization would
    /// count as clean and never be saved).
    static func isSameText(_ lhs: String, _ rhs: String) -> Bool {
        lhs.utf16.count == rhs.utf16.count && lhs.utf16.elementsEqual(rhs.utf16)
    }

    private var bufferMatchesSaved: Bool { Self.isSameText(editor.text, savedText) }

    /// Every "make the rendered view show this" goes through here, so the
    /// session knows what the view shows.
    private func commit(_ text: String) {
        lastCommittedText = text
        environment.commitText(text)
    }

    /// The rendered selection, for carrying it into the editor (S-D14b): its
    /// plain text, the rendered text right before and after it inside its
    /// first / last row (to tell apart several occurrences —
    /// `SourceEditSupport.sourceRange(ofSelection:before:after:in:lines:)`),
    /// and the 0-based source lines of the blocks it touches
    /// (`DocumentReadingPosition.selectionHint`).
    struct SelectionHint: Equatable {
        let text: String
        var before = ""
        var after = ""
        let lines: Range<Int>
    }

    /// A carry-over is for "select a typo, fix it": a selection over more
    /// rows than this is not looked for (and its text is never built — ⌘A on
    /// a large document must not produce megabytes that cannot match).
    /// Rows are single blocks (one paragraph, one list, one loose-list item),
    /// so a few short paragraphs are already several rows; the length cap
    /// below is what bounds the text.
    static let selectionHintMaxRows = 8
    /// Longer hint texts are ignored, for the same reason.
    static let selectionHintMaxLength = 1000
    /// Rendered characters of context on each side of the selection.
    static let selectionHintContextLength = 40

    /// Enters the editor with the caret at the start of 0-based `line` (nil:
    /// the top), scrolled to the top of the visible area — the view converts
    /// the reading position's 1-based `editorLine()`. `selection` supplies
    /// the rendered selection as a hint; it is asked only once every entry
    /// check has passed (building it costs, a refusal must not). If its text
    /// occurs literally in its source lines, that occurrence is selected
    /// instead, its first line at the top (select a typo, ⌥⌘E, type the fix);
    /// otherwise the caret goes to `line` as without one. Returns nil when it
    /// entered; otherwise nothing changed and the refusal says why. Checks in
    /// the spec's order: no file, missing, unreadable, read-only, too large,
    /// unsafe. A file only the SANDBOX keeps from writing (1.18.1,
    /// `WriteBarrier.sandbox`) is no read-only file: it goes through every
    /// later check and only then is refused `.needsFolderAccess`, so the
    /// folder is never asked for a file that would be refused anyway (too
    /// large, unsafe). The view requests focus after mounting the editor
    /// (`focusEditor`).
    @discardableResult
    func enter(atLine line: Int?, selection: (() -> SelectionHint?)? = nil) -> EnterRefusal? {
        guard !isActive, !isPrompting else { return .alreadyEditing }
        guard let location = environment.location else { return .noFile }
        let url = location.contentURL
        let name = location.savedFileName
        let path = url.path
        let fileManager = FileManager.default
        guard fileManager.fileExists(atPath: path) else { return .missing(fileName: name) }
        guard fileManager.isReadableFile(atPath: path) else { return .unreadable(fileName: name) }
        let barrier = Self.writeBarrierForEnter(path)
        if barrier == .fileSystem { return .readOnly(fileName: name) }
        // The KIND, before any read: a folder passes all three checks above
        // (a TextBundle handed over as the file did), and a FIFO or a device
        // is no document; never left to how a Foundation version reads one.
        // `stat`, not `lstat` (`attributesOfItem`): like the writer
        // (`DocumentFileWriter`, which refuses anything but a regular file
        // too), a symbolic link to a regular file is edited through the link.
        var info = stat()
        guard stat(path, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { return .unreadable(fileName: name) }
        // Size from the same `stat` first (the target's, never the link's):
        // a huge file is refused unread.
        if info.st_size > Int64(Self.maximumEditableBytes) {
            return .tooLarge(fileName: name)
        }
        // Fresh from disk, not the rendered text: the watcher's debounce may lag.
        guard let data = try? Self.readForEnter(url) else { return .unreadable(fileName: name) }
        guard data.count <= Self.maximumEditableBytes else { return .tooLarge(fileName: name) }
        guard let decoded = DocumentFileFormat.decode(data) else { return .unreadable(fileName: name) }
        guard decoded.isLosslessDecode else { return .unsafe(fileName: name) }
        if barrier == .sandbox { return .needsFolderAccess(fileName: name) }

        adopt(decoded, bytes: data)
        hasSavedOnce = false
        externalChange = false
        isDirty = false
        if environment.renderedText().map({ Self.isSameText($0, decoded.text) }) ?? false {
            lastCommittedText = decoded.text
        } else {
            commit(decoded.text)
        }
        editor.load(decoded.text)
        installGuardIfNeeded()
        closeGuard?.setEdited(false)
        isActive = true
        if let hint = selection?(), hint.text.utf16.count <= Self.selectionHintMaxLength,
           let range = SourceEditSupport.sourceRange(ofSelection: hint.text, before: hint.before,
                                                     after: hint.after, in: decoded.text, lines: hint.lines) {
            // Select, then put the first line at the top WITHOUT moving the
            // caret (`placeCaret` would collapse the selection).
            editor.select(range)
            editor.scroll(toLine: SourceEditSupport.line(containing: range.location, in: decoded.text))
        } else {
            editor.placeCaret(atLine: max(line ?? 0, 0))
        }
        entryLine = editor.caretLine
        return nil
    }

    func focusEditor() {
        editor.focus()
    }

    /// Side by side on or off (⌥⇧⌘E, the pill) while editing: allowed only
    /// when no prompt is up — like every other menu action, it beeps then
    /// (the layout must not change under the Esc or conflict sheet).
    func mayChangeLayout() -> Bool {
        guard isActive else { return false }
        guard !isPrompting else {
            Self.beep()
            return false
        }
        return true
    }

    /// Esc while editing (S-D10): closes the find bar first, then leaves. The
    /// ONE place that decides it — reached from the text view (`onEscape`)
    /// and from the window's key monitor when the focus is elsewhere (a
    /// banner button, a sidebar control, nothing). Esc inside the find bar's
    /// own field never gets here: the bar closes itself.
    func escape() {
        guard isActive else { return }
        if editor.isFindBarVisible {
            editor.hideFind()
        } else {
            requestLeave()
        }
    }

    /// Format, base bytes and saved text always move TOGETHER — from one read
    /// of the disk, or from one successful write.
    private func adopt(_ decoded: DocumentFileFormat.Decoded, bytes: Data) {
        format = decoded.format
        baseBytes = bytes
        savedText = decoded.text
        hasMixedLineEndings = decoded.hasMixedLineEndings
    }

    /// The guard is installed once per window and stays; while the session
    /// is inactive or clean it answers "not dirty" and forwards everything.
    private func installGuardIfNeeded() {
        guard let window else { return }
        if let closeGuard, closeGuard.window === window, !closeGuard.isClosed { return }
        closeGuard = EditCloseGuard.install(on: window, handlers: EditCloseGuard.Handlers(
            isDirty: { [weak self] in self?.checkDirty() ?? false },
            confirm: { [weak self] window, completion in
                guard let self else { return completion(true) }
                self.confirmClose(on: window, completion: completion)
            },
            resolveSynchronously: { [weak self] _ in self?.resolveSynchronously() }
        ))
    }

    // MARK: - Dirty state

    private func bufferDidChange() {
        guard !isApplyingOwnEdit, isActive else { return }
        markDirty()
    }

    /// The exact check: the flag only says "something was typed". Clears the
    /// flag (and the close button's dot) when the buffer is back to the saved
    /// text. Cheap while clean — the comparison runs only once flagged.
    ///
    /// Once flagged it compares the whole buffer: up to tens of ms on a 2 MB
    /// buffer. For a user action (save, leave, close) — anything evaluated
    /// often (menu enabling, a view's `body`) must read the published
    /// `isDirty` and never call this.
    @discardableResult
    func checkDirty() -> Bool {
        guard isActive, isDirty else { return false }
        if bufferMatchesSaved { markClean() }
        return isDirty
    }

    private func markDirty() {
        guard !isDirty else { return }
        isDirty = true
        installGuardIfNeeded()
        closeGuard?.setEdited(true)
    }

    private func markClean() {
        if isDirty { isDirty = false }
        closeGuard?.setEdited(false)
    }

    /// After the session changed the buffer or the saved text: the flag
    /// follows what the buffer really holds. Never "clean" on faith — a
    /// refused `replaceAll` leaves the user's text in place, still unsaved.
    private func syncDirtyWithBuffer() {
        if bufferMatchesSaved { markClean() } else { markDirty() }
    }

    /// Runs `body` (which replaces the buffer through the editor) without the
    /// edit counting as the user's.
    private func replaceBufferAsOwnEdit(_ body: () -> Void) {
        isApplyingOwnEdit = true
        body()
        isApplyingOwnEdit = false
    }

    // MARK: - Prompt chains

    /// Runs one prompt chain unless one is already running (then `completion`
    /// gets false at once). `body` receives the chain's ONLY exit: it ends the
    /// chain and reports the result, once — every path of `body` must call it.
    private func runChain(_ completion: ((Bool) -> Void)?, _ body: (@escaping (Bool) -> Void) -> Void) {
        guard !isPrompting else {
            completion?(false)
            return
        }
        isPrompting = true
        var finished = false
        body { [weak self] result in
            guard !finished else { return }
            finished = true
            self?.isPrompting = false
            completion?(result)
        }
    }

    // MARK: - Saving (S-D7)

    /// ⌘S. Synchronous except for prompts; `then` gets true once the buffer
    /// is on disk (or nothing needed saving) and false on cancel, failure, or
    /// when another prompt is already up — called after the last prompt is
    /// answered.
    func save(then completion: ((Bool) -> Void)? = nil) {
        guard isActive else { completion?(false); return }
        runChain(completion) { finish in
            performSave(window: window, finish: finish)
        }
    }

    /// The save steps, inside a chain. `window` is where every follow-up sheet
    /// goes — the one the chain started on (the guard's `confirm` hands its
    /// own: a sheet elsewhere, or none, would look like a lost confirmation).
    private func performSave(window: NSWindow?, finish: @escaping (Bool) -> Void) {
        guard isActive, environment.location != nil else { return finish(false) }
        let text = editor.text
        // Nothing to write — unless the banner is up: then the disk is not
        // what the buffer holds, and the conflict flow decides.
        if !externalChange && Self.isSameText(text, savedText) {
            markClean()
            return finish(true)
        }
        if let data = format.encode(text) {
            saveCheckingDisk(text: text, data: data, format: format, window: window, finish: finish)
            return
        }
        prompts.encodingFallback(window, fileName, Self.displayName(of: format.encoding)) { [self] useUTF8 in
            guard useUTF8 else { return finish(false) }
            let fallback = format.utf8Fallback
            // UTF-8 represents every String.
            guard let data = fallback.encode(text) else { return finish(false) }
            saveCheckingDisk(text: text, data: data, format: fallback, window: window, finish: finish)
        }
    }

    /// Step 2: the disk must still hold `baseBytes`, or the user decides —
    /// about the version they were shown. Save Anyway re-reads the disk: if
    /// it moved while the prompt was up, the user is asked again about the
    /// NEW version; nothing is ever overwritten (or "restored" over) unseen.
    private func saveCheckingDisk(text: String, data: Data, format target: DocumentFileFormat,
                                  window: NSWindow?, finish: @escaping (Bool) -> Void) {
        guard let url = fileURL else { return finish(false) }
        // Unreadable / missing: nothing to conflict with — the write reports it.
        guard let disk = try? Data(contentsOf: url), disk != baseBytes else {
            return write(text: text, data: data, format: target, restoring: baseBytes,
                         window: window, finish: finish)
        }
        // The disk moved on: the rendered view shows it, the banner says so.
        noteExternalChange(disk)
        prompts.saveConflict(window, fileName) { [self] choice in
            switch choice {
            case .saveAnyway:
                if let now = try? Data(contentsOf: url), now != disk {
                    saveCheckingDisk(text: text, data: data, format: target, window: window, finish: finish)
                    return
                }
                // `baseBytes` stays until the write succeeded; a failed write
                // puts back exactly the version the user agreed to replace.
                write(text: text, data: data, format: target, restoring: disk, window: window, finish: finish)
            case .loadDiskVersion:
                applyDiskVersion()
                finish(false)
            case .cancel:
                finish(false)
            }
        }
    }

    /// Steps 3 and 4.
    private func write(text: String, data: Data, format target: DocumentFileFormat, restoring: Data,
                       window: NSWindow?, finish: @escaping (Bool) -> Void) {
        guard let location = environment.location else { return finish(false) }
        do {
            try DocumentFileWriter.write(data, to: location.contentURL, restoring: restoring)
        } catch {
            // The buffer stays dirty; the user can keep a copy of it.
            prompts.saveFailed(window, error) { [self] choice in
                guard choice == .saveCopy else { return finish(false) }
                prompts.copyDestination(window, location.copyName, location.copyFolder) { [self] destination in
                    if let destination { writeCopy(data, to: destination) }
                    finish(false)
                }
            }
            return
        }
        didSave(text: text, data: data, format: target)
        finish(true)
    }

    private func didSave(text: String, data: Data, format target: DocumentFileFormat) {
        format = target
        baseBytes = data
        savedText = text
        hasSavedOnce = true
        externalChange = false
        let unified = hasMixedLineEndings
        hasMixedLineEndings = false
        commit(text)
        syncDirtyWithBuffer()
        environment.toast(unified ? L10n.tr("Saved · line endings unified to \(Self.displayName(of: target.lineEnding))")
                                  : L10n.tr("Saved"))
    }

    /// The disk differs from `baseBytes` (seen by the save check): keep the
    /// rendered text equal to it and show the banner. Base and saved text stay.
    private func noteExternalChange(_ data: Data) {
        guard let decoded = DocumentFileFormat.decode(data) else { return }
        commit(decoded.text)
        externalChange = true
    }

    /// A copy is a new file the save panel granted: a plain (non-atomic)
    /// write. The document itself stays unsaved.
    @discardableResult
    private func writeCopy(_ data: Data, to destination: URL) -> Bool {
        do {
            try data.write(to: destination)
            environment.toast(L10n.tr("Copy saved"))
            return true
        } catch {
            environment.toast(L10n.tr("The copy could not be saved: \(error.localizedDescription)"))
            return false
        }
    }

    static func displayName(of encoding: DocumentFileFormat.Encoding) -> String {
        switch encoding {
        case .utf8: return "UTF-8"
        case .utf16LittleEndian, .utf16BigEndian: return "UTF-16"
        case .isoLatin1: return "ISO Latin 1"
        }
    }

    static func displayName(of lineEnding: DocumentFileFormat.LineEnding) -> String {
        switch lineEnding {
        case .lf: return "LF"
        case .crlf: return "CRLF"
        case .cr: return "CR"
        }
    }

    // MARK: - Leaving (S-D10)

    /// Esc, Done, the toggle command. Clean → leaves at once. Dirty → the
    /// unsaved-changes sheet: Save leaves only if the save succeeded, Don't
    /// Save leaves and drops the buffer, Cancel stays. `then(true)` = left;
    /// false also when another prompt is already up.
    func requestLeave(then completion: ((Bool) -> Void)? = nil) {
        guard isActive else { completion?(false); return }
        runChain(completion) { finish in
            guard checkDirty() else {
                leave()
                return finish(true)
            }
            let window = self.window
            prompts.unsavedChanges(window, fileName) { [self] choice in
                switch choice {
                case .save:
                    performSave(window: window) { [self] saved in
                        if saved { leave() }
                        finish(saved)
                    }
                case .discard:
                    leave(discarding: true)
                    finish(true)
                case .cancel:
                    finish(false)
                }
            }
        }
    }

    /// `discarding`: Don't Save — the buffer the caret is in is thrown away,
    /// so its line means nothing for the rendered (saved) text: land only if
    /// something was saved (the list shows that text, not where the reader
    /// left it), and at most on the saved text's last line. Best effort: after
    /// "saved once, then more edits discarded" the line is the DISCARDED
    /// buffer's caret line clamped to the saved text, so it can be off by the
    /// number of lines inserted above the caret after that save.
    private func leave(discarding: Bool = false) {
        var line = editor.caretLine
        if discarding {
            line = min(line, SourceEditSupport.lineCount(in: savedText) - 1)
        }
        leaveSequence += 1
        emptyFileRecheck?.cancel()
        emptyFileRecheck = nil
        // A finished session keeps nothing alive: a focus request that never
        // reached a window must not fire on a later mount, and the undo stack
        // (operations holding removed text) goes — the next `enter` loads
        // fresh from disk anyway.
        editor.cancelPendingFocus()
        editor.undoManager.removeAllActions()
        isActive = false
        externalChange = false
        if isDirty { isDirty = false }
        closeGuard?.setEdited(false)
        let shouldLand = discarding ? hasSavedOnce : (hasSavedOnce || line != entryLine)
        lastLeave = LeaveInfo(caretLine: max(line, 0), shouldLand: shouldLand, sequence: leaveSequence)
    }

    /// "Discard Changes": back to the saved text as ONE undoable edit (⌘Z
    /// brings the changes back, and with them the dirty state); stays in the
    /// mode. With the banner up the saved text is no longer what is on disk —
    /// "drop my edits" then means the disk version (`loadDiskVersion`).
    func discardChanges() {
        guard isActive else { return }
        guard !isPrompting else { return Self.beep() }
        if externalChange { return applyDiskVersion() }
        if !bufferMatchesSaved {
            replaceBufferAsOwnEdit { editor.replaceAll(with: savedText) }
        }
        syncDirtyWithBuffer()
    }

    // MARK: - External changes (S-D9)

    /// The view's file watcher fired while the session is active.
    func diskDidChange() {
        emptyFileRecheck?.cancel()
        emptyFileRecheck = nil
        handleDiskChange(adoptingEmpty: false)
    }

    private func handleDiskChange(adoptingEmpty: Bool) {
        guard isActive, let url = fileURL,
              let data = try? Data(contentsOf: url) else { return }
        guard data != baseBytes else {
            // Our own save's echo, a touch — or the file went back to the
            // version the buffer is based on: after a change the banner
            // showed, or after a moment of emptiness (a non-atomic writer
            // re-saving the same content between truncate and write — the ""
            // was committed, the recheck is now cancelled). Either way the
            // rendered text must be the saved text again.
            externalChange = false
            if !(lastCommittedText.map { Self.isSameText($0, savedText) } ?? true) {
                commit(savedText)
            }
            return
        }
        guard let decoded = DocumentFileFormat.decode(data) else { return }
        // Rendered == disk, whatever the buffer holds.
        commit(decoded.text)
        // A prompt is up (its chain is deciding about the buffer), or the
        // buffer holds unsaved text: the banner, never a replaced buffer.
        if isPrompting || checkDirty() {
            externalChange = true
            return
        }
        if let refusal = refusal(forDisk: decoded, bytes: data) {
            // Clean, so nothing is lost; continuing would mean saving a file
            // this session could not have entered.
            leave()
            environment.toast(refusal.message)
            return
        }
        if data.isEmpty && !baseBytes.isEmpty && !adoptingEmpty {
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                self.emptyFileRecheck = nil
                self.handleDiskChange(adoptingEmpty: true)
            }
            emptyFileRecheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + emptyFileRecheckDelay, execute: work)
            return
        }
        adopt(decoded, bytes: data)
        externalChange = false
        editor.reload(decoded.text)
    }

    /// The entry checks that still matter for a file already open.
    private func refusal(forDisk decoded: DocumentFileFormat.Decoded, bytes: Data) -> EnterRefusal? {
        if bytes.count > Self.maximumEditableBytes { return .tooLarge(fileName: fileName) }
        if !decoded.isLosslessDecode { return .unsafe(fileName: fileName) }
        return nil
    }

    /// Reads the disk for a banner action. Nil (after a toast saying why) when
    /// it cannot be read or this session could not have entered it.
    private func readDiskForAdoption() -> (decoded: DocumentFileFormat.Decoded, bytes: Data)? {
        guard let url = fileURL else { return nil }
        guard FileManager.default.fileExists(atPath: url.path) else {
            environment.toast(EnterRefusal.missing(fileName: fileName).message)
            return nil
        }
        guard let data = try? Data(contentsOf: url), let decoded = DocumentFileFormat.decode(data) else {
            environment.toast(EnterRefusal.unreadable(fileName: fileName).message)
            return nil
        }
        if let refusal = refusal(forDisk: decoded, bytes: data) {
            environment.toast(refusal.message)
            return nil
        }
        return (decoded, data)
    }

    /// Banner: "Keep My Version". The disk's current content — bytes, text
    /// AND format — becomes the base: acknowledged, so a later save does not
    /// ask again, and written back in the file's NEW format (a CRLF file git
    /// rewrote as LF stays LF). The buffer is dirty against that text. A disk
    /// that cannot be read or entered keeps the banner (base and saved text
    /// never get out of step).
    func keepMyVersion() {
        guard isActive else { return }
        guard !isPrompting else { return Self.beep() }
        guard let disk = readDiskForAdoption() else { return }
        adopt(disk.decoded, bytes: disk.bytes)
        externalChange = false
        syncDirtyWithBuffer()
    }

    /// Banner: "Load Disk Version". Replaces the buffer as ONE undoable edit
    /// — ⌘Z brings the user's text back, dirty again — and adopts the disk as
    /// the clean state.
    func loadDiskVersion() {
        guard isActive else { return }
        guard !isPrompting else { return Self.beep() }
        applyDiskVersion()
    }

    /// `loadDiskVersion` without the prompt check — also the conflict
    /// prompt's answer, from inside its chain.
    private func applyDiskVersion() {
        guard isActive, let disk = readDiskForAdoption() else { return }
        adopt(disk.decoded, bytes: disk.bytes)
        externalChange = false
        commit(disk.decoded.text)
        if !bufferMatchesSaved {
            replaceBufferAsOwnEdit { editor.replaceAll(with: disk.decoded.text) }
        }
        syncDirtyWithBuffer()
    }

    // MARK: - Close guard (S-D11)

    /// The guard's `confirm`: the unsaved-changes sheet on that window.
    /// `completion(true)` only once clean — saved, or Don't Save reverted the
    /// buffer (also when another tab then cancels the quit and this window
    /// stays open). A close or quit that arrives while one of our prompts is
    /// up (Esc's sheet, a save's) is cancelled with a beep, not queued.
    private func confirmClose(on window: NSWindow, completion: @escaping (Bool) -> Void) {
        guard !isPrompting else {
            Self.beep()
            return completion(false)
        }
        guard checkDirty() else { return completion(true) }
        runChain(completion) { finish in
            prompts.unsavedChanges(window, fileName) { [self] choice in
                switch choice {
                case .save:
                    performSave(window: window, finish: finish)
                case .discard:
                    revertToSaved()
                    finish(true)
                case .cancel:
                    finish(false)
                }
            }
        }
    }

    /// Don't Save on close: the buffer really goes back to the saved text
    /// (not undoable — the window is closing), the caret stays put.
    private func revertToSaved() {
        editor.reload(savedText)
        syncDirtyWithBuffer()
    }

    /// The window is already closing and cannot be kept: app-modal Save /
    /// Don't Save, and Save writes without further questions — UTF-8 if the
    /// encoding cannot hold the text, over a changed disk (the user said
    /// Save), and a copy through an app-modal panel if the write fails.
    private func resolveSynchronously() {
        guard checkDirty(), let location = environment.location else { return }
        let url = location.contentURL
        guard prompts.unsavedChangesModal(fileName) == .save else { return revertToSaved() }
        let text = editor.text
        let target = format.encode(text) != nil ? format : format.utf8Fallback
        guard let data = target.encode(text) else { return }
        let onDisk = (try? Data(contentsOf: url)) ?? baseBytes
        do {
            try DocumentFileWriter.write(data, to: url, restoring: onDisk)
            didSave(text: text, data: data, format: target)
        } catch {
            // Until a copy is written or the user gives up on the panel.
            while let destination = prompts.copyDestinationModal(location.copyName, location.copyFolder) {
                if writeCopy(data, to: destination) { break }
            }
        }
    }
}

// MARK: - Standard prompts

extension SourceEditSession.Prompts {

    static let conflictSaveAnywayIdentifier = "source-conflict-save-anyway"
    static let conflictLoadDiskIdentifier = "source-conflict-load-disk"
    static let conflictCancelIdentifier = "source-conflict-cancel"
    static let encodingUTF8Identifier = "source-encoding-utf8"
    static let encodingCancelIdentifier = "source-encoding-cancel"
    static let saveFailedCopyIdentifier = "source-savefail-copy"
    static let saveFailedOKIdentifier = "source-savefail-ok"
    static let copyPanelIdentifier = "source-copy-panel"

    /// Real sheets on the window, app-modal without one — with the same
    /// buttons either way (the unsaved-changes prompt keeps its Cancel).
    static let standard = SourceEditSession.Prompts(
        unsavedChanges: { window, fileName, completion in
            guard let window else {
                let alert = UnsavedChangesAlert.makeAlert(fileName: fileName, allowsCancel: true)
                return completion(UnsavedChangesAlert.choice(for: alert.runModal()))
            }
            UnsavedChangesAlert.beginSheet(on: window, fileName: fileName, completion: completion)
        },
        unsavedChangesModal: { fileName in
            UnsavedChangesAlert.runModal(fileName: fileName)
        },
        saveConflict: { window, fileName, completion in
            run(makeConflictAlert(fileName: fileName), on: window) { response in
                switch response {
                case .alertFirstButtonReturn: completion(.saveAnyway)
                case .alertSecondButtonReturn: completion(.loadDiskVersion)
                default: completion(.cancel)
                }
            }
        },
        encodingFallback: { window, fileName, encodingName, completion in
            run(makeEncodingAlert(fileName: fileName, encodingName: encodingName), on: window) {
                completion($0 == .alertFirstButtonReturn)
            }
        },
        saveFailed: { window, error, completion in
            let alert = NSAlert()
            alert.alertStyle = .critical
            let localized = error as? LocalizedError
            alert.messageText = localized?.errorDescription ?? error.localizedDescription
            alert.informativeText = [localized?.failureReason, localized?.recoverySuggestion]
                .compactMap { $0 }.joined(separator: "\n\n")
            addButton(to: alert, L10n.tr("Save a Copy…"), identifier: saveFailedCopyIdentifier)
            addButton(to: alert, L10n.tr("OK"), identifier: saveFailedOKIdentifier, key: "\u{1b}")
            run(alert, on: window) { completion($0 == .alertFirstButtonReturn ? .saveCopy : .ok) }
        },
        copyDestination: { window, suggestedName, directory, completion in
            let panel = copyPanel(suggestedName: suggestedName, directory: directory)
            guard let window else {
                return completion(panel.runModal() == .OK ? panel.url : nil)
            }
            panel.beginSheetModal(for: window) { response in
                completion(response == .OK ? panel.url : nil)
            }
        },
        copyDestinationModal: { suggestedName, directory in
            let panel = copyPanel(suggestedName: suggestedName, directory: directory)
            return panel.runModal() == .OK ? panel.url : nil
        }
    )

    /// Built separately so the tests can check the buttons without a sheet.
    static func makeConflictAlert(fileName: SavedFileName) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = fileName.says(
            { L10n.tr("\u{201C}\($0)\u{201D} has been changed by another application.") },
            inBundle: { L10n.tr("\u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} has been changed by another application.") })
        // "Save Anyway" and "Load Disk Version" name the buttons below: the
        // translation uses the same words as their keys.
        alert.informativeText = L10n.tr("""
            Save Anyway replaces the other version with yours. Load Disk Version \
            shows the file as it is on disk; Undo brings your text back.
            """)
        // No default button: Return must not overwrite another application's
        // changes on reflex. Escape cancels.
        addButton(to: alert, L10n.tr("Save Anyway"), identifier: conflictSaveAnywayIdentifier, key: "")
        addButton(to: alert, L10n.tr("Load Disk Version"), identifier: conflictLoadDiskIdentifier)
        addButton(to: alert, L10n.tr("Cancel"), identifier: conflictCancelIdentifier, key: "\u{1b}")
        return alert
    }

    /// Says nothing about line endings: a mixed file has them unified by the
    /// same save, a uniform one keeps them — one sentence true for both is
    /// the one about the characters.
    static func makeEncodingAlert(fileName: SavedFileName, encodingName: String) -> NSAlert {
        let alert = NSAlert()
        alert.alertStyle = .warning
        // `encodingName` is the encoding's own name ("UTF-16"), never translated.
        alert.messageText = fileName.says(
            { L10n.tr("\u{201C}\($0)\u{201D} uses \(encodingName), which cannot store some of the characters you typed.") },
            inBundle: { L10n.tr("""
                \u{201C}\($0)\u{201D} in \u{201C}\($1)\u{201D} uses \(encodingName), \
                which cannot store some of the characters you typed.
                """) })
        alert.informativeText = L10n.tr("Saving as UTF-8 keeps every character you typed.")
        addButton(to: alert, L10n.tr("Save as UTF-8"), identifier: encodingUTF8Identifier)
        addButton(to: alert, L10n.tr("Cancel"), identifier: encodingCancelIdentifier, key: "\u{1b}")
        return alert
    }

    private static func addButton(to alert: NSAlert, _ title: String, identifier: String, key: String? = nil) {
        let button = alert.addButton(withTitle: title)
        if let key { button.keyEquivalent = key }
        button.setAccessibilityIdentifier(identifier)
    }

    private static func run(_ alert: NSAlert, on window: NSWindow?,
                            completion: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window else { return completion(alert.runModal()) }
        alert.beginSheetModal(for: window, completionHandler: completion)
    }

    private static func copyPanel(suggestedName: String, directory: URL?) -> NSSavePanel {
        let panel = NSSavePanel()
        panel.title = L10n.tr("Save a Copy")
        panel.nameFieldStringValue = suggestedName
        panel.directoryURL = directory
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.identifier = NSUserInterfaceItemIdentifier(copyPanelIdentifier)
        return panel
    }
}
