import XCTest
import AppKit

/// Source Edit side by side (#55 and its follow-up): what the preview shows
/// (`SideBySidePreview`), when it re-parses (`PreviewRefreshScheduler`), how
/// wide the window must be (`SideBySideLayout`), the menu state, section copy
/// against the preview's headings, and the session hooks that feed the
/// preview — driven through a real `SourceEditSession` on temp files with an
/// offscreen editor, as in `SourceEditSessionTests`.
final class SideBySideTests: XCTestCase {

    // MARK: - SideBySidePreview: the rule

    func testNoPreviewUnlessSideBySideAndTheBufferIsNotRead() {
        var asked = false
        let text = SideBySidePreview.text(isShowing: false, buffer: { asked = true; return "b" }, rendered: "a")
        XCTAssertNil(text)
        XCTAssertFalse(asked, "reading the buffer copies it: only while side by side")
    }

    func testNoPreviewWhenTheBufferIsTheSavedText() {
        XCTAssertNil(SideBySidePreview.text(isShowing: true, buffer: { "same\n" }, rendered: "same\n"))
        XCTAssertEqual(SideBySidePreview.text(isShowing: true, buffer: { "mine\n" }, rendered: "disk\n"), "mine\n")
    }

    func testANormalizationOnlyDifferenceIsStillPreviewed() {
        // "é" decomposed in the buffer, precomposed on disk: `==` calls them
        // equal, the session calls the buffer dirty — and so does the preview.
        let nfd = "caf\u{0065}\u{0301}\n", nfc = "caf\u{00E9}\n"
        XCTAssertEqual(nfd, nfc, "Swift's canonical equivalence")
        XCTAssertEqual(SideBySidePreview.text(isShowing: true, buffer: { nfd }, rendered: nfc)?.utf16.count,
                       nfd.utf16.count)
    }

    func testRefreshReportsOnlyRealChanges() {
        var preview = SideBySidePreview()
        XCTAssertFalse(preview.refresh(isShowing: true, buffer: { "a" }, rendered: "a"))
        XCTAssertTrue(preview.refresh(isShowing: true, buffer: { "b" }, rendered: "a"))
        XCTAssertEqual(preview.text, "b")
        XCTAssertFalse(preview.refresh(isShowing: true, buffer: { "b" }, rendered: "a"))
        XCTAssertTrue(preview.refresh(isShowing: true, buffer: { "c" }, rendered: "a"))
        XCTAssertTrue(preview.refresh(isShowing: false, buffer: { "c" }, rendered: "a"))
        XCTAssertNil(preview.text)
    }

    func testTheListIgnoresAPreviewOnceSideBySideIsGone() {
        XCTAssertEqual(SideBySidePreview.renderedSource(isShowing: true, preview: "buffer", current: "disk"), "buffer")
        XCTAssertEqual(SideBySidePreview.renderedSource(isShowing: true, preview: nil, current: "disk"), "disk")
        XCTAssertEqual(SideBySidePreview.renderedSource(isShowing: false, preview: "buffer", current: "disk"), "disk",
                       "a leftover preview never reaches the list after leaving")
    }

    // MARK: - Section copy (review finding 2)

    private func headings(of markdown: String) -> [ToCEntry] {
        ToCEntry.entries(of: MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(markdown))
    }

    func testSectionCopySlicesTheTextTheHeadingsCameFrom() throws {
        let disk = "# A\na\n\n## B\nb\n\n## C\nc\n"
        // Ten lines inserted above `## B`, not saved: the preview's headings
        // come from this buffer.
        let buffer = "# A\na\n" + String(repeating: "new\n", count: 10) + "\n## B\nb\n\n## C\nc\n"
        let toc = headings(of: buffer)
        let entry = try XCTUnwrap(toc.first { $0.title == "B" })
        let source = SideBySidePreview.sectionSource(isShowing: true, installed: buffer, current: disk)
        XCTAssertEqual(SectionExtractor.extractSection(from: source, entry: entry, blocks: MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(buffer)), "## B\nb")
        // What the merged PR did: the disk text at the buffer's line numbers.
        XCTAssertNotEqual(SectionExtractor.extractSection(from: disk, entry: entry, blocks: MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(buffer)), "## B\nb")
    }

    func testSectionCopyWithoutAnInstalledParseUsesTheCurrentText() {
        XCTAssertEqual(SideBySidePreview.sectionSource(isShowing: true, installed: nil, current: "disk"), "disk")
    }

    func testSectionCopyOutsideSideBySideIsTheSavedTextAsBefore() {
        // Reading and the editor alone: unchanged from 1.14.4.
        XCTAssertEqual(SideBySidePreview.sectionSource(isShowing: false, installed: "older parse", current: "disk"),
                       "disk")
    }

    // MARK: - Menu state

    func testSideBySideTitle() {
        func state(_ editing: Bool, _ sideBySide: Bool) -> SourceEditMenuState {
            SourceEditMenuState(isEditing: editing, isDirty: false, isSideBySide: sideBySide)
        }
        XCTAssertEqual(SourceEditMenuState.sideBySideTitle(for: nil), "Edit Side by Side")
        XCTAssertEqual(SourceEditMenuState.sideBySideTitle(for: state(false, false)), "Edit Side by Side")
        XCTAssertEqual(SourceEditMenuState.sideBySideTitle(for: state(false, true)), "Edit Side by Side",
                       "a flag left over from the last session does not name the reading state")
        XCTAssertEqual(SourceEditMenuState.sideBySideTitle(for: state(true, false)), "Edit Side by Side")
        XCTAssertEqual(SourceEditMenuState.sideBySideTitle(for: state(true, true)), "Editor Only")
    }

    func testSavedTextCommandsStayOffWhileEditingSideBySideToo() {
        XCTAssertTrue(SourceEditMenuState(isEditing: false, isDirty: false).allowsSavedTextCommands)
        XCTAssertFalse(SourceEditMenuState(isEditing: true, isDirty: false).allowsSavedTextCommands)
        XCTAssertFalse(SourceEditMenuState(isEditing: true, isDirty: true, isSideBySide: true).allowsSavedTextCommands,
                       "Print / Export / Copy Markdown would act on the saved text while the preview shows the buffer")
    }

