import XCTest
import AppKit

/// `PrintPreparation`: File ▸ Print and File ▸ Export as PDF hand the page
/// generator the same `PrintableDocument` — the light parse plus a picture
/// for every Mermaid diagram that rendered (until 1.17 Print passed none, so
/// every diagram printed as its source). The diagram renderer is injected:
/// `MermaidPDFRenderer` and the generator (MarkdownExport.swift) are not in
/// the test target, so what reaches the generator is checked here, and the
/// wiring of the two commands to `PDFExportManager.prepare` in the GUI.
@MainActor
final class PrintPreparationTests: XCTestCase {

    private static let document = """
        # Diagrams

        ```mermaid
        graph TD
          A-->B
        ```

        ```swift
        let notADiagram = 1
        ```

        <details>
        <summary>Closed section</summary>

        ```mermaid
        sequenceDiagram
          A->>B: hi
        ```

        </details>

        - an item

          ```mermaid
          graph LR
            C-->D
          ```

        ```svg
        <svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>
        ```

        ```mermaid
        graph TD
          A-->B
        ```
        """

    private static let first = "graph TD\n  A-->B"
    private static let inDetails = "sequenceDiagram\n  A->>B: hi"
    private static let inItem = "graph LR\n  C-->D"

    /// A renderer that answers from `pictures` and records what it was asked.
    private final class FakeRenderer {
        var pictures: [String: NSImage] = [:]
        var outOfTime = 0
        var requests: [[String]] = []

        func render(_ sources: [String]) -> DiagramPictures.Collected {
            requests.append(sources)
            return DiagramPictures.Collected(pictures: pictures.filter { sources.contains($0.key) },
                                             outOfTime: outOfTime)
        }
    }

    private func picture() -> NSImage { NSImage(size: NSSize(width: 8, height: 8)) }

    private func diagramBlocks(_ blocks: [MarkdownBlock]) -> [(block: MarkdownBlock, source: String)] {
        blocks.compactMap { block in
            if case .mermaidDiagram(let source) = block.content { return (block, source) }
            return nil
        }
    }

    // MARK: Which blocks need a picture

    func testEveryMermaidBlockNeedsAPictureInDocumentOrder() {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse(Self.document)
        XCTAssertEqual(PrintPreparation.diagramSources(in: blocks),
                       [Self.first, Self.inDetails, Self.inItem, Self.first],
                       "top level, inside a closed <details> (print shows it open), under a list item, "
                       + "and a repeat — never the swift or svg fence")
        XCTAssertEqual(PrintPreparation.diagramSources(in: MarkdownBlockParser(colorScheme: .light)
                        .parse("Text\n\n```js\nx\n```\n")), [])
    }

    // MARK: What the generator receives

    func testEveryRenderedDiagramReachesTheGenerator() async {
        let renderer = FakeRenderer()
        let pictures = [Self.first: picture(), Self.inDetails: picture(), Self.inItem: picture()]
        renderer.pictures = pictures

        let prepared = await PrintPreparation.prepare(documentText: Self.document) { renderer.render($0) }

        XCTAssertEqual(renderer.requests, [[Self.first, Self.inDetails, Self.inItem, Self.first]],
                       "one request with every diagram of the document")
        let diagrams = diagramBlocks(prepared.blocks)
        XCTAssertEqual(diagrams.count, 4)
        for diagram in diagrams {
            XCTAssertTrue(prepared.diagramImage(for: diagram.block) === pictures[diagram.source],
                          "\(diagram.source) prints as its picture")
        }
        for block in prepared.blocks where diagramBlocks([block]).isEmpty {
            XCTAssertNil(prepared.diagramImage(for: block), "only diagrams print as a diagram picture")
        }
    }

    func testADiagramThatFailsPrintsItsSourceAndTheRestPrints() async {
        let renderer = FakeRenderer()
        let survivor = picture()
        renderer.pictures = [Self.inDetails: survivor]   // the other two failed or timed out

        let prepared = await PrintPreparation.prepare(documentText: Self.document) { renderer.render($0) }

        let all = MarkdownBlockParser(colorScheme: .light).parse(Self.document)
        XCTAssertEqual(prepared.blocks.map(\.id), all.map(\.id), "every block still prints")
        for diagram in diagramBlocks(prepared.blocks) {
            if diagram.source == Self.inDetails {
                XCTAssertTrue(prepared.diagramImage(for: diagram.block) === survivor)
            } else {
                XCTAssertNil(prepared.diagramImage(for: diagram.block),
                             "\(diagram.source) falls back to its styled source")
            }
        }
        XCTAssertEqual(Set(prepared.diagramImages.keys), [Self.inDetails],
                       "the generator receives no picture for a failed diagram")
    }

    /// What printed as code only for lack of time reaches the window's
    /// message (T3f), from the renderer's count.
    func testTheDiagramsWithoutTimeReachTheDocument() async {
        let renderer = FakeRenderer()
        renderer.pictures = [Self.first: picture()]
        renderer.outOfTime = 2
        let prepared = await PrintPreparation.prepare(documentText: Self.document) { renderer.render($0) }
        XCTAssertEqual(prepared.diagramsOutOfTime, 2)
        let none = await PrintPreparation.prepare(documentText: "# Title\n") { renderer.render($0) }
        XCTAssertEqual(none.diagramsOutOfTime, 0, "no diagrams, nothing to say")
    }

    func testADocumentWithoutDiagramsNeverAsksTheRenderer() async {
        let renderer = FakeRenderer()
        let prepared = await PrintPreparation.prepare(documentText: "# Title\n\nText.\n") { renderer.render($0) }
        XCTAssertEqual(renderer.requests, [], "no web view for a document without diagrams")
        XCTAssertTrue(prepared.diagramImages.isEmpty)
        XCTAssertFalse(prepared.blocks.isEmpty)
    }

    /// The light parse runs OFF the main thread (R1 of the T3f review): a
    /// 1.1 MB document takes about 1 s, and the GitHub build's save panel —
    /// up while Export prepares — runs in our process: on the main thread it
    /// froze while the reader typed a name. One parse per preparation.
    func testThePrintParseRunsOffTheMainThread() async {
        _ = PrintPreparation.printParseThreadsForTesting.take()
        let prepared = await PrintPreparation.prepare(documentText: Self.document) { _ in DiagramPictures.Collected() }
        XCTAssertEqual(PrintPreparation.printParseThreadsForTesting.take(), [false], "one parse, not on main")
        XCTAssertEqual(prepared.blocks.map(\.id), MarkdownBlockParser(colorScheme: .light).parse(Self.document).map(\.id))
    }

