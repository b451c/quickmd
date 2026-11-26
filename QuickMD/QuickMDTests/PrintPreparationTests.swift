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
        var requests: [[String]] = []

        func render(_ sources: [String]) -> [String: NSImage] {
            requests.append(sources)
            return pictures.filter { sources.contains($0.key) }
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

    func testADocumentWithoutDiagramsNeverAsksTheRenderer() async {
        let renderer = FakeRenderer()
        let prepared = await PrintPreparation.prepare(documentText: "# Title\n\nText.\n") { renderer.render($0) }
        XCTAssertEqual(renderer.requests, [], "no web view for a document without diagrams")
        XCTAssertTrue(prepared.diagramImages.isEmpty)
        XCTAssertFalse(prepared.blocks.isEmpty)
    }

    /// Print stays light at 1.0 zoom with the Settings fonts: the prepared
    /// blocks are exactly what `MarkdownBlockParser(colorScheme: .light)`
    /// makes, and the dump below tells that parse from a dark and a zoomed
    /// one (compared with each other, never with stored colours or sizes).
    func testThePrintParseIsLightAtActualSize() async {
        let text = "# Title\n\nBody with a [link](https://example.com) and `code`.\n\n> Quote\n"
        let prepared = await PrintPreparation.prepare(documentText: text) { _ in [:] }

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
        XCTAssertTrue(preparing.begin(windowA), "the next Print once the panel is up")
        XCTAssertFalse(preparing.begin(windowB))
        withExtendedLifetime((objectA, objectB)) {}
    }

    // MARK: The window when the diagrams are ready

    private typealias State = PrintPreparation.WindowState

    func testWhatHappensWhenTheDiagramsAreReady() {
        func next(_ command: PrintPreparation.Command, _ state: State, preparations: Int = 1) -> PrintPreparation.Next {
            PrintPreparation.next(command, prepared: "# A", preparations: preparations, window: state)
        }
        let unchanged = State(currentText: "# A")
        XCTAssertEqual(next(.print, unchanged), .present)
        XCTAssertEqual(next(.export, unchanged), .present)

        // The window closed: no panel; the PDF still goes to the chosen file.
        XCTAssertEqual(next(.print, State(isClosed: true)), .drop)
        XCTAssertEqual(next(.export, State(isClosed: true)), .present)

        // Editing: Print and Export are off there (constraint 16), whatever else.
        XCTAssertEqual(next(.print, State(isEditing: true, currentText: "# B", isBlocked: true)), .drop)
        XCTAssertEqual(next(.export, State(isEditing: true, currentText: "# A")), .drop)

        // The text changed meanwhile (a reload, a save): once more with it,
        // then what was prepared last.
        XCTAssertEqual(next(.print, State(currentText: "# B")), .prepareAgain("# B"))
        XCTAssertEqual(next(.export, State(currentText: "# B")), .prepareAgain("# B"))
        XCTAssertEqual(next(.print, State(currentText: "# C"), preparations: 2), .present)
        // Only a real difference: UTF-16, not Swift's canonical equality.
        XCTAssertEqual(PrintPreparation.next(.print, prepared: "e\u{301}", preparations: 1,
                                             window: State(currentText: "\u{E9}")), .prepareAgain("\u{E9}"))
        XCTAssertEqual(next(.print, State(currentText: nil)), .present, "an unknown text is not a change")

        // A modal panel or a sheet in the way: the print panel waits; a file
        // is written anyway.
        XCTAssertEqual(next(.print, State(currentText: "# A", isBlocked: true)), .wait)
        XCTAssertEqual(next(.export, State(currentText: "# A", isBlocked: true)), .present)
        XCTAssertEqual(next(.print, State(currentText: "# B", isBlocked: true)), .prepareAgain("# B"),
                       "the text first, then the wait")
    }

    func testExportReadsTheWindowAgainAfterItsSavePanel() {
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(currentText: "# B")), "# B")
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(currentText: nil)), "# A")
        XCTAssertNil(PrintPreparation.startingText(captured: "# A", window: State(isEditing: true, currentText: "# A")),
                     "no PDF of a window in Source Edit")
        XCTAssertEqual(PrintPreparation.startingText(captured: "# A", window: State(isClosed: true)), "# A")
    }

    /// The loop both commands run, with the window and the work faked.
    @MainActor
    private final class Job {
        var states: [State]
        var prepared: [String] = []
        var pauses = 0

        init(_ states: [State]) { self.states = states }

        func run(_ command: PrintPreparation.Command, text: String) async -> PrintableDocument? {
            await PrintPreparation.prepare(
                for: command, text: text,
                window: { self.states.count > 1 ? self.states.removeFirst() : self.states[0] },
                prepare: { text in
                    self.prepared.append(text)
                    return await PrintPreparation.prepare(documentText: text) { _ in [:] }
                },
                pause: { self.pauses += 1 })
        }
    }

    func testAChangedTextIsPreparedOnceMoreAndThenPresented() async {
        let job = Job([State(currentText: "# B"), State(currentText: "# C")])
        let document = await job.run(.print, text: "# A")
        XCTAssertEqual(job.prepared, ["# A", "# B"], "one retry")
        XCTAssertEqual(document?.blocks.count, 1)
        XCTAssertEqual(job.pauses, 0)
    }

    func testAPrintWaitsForAModalPanelThenPresents() async {
        let job = Job([State(currentText: "# A", isBlocked: true), State(currentText: "# A", isBlocked: true),
                       State(currentText: "# A")])
        let document = await job.run(.print, text: "# A")
        XCTAssertNotNil(document)
        XCTAssertEqual(job.pauses, 2)
        XCTAssertEqual(job.prepared, ["# A"])
    }

    func testAWindowThatStartedEditingOrClosedGetsNoPanel() async {
        let editing = Job([State(isEditing: true, currentText: "# A")])
        let none = await editing.run(.print, text: "# A")
        XCTAssertNil(none)
        let closed = Job([State(currentText: "# A", isBlocked: true), State(isClosed: true)])
        let gone = await closed.run(.print, text: "# A")
        XCTAssertNil(gone, "closed while the panel waited for a modal panel")
        XCTAssertEqual(closed.pauses, 1)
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
        let job = Job([State(currentText: "# A", isBlocked: true), State(currentText: "# A")])
        _ = await PrintPreparation.prepare(
            for: .print, text: "# A", window: { job.states.count > 1 ? job.states.removeFirst() : job.states[0] },
            toast: world.toast,
            prepare: { text in
                world.fire()   // the diagrams take longer than the delay
                return await PrintPreparation.prepare(documentText: text) { _ in [:] }
            },
            pause: { XCTAssertEqual(world.shown.last, false, "the wait for a modal panel shows no toast") })
        XCTAssertEqual(world.shown, [true, false])
        XCTAssertFalse(world.toast.isWaiting)
    }

    // MARK: A failed render never prints as a picture

    // The store is process-wide: every test below uses diagrams of its own
    // (`unique`), and pictures are retained (NSCache may evict at any time).
    override func setUp() {
        super.setUp()
        MermaidSnapshotStore.retainSnapshotsForTesting(true)
    }

    override func tearDown() {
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
    /// each render advances, and every call recorded.
    private final class FakeOffscreen {
        var outcomes: [String: DiagramPictures.Outcome] = [:]
        var calls: [(source: String, timeout: TimeInterval)] = []
        var clock = Date(timeIntervalSinceReferenceDate: 0)
        var costPerRender: TimeInterval = 0

        func collect(_ sources: [String], budget: TimeInterval = 20) async -> [String: NSImage] {
            await DiagramPictures.collect(sources: sources, budget: budget, now: { self.clock }) { source, timeout in
                self.calls.append((source, timeout))
                self.clock += self.costPerRender
                return self.outcomes[source] ?? .timedOut
            }
        }
    }

    func testAFailedDiagramIsRenderedOnceAndPrintsItsSource() async {
        let good = unique("graph TD\n  A-->B"), broken = unique("graph LR\n  A -->")
        let image = picture()
        let offscreen = FakeOffscreen()
        offscreen.outcomes = [good: .rendered(image), broken: .failed]

        let pictures = await offscreen.collect([good, broken, broken, good])
        XCTAssertEqual(offscreen.calls.map(\.source), [good, broken], "each distinct diagram once")
        XCTAssertTrue(pictures[good] === image)
        XCTAssertNil(pictures[broken], "the generator gets no picture: it prints the source")

        let again = await offscreen.collect([broken, good])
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
        let pictures = await offscreen.collect([broken])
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
        let pictures = await offscreen.collect([diagram])
        XCTAssertTrue(offscreen.calls.isEmpty)
        XCTAssertTrue(pictures[diagram] === shot)
    }

    func testATimeoutIsTriedAgainNextTime() async {
        let slow = unique("graph TD\n  A-->B")
        let offscreen = FakeOffscreen()
        offscreen.outcomes = [slow: .timedOut]
        let first = await offscreen.collect([slow])
        XCTAssertNil(first[slow])
        XCTAssertEqual(printPicture(slow), .unknown, "a timeout is not the diagram's fault")
        _ = await offscreen.collect([slow])
        XCTAssertEqual(offscreen.calls.count, 2)
    }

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
}