    // MARK: - Window width

    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)

    func testWideEnoughFits() {
        XCTAssertEqual(SideBySideLayout.fit(windowFrame: NSRect(x: 10, y: 10, width: 800, height: 600),
                                            contentWidth: 800, requiredContentWidth: 700,
                                            screenFrame: screen, isFullScreen: false), .fits)
    }

    func testNarrowWindowGrowsToTheRightKeepingItsTop() {
        let fit = SideBySideLayout.fit(windowFrame: NSRect(x: 100, y: 200, width: 500, height: 600),
                                       contentWidth: 500, requiredContentWidth: SideBySideLayout.requiredContentWidth(sidebars: 0),
                                       screenFrame: screen, isFullScreen: false)
        XCTAssertEqual(fit, .grow(to: NSRect(x: 100, y: 200, width: 700, height: 600)))
    }

    func testGrowingAtTheScreenEdgeMovesLeftOnlyAsFarAsNeeded() {
        let fit = SideBySideLayout.fit(windowFrame: NSRect(x: 1000, y: 0, width: 400, height: 600),
                                       contentWidth: 400, requiredContentWidth: 921,
                                       screenFrame: screen, isFullScreen: false)
        XCTAssertEqual(fit, .grow(to: NSRect(x: 519, y: 0, width: 921, height: 600)))
    }

    func testSidebarsAddToTheRequiredWidth() {
        XCTAssertEqual(SideBySideLayout.requiredContentWidth(sidebars: 221), 921)
        XCTAssertEqual(SideBySideLayout.requiredContentWidth(sidebars: -5), SideBySideLayout.minimumDocumentWidth)
    }

    func testAScreenTooSmallRefuses() {
        XCTAssertEqual(SideBySideLayout.fit(windowFrame: NSRect(x: 0, y: 0, width: 500, height: 600),
                                            contentWidth: 500, requiredContentWidth: 1500,
                                            screenFrame: screen, isFullScreen: false), .tooNarrow)
    }

    func testFullScreenCannotGrow() {
        XCTAssertEqual(SideBySideLayout.fit(windowFrame: NSRect(x: 0, y: 0, width: 600, height: 600),
                                            contentWidth: 600, requiredContentWidth: 700,
                                            screenFrame: screen, isFullScreen: true), .tooNarrow)
    }

    // MARK: - PreviewRefreshScheduler (fake clock)

    /// A scheduler on a fake clock: timers are recorded and fired by `advance`.
    private final class Clock {
        var time: TimeInterval = 100
        var timers: [(deadline: TimeInterval, work: DispatchWorkItem)] = []
        var published = 0
        /// Parses running at once, as the scheduler lets them start.
        var running = 0
        var maximumRunning = 0

        func make() -> PreviewRefreshScheduler {
            let scheduler = PreviewRefreshScheduler()
            scheduler.now = { [unowned self] in self.time }
            scheduler.schedule = { [unowned self] delay, work in self.timers.append((self.time + delay, work)) }
            scheduler.publish = { [unowned self] in self.published += 1 }
            return scheduler
        }

        /// Moves to `time`, firing every live timer due on the way, in order.
        func advance(to target: TimeInterval) {
            while let index = timers.indices
                    .filter({ !timers[$0].work.isCancelled && timers[$0].deadline <= target })
                    .min(by: { timers[$0].deadline < timers[$1].deadline }) {
                let timer = timers.remove(at: index)
                time = max(time, timer.deadline)
                timer.work.perform()
            }
            time = target
        }

        var liveTimers: Int { timers.filter { !$0.work.isCancelled }.count }
    }

    func testKeystrokesCoalesceIntoOnePublish() {
        let clock = Clock()
        let scheduler = clock.make()
        for step in 0..<5 {
            clock.advance(to: 100 + Double(step) * 0.1)
            scheduler.bufferChanged(length: 100)
        }
        XCTAssertEqual(clock.liveTimers, 1, "one timer, re-armed per keystroke")
        clock.advance(to: 100.69)
        XCTAssertEqual(clock.published, 0, "0.3 s after the LAST keystroke, not before")
        clock.advance(to: 100.71)
        XCTAssertEqual(clock.published, 1)
        clock.advance(to: 110)
        XCTAssertEqual(clock.published, 1)
    }

    func testCancelStopsAPendingPublish() {
        let clock = Clock()
        let scheduler = clock.make()
        scheduler.bufferChanged(length: 100)
        scheduler.cancel()
        clock.advance(to: 110)
        XCTAssertEqual(clock.published, 0)
    }

    func testContinuousTypingPublishesAfterTheMaximumWait() {
        let clock = Clock()
        let scheduler = clock.make()
        var publishedAt: [TimeInterval] = []
        scheduler.publish = { publishedAt.append(clock.time) }
        // A keystroke every 0.2 s for 2.5 s: never a 0.3 s pause.
        for step in 0...12 {
            clock.advance(to: 100 + Double(step) * 0.2)
            scheduler.bufferChanged(length: 100)
        }
        XCTAssertEqual(publishedAt.first.map { ($0 - 100).rounded() }, 1, "the first edit waited 1 s, not forever")
        XCTAssertGreaterThanOrEqual(publishedAt.count, 2)
    }

    func testNothingIsPublishedWhileAParseRunsAndTheLatestGoesOutAfterIt() {
        let clock = Clock()
        let scheduler = clock.make()
        scheduler.publish = {
            clock.published += 1
            // The view publishes → its parse task starts.
            clock.running += 1
            clock.maximumRunning = max(clock.maximumRunning, clock.running)
            scheduler.parseStarted()
        }
        func finishParse(after duration: TimeInterval) {
            clock.advance(to: clock.time + duration)
            clock.running -= 1
            scheduler.parseFinished(duration: duration)
        }
        scheduler.bufferChanged(length: 100)
        clock.advance(to: 100.3)
        XCTAssertEqual(clock.published, 1)
        // Typing on while that parse runs for 2 s: debounces and maximum
        // waits come and go, nothing is published.
        for step in 1...9 {
            clock.advance(to: 100.3 + Double(step) * 0.2)
            scheduler.bufferChanged(length: 100)
        }
        clock.advance(to: 102.29)
        XCTAssertEqual(clock.published, 1, "single flight")
        finishParse(after: 0.01)
        // Overdue: a zero-delay timer, i.e. the next turn of the main queue.
        clock.advance(to: clock.time)
        XCTAssertEqual(clock.published, 2, "the pending edits go out as soon as it landed")
        XCTAssertEqual(clock.maximumRunning, 1)
    }

    func testAFlushDuringAParseWaitsForIt() {
        let clock = Clock()
        let scheduler = clock.make()
        scheduler.parseStarted()
        scheduler.flush()
        XCTAssertEqual(clock.published, 0)
        scheduler.parseFinished(duration: 0.5)
        XCTAssertEqual(clock.published, 1, "a replacement is never dropped, only delayed")
        scheduler.flush()
        XCTAssertEqual(clock.published, 2, "idle: at once")
    }

    func testTwoOverlappingParsesBothHaveToFinish() {
        // SwiftUI starts the new parse task before the cancelled one's
        // detached parse has finished.
        let clock = Clock()
        let scheduler = clock.make()
        scheduler.parseStarted()
        scheduler.parseStarted()
        scheduler.flush()
        scheduler.parseFinished(duration: 0.1)
        XCTAssertEqual(clock.published, 0)
        scheduler.parseFinished(duration: 0.1)
        XCTAssertEqual(clock.published, 1)
    }

    func testABigDocumentWaitsAsLongAsItsLastParse() {
        let clock = Clock()
        let scheduler = clock.make()
        scheduler.parseStarted()
        scheduler.parseFinished(duration: 1.4)
        let large = PreviewRefreshScheduler.largeDocumentLength + 1
        scheduler.bufferChanged(length: large)
        clock.advance(to: 100 + 1.39)
        XCTAssertEqual(clock.published, 0, "the debounce is the last parse's duration")
        clock.advance(to: 100 + 1.41)
        XCTAssertEqual(clock.published, 1)

        // A small document keeps 0.3 s whatever the last parse took.
        let small = clock.make()
        small.parseStarted()
        small.parseFinished(duration: 1.4)
        let before = clock.published
        small.bufferChanged(length: 100)
        clock.advance(to: clock.time + 0.31)
        XCTAssertEqual(clock.published, before + 1)
    }

    // MARK: - The preview fed by a real session (review finding 1)

    private var directory: URL!
    private var windows: [NSWindow] = []
    private var savedHasAttachedSheet: ((NSWindow) -> Bool)!
    private var savedDisable: ((String) -> Void)!
    private var savedEnable: ((String) -> Void)!
    private var savedBeep: (() -> Void)!
    private var beeps = 0

    override func setUpWithError() throws {
        try super.setUpWithError()
        _ = NSApplication.shared
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("SideBySideTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        savedHasAttachedSheet = EditCloseGuard.hasAttachedSheet
        savedDisable = EditCloseGuard.disableAutomaticTermination
        savedEnable = EditCloseGuard.enableAutomaticTermination
        EditCloseGuard.hasAttachedSheet = { _ in false }
        EditCloseGuard.disableAutomaticTermination = { _ in }
        EditCloseGuard.enableAutomaticTermination = { _ in }
        savedBeep = SourceEditSession.beep
        beeps = 0
        SourceEditSession.beep = { [weak self] in self?.beeps += 1 }
    }

    override func tearDownWithError() throws {
        windows.forEach { $0.close() }
        windows.removeAll()
        EditCloseGuard.hasAttachedSheet = savedHasAttachedSheet
        EditCloseGuard.disableAutomaticTermination = savedDisable
        EditCloseGuard.enableAutomaticTermination = savedEnable
        SourceEditSession.beep = savedBeep
        try? FileManager.default.removeItem(at: directory)
        try super.tearDownWithError()
    }

    /// What `MarkdownView` does with the session's hooks, minus SwiftUI: the
    /// rendered text follows `commitText`; every hook re-applies the ONE rule
    /// (the scheduler's eventual publish, at once here).
    private final class PreviewHost {
        var rendered = ""
        var isSideBySide = false
        var preview = SideBySidePreview()
        var changed = 0
        var replaced = 0
        weak var session: SourceEditSession?

        var isShowing: Bool { (session?.isActive ?? false) && isSideBySide }
        /// What the list renders.
        var listText: String {
            SideBySidePreview.renderedSource(isShowing: isShowing, preview: preview.text, current: rendered)
        }

        func refresh() {
            guard let session else { return }
            preview.refresh(isShowing: isShowing, buffer: { session.editor.text }, rendered: rendered)
        }
    }

    /// Unsaved-changes answers in order; every other prompt cancels.
    private var unsavedAnswers: [UnsavedChangesAlert.Choice] = []
    private var heldUnsaved: ((UnsavedChangesAlert.Choice) -> Void)?
    private var holdUnsaved = false

    private func prompts() -> SourceEditSession.Prompts {
        SourceEditSession.Prompts(
            unsavedChanges: { [unowned self] _, _, completion in
                if holdUnsaved { heldUnsaved = completion; return }
                completion(unsavedAnswers.isEmpty ? .cancel : unsavedAnswers.removeFirst())
            },
            unsavedChangesModal: { _ in .discard },
            saveConflict: { _, _, completion in completion(.cancel) },
            encodingFallback: { _, _, _, completion in completion(false) },
            saveFailed: { _, _, completion in completion(.ok) },
            copyDestination: { _, _, _, completion in completion(nil) },
            copyDestinationModal: { _, _ in nil }
        )
    }

    private func fixture(_ text: String) throws -> URL {
        let url = directory.appendingPathComponent("doc.md")
        try Data(text.utf8).write(to: url)
        return url
    }

    /// An entered session (editor offscreen) wired to `host` like the view.
    private func entered(_ url: URL, host: PreviewHost) throws -> (SourceEditSession, NSWindow) {
        let session = SourceEditSession()
        session.editor.undoManager.groupsByEvent = false
        let style = SourceEditorController.Style(theme: MarkdownTheme.cached(for: .light),
                                                 fontScale: 1, isReadingLayout: false)
        let scrollView = session.editor.makeScrollView(style: style)
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        scrollView.frame = window.contentView!.bounds
        window.contentView!.addSubview(scrollView)
        windows.append(window)
        host.session = session
        host.rendered = try String(contentsOf: url, encoding: .utf8)
        session.environment = SourceEditSession.Environment(
            location: DocumentLocation(documentURL: url),
            window: { [weak window] in window },
            renderedText: { [weak host] in host?.rendered },
            commitText: { [weak host] text in
                host?.rendered = text
                host?.refresh()
            },
            toast: { _ in },
            bufferChanged: { [weak host] in
                host?.changed += 1
                host?.refresh()
            },
            bufferReplaced: { [weak host] in
                host?.replaced += 1
                host?.refresh()
            }
        )
        session.prompts = prompts()
        XCTAssertNil(session.enter(atLine: 0))
        return (session, window)
    }

    private func type(_ session: SourceEditSession, _ string: String, at offset: Int) {
        let textView = session.editor.textView
        textView.setSelectedRange(NSRange(location: offset, length: 0))
        session.editor.undoManager.beginUndoGrouping()
        textView.insertText(string, replacementRange: textView.selectedRange())
        session.editor.undoManager.endUndoGrouping()
    }

    private func turnOnSideBySide(_ host: PreviewHost) {
        host.isSideBySide = true
        host.refresh()
    }

    /// Review finding 1, first sequence: type B, ⌘S, another app writes C
    /// while the buffer is clean — the editor shows C, and so must the list.
    func testSaveThenACleanExternalChangeKeepsThePreviewCurrent() throws {
        let url = try fixture("A\n")
        let host = PreviewHost()
        let (session, _) = try entered(url, host: host)
        turnOnSideBySide(host)
        type(session, "B", at: 0)
        XCTAssertEqual(host.listText, "BA\n")
        var saved: Bool?
        session.save { saved = $0 }
        XCTAssertEqual(saved, true)
        XCTAssertNil(host.preview.text, "after Save the buffer IS the saved text")
        XCTAssertEqual(host.listText, "BA\n")

        try Data("C\n".utf8).write(to: url)
        session.diskDidChange()
        XCTAssertEqual(session.editor.text, "C\n", "clean buffer: the session reloaded it")
        XCTAssertEqual(host.listText, "C\n", "the preview follows the reload")
        XCTAssertNil(host.preview.text)
    }

    /// The same with the preview still SHOWING the typed text when the save
    /// lands — a commit alone must not leave it behind.
    func testAReloadNeverLeavesTheBufferItReplacedOnTheList() throws {
        let url = try fixture("one\n")
        let host = PreviewHost()
        let (session, _) = try entered(url, host: host)
        turnOnSideBySide(host)
        type(session, "x", at: 0)
        session.editor.undoManager.undo()
        XCTAssertNil(host.preview.text)
        // A clean buffer, an external rewrite.
        try Data("two\n".utf8).write(to: url)
        session.diskDidChange()
        XCTAssertEqual(host.listText, session.editor.text)
    }

    /// Review finding 1, second sequence: quit with unsaved text, Don't Save
    /// reverts the buffer, another tab cancels the quit — this window stays,
    /// the editor shows the saved text, and so must the list.
    func testDontSaveOnQuitRevertsThePreviewToo() throws {
        let url = try fixture("saved\n")
        let host = PreviewHost()
        let (session, window) = try entered(url, host: host)
        turnOnSideBySide(host)
        type(session, "discarded ", at: 0)
        XCTAssertEqual(host.listText, "discarded saved\n")
        unsavedAnswers = [.discard]
        let handlers = try XCTUnwrap(EditCloseGuard.guardFor(window)).handlers
        var confirmed: Bool?
        handlers.confirm(window) { confirmed = $0 }
        XCTAssertEqual(confirmed, true)
        // The quit was cancelled elsewhere: still editing, side by side.
        XCTAssertTrue(session.isActive)
        XCTAssertEqual(session.editor.text, "saved\n")
        XCTAssertEqual(host.listText, "saved\n", "the discarded edits are gone from the preview too")
        XCTAssertEqual(bytes(url), Data("saved\n".utf8))
    }

    func testTheModalDontSaveRevertsThePreviewToo() throws {
        let url = try fixture("saved\n")
        let host = PreviewHost()
        let (session, window) = try entered(url, host: host)
        turnOnSideBySide(host)
        type(session, "gone ", at: 0)
        try XCTUnwrap(EditCloseGuard.guardFor(window)).handlers.resolveSynchronously(window)
        XCTAssertEqual(host.listText, "saved\n")
    }

    private func bytes(_ url: URL) -> Data? { try? Data(contentsOf: url) }

    // MARK: - Session hooks (spec 8)

    func testHooksForTypingAndTheSessionsOwnReplacements() throws {
        let url = try fixture("base\n")
        let host = PreviewHost()
        let (session, _) = try entered(url, host: host)
        XCTAssertEqual(host.replaced, 1, "entering loads the buffer")
        XCTAssertEqual(host.changed, 0, "a load is not an edit")

        type(session, "x", at: 0)
        XCTAssertEqual(host.changed, 1)
        session.discardChanges()  // replaceAll
        XCTAssertEqual(host.changed, 2, "Discard Changes")
        XCTAssertEqual(session.editor.text, "base\n")

        type(session, "mine ", at: 0)
        try Data("disk\n".utf8).write(to: url)
        session.diskDidChange()  // dirty: the banner, the buffer stays
        XCTAssertEqual(host.replaced, 1)
        let before = host.changed
        session.loadDiskVersion()  // replaceAll
        XCTAssertEqual(host.changed, before + 1, "Load Disk Version")
        XCTAssertEqual(session.editor.text, "disk\n")

        try Data("again\n".utf8).write(to: url)
        session.diskDidChange()  // clean: reload
        XCTAssertEqual(host.replaced, 2, "a clean external change reloads")
        XCTAssertEqual(session.editor.text, "again\n")
    }

    func testTheHooksNeitherDirtyNorWrite() throws {
        let url = try fixture("base\n")
        let host = PreviewHost()
        let (session, _) = try entered(url, host: host)
        turnOnSideBySide(host)
        // A preview refresh on every hook, and still: clean, nothing written.
        session.environment.bufferChanged()
        session.environment.bufferReplaced()
        XCTAssertFalse(session.isDirty)
        XCTAssertEqual(bytes(url), Data("base\n".utf8))
        type(session, "x", at: 0)
        session.editor.undoManager.undo()
        XCTAssertFalse(session.checkDirty())
        XCTAssertEqual(bytes(url), Data("base\n".utf8))
    }

    // MARK: - Guards

    func testTheLayoutDoesNotChangeWhileAPromptIsUp() throws {
        let url = try fixture("abc\n")
        let host = PreviewHost()
        let (session, _) = try entered(url, host: host)
        XCTAssertTrue(session.mayChangeLayout())
        XCTAssertEqual(beeps, 0)
        type(session, "x", at: 0)
        holdUnsaved = true
        session.requestLeave()
        XCTAssertTrue(session.isPrompting)
        XCTAssertFalse(session.mayChangeLayout())
        XCTAssertEqual(beeps, 1, "beeps like the other menu actions")
        try XCTUnwrap(heldUnsaved)(.cancel)
        XCTAssertTrue(session.mayChangeLayout())
    }

    func testNoLayoutChangeWhenNotEditing() {
        XCTAssertFalse(SourceEditSession().mayChangeLayout())
    }

    // MARK: - Giving the grown width back (SideBySideGrowthState)

    private let narrow = NSSize(width: 800, height: 600)
    private let wide = NSSize(width: 1150, height: 600)
    private let screenFrame = NSRect(x: 0, y: 0, width: 1440, height: 900)

    /// A, B, C: tabs (window ids); a group is the set of tabs sharing a frame.
    private let tabA = 1, tabB = 2, tabC = 3

    func testLeavingGivesTheWidthBackAndNothingGrownIsRemembered() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertEqual(state.sizeToRemember(group: [tabA], size: wide, isFullScreen: false), narrow,
                       "closed / quit while grown: the size from before")
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA], size: wide, isFullScreen: false), 800)
        state.didGiveBack(group: [tabA])
        XCTAssertTrue(state.entries.isEmpty)
        XCTAssertEqual(state.sizeToRemember(group: [tabA], size: narrow, isFullScreen: false), narrow)
    }

    /// Review 3 finding 1: grow, MOVE the window, show Contents (re-grow),
    /// leave — the width comes back at the CURRENT origin, never the old one.
    func testAMoveIsNotAResizeAndTheOriginIsKept() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        // Moved: same size. Contents shown → a second growth.
        let wider = NSSize(width: 1371, height: 600)
        state.didGrow(window: tabA, group: [tabA], from: wide, to: wider)
        let width = state.didLeave(window: tabA, remaining: [tabA], size: wider, isFullScreen: false)
        XCTAssertEqual(width, 800, "the first pre-grow size")
        let movedTo = NSRect(x: 300, y: 50, width: 1371, height: 600)
        XCTAssertEqual(SideBySideGrowthState.restoredFrame(current: movedTo, width: 800, screen: screenFrame),
                       NSRect(x: 300, y: 50, width: 800, height: 600))
    }

    /// Review 3 finding 1 with a resize: grow, the user resizes to 1000,
    /// Contents re-grows — the user's 1000 is the new pre-grow size.
    func testAResizeByHandBecomesTheNewPreGrowSize() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        let users = NSSize(width: 1000, height: 600)
        XCTAssertEqual(state.sizeToRemember(group: [tabA], size: users, isFullScreen: false), users,
                       "resized by hand: the user's size is remembered")
        state.didGrow(window: tabA, group: [tabA], from: users, to: NSSize(width: 1221, height: 600))
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA], size: NSSize(width: 1221, height: 600),
                                      isFullScreen: false), 1000)
    }

    func testResizedByHandNothingIsGivenBack() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertNil(state.didLeave(window: tabA, remaining: [tabA], size: NSSize(width: 1300, height: 600),
                                    isFullScreen: false))
        XCTAssertTrue(state.entries.isEmpty)
        XCTAssertNil(state.didLeave(window: tabA, remaining: [tabA], size: NSSize(width: 1150, height: 700),
                                    isFullScreen: false), "a height change is a resize too")
    }

    /// Review 3 finding 2: grow, ⌘O opens tab B into the grown group, ⌘W
    /// closes B — B is in the group at QUERY time, so its close remembers
    /// the pre-grow size.
    func testATabThatJoinedLaterBelongsToTheGrownGroup() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertEqual(state.sizeToRemember(group: [tabA, tabB], size: wide, isFullScreen: false), narrow)
        XCTAssertNil(state.didLeave(window: tabB, remaining: [tabA], size: wide, isFullScreen: false),
                     "B never showed side by side")
        state.didClose(window: tabB)
        XCTAssertTrue(state.isGrown(group: [tabA]))
    }

    func testATabDraggedOutStartsUngrown() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        // B is now a window of its own: its group is just B. It takes no part
        // in the growth (showing side by side, it runs its own fit) …
        XCTAssertFalse(state.isGrown(group: [tabB]))
        state.didShowWithoutGrowing(window: tabB, group: [tabB])
        XCTAssertNil(state.didLeave(window: tabA, remaining: [tabA, tabB], size: NSSize(width: 1, height: 1),
                                    isFullScreen: false), "B never joined A's side-by-side tabs")
        // … but the grown width it carries away is not remembered as B's.
        var other = SideBySideGrowthState()
        other.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        XCTAssertEqual(other.sizeToRemember(group: [tabB], size: wide, isFullScreen: false), narrow)
        XCTAssertEqual(other.sizeToRemember(group: [tabB], size: NSSize(width: 990, height: 600), isFullScreen: false),
                       NSSize(width: 990, height: 600), "resized by hand: B's own size")
    }

    // MARK: Review 4

    /// should-fix 1: Source Edit with the editor alone never joins a grown
    /// group's side-by-side tabs.
    func testTheEditorAloneAppliesNoFit() {
        let grow = SideBySideLayout.Fit.grow(to: NSRect(x: 0, y: 0, width: 1150, height: 600))
        XCTAssertNil(SideBySideLayout.fitToApply(enteringSideBySide: false, grow))
        XCTAssertNil(SideBySideLayout.fitToApply(enteringSideBySide: false, .fits))
        XCTAssertEqual(SideBySideLayout.fitToApply(enteringSideBySide: true, grow), grow)
        XCTAssertEqual(SideBySideLayout.fitToApply(enteringSideBySide: true, .fits), .fits)
    }

    func testASideBySideTabLeavingWhileAnotherTabEditsAloneGivesTheWidthBack() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        // B enters the editor alone: nothing is registered for it.
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA, tabB], size: wide, isFullScreen: false), 800)
    }

    /// should-fix 2: closing the last side-by-side tab — the entry stays
    /// until the give-back really happened on the tab that stays visible.
    func testTheEntryStaysUntilTheGiveBackHappened() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB, tabC], from: narrow, to: wide)
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabB, tabC], size: wide, isFullScreen: false), 800)
        state.didClose(window: tabA)
        XCTAssertEqual(state.sizeToRemember(group: [tabB, tabC], size: wide, isFullScreen: false), narrow,
                       "a tab closed before the give-back ran still remembers the size from before")
        state.didGiveBack(group: [tabB, tabC])
        XCTAssertTrue(state.entries.isEmpty)
        XCTAssertEqual(state.sizeToRemember(group: [tabB, tabC], size: narrow, isFullScreen: false), narrow)
    }

    /// should-fix 2: AppKit no longer lists the tabs during the close.
    func testTheStateKnowsTheSiblingsOfAClosingTab() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        state.noteGroup([tabA, tabB, tabC])  // C opened into the group, became key
        XCTAssertEqual(state.knownSiblings(of: tabA), [tabB, tabC])
    }

    /// nit 3: Merge All Windows on two grown groups — one group: nothing is
    /// given back while a tab of either still shows side by side; then the
    /// smaller pre-grow width.
    func testTwoGrownGroupsMergedAreOne() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        state.didGrow(window: tabC, group: [tabC], from: NSSize(width: 900, height: 600), to: wide)
        let merged: Set<Int> = [tabA, tabC]
        XCTAssertNil(state.didLeave(window: tabA, remaining: merged, size: wide, isFullScreen: false),
                     "C still shows side by side")
        XCTAssertEqual(state.entries.count, 1)
        XCTAssertEqual(state.sizeToRemember(group: merged, size: wide, isFullScreen: false), narrow)
        XCTAssertEqual(state.didLeave(window: tabC, remaining: merged, size: wide, isFullScreen: false), 800)
    }

    /// nit 4: the side-by-side tab dragged out — the group it left keeps
    /// remembering the size from before while it has the grown size.
    func testTheGroupADraggedOutTabLeftRemembersThePreGrowSize() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        state.noteGroup([tabA, tabB])  // B opened into the group
        // A dragged out; A leaves side by side in its own window.
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA], size: wide, isFullScreen: false), 800)
        state.didGiveBack(group: [tabA])
        XCTAssertEqual(state.sizeToRemember(group: [tabB], size: wide, isFullScreen: false), narrow)
        XCTAssertEqual(state.sizeToRemember(group: [tabB], size: NSSize(width: 1000, height: 600), isFullScreen: false),
                       NSSize(width: 1000, height: 600))
        XCTAssertFalse(state.isGrown(group: [tabB]))
        state.didClose(window: tabB)
        XCTAssertTrue(state.entries.isEmpty)
    }

    /// Review 3 finding 2b / 3: A grew, B shows side by side too (re-grew or
    /// fit). A leaves: nothing shrinks under B; B leaves last: restored.
    func testOnlyTheLastSideBySideTabGivesTheWidthBack() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        state.didShowWithoutGrowing(window: tabB, group: [tabA, tabB])
        XCTAssertNil(state.didLeave(window: tabA, remaining: [tabA, tabB], size: wide, isFullScreen: false),
                     "never under a tab that still shows side by side")
        XCTAssertEqual(state.sizeToRemember(group: [tabA, tabB], size: wide, isFullScreen: false), narrow,
                       "still grown: B keeps it so")
        XCTAssertEqual(state.didLeave(window: tabB, remaining: [tabA, tabB], size: wide, isFullScreen: false), 800)
    }

    func testBReGrowingKeepsTheGroupsPreGrowSize() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        let wider = NSSize(width: 1371, height: 600)
        state.didGrow(window: tabB, group: [tabA, tabB], from: wide, to: wider)
        XCTAssertNil(state.didLeave(window: tabA, remaining: [tabA, tabB], size: wider, isFullScreen: false))
        XCTAssertEqual(state.didLeave(window: tabB, remaining: [tabA, tabB], size: wider, isFullScreen: false), 800)
    }

    func testClosingTheLastSideBySideTabGivesTheWidthToTheTabsThatStay() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB, tabC], from: narrow, to: wide)
        // Close A: remembered first (pre-grow), then the width goes to B / C.
        XCTAssertEqual(state.sizeToRemember(group: [tabA, tabB, tabC], size: wide, isFullScreen: false), narrow)
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabB, tabC], size: wide, isFullScreen: false), 800)
        state.didClose(window: tabA)
        state.didGiveBack(group: [tabB, tabC])
        XCTAssertTrue(state.entries.isEmpty)
    }

    func testClosingAGrownLoneWindowLeavesNoState() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertEqual(state.sizeToRemember(group: [tabA], size: wide, isFullScreen: false), narrow)
        XCTAssertNil(state.didLeave(window: tabA, remaining: [], size: wide, isFullScreen: false))
        state.didClose(window: tabA)
        XCTAssertTrue(state.entries.isEmpty, "dropped with the group's last window")
    }

    /// Review 3 nit 5: side by side left in full screen — nothing remembered
    /// meanwhile, the width comes back once the window is out.
    func testLeavingInFullScreenGivesTheWidthBackAfterTheExit() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertNil(state.sizeToRemember(group: [tabA], size: NSSize(width: 1440, height: 900), isFullScreen: true))
        XCTAssertNil(state.didLeave(window: tabA, remaining: [tabA], size: NSSize(width: 1440, height: 900),
                                    isFullScreen: true))
        XCTAssertEqual(state.sizeToRemember(group: [tabA], size: wide, isFullScreen: false), narrow,
                       "a quit right after the exit still remembers the size from before")
        XCTAssertEqual(state.didExitFullScreen(group: [tabA], size: wide), 800)
        state.didGiveBack(group: [tabA])
        XCTAssertTrue(state.entries.isEmpty)
    }

    func testFullScreenEnteredWhileSideBySideNeedsNothing() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertNil(state.didExitFullScreen(group: [tabA], size: wide), "still side by side: still grown")
        XCTAssertTrue(state.isGrown(group: [tabA]))
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA], size: wide, isFullScreen: false), 800)
    }

    /// List item 77: every attempt of a give-back asks what is still owed;
    /// asking forgets nothing.
    func testWhatIsOwedIsAskedAtEveryAttempt() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA], from: narrow, to: wide)
        XCTAssertNil(state.owedWidth(group: [tabA], size: wide), "still side by side")
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA], size: wide, isFullScreen: false), 800)
        XCTAssertEqual(state.owedWidth(group: [tabA], size: wide), 800)
        XCTAssertEqual(state.owedWidth(group: [tabA], size: wide), 800, "asking forgets nothing")
        state.didShowWithoutGrowing(window: tabA, group: [tabA])
        XCTAssertNil(state.owedWidth(group: [tabA], size: wide), "side by side showed again")
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA], size: wide, isFullScreen: false), 800)
        state.waitForFullScreenExit(group: [tabA])
        XCTAssertNil(state.owedWidth(group: [tabA], size: wide), "waits for the exit from full screen")
        XCTAssertEqual(state.didExitFullScreen(group: [tabA], size: wide), 800)
        XCTAssertEqual(state.owedWidth(group: [tabA], size: wide), 800)
        state.didGiveBack(group: [tabA])
        XCTAssertNil(state.owedWidth(group: [tabA], size: wide), "given back")
        XCTAssertTrue(state.entries.isEmpty)
    }

    func testAResizeByHandWhileTheGiveBackWaitsEndsIt() {
        var state = SideBySideGrowthState()
        state.didGrow(window: tabA, group: [tabA, tabB], from: narrow, to: wide)
        XCTAssertEqual(state.didLeave(window: tabA, remaining: [tabA, tabB], size: wide, isFullScreen: false), 800)
        XCTAssertEqual(state.owedWidth(group: [tabB], size: wide), 800, "owed to the group, whichever tab is shown")
        XCTAssertNil(state.owedWidth(group: [tabA, tabB], size: NSSize(width: 1000, height: 600)))
        XCTAssertTrue(state.entries.isEmpty, "the reader's size stands")
    }

    /// Grown 800 → 926 beside Documents: until SwiftUI's next update the
    /// window's minimum is still side by side's (926). The viewer's floor
    /// (626), or one raised by Contents shown meanwhile (847), is given
    /// back to.
    func testOnlySideBySidesOwnMinimumHoldsTheGiveBack() {
        XCTAssertTrue(SideBySideGrowthState.minimumForbidsGiveBack(width: 800, currentWidth: 926, minimumWidth: 926))
        XCTAssertFalse(SideBySideGrowthState.minimumForbidsGiveBack(width: 800, currentWidth: 926, minimumWidth: 626))
        XCTAssertFalse(SideBySideGrowthState.minimumForbidsGiveBack(width: 800, currentWidth: 926, minimumWidth: 847))
        XCTAssertFalse(SideBySideGrowthState.minimumForbidsGiveBack(width: 926, currentWidth: 926, minimumWidth: 926),
                       "nothing owed below the width")
    }

    /// Review F1: side by side's minimum read when it was left holds the
    /// give-back while the window still has it, also below the grown width
    /// (Documents dragged to 160 meanwhile: 866); the viewer's does not.
    func testSideBySidesMinimumReadAtTheLeaveHoldsTheGiveBack() {
        func forbids(_ minimum: CGFloat, held: CGFloat?) -> Bool {
            SideBySideGrowthState.minimumForbidsGiveBack(width: 800, currentWidth: 926, minimumWidth: minimum,
                                                         sideBySideMinimum: held)
        }
        XCTAssertTrue(forbids(866, held: 866), "still side by side's")
        XCTAssertFalse(forbids(566, held: 866), "the viewer's floor")
        XCTAssertFalse(forbids(866, held: nil), "a close or the exit from full screen: nothing was read")
        XCTAssertFalse(forbids(790, held: 790), "side by side's below the width owed: nothing to wait for")
        XCTAssertTrue(forbids(926, held: 866), "at the current width it forbids anyway")
        XCTAssertFalse(SideBySideGrowthState.minimumForbidsGiveBack(width: 926, currentWidth: 926, minimumWidth: 926,
                                                                    sideBySideMinimum: 926),
                       "nothing owed below the width")
    }

    func testTheRestoredFrameStaysOnTheScreen() {
        XCTAssertEqual(SideBySideGrowthState.restoredFrame(current: NSRect(x: -100, y: 0, width: 1150, height: 600),
                                                          width: 800, screen: screenFrame),
                       NSRect(x: 0, y: 0, width: 800, height: 600))
    }

    /// The real glue: closing a grown window remembers the pre-grow size.
    func testWindowSizeMemoryRemembersThePreGrowSizeOfAGrownWindow() {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 1150, height: 600),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        WindowSizeMemory.sideBySideDidGrow(window, from: NSSize(width: 800, height: window.frame.height))
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 800)
        WindowSizeMemory.sideBySideDidEnd(window)
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 800, "until the give-back ran")
        // The give-back runs on the next turn of the main queue.
        var drained = false
        DispatchQueue.main.async { drained = true }
        while !drained { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
        XCTAssertFalse(WindowSizeMemory.sideBySideGrowth.isGrown(group: [ObjectIdentifier(window).hashValue]))
        XCTAssertEqual(window.frame.width, 800, "the width went back")
    }

    // MARK: - Minimum width (second review, finding 4)

    func testTheMinimumNeverExceedsWhatTheWindowHas() {
        // Room (or grown): what side by side needs.
        XCTAssertEqual(SideBySideLayout.minimumContentWidth(required: 921, contentWidth: 1000), 921)
        // A sidebar shown in full screen / on a small screen: no more than
        // the window has — the halves get narrower, nothing is clipped.
        XCTAssertEqual(SideBySideLayout.minimumContentWidth(required: 1427, contentWidth: 1200), 1200)
        XCTAssertEqual(SideBySideLayout.minimumContentWidth(required: 700, contentWidth: 300),
                       SideBySideLayout.standardMinimumWidth)
    }

    // MARK: - No left-over preview, one parse (second review, should-fix 3)

    /// MarkdownView's preview plumbing without SwiftUI: the list's text is
    /// `renderedSource`; when it changes, the running "task" is cancelled
    /// and a new one waits for the scheduler's idle gate, as the view's
    /// `.task(id:)` does. Parses finish when the test says so.
    private final class ListSim {
        let clock = Clock()
        let scheduler: PreviewRefreshScheduler
        var disk = "disk\n"
        var buffer = "disk\n"
        var isActive = true
        var isSideBySide = true
        var preview = SideBySidePreview()
        private var taskText: String?
        private var taskToken = 0
        /// Detached parses running: (token, text).
        var running: [(token: Int, text: String, isPreview: Bool)] = []
        var maximumRunning = 0
        /// Every text a parse INSTALLED, in order.
        var installed: [String] = []

        init() {
            scheduler = clock.make()
            scheduler.publish = { [unowned self] in
                self.preview.refresh(isShowing: self.isShowing, buffer: { self.buffer }, rendered: self.disk)
            }
        }

        var isShowing: Bool { isActive && isSideBySide }
        var listText: String {
            SideBySidePreview.renderedSource(isShowing: isShowing, preview: preview.text, current: disk)
        }

        /// The body re-evaluates: a new list text restarts the task.
        func update() {
            let text = listText
            guard text != taskText else { return }
            taskText = text
            taskToken += 1
            let token = taskToken
            let isEditing = isActive
            let start = { [unowned self] in
                guard token == self.taskToken else { return }  // superseded: cancelled
                let isPreview = self.isShowing && self.preview.text != nil
                self.scheduler.parseStarted(isPreview: isPreview)
                self.running.append((token, text, isPreview))
                self.maximumRunning = max(self.maximumRunning, self.running.count)
            }
            // As the view: wait only when `mustWait`, else start at once.
            if scheduler.mustWait(isEditing: isEditing) {
                scheduler.whenIdle(isEditing: isEditing, start)
            } else {
                start()
            }
        }

        func finishParse() {
            let parse = running.removeFirst()
            if parse.token == taskToken { installed.append(parse.text) }
            scheduler.parseFinished(duration: 1, isPreview: parse.isPreview)
            update()
        }

        func type(_ text: String) {
            buffer = text
            if isShowing { scheduler.bufferChanged(length: text.utf16.count) }
            clock.advance(to: clock.time + 2)
            update()
        }
    }

    func testTogglingOffAndOnDuringAParseNeverBringsTheOldTextBack() {
        let sim = ListSim()
        sim.update()
        sim.finishParse()                        // the disk
        sim.type("A\n")                          // published → parse of A starts
        XCTAssertEqual(sim.running.map(\.text), ["A\n"])
        // ⌥⇧⌘E: editor only — what `toggleSideBySide` does.
        sim.isSideBySide = false
        sim.scheduler.hide()
        sim.update()
        XCTAssertNil(sim.preview.text, "cleared at once, not after the parse")
        sim.type("B\n")
        // ⌥⇧⌘E again while A is still parsing.
        sim.isSideBySide = true
        sim.scheduler.flush()
        sim.update()
        XCTAssertNotEqual(sim.listText, "A\n", "the left-over text never returns")
        while !sim.running.isEmpty { sim.finishParse() }
        XCTAssertEqual(sim.listText, "B\n")
        XCTAssertEqual(sim.installed.last, "B\n")
        XCTAssertFalse(sim.installed.dropFirst().contains("A\n"), "a parse started for older text never lands")
        XCTAssertEqual(sim.maximumRunning, 1, "never two detached parses")
    }

    func testDontSaveThenReenteringDuringAParseShowsTheDisk() {
        let sim = ListSim()
        sim.update()
        sim.finishParse()
        sim.type("discarded\n")
        XCTAssertEqual(sim.running.map(\.text), ["discarded\n"])
        // Esc → Don't Save: the session leaves, the buffer is gone — what
        // `didLeaveSourceEdit` does.
        sim.isActive = false
        sim.buffer = sim.disk
        sim.scheduler.hide()
        sim.update()
        XCTAssertNil(sim.preview.text)
        // ⌥⇧⌘E while the discarded text is still parsing: the buffer is
        // loaded from disk (`bufferReplaced` → flush).
        sim.isActive = true
        sim.scheduler.flush()
        sim.update()
        XCTAssertEqual(sim.listText, "disk\n")
        while !sim.running.isEmpty { sim.finishParse() }
        XCTAssertEqual(sim.listText, "disk\n")
        XCTAssertEqual(sim.installed.last, "disk\n")
        XCTAssertFalse(sim.installed.contains("discarded\n"))
        XCTAssertEqual(sim.maximumRunning, 1)
    }

    /// Not editing: scheduling exactly as on main — a superseding parse
    /// (zoom, theme, reload, an external change) starts AT ONCE while the
    /// previous one still runs; the superseded one never lands.
    func testNotEditingASupersedingParseStartsImmediately() {
        let sim = ListSim()
        sim.isActive = false
        sim.update()
        XCTAssertEqual(sim.running.map(\.text), ["disk\n"])
        sim.disk = "changed on disk\n"
        sim.update()
        XCTAssertEqual(sim.running.map(\.text), ["disk\n", "changed on disk\n"],
                       "started immediately, next to the running one")
        XCTAssertFalse(sim.scheduler.mustWait(isEditing: false))
        sim.finishParse()
        sim.finishParse()
        XCTAssertEqual(sim.installed, ["changed on disk\n"], "the superseded parse is dropped")
    }

    func testIdleWaitersRunAfterTheLastParseAndRecheck() {
        let clock = Clock()
        let scheduler = clock.make()
        var ran: [String] = []
        scheduler.whenIdle { ran.append("now") }
        XCTAssertEqual(ran, ["now"])
        scheduler.parseStarted()
        scheduler.whenIdle {
            ran.append("first")
            scheduler.parseStarted()   // starts a parse itself
        }
        scheduler.whenIdle { ran.append("second") }
        scheduler.parseFinished(duration: 0.1)
        XCTAssertEqual(ran, ["now", "first"], "the second waits for the parse the first started")
        scheduler.parseFinished(duration: 0.1)
        XCTAssertEqual(ran, ["now", "first", "second"])
    }
}