    /// Print stays light at 1.0 zoom with the Settings fonts: the prepared
    /// blocks are exactly what `MarkdownBlockParser(colorScheme: .light)`
    /// makes, and the dump below tells that parse from a dark and a zoomed
    /// one (compared with each other, never with stored colours or sizes).
    func testThePrintParseIsLightAtActualSize() async {
        let text = "# Title\n\nBody with a [link](https://example.com) and `code`.\n\n> Quote\n"
        let prepared = await PrintPreparation.prepare(documentText: text) { _ in DiagramPictures.Collected() }

        func dump(_ blocks: [MarkdownBlock]) -> [String] {
            blocks.flatMap { block -> [String] in
                guard case .text(let attributed) = block.content,
                      let ns = try? NSAttributedString(attributed, including: \.appKit) else {
                    return ["\(block.id) \(block.content)"]
                }
                var runs: [String] = []
                ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attributes, range, _ in
                    let font = attributes[.font] as? NSFont
                    let colour = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
                    let rgba = colour.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent]
                        .map { String(format: "%.3f", $0) }.joined(separator: ",") } ?? "-"
                    let size = font.map { String(format: "%.2f", $0.pointSize) } ?? "-"
                    runs.append("\(block.id) \"\(ns.attributedSubstring(from: range).string)\" "
                                + "\(font?.fontName ?? "-") \(size) \(rgba)")
                }
                return runs
            }
        }

        let light = MarkdownBlockParser(colorScheme: .light).parse(text)
        let dark = MarkdownBlockParser(colorScheme: .dark).parse(text)
        let zoomed = MarkdownBlockParser(theme: MarkdownTheme.exportTheme(for: .light), fontScale: 1.5).parse(text)
        XCTAssertEqual(dump(prepared.blocks), dump(light))
        XCTAssertNotEqual(dump(light), dump(dark), "the dump sees the colour scheme")
        XCTAssertNotEqual(dump(light), dump(zoomed), "the dump sees the zoom")
    }

    // MARK: One print per window at a time

    func testASecondPrintOfTheSameWindowIsRefusedUntilTheFirstIsReady() {
        // Both objects stay alive for the whole test: a freed one's address
        // (its identity) could be reused by the next.
        let objectA = NSObject(), objectB = NSObject()
        let windowA = ObjectIdentifier(objectA), windowB = ObjectIdentifier(objectB)
        var preparing = PrintsInPreparation()

        XCTAssertTrue(preparing.begin(windowA))
        XCTAssertFalse(preparing.begin(windowA), "a second ⌘P while the diagrams render")
        XCTAssertTrue(preparing.begin(windowB), "another window prints freely")
        XCTAssertTrue(preparing.begin(nil), "no key window is a key of its own")
        XCTAssertFalse(preparing.begin(nil))

        preparing.end(windowA)
        XCTAssertTrue(preparing.begin(windowA), "the next Print once the print operation ended")
        XCTAssertFalse(preparing.begin(windowB))
        withExtendedLifetime((objectA, objectB)) {}
    }

    // MARK: Print: the window when the pages are ready

    private typealias State = PrintPreparation.WindowState

    func testWhatPrintDoesWhenItsPagesAreReady() {
        func next(_ state: State, preparations: Int = 1, waited: TimeInterval = 0) -> PrintPreparation.Next {
            PrintPreparation.next(prepared: "# A", preparations: preparations,
                                  times: .init(sinceReady: waited), window: state)
        }
        XCTAssertEqual(next(State(currentText: "# A")), .present)

        // Closed or editing (Print is off there: constraint 16): no panel,
        // whatever else.
        XCTAssertEqual(next(State(isClosed: true)), .drop)
        XCTAssertEqual(next(State(isEditing: true, currentText: "# B", isKey: false)), .drop)

        // The text changed meanwhile (a reload, a save): prepared again until
        // it is the text prepared — at most three preparations, then what was
        // prepared last.
        XCTAssertEqual(next(State(currentText: "# B")), .prepareAgain("# B"))
        XCTAssertEqual(next(State(currentText: "# C"), preparations: 2), .prepareAgain("# C"))
        XCTAssertEqual(next(State(currentText: "# D"), preparations: 3), .present)
        // Only a real difference: UTF-16, not Swift's canonical equality.
        XCTAssertEqual(PrintPreparation.next(prepared: "e\u{301}", preparations: 1, times: .init(),
                                             window: State(currentText: "\u{E9}")), .prepareAgain("\u{E9}"))
        XCTAssertEqual(next(State(currentText: nil)), .present, "an unknown text is not a change")
        XCTAssertEqual(next(State(currentText: "# B", isKey: false)), .prepareAgain("# B"),
                       "the text first, then the wait")
    }

    /// The panel appears only on a window the reader sees and types into:
    /// key, visible, its group's selected tab — a hidden tab's window can be
    /// made key through accessibility — with nothing in front of it.
    func testThePanelWaitsUntilTheWindowIsTheReaders() {
        func next(_ state: State) -> PrintPreparation.Next {
            PrintPreparation.next(prepared: "# A", preparations: 1, times: .init(), window: state)
        }
        XCTAssertEqual(next(State(currentText: "# A", isKey: false)), .wait,
                       "another window, app or tab is in front, or it is minimised")
        XCTAssertEqual(next(State(currentText: "# A", isVisible: false)), .wait, "key but not on screen")
        XCTAssertEqual(next(State(currentText: "# A", isSelectedTab: false)), .wait, "key but a hidden tab")
        XCTAssertEqual(next(State(currentText: "# A", hasSheet: true)), .wait)
        XCTAssertEqual(next(State(currentText: "# A", isAppBusy: true)), .wait, "an app-modal panel or a menu")
        XCTAssertEqual(next(State(currentText: "# A", isKey: false, secondsSinceKeyPress: 0)), .wait,
                       "the window first, then the typing")
    }

    /// The review of 1.17: ⌘P, then typing in the same window (its find
    /// field) when the pages were ready — the panel opened and the next
    /// Return printed. It waits for a pause in the typing; "typing" is a key
    /// press made after the command or the window's return.
    func testThePanelWaitsForAPauseInTheTyping() {
        func next(typedAgo seconds: TimeInterval, since startOrReturn: TimeInterval = 5,
                  paused: TimeInterval = 0) -> PrintPreparation.Next {
            PrintPreparation.next(prepared: "# A", preparations: 1,
                                  times: .init(sinceStartOrReturn: startOrReturn, typingPaused: paused),
                                  window: State(currentText: "# A", secondsSinceKeyPress: seconds))
        }
        XCTAssertEqual(PrintPreparation.typingQuiet, 0.75)
        XCTAssertEqual(next(typedAgo: 0.25), .pauseForTyping(0.5),
                       "typing after the command: until 0.75 s after the last key press")
        XCTAssertEqual(next(typedAgo: 0.75), .present)
        XCTAssertEqual(next(typedAgo: 2, since: 10), .present,
                       "typing that stopped 2 s before the pages were ready")
        XCTAssertEqual(next(typedAgo: .infinity), .present)
    }

    /// The delta review of 1.17: every ⌘P waited 0.75 s, also with no
    /// diagrams — its own key press counted as typing; so did ⌘Tab / ⌘` back
    /// to the window. A key press before the command or the return, or
    /// within `typingTolerance` after it, is the one that caused it.
    func testTheKeyPressThatStartedOrBroughtBackThePrintIsNoTyping() {
        func next(typedAgo seconds: TimeInterval, since startOrReturn: TimeInterval) -> PrintPreparation.Next {
            PrintPreparation.next(prepared: "# A", preparations: 1, times: .init(sinceStartOrReturn: startOrReturn),
                                  window: State(currentText: "# A", secondsSinceKeyPress: seconds))
        }
        XCTAssertEqual(PrintPreparation.typingTolerance, 0.15)
        XCTAssertEqual(next(typedAgo: 0.02, since: 0.01), .present, "⌘P, pages ready at once: printed at once")
        XCTAssertEqual(next(typedAgo: 0.1, since: 0.2), .present, "within the tolerance after the command")
        XCTAssertEqual(next(typedAgo: 0.1, since: 0.3), .pauseForTyping(0.65), "beyond it: typing")
    }

    /// A held key, a tool posting keys, a system answering 0: the pauses end
    /// after `maximumTypingPause` in all, and the panel appears.
    func testTheTypingPausesAreCapped() {
        func next(paused: TimeInterval) -> PrintPreparation.Next {
            PrintPreparation.next(prepared: "# A", preparations: 1,
                                  times: .init(sinceStartOrReturn: 60, typingPaused: paused),
                                  window: State(currentText: "# A", secondsSinceKeyPress: 0))
        }
        XCTAssertEqual(PrintPreparation.maximumTypingPause, 10)
        XCTAssertEqual(next(paused: 9.5), .pauseForTyping(0.5), "never past the cap")
        XCTAssertEqual(next(paused: 10), .present)
    }

    /// The review of 1.17: a panel popping up an hour after ⌘P is worse
    /// than pressing it again (instant then, from the cache).
    func testPagesThatWaitedTooLongForTheirWindowAreDropped() {
        func next(waited: TimeInterval) -> PrintPreparation.Next {
            PrintPreparation.next(prepared: "# A", preparations: 1, times: .init(sinceReady: waited),
                                  window: State(currentText: "# A"))
        }
        XCTAssertEqual(PrintPreparation.maximumWaitForWindow, 5 * 60)
        XCTAssertEqual(next(waited: PrintPreparation.maximumWaitForWindow), .present)
        XCTAssertEqual(next(waited: PrintPreparation.maximumWaitForWindow + 1), .drop)
    }

    /// The review of 1.17: a Source Edit session started after the save
    /// panel closed cancelled the export (a beep, no file). The reader chose
    /// a file: it is written, with the saved text (== disk, also while
    /// editing).
    func testExportWritesTheTextTheWindowHadWhenItsSavePanelClosed() {
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(currentText: "# B")), "# B")
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(currentText: nil)), "# A")
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(isEditing: true, currentText: "# B")),
                       "# B", "editing: the saved text, never no file")
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(isClosed: true)), "# A")
    }

    /// Print's loop with the window, the clock and the work faked. `states`
    /// are what the window answers, one per look (the last one repeats).
    @MainActor
    private final class Job {
        var states: [State]
        var prepared: [String] = []
        /// The look each preparation was asked for.
        var looks: [ExportOptions] = []
        /// Waits for the window.
        var waits = 0
        /// Pauses for the reader's typing, in seconds; each advances `clock`.
        var pauses: [TimeInterval] = []
        /// Seconds, as the monotonic clock of the app.
        var clock: TimeInterval = 0
        /// What a preparation costs on `clock` (diagrams rendering).
        var preparationCost: TimeInterval = 0
        /// Runs at every wait for the window (it changes, the task is cancelled).
        var onWait: () -> Void = {}

        init(_ states: [State]) { self.states = states }

        func run(text: String, toast: WaitingToast? = nil, beforeEachPreparation: @escaping () -> Void = {})
            async -> PrintableDocument? {
            await PrintPreparation.preparePrint(
                text: text,
                window: { self.states.count > 1 ? self.states.removeFirst() : self.states[0] },
                toast: toast,
                now: { self.clock },
                prepare: { text, options in
                    beforeEachPreparation()
                    self.clock += self.preparationCost
                    self.prepared.append(text)
                    self.looks.append(options)
                    return await PrintPreparation.prepare(documentText: text, options: options) { _ in
                        DiagramPictures.Collected()
                    }
                },
                waitForWindow: {
                    self.waits += 1
                    self.onWait()
                },
                pause: { seconds in
                    self.pauses.append(seconds)
                    self.clock += seconds
                })
        }
    }

    func testAChangedTextIsPreparedAgainUntilItIsThePreparedOne() async {
        let settles = Job([State(currentText: "# B"), State(currentText: "# C"), State(currentText: "# C")])
        let settled = await settles.run(text: "# A")
        XCTAssertEqual(settles.prepared, ["# A", "# B", "# C"], "the text the window shows when it is presented")
        XCTAssertEqual(settled?.blocks.count, 1)
        XCTAssertEqual(settles.waits, 0)

        let keepsChanging = Job([State(currentText: "# B"), State(currentText: "# C"), State(currentText: "# D")])
        let last = await keepsChanging.run(text: "# A")
        XCTAssertEqual(keepsChanging.prepared, ["# A", "# B", "# C"], "at most three preparations")
        XCTAssertNotNil(last, "then what was prepared last")
    }

    /// Print's look is decided by the print job itself and is the standard
    /// one: the job takes no theme from anyone (review of T3b: Print built
    /// from the window's theme printed dark in a Dracula window).
    /// Run with Export's "Use the current theme" switch ON (a suite added to
    /// the standard defaults, removed after): a Print that read it would
    /// show here (D2 of the T3b delta review: with the switch off a Print
    /// built by `forExport` passed).
    func testEveryPreparationOfAPrintIsTheStandardLook() async throws {
        let suite = try TemporaryDefaults("PrintLook")
        defer { suite.remove() }
        suite.defaults.set(true, forKey: ExportOptions.usesCurrentThemeKey)
        UserDefaults.standard.addSuite(named: suite.suiteName)
        defer { UserDefaults.standard.removeSuite(named: suite.suiteName) }
        XCTAssertTrue(ExportOptions.usesCurrentTheme(), "the switch is ON while this Print is prepared")
        let job = Job([State(currentText: "# B"), State(currentText: "# C"), State(currentText: "# C")])
        _ = await job.run(text: "# A")
        XCTAssertEqual(job.looks.count, 3, "every preparation is told the look")
        let standard = ExportOptions.standard()
        for look in job.looks {
            XCTAssertFalse(look.isDark)
            XCTAssertFalse(look.pageNumbers)
            XCTAssertFalse(look.outline)
            XCTAssertEqual(look.theme.name, standard.theme.name)
            XCTAssertEqual(look.theme.fonts, standard.theme.fonts)
            for role in PrintPalette.Role.allCases {
                XCTAssertEqual(look.palette.color(for: role), standard.palette.color(for: role), "\(role)")
            }
            XCTAssertNil(look.palette.appearanceName, "the 1.16 print look, not a themed one")
        }
    }

    func testAPrintWaitsForItsWindowThenPresents() async {
        let job = Job([State(currentText: "# A", isKey: false), State(currentText: "# A", isSelectedTab: false),
                       State(currentText: "# A")])
        let document = await job.run(text: "# A")
        XCTAssertNotNil(document)
        XCTAssertEqual(job.waits, 2, "one wait per change of the window, no polling in between")
        XCTAssertEqual(job.prepared, ["# A"])
    }

    func testAPrintPausesWhileTheReaderTypesThenPresents() async {
        let job = Job([State(currentText: "# A", secondsSinceKeyPress: 0.2),
                       State(currentText: "# A", secondsSinceKeyPress: 0.1),
                       State(currentText: "# A", secondsSinceKeyPress: 0.9)])
        job.preparationCost = 3   // the reader typed while diagrams rendered
        let document = await job.run(text: "# A")
        XCTAssertNotNil(document)
        XCTAssertEqual(job.pauses.count, 2)
        XCTAssertEqual(job.pauses[0], 0.55, accuracy: 1e-9)
        XCTAssertEqual(job.pauses[1], 0.65, accuracy: 1e-9)
        XCTAssertEqual(job.waits, 0, "a pause, not a wait for window events: typing posts none")
    }

    func testADocumentReadyAtOncePrintsAtOnce() async {
        // ⌘P pressed 0.05 s before the job looked; no diagrams to render.
        let job = Job([State(currentText: "# A", secondsSinceKeyPress: 0.05)])
        let document = await job.run(text: "# A")
        XCTAssertNotNil(document)
        XCTAssertEqual(job.pauses, [], "no pause for the command's own key press")
    }

    func testAReadyJobPresentsAtOnceWhenTheReaderComesBackByKeyboard() async {
        // ⌘P, then another app; 60 s later ⌘Tab back: the key press is just
        // before the window became key again.
        let job = Job([State(currentText: "# A", isKey: false),
                       State(currentText: "# A", secondsSinceKeyPress: 0.08)])
        job.preparationCost = 3
        job.onWait = { [unowned job] in job.clock += 60 }
        let document = await job.run(text: "# A")
        XCTAssertNotNil(document)
        XCTAssertEqual(job.waits, 1)
        XCTAssertEqual(job.pauses, [], "⌘Tab is not typing")
    }

    func testAKeyThatNeverStopsHoldsThePanelTenSecondsAtMost() async {
        let job = Job([State(currentText: "# A", secondsSinceKeyPress: 0)])
        job.preparationCost = 3
        let document = await job.run(text: "# A")
        XCTAssertNotNil(document, "then presented")
        XCTAssertEqual(job.pauses.reduce(0, +), PrintPreparation.maximumTypingPause, accuracy: 1e-9)
    }

    /// The job's clock only moves forward and counts on through a sleep:
    /// a change of the system time does not age the pages.
    func testTheJobClockIsMonotonic() {
        let first = PrintPreparation.monotonicSeconds()
        let second = PrintPreparation.monotonicSeconds()
        XCTAssertGreaterThanOrEqual(second, first)
    }

    func testAPrintThatWaitedTooLongForItsWindowIsDroppedWhenTheWaitWakes() async {
        for (waited, presents) in [(PrintPreparation.maximumWaitForWindow - 1, true),
                                   (PrintPreparation.maximumWaitForWindow + 1, false)] {
            let job = Job([State(currentText: "# A", isKey: false), State(currentText: "# A")])
            job.onWait = { [unowned job] in job.clock += waited }
            let document = await job.run(text: "# A")
            XCTAssertEqual(document != nil, presents, "back after \(waited) s")
            XCTAssertEqual(job.waits, 1, "no timer: decided when the wait woke")
        }
    }

    func testAWindowThatStartedEditingOrClosedGetsNoPanel() async {
        let editing = Job([State(isEditing: true, currentText: "# A")])
        let none = await editing.run(text: "# A")
        XCTAssertNil(none)
        let closed = Job([State(currentText: "# A", isKey: false), State(isClosed: true)])
        let gone = await closed.run(text: "# A")
        XCTAssertNil(gone, "closed while the panel waited for its window")
        XCTAssertEqual(closed.waits, 1)
    }

    /// Closing the window cancels the job's task: the loop ends at once — it
    /// neither looks at the window again nor presents.
    func testACancelledPrintStopsAtOnce() async {
        let job = Job([State(currentText: "# A", isKey: false)])
        job.onWait = { [unowned job] in
            if job.waits == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            // Without the check the window would be asked again and again:
            // it becomes the reader's after a while, so that run presents.
            if job.waits > 5 { job.states = [State(currentText: "# A")] }
        }
        // A job that does not end fails the bound (and the test) there.
        guard let document = await bounded("the cancelled job", { await job.run(text: "# A") }) else { return }
        XCTAssertNil(document, "no panel for a closed window")
        XCTAssertEqual(job.waits, 1)
    }

    func testTheCommandBelongsToADocumentWindowNeverToAPanel() {
        let document = NSObject(), other = NSObject(), panel = NSObject()
        func window(focused: NSObject?, main: NSObject?, key: NSObject?) -> NSObject? {
            PrintPreparation.documentWindow(focused: focused, main: main, key: key, documentWindows: [document, other])
        }
        XCTAssertTrue(window(focused: other, main: document, key: panel) === other, "the focused scene's own")
        XCTAssertTrue(window(focused: nil, main: document, key: panel) === document)
        XCTAssertTrue(window(focused: nil, main: panel, key: other) === other)
        XCTAssertNil(window(focused: nil, main: panel, key: panel), "a key panel is no document window")
    }

    // MARK: "Preparing diagrams…"

    /// The toast with its timer in the test's hand: `fire` runs what is due.
    @MainActor
    private final class ToastWorld {
        var shown: [Bool] = []
        var timers: [(delay: TimeInterval, work: () -> Void)] = []
        lazy var toast = WaitingToast(setShown: { self.shown.append($0) },
                                      schedule: { self.timers.append(($0, $1)) })

        func fire() {
            let due = timers
            timers = []
            due.forEach { $0.work() }
        }
    }

    func testTheWaitingToastShowsOnlyAfterItsDelay() {
        let world = ToastWorld()
        world.toast.begin()
        XCTAssertEqual(world.shown, [], "nothing at once: the fast path shows no toast")
        XCTAssertEqual(world.timers.map(\.delay), [WaitingToast.delay])
        world.fire()
        XCTAssertEqual(world.shown, [true])
        world.toast.end()
        XCTAssertEqual(world.shown, [true, false], "removed when the wait ends")
    }

    func testAWaitShorterThanTheDelayShowsNothing() {
        let world = ToastWorld()
        world.toast.begin()
        world.toast.end()
        world.fire()
        XCTAssertFalse(world.shown.contains(true))
    }

    func testTheTimerOfAnEndedWaitDoesNotShowTheNextWaitEarly() {
        let world = ToastWorld()
        world.toast.begin()
        world.toast.end()
        let stale = world.timers
        world.timers = []
        world.toast.begin()
        stale.forEach { $0.work() }
        XCTAssertFalse(world.shown.contains(true), "the first wait's timer")
        world.fire()
        XCTAssertEqual(world.shown.last, true, "the second wait's own timer")
    }

    func testASecondRequestShowsWhatTheFirstWaitsFor() {
        XCTAssertEqual(PrintsInPreparation.secondRequest(savePanelIsUp: true, waitingForDiagrams: false),
                       .showSavePanel, "Export's save panel comes forward")
        XCTAssertEqual(PrintsInPreparation.secondRequest(savePanelIsUp: false, waitingForDiagrams: true),
                       .showWaitingToast, "no beep while diagrams render")
        XCTAssertEqual(PrintsInPreparation.secondRequest(savePanelIsUp: false, waitingForDiagrams: false), .beep,
                       "nothing on screen to show")
    }

    func testASecondRequestShowsTheToastAtOnceOnlyWhileWaiting() {
        let world = ToastWorld()
        XCTAssertFalse(world.toast.showNow(), "not waiting: the caller beeps")
        world.toast.begin()
        XCTAssertTrue(world.toast.showNow(), "no beep: the toast, before its delay")
        XCTAssertEqual(world.shown, [true])
        world.toast.end()
        XCTAssertFalse(world.toast.showNow())
    }

    func testTheToastIsUpWhileDiagramsRenderNotWhileThePanelWaits() async {
        let world = ToastWorld()
        let job = Job([State(currentText: "# A", secondsSinceKeyPress: 0), State(currentText: "# A", isKey: false),
                       State(currentText: "# A")])
        job.preparationCost = 3   // typed while diagrams rendered
        job.onWait = { [unowned world] in
            XCTAssertEqual(world.shown.last, false, "the wait for the window shows no toast")
        }
        // The diagrams take longer than the delay.
        _ = await job.run(text: "# A", toast: world.toast, beforeEachPreparation: { world.fire() })
        XCTAssertEqual(world.shown, [true, false], "nor the pause for the typing")
        XCTAssertFalse(world.toast.isWaiting)
        XCTAssertEqual(job.waits, 1)
        XCTAssertEqual(job.pauses.count, 1)
    }

    /// The window's toast state: "Preparing diagrams…" per job, under the
    /// transient toasts.
    func testTheWaitingToastHasItsOwnStatePerJob() {
        var jobs = WaitingToastJobs()
        func text(_ transient: String? = nil) -> String? { WaitingToastJobs.text(transient: transient, waiting: jobs) }
        let print = UUID(), export = UUID()
        XCTAssertNil(text())
        XCTAssertTrue(jobs.set(print, shown: true))
        XCTAssertFalse(jobs.set(print, shown: true), "nothing changed: no animation")
        XCTAssertEqual(text(), WaitingToast.text)
        XCTAssertEqual(text("Copied 12 characters"), "Copied 12 characters", "a transient toast covers it")
        XCTAssertEqual(text(), WaitingToast.text, "and when it goes, the waiting one is back")
        jobs.set(export, shown: true)
        jobs.set(print, shown: false)
        XCTAssertEqual(text(), WaitingToast.text, "Print ending does not clear Export's")
        jobs.set(export, shown: false)
        XCTAssertNil(text())
    }

    // MARK: The window's side

    /// One instance per window, published by identity: a body pass hands
    /// the menu commands an EQUAL value (no command invalidated), two windows
    /// never compare equal, and an unbound one (its view gone) reads nothing
    /// and writes nothing.
    func testTheWindowContextIsOneValueComparedByIdentity() {
        let context = ExportWindowContext(), other = ExportWindowContext()
        var shown: [Bool] = []
        context.currentText = { "# A" }
        context.isEditing = { true }
        context.setWaiting = { _, value in shown.append(value) }
        XCTAssertEqual(context, context)
        XCTAssertNotEqual(context, other)

        context.unbind()
        XCTAssertNil(context.currentText())
        XCTAssertFalse(context.isEditing())
        XCTAssertNil(context.window())
        context.setWaiting(UUID(), true)
        XCTAssertEqual(shown, [], "nothing is written to a closed window's view")
    }


    private func offscreenWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        addTeardownBlock { withExtendedLifetime(window) {} }
        return window
    }

    /// Print's wait for its window ends on the window's own events — it
    /// becomes key, is shown again, a sheet ends, it closes — or a cancelled
    /// task; another window's events do not wake it (no timer either).
    func testTheWaitForTheWindowEndsOnItsEventsOnly() async {
        let window = offscreenWindow(), otherWindow = offscreenWindow()
        for event in WindowWake.windowEvents {
            let ended = Flag()
            let wait = Task { @MainActor in
                await WindowWake.wait(for: window, mode: .default)
                ended.value = true
            }
            for _ in 0..<20 { await Task.yield() }
            NotificationCenter.default.post(name: event, object: otherWindow)
            for _ in 0..<20 { await Task.yield() }
            XCTAssertFalse(ended.value, "another window's event is not this one's (\(event.rawValue))")
            NotificationCenter.default.post(name: event, object: window)
            let woke: Void? = await bounded("wake on \(event.rawValue)") { await wait.value }
            XCTAssertNotNil(woke, event.rawValue)
        }

        let cancelled = Task { @MainActor in await WindowWake.wait(for: window, mode: .default) }
        for _ in 0..<20 { await Task.yield() }
        cancelled.cancel()
        let ended: Void? = await bounded("end on cancellation") { await cancelled.value }
        XCTAssertNotNil(ended, "the window's job ended")
    }

    /// A wait that began inside a menu, a drag or an app-modal panel (the run
    /// loop in another mode) ends once the run loop is back in its default
    /// mode — no window event comes for those.
    func testAWaitBegunInAMenuEndsBackInTheDefaultMode() async {
        let window = offscreenWindow()
        let woke: Void? = await bounded("wake in the default mode") {
            await WindowWake.wait(for: window, mode: .eventTracking)
        }
        XCTAssertNotNil(woke)
    }

    /// The print slot is freed once, by whichever end comes first: the
    /// operation's didRun (printed or cancelled), the panel's sheet ending on
    /// the window, a drop or the window closing.
    func testThePrintSlotIsFreedOnceByWhicheverEndComesFirst() {
        let window = offscreenWindow(), otherWindow = offscreenWindow()
        let operation = NSPrintOperation.pdfOperation(with: NSView(), inside: .zero, to: NSMutableData())
        var released = 0

        let byDidRun = PrintSlot(release: { released += 1 })
        byDidRun.presented(on: window)
        byDidRun.printOperationDidRun(operation, success: false, contextInfo: nil)
        XCTAssertEqual(released, 1, "the operation ended (cancelled)")
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        byDidRun.end()
        XCTAssertEqual(released, 1, "once")

        let bySheet = PrintSlot(release: { released += 1 })
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        XCTAssertEqual(released, 1, "a sheet that ended before the panel was begun is not the panel's")
        bySheet.presented(on: window)
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: otherWindow)
        XCTAssertEqual(released, 1, "another window's sheet")
        NotificationCenter.default.post(name: NSWindow.didEndSheetNotification, object: window)
        XCTAssertEqual(released, 2, "the panel's sheet ended: freed even if didRun never comes")
        bySheet.printOperationDidRun(operation, success: true, contextInfo: nil)
        XCTAssertEqual(released, 2)

        let dropped = PrintSlot(release: { released += 1 })
        XCTAssertTrue(dropped.isHeld)
        dropped.end()
        dropped.end()
        XCTAssertEqual(released, 3)
        XCTAssertFalse(dropped.isHeld)
    }

    // MARK: When a key last reached the window

    /// The GUI check of 1.17: the system-wide key-down age did not follow
    /// keys typed into the window. The recorder keeps, per window, when a key
    /// press was delivered to it — keys in other windows never count.
    func testTheRecorderKeepsTheLastKeyPressOfEachWindow() {
        var clock: TimeInterval = 100
        let recorder = KeyPressRecorder(now: { clock })
        let window = offscreenWindow(), other = offscreenWindow()
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: window), .infinity, "never typed into")
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: nil), .infinity)
        recorder.record(window)
        clock += 2
        recorder.record(other)
        clock += 0.5
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: window), 2.5)
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: other), 0.5, "another window's key is its own")
        recorder.record(window)
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: window), 0, "the last one counts")
    }

    /// The monitor only stamps: the event goes on untouched, to its window.
    func testTheMonitorReturnsTheEventUntouchedAndStampsItsWindow() throws {
        var clock: TimeInterval = 7
        let recorder = KeyPressRecorder(now: { clock })
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 40, height: 40),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: window.windowNumber,
            context: nil, characters: "a", charactersIgnoringModifiers: "a", isARepeat: false, keyCode: 0))
        XCTAssertTrue(event.window === window, "precondition: the event is addressed to the window")
        XCTAssertTrue(recorder.handle(event) === event)
        clock += 0.3
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: window), 0.3, accuracy: 1e-9)

        recorder.install()
        let monitor = recorder.monitorForTesting
        recorder.install()
        XCTAssertNotNil(monitor)
        XCTAssertTrue((recorder.monitorForTesting as AnyObject) === (monitor as AnyObject), "one monitor")
        recorder.removeMonitorForTesting()
        withExtendedLifetime(window) {}
    }

    /// Nothing of a closed window stays: its time is forgotten when it
    /// closes, and the window itself is never held.
    func testTheRecorderKeepsNothingOfAClosedWindow() {
        let recorder = KeyPressRecorder(now: { 1 })
        let window = offscreenWindow()
        recorder.record(window)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(recorder.secondsSinceKeyPress(in: window), .infinity)

        weak var released: NSWindow?
        autoreleasepool {
            let gone = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 40, height: 40), styleMask: [.borderless],
                                backing: .buffered, defer: true)
            gone.isReleasedWhenClosed = false
            recorder.record(gone)
            released = gone
        }
        XCTAssertNil(released, "the recorder does not keep a window alive")
    }

    /// The recorder's clock is the job's: monotonic.
    func testTheRecorderReadsTheMonotonicClock() {
        let recorder = KeyPressRecorder()
        let window = offscreenWindow()
        recorder.record(window)
        XCTAssertGreaterThanOrEqual(recorder.secondsSinceKeyPress(in: window), 0)
        XCTAssertLessThan(recorder.secondsSinceKeyPress(in: window), .infinity)
    }

    /// Closing the window ends its Print job (`PrintManager` cancels the task
    /// and frees the slot there): once, and only for that window.
    func testClosingTheWindowEndsItsJobOnce() {
        let window = offscreenWindow(), otherWindow = offscreenWindow()
        let watch = WindowCloseWatch(window)
        var closes = 0
        watch.onClose = { closes += 1 }
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: otherWindow)
        XCTAssertFalse(watch.didClose)
        XCTAssertEqual(closes, 0)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertTrue(watch.didClose)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(closes, 1)
    }

    // MARK: A failed render never prints as a picture

    // The store is process-wide: every test below uses diagrams of its own
    // (`unique`), and pictures are retained (NSCache may evict at any time).
    // The failed-render marks are process-wide too: emptied before and after
    // every test (constraint 28).
    override func setUp() {
        super.setUp()
        MermaidSnapshotStore.retainSnapshotsForTesting(true)
        MermaidSnapshotStore.forgetFailedDiagramsForTesting()
    }

    override func tearDown() {
        MermaidSnapshotStore.forgetFailedDiagramsForTesting()
        MermaidSnapshotStore.retainSnapshotsForTesting(false)
        super.tearDown()
    }

    private func unique(_ source: String) -> String { source + "\n%% " + UUID().uuidString }

    private func printPicture(_ diagram: String) -> MermaidSnapshotStore.PrintPicture {
        MermaidSnapshotStore.printPicture(diagram: diagram)
    }

    func testTheTemplateReportIsReadOnlyInItsExplicitForm() {
        typealias Report = BlockLayout.Mermaid.RenderReport
        // As WebKit delivers a JS object: numbers and booleans as NSNumber.
        let rendered = Report(messageBody: ["height": NSNumber(value: 120.5), "rendered": NSNumber(value: true)])
        XCTAssertEqual(rendered?.height, 120.5)
        XCTAssertEqual(rendered?.rendered, true)
        XCTAssertEqual(Report(messageBody: ["height": NSNumber(value: 64), "rendered": NSNumber(value: false)])?
                        .rendered, false)
        XCTAssertNil(Report(messageBody: NSNumber(value: 120.5)), "a bare height says nothing about success")
        XCTAssertNil(Report(messageBody: ["height": NSNumber(value: 64)]))
        XCTAssertNil(Report(messageBody: ["rendered": NSNumber(value: true)]))
    }

    /// The defect of the 1.17 GUI test: the window had shown a broken diagram
    /// (Mermaid's red error text), its snapshot went where print looked, and
    /// print showed that picture instead of the source.
    func testAFailedInlineRenderNeverBecomesAPrintPicture() {
        let broken = unique("graph LR\n  A -->\n  this is not ((valid")
        let errorShot = picture()
        // The inline view: the outcome when the page reports, the snapshot
        // when it has painted.
        MermaidSnapshotStore.recordOutcome(rendered: false, diagram: broken, isDark: false)
        MermaidSnapshotStore.recordInlineSnapshot(errorShot, rendered: false, diagram: broken, isDark: false,
                                                  fontScale: 1, contentWidth: 819)
        XCTAssertEqual(printPicture(broken), .failed)
        XCTAssertTrue(MermaidSnapshotStore.image(
            source: MermaidSnapshotStore.screenKey(diagram: broken, fontScale: 1, contentWidth: 819),
            isDark: false) === errorShot, "the row still re-displays what the page showed")

        // Even without the mark, a snapshot of a failure is no print picture.
        let unmarked = unique("graph LR\n  B -->")
        MermaidSnapshotStore.recordInlineSnapshot(errorShot, rendered: false, diagram: unmarked, isDark: false,
                                                  fontScale: 1, contentWidth: 819)
        XCTAssertEqual(printPicture(unmarked), .unknown)
    }

    func testOnlyARenderedSnapshotOfALightWindowAt100PercentPrints() {
        let shot = picture()
        let atActualSize = unique("graph TD\n  A-->B")
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: true, diagram: atActualSize, isDark: false,
                                                  fontScale: 1, contentWidth: 819)
        XCTAssertEqual(printPicture(atActualSize), .picture(shot))

        let zoomed = unique("graph TD\n  A-->B")
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: true, diagram: zoomed, isDark: false,
                                                  fontScale: 1.25, contentWidth: 819)
        XCTAssertEqual(printPicture(zoomed), .unknown, "a zoomed picture is not print's size")

        let dark = unique("graph TD\n  A-->B")
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: true, diagram: dark, isDark: true,
                                                  fontScale: 1, contentWidth: 819)
        XCTAssertEqual(printPicture(dark), .unknown, "print draws the light Mermaid theme")
    }

    func testTheMarkIsTheLastOutcomeInItsTheme() {
        let diagram = unique("graph TD\n  A-->B")
        MermaidSnapshotStore.recordOutcome(rendered: false, diagram: diagram, isDark: true)
        XCTAssertEqual(printPicture(diagram), .unknown, "a failure in a dark window says nothing about print's")
        MermaidSnapshotStore.recordOutcome(rendered: false, diagram: diagram, isDark: false)
        XCTAssertEqual(printPicture(diagram), .failed)
        MermaidSnapshotStore.recordOutcome(rendered: true, diagram: diagram, isDark: false)
        XCTAssertEqual(printPicture(diagram), .unknown, "a diagram that renders again is rendered for print again")
    }

    /// The offscreen renderer's stand-in: outcomes by source, a clock that
    /// each render advances by its cost (`costs`, else `costPerRender`), and
    /// every call recorded. A render that would cost more than its limit ends
    /// at the limit without an answer, as `OffscreenDiagramSession` does.
    private final class FakeOffscreen {
        var outcomes: [String: DiagramPictures.Outcome] = [:]
        var calls: [(source: String, timeout: TimeInterval)] = []
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var costPerRender: TimeInterval = 0
        var costs: [String: TimeInterval] = [:]
        var onRender: () -> Void = {}

        func collect(_ sources: [String], budget: TimeInterval = 20) async -> DiagramPictures.Collected {
            await DiagramPictures.collect(sources: sources, budget: budget, now: { self.clock }) { source, timeout in
                self.calls.append((source, timeout))
                self.onRender()
                let cost = self.costs[source] ?? self.costPerRender
                guard cost <= timeout else {
                    self.clock += timeout
                    return .timedOut
                }
                self.clock += cost
                return self.outcomes[source] ?? .timedOut
            }
        }
    }

    func testAFailedDiagramIsRenderedOnceAndPrintsItsSource() async {
        let good = unique("graph TD\n  A-->B"), broken = unique("graph LR\n  A -->")
        let image = picture()
        let offscreen = FakeOffscreen()
        offscreen.outcomes = [good: .rendered(image), broken: .failed]

        let pictures = await offscreen.collect([good, broken, broken, good]).pictures
        XCTAssertEqual(offscreen.calls.map(\.source), [good, broken], "each distinct diagram once")
        XCTAssertTrue(pictures[good] === image)
        XCTAssertNil(pictures[broken], "the generator gets no picture: it prints the source")

        let again = await offscreen.collect([broken, good]).pictures
        XCTAssertEqual(offscreen.calls.count, 2, "the next print renders nothing again")
        XCTAssertTrue(again[good] === image)
        XCTAssertNil(again[broken])
    }

    func testADiagramThatFailedOnScreenIsNotRenderedForPrint() async {
        let broken = unique("graph LR\n  A -->")
        MermaidSnapshotStore.recordOutcome(rendered: false, diagram: broken, isDark: false)
        MermaidSnapshotStore.recordInlineSnapshot(picture(), rendered: false, diagram: broken, isDark: false,
                                                  fontScale: 1, contentWidth: 819)
        let offscreen = FakeOffscreen()
        let pictures = await offscreen.collect([broken]).pictures
        XCTAssertTrue(offscreen.calls.isEmpty)
        XCTAssertNil(pictures[broken])
    }

    func testAPictureTheWindowRenderedIsUsedAsIs() async {
        let diagram = unique("graph TD\n  A-->B")
        let shot = picture()
        MermaidSnapshotStore.recordOutcome(rendered: true, diagram: diagram, isDark: false)
        MermaidSnapshotStore.recordInlineSnapshot(shot, rendered: true, diagram: diagram, isDark: false,
                                                  fontScale: 1, contentWidth: 819)
        let offscreen = FakeOffscreen()
        let pictures = await offscreen.collect([diagram]).pictures
        XCTAssertTrue(offscreen.calls.isEmpty)
        XCTAssertTrue(pictures[diagram] === shot)
    }

    func testATimeoutIsTriedAgainNextTime() async {
        let slow = unique("graph TD\n  A-->B")
        let offscreen = FakeOffscreen()
        offscreen.outcomes = [slow: .timedOut]
        let first = await offscreen.collect([slow]).pictures
        XCTAssertNil(first[slow])
        XCTAssertEqual(printPicture(slow), .unknown, "a timeout is not the diagram's fault")
        _ = await offscreen.collect([slow])
        XCTAssertEqual(offscreen.calls.count, 2)
    }

    /// Closing Print's window cancels its job: no offscreen render starts
    /// after that (the one in flight ends at once: `MermaidPDFRenderer`).
    func testACancelledJobStartsNoMoreRenders() async {
        let sources = (0..<3).map { unique("graph TD\n  K\($0)-->L") }
        let offscreen = FakeOffscreen()
        offscreen.onRender = { withUnsafeCurrentTask { $0?.cancel() } }
        let collected: Void? = await bounded("the cancelled job's renders") { _ = await offscreen.collect(sources) }
        XCTAssertNotNil(collected)
        XCTAssertEqual(offscreen.calls.map(\.source), [sources[0]])
    }

    /// The 1.17 window run (W1): 30 valid diagrams of about 1.4 s each
    /// (as the screen draws them) all print as pictures — a render that
    /// ANSWERS, drawn or failed, takes nothing of the document's budget,
    /// however long the document. Until now the budget ran out after 14 of
    /// them and the rest printed as code.
    func testDiagramsThatAnswerAreAllDrawnHoweverManyThereAre() async {
        let sources = (0..<30).map { unique("graph TD\n  W\($0)-->X") }
        let offscreen = FakeOffscreen()
        offscreen.costPerRender = 1.4
        for (index, source) in sources.enumerated() {
            offscreen.outcomes[source] = index % 5 == 4 ? .failed : .rendered(picture())
        }
        let collected = await offscreen.collect(sources, budget: 20)
        XCTAssertEqual(offscreen.calls.map(\.source), sources, "every diagram rendered: 42 s of answers")
        XCTAssertEqual(Set(offscreen.calls.map(\.timeout)), [DiagramPictures.perDiagramTimeout],
                       "each with its whole own limit")
        XCTAssertEqual(collected.pictures.count, 24)
        XCTAssertEqual(collected.outOfTime, 0)
    }

    /// A FAILED answer takes nothing of the budget either (P1 of the T3f
    /// delta review: only `.rendered` was pinned): 20 broken diagrams of
    /// 1.5 s each — 30 s of failures — and the valid one after them is
    /// still drawn.
    func testDiagramsThatFailTakeNothingOfTheBudget() async {
        let broken = (0..<20).map { unique("graph LR\n  B\($0) -->") }
        let valid = unique("graph TD\n  V-->W")
        let offscreen = FakeOffscreen()
        offscreen.costPerRender = 1.5
        for source in broken { offscreen.outcomes[source] = .failed }
        offscreen.outcomes[valid] = .rendered(picture())
        let collected = await offscreen.collect(broken + [valid], budget: 20)
        XCTAssertEqual(offscreen.calls.map(\.source), broken + [valid], "every one tried")
        XCTAssertEqual(Set(offscreen.calls.map(\.timeout)), [DiagramPictures.perDiagramTimeout],
                       "each with its whole own limit")
        XCTAssertEqual(Set(collected.pictures.keys), [valid])
        XCTAssertEqual(collected.outOfTime, 0, "a failure prints its source without a word")
    }

    /// One diagram that never answers costs its own limit and nothing more:
    /// the valid ones after it are drawn.
    func testADiagramWithoutAnAnswerCostsOnlyItsOwnTime() async {
        let hang = unique("graph TD\n  H-->I")
        let valid = (0..<20).map { unique("graph TD\n  V\($0)-->U") }
        let offscreen = FakeOffscreen()
        offscreen.costPerRender = 1
        offscreen.costs[hang] = 60
        for source in valid { offscreen.outcomes[source] = .rendered(picture()) }
        let collected = await offscreen.collect([hang] + valid, budget: 20)
        XCTAssertEqual(offscreen.calls.first?.timeout, DiagramPictures.perDiagramTimeout)
        XCTAssertEqual(offscreen.calls.dropFirst().map(\.timeout),
                       Array(repeating: DiagramPictures.perDiagramTimeout, count: 20),
                       "12 s of the budget stay left: each gets its whole own limit")
        XCTAssertEqual(collected.pictures.count, 20)
        XCTAssertEqual(collected.outOfTime, 1, "the one that timed out")
    }

    /// Time WITHOUT an answer is what the budget bounds: renders that time
    /// out use it up, then no render starts.
    func testTheDocumentBudgetBoundsTheRenders() async {
        let sources = (0..<4).map { unique("graph TD\n  N\($0)-->M") }
        let offscreen = FakeOffscreen()
        offscreen.costPerRender = 7
        _ = await offscreen.collect(sources, budget: 20)
        XCTAssertEqual(offscreen.calls.map(\.source), Array(sources.prefix(3)),
                       "no render starts with a second or less of the budget left")
        XCTAssertEqual(offscreen.calls.map(\.timeout), [DiagramPictures.perDiagramTimeout,
                                                        DiagramPictures.perDiagramTimeout, 6],
                       "a render gets at most its own limit and never more than the budget left")
    }

    /// A job ends after `jobLimit` (60 s) whatever its diagrams do: 100 that
    /// answer in 1 s each do not hold Print for minutes with nothing but
    /// "Preparing diagrams…" — the rest prints as code, and the window says
    /// so (the lead's addition to W1).
    func testAJobOfDiagramsThatAnswerEndsAtItsTotalLimit() async {
        XCTAssertEqual(DiagramPictures.jobLimit, 60)
        let sources = (0..<100).map { unique("graph TD\n  J\($0)-->K") }
        let offscreen = FakeOffscreen()
        offscreen.costPerRender = 1
        for source in sources { offscreen.outcomes[source] = .rendered(picture()) }
        let collected = await offscreen.collect(sources, budget: 20)
        XCTAssertEqual(offscreen.calls.count, 59, "no render starts with a second or less of the 60 s left")
        XCTAssertEqual(offscreen.calls.last?.timeout, 2, "and none gets more than what is left of them")
        XCTAssertEqual(collected.pictures.count, 59)
        XCTAssertEqual(collected.outOfTime, 41)
    }

    // MARK: What had no time is told (T3f)

    /// A diagram prints as code without a word only when its code is wrong:
    /// one that timed out, and one the budget left no time for, are counted
    /// — each distinct diagram once; a cached picture and a failed diagram
    /// are not.
    func testWhatHadNoTimeIsCounted() async {
        let slow = unique("graph TD\n  S-->T"), broken = unique("graph LR\n  A -->")
        let good = unique("graph TD\n  G-->H"), late = unique("graph TD\n  L-->M")
        let slower = unique("graph TD\n  P-->R"), slowest = unique("graph TD\n  Y-->Z")
        let cached = unique("graph TD\n  C-->D")
        MermaidSnapshotStore.recordOutcome(rendered: true, diagram: cached, isDark: false)
        MermaidSnapshotStore.recordInlineSnapshot(picture(), rendered: true, diagram: cached, isDark: false,
                                                  fontScale: 1, contentWidth: 819)
        let offscreen = FakeOffscreen()
        offscreen.outcomes = [broken: .failed, good: .rendered(picture()), late: .rendered(picture())]
        offscreen.costPerRender = 1
        for hanging in [slow, slower, slowest] { offscreen.costs[hanging] = 60 }
        let collected = await offscreen.collect([cached, slow, broken, slow, good, slower, slowest, late],
                                                budget: 20)
        XCTAssertEqual(offscreen.calls.map(\.source), [slow, broken, good, slower, slowest],
                       "8 + 8 + 4 s without an answer: no time for the last one")
        XCTAssertEqual(collected.outOfTime, 4, "the three timeouts and the one with no time left; not the failure")
        XCTAssertEqual(Set(collected.pictures.keys), [cached, good])
    }

    /// A job that ends (its window closed, Export's panel cancelled) has no
    /// one to tell: its renders cut short count nothing.
    func testACancelledJobCountsNothingOutOfTime() async {
        let sources = (0..<3).map { unique("graph TD\n  Q\($0)-->R") }
        let offscreen = FakeOffscreen()
        offscreen.onRender = { withUnsafeCurrentTask { $0?.cancel() } }
        let collected = await bounded("the cancelled job") { await offscreen.collect(sources) }
        XCTAssertEqual(collected?.outOfTime, 0)
    }

    func testTheOutOfTimeMessageCountsAndNamesTheCommand() {
        XCTAssertNil(DiagramPictures.outOfTimeMessage(count: 0, exported: false), "nothing to say")
        XCTAssertEqual(DiagramPictures.outOfTimeMessage(count: 1, exported: false),
                       "1 diagram printed as code: drawing it took too long")
        XCTAssertEqual(DiagramPictures.outOfTimeMessage(count: 3, exported: true),
                       "3 diagrams exported as code: drawing them took too long")
        XCTAssertGreaterThan(DiagramPictures.outOfTimeMessageDuration, 1.5, "longer than a Copied toast")
    }

    /// Export prepares from the moment its save panel opens, with the text
    /// at the command; after the panel the same text writes those pages, a
    /// changed one is prepared again.
    func testExportUsesThePagesPreparedWhileItsPanelWasUp() {
        let options = ExportOptions.standard()
        XCTAssertEqual(PrintPreparation.exportPreparation(captured: "# A\n", capturedOptions: options,
                                                          starting: "# A\n", options: options), .early)
        XCTAssertEqual(PrintPreparation.exportPreparation(captured: "# A\n", capturedOptions: options,
                                                          starting: "# B\n", options: options), .again("# B\n"))
    }

    /// A render the test holds: the first one waits until `release`, so a
    /// Cancel can come while it is in flight; every render is counted.
    @MainActor
    private final class RenderGate {
        private(set) var started = 0
        private var held: CheckedContinuation<Void, Never>?
        private var firstStart: CheckedContinuation<Void, Never>?

        func render() async -> DiagramPictures.Outcome {
            started += 1
            if started == 1 {
                firstStart?.resume()
                firstStart = nil
                await withCheckedContinuation { held = $0 }
            }
            return .rendered(NSImage(size: NSSize(width: 8, height: 8)))
        }

        func firstRenderStarted() async {
            guard started == 0 else { return }
            await withCheckedContinuation { firstStart = $0 }
        }

        func release() {
            held?.resume()
            held = nil
        }
    }

    private func mermaidDocument(_ diagrams: [String]) -> String {
        diagrams.map { "```mermaid\n\($0)\n```\n" }.joined(separator: "\n")
    }

    /// R2 of the T3f review: Cancel in Export's save panel stops the work
    /// begun when the panel opened — no render starts after it (the one in
    /// flight ends: `OffscreenDiagramSession`). Without that, Cancel rendered
    /// on for up to 20 s. The panel's end is ONE call for Save and Cancel
    /// (`pages(afterPanelSaving:)`), so the app cannot take the pages without
    /// also stopping them on Cancel.
    func testCancellingTheSavePanelStartsNoMoreRenders() async {
        let diagrams = (0..<3).map { unique("graph TD\n  E\($0)-->F") }
        let gate = RenderGate()
        let early = EarlyExportPreparation(text: mermaidDocument(diagrams), options: .standard()) { text, options in
            await PrintPreparation.prepare(documentText: text, options: options) { sources in
                await DiagramPictures.collect(sources: sources, budget: 20,
                                              now: { Date(timeIntervalSinceReferenceDate: 0) }) { _, _ in
                    await gate.render()
                }
            }
        }
        let started: Void? = await bounded("the first render of the early preparation") {
            await gate.firstRenderStarted()
        }
        XCTAssertNotNil(started)
        let pages = await early.pages(afterPanelSaving: nil, options: .standard())
        XCTAssertNil(pages, "Cancel writes nothing")
        gate.release()
        let ended = await bounded("the cancelled preparation") { await early.earlyPagesForTesting() }
        XCTAssertNotNil(ended)
        XCTAssertEqual(gate.started, 1, "no render starts after Cancel")
    }

    /// Save takes the pages prepared while the panel was up; a text that
    /// changed meanwhile is prepared again, and only its diagrams render.
    func testSaveTakesTheEarlyPagesOrPreparesTheChangedText() async {
        let first = unique("graph TD\n  S-->T"), second = unique("graph TD\n  U-->V")
        var asked: [[String]] = []
        func preparation(_ text: String) -> EarlyExportPreparation {
            EarlyExportPreparation(text: text, options: .standard()) { text, options in
                await PrintPreparation.prepare(documentText: text, options: options) { sources in
                    asked.append(sources)
                    return DiagramPictures.Collected(pictures: Dictionary(uniqueKeysWithValues: sources.map {
                        ($0, NSImage(size: NSSize(width: 8, height: 8)))
                    }))
                }
            }
        }
        let same = await preparation(mermaidDocument([first])).pages(afterPanelSaving: mermaidDocument([first]), options: .standard())
        XCTAssertEqual(same.map { Set($0.diagramImages.keys) }, [first])
        XCTAssertEqual(asked, [[first]], "prepared once, when the panel opened")

        asked = []
        let changed = await preparation(mermaidDocument([first])).pages(afterPanelSaving: mermaidDocument([second]), options: .standard())
        XCTAssertEqual(changed.map { Set($0.diagramImages.keys) }, [second], "the text Save writes")
        XCTAssertTrue(asked.contains([second]))
    }
}

@MainActor
private final class Flag {
    var value = false
}

@MainActor
private final class Box<T> {
    var value: T?
}

extension XCTestCase {
    /// Awaits `operation` for at most `seconds` — a bound for a regression
    /// (the test fails, CI does not hang), never a measurement: nil when it
    /// did not finish.
    @MainActor
    func bounded<T>(_ step: String, seconds: TimeInterval = 30,
                    _ operation: @escaping @MainActor () async -> T) async -> T? {
        let done = expectation(description: step)
        let box = Box<T>()
        let task = Task { @MainActor in
            box.value = await operation()
            done.fulfill()
        }
        await fulfillment(of: [done], timeout: seconds)
        if box.value == nil { task.cancel() }
        return box.value
    }
}
