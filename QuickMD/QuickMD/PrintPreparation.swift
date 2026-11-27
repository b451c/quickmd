import AppKit

// MARK: - Print / PDF preparation
//
// File ▸ Print and File ▸ Export as PDF draw the same pages: both hand the
// page generator (`PDFExportManager.generateMultiPagePDF`, MarkdownExport.swift)
// a `PrintableDocument`, and the only way to get one is `PrintPreparation.prepare`.
// Until 1.17 Print called a generator overload that parsed the text itself and
// passed no diagram pictures, so every Mermaid diagram printed as its source
// while Export drew it. MarkdownExport.swift and MermaidPDFRenderer.swift are
// not in the test target (by design), so the decisions live here, compiled
// into both targets, and the diagram renderer is handed in.

/// What the page generator receives: the document parsed for print, a
/// picture for every Mermaid diagram that rendered, and the options both were
/// made with — the generator draws with the very theme the blocks were parsed
/// in.
struct PrintableDocument {
    /// The parse in `options.theme` at 1.0 zoom: the light export theme with
    /// the Settings fonts for Print and the default export
    /// (`MarkdownBlockParser(colorScheme: .light)`'s); the window's theme
    /// when the export asked for it. Never the window's zoom (constraints
    /// "Default zoom").
    let blocks: [MarkdownBlock]
    /// Rendered diagrams by their source, as `MermaidPDFRenderer.renderAll`
    /// returns them (in `options.isDark`'s Mermaid theme). A source without
    /// an entry failed or ran out of time.
    let diagramImages: [String: NSImage]
    /// Distinct diagrams that print as their source only because there was
    /// not time to draw them (`DiagramPictures.Collected.outOfTime`): the
    /// window says so (`DiagramPictures.outOfTimeMessage`).
    let diagramsOutOfTime: Int
    /// The look of the pages (`ExportOptions`).
    let options: ExportOptions

    /// Only `PrintPreparation.prepare` builds one, so no caller can reach the
    /// generator with diagrams that were never asked for.
    fileprivate init(blocks: [MarkdownBlock], diagramImages: [String: NSImage], diagramsOutOfTime: Int,
                     options: ExportOptions) {
        self.blocks = blocks
        self.diagramImages = diagramImages
        self.diagramsOutOfTime = diagramsOutOfTime
        self.options = options
    }

    /// The same blocks and pictures, drawn in `options` — whose theme
    /// prepares alike (`ExportOptions.preparesLike`): Export as PDF writes the
    /// look chosen at Save, never the one of the early preparation.
    fileprivate func drawn(in options: ExportOptions) -> PrintableDocument {
        PrintableDocument(blocks: blocks, diagramImages: diagramImages, diagramsOutOfTime: diagramsOutOfTime,
                          options: options)
    }

    /// The picture `block` prints as; nil when it prints its source instead —
    /// it is not a diagram, or its render failed or timed out (the styled code
    /// block, as before; the rest of the document prints either way).
    func diagramImage(for block: MarkdownBlock) -> NSImage? {
        guard case .mermaidDiagram(let source) = block.content else { return nil }
        return diagramImages[source]
    }
}

enum PrintPreparation {

    /// The diagram sources that need a picture: every `.mermaidDiagram`
    /// block, in document order, repeated sources included —
    /// `DiagramPictures.collect` looks at each distinct source once.
    /// Blocks inside a closed `<details>` count: print shows every section open.
    static func diagramSources(in blocks: [MarkdownBlock]) -> [String] {
        blocks.compactMap { block in
            if case .mermaidDiagram(let source) = block.content { return source }
            return nil
        }
    }

    /// The parse as paper shows it: the footnote list without its back links
    /// (v1.17 T2d) — a ↩ on a page goes nowhere, so the notes print as
    /// they did before the links. A reference prints as before: the same
    /// superscript in the theme's link colour (the parse's theme is the
    /// options'), as plain text (`FootnoteLinks.onPaper`).
    static func printable(_ blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        blocks.map { block in
            guard block.isFootnoteList, case .text(let list) = block.content else { return block }
            return block.replacingContent(.text(FootnoteLinks.removingBackLinks(list)),
                                          substitutesFormula: block.substitutesFormula)
        }
    }

    /// Parses `documentText` for print and renders its diagrams — the ONE
    /// preparation Print and Export as PDF share. `options`: the look, built
    /// once per command (Print: `preparePrint`'s `ExportOptions.forPrint()`;
    /// Export as PDF: `ExportOptions.forExport`); the parse takes its theme
    /// at 1.0 zoom and runs off the main thread (`printBlocks`).
    /// `renderDiagrams` is `MermaidPDFRenderer.renderAll` in the app, asked
    /// for `options.isDark`'s Mermaid theme: asynchronous (one offscreen
    /// page for the job), so the main thread stays free while it runs. A
    /// document without diagrams never asks it.
    @MainActor
    static func prepare(documentText: String, options: ExportOptions = .standard(),
                        renderDiagrams: @MainActor ([String]) async -> DiagramPictures.Collected) async
        -> PrintableDocument {
        let blocks = await printBlocks(of: documentText, theme: options.theme)
        let sources = diagramSources(in: blocks)
        let collected = sources.isEmpty ? DiagramPictures.Collected() : await renderDiagrams(sources)
        return PrintableDocument(blocks: blocks, diagramImages: collected.pictures,
                                 diagramsOutOfTime: collected.outOfTime, options: options)
    }

    /// The parse in `theme` at actual size, OFF the main thread (R1 of the
    /// T3f review): a 1.1 MB document takes about 1 s, and the GitHub build's
    /// save panel runs in our process — up while Export prepares, it froze
    /// while the reader typed a name. The same parser runs off main for the
    /// window (`MarkdownView`'s detached parse). Not the window's own blocks:
    /// they carry its zoom; print's are at actual size, in the light export
    /// theme for Print and the default export (`ExportOptions.standard`,
    /// `testThePrintParseIsLightAtActualSize`), the window's theme for an
    /// export that asked for it.
    static func printBlocks(of text: String, theme: MarkdownTheme) async -> [MarkdownBlock] {
        await Task.detached(priority: .userInitiated) {
            #if DEBUG
            printParseThreadsForTesting.record()
            #endif
            return printable(MarkdownBlockParser(theme: theme, fontScale: 1).parse(text))
        }.value
    }

    #if DEBUG
    /// Unit tests only: for each print parse, whether it ran on the main
    /// thread.
    static let printParseThreadsForTesting = ThreadLog()

    final class ThreadLog: @unchecked Sendable {
        private let lock = NSLock()
        private var onMain: [Bool] = []

        func record() {
            lock.lock()
            onMain.append(Thread.isMainThread)
            lock.unlock()
        }

        /// What was recorded since the last call.
        func take() -> [Bool] {
            lock.lock()
            defer {
                onMain = []
                lock.unlock()
            }
            return onMain
        }
    }
    #endif

    // MARK: Print: the window when the pages are ready

    /// The window a Print came from, as it is NOW (read through the window's
    /// live state, `ExportWindowContext`, and AppKit: `ExportTarget.state`),
    /// and what the reader is doing.
    struct WindowState: Equatable {
        /// The window closed while its pages were prepared.
        var isClosed = false
        /// It is in Source Edit (Print is off there: constraint 16).
        var isEditing = false
        /// The text it shows now — the saved text, == disk; nil when unknown.
        var currentText: String?
        /// It is the key window: QuickMD is active and the window takes the
        /// keyboard (a minimised window is never key).
        var isKey = true
        /// It is on screen (`NSWindow.isVisible`).
        var isVisible = true
        /// It is its tab group's selected tab (no group: true). Accessibility
        /// can make a hidden tab's window key; nobody sees a panel there.
        var isSelectedTab = true
        /// A sheet is on it.
        var hasSheet = false
        /// An app-modal panel is up, or a menu or drag is being tracked.
        var isAppBusy = false
        /// Seconds since the last key press delivered to THIS window
        /// (`KeyPressRecorder`): keys typed in other apps or windows never
        /// count; synthetic ones do.
        var secondsSinceKeyPress: TimeInterval = .infinity

        /// The print panel may appear: the reader sees this window and it is
        /// theirs to type into, with nothing in front of it. A panel begun
        /// otherwise would take the keyboard from what they are doing (the
        /// next Return would print) or sit where nobody sees it.
        var isReadersWindow: Bool {
            isKey && isVisible && isSelectedTab && !hasSheet && !isAppBusy
        }
    }

    /// What to do once the pages are prepared.
    enum Next: Equatable {
        /// Show the print panel with what was prepared.
        case present
        /// The window's text changed meanwhile (a reload, a Source Edit save):
        /// prepare again with it.
        case prepareAgain(String)
        /// Wait until the window is the reader's again — or closes.
        case wait
        /// The reader is typing: look again after this many seconds.
        case pauseForTyping(TimeInterval)
        /// Nothing: the window closed or is editing, or the pages have
        /// waited too long for it.
        case drop
    }

    /// A text that keeps changing is prepared at most this often (diagram
    /// pictures are cached by then, so a preparation is cheap); then what was
    /// prepared last is presented.
    static let maximumPreparations = 3

    /// The panel never appears sooner than this after a key press the
    /// reader made while the job ran (`next`): typing in the window (its find
    /// field, say) when the pages are ready must not end on a Return that
    /// prints.
    static let typingQuiet: TimeInterval = 0.75

    /// A key press this soon after the command or the window's return is the
    /// one that caused it (⌘P, ⌘Tab, ⌘`), not typing: the two clocks (the
    /// event's, the job's) and the hop to the job's task differ by a little.
    static let typingTolerance: TimeInterval = 0.15

    /// The typing pauses of a job end after this in total, and the panel
    /// appears: a held key, a tool posting keys or a system that keeps
    /// answering 0 must not hold it until the job is dropped.
    static let maximumTypingPause: TimeInterval = 10

    /// Pages that waited longer than this for their window are dropped (and
    /// the window's slot freed): a print panel popping up an hour later is
    /// worse than pressing ⌘P again — instant then, from the cache.
    static let maximumWaitForWindow: TimeInterval = 5 * 60

    /// The job's own times (`preparePrint`'s clock), in seconds.
    struct JobTimes: Equatable {
        /// Since the pages to present were ready (the last preparation ended).
        var sinceReady: TimeInterval = 0
        /// Since the later of the command and the window's last return (the
        /// wake that ended a wait for it). A key press before that is not
        /// the reader typing.
        var sinceStartOrReturn: TimeInterval = .infinity
        /// The typing pauses so far, in total.
        var typingPaused: TimeInterval = 0
    }

    /// The decision when a preparation ends (`preparations` done so far) or
    /// the loop wakes (the window changed, a typing pause ended).
    static func next(prepared text: String, preparations: Int, times: JobTimes,
                     window: WindowState) -> Next {
        if window.isClosed || window.isEditing { return .drop }
        if times.sinceReady > maximumWaitForWindow { return .drop }
        if let current = window.currentText, !SourceEditSession.isSameText(current, text),
           preparations < maximumPreparations {
            return .prepareAgain(current)
        }
        if !window.isReadersWindow { return .wait }
        // Typing: a key press made after the command / the window's return
        // (beyond the tolerance), less than `typingQuiet` ago — and only
        // until the pauses reach their cap.
        let keyAge = max(window.secondsSinceKeyPress, 0)
        let typedSince = keyAge < times.sinceStartOrReturn - typingTolerance
        let pauseLeft = maximumTypingPause - times.typingPaused
        if typedSince, keyAge < typingQuiet, pauseLeft > 0 {
            return .pauseForTyping(min(max(typingQuiet - keyAge, 0.05), pauseLeft))
        }
        return .present
    }

    /// Export as PDF after its save panel (which can stay up for minutes):
    /// the text to export — the window's text when the panel closed (the
    /// saved text, == disk, also while editing). A window that closed
    /// meanwhile exports the text it had at the command. Nothing after this
    /// cancels the export: the reader chose a file and gets it.
    static func startingText(captured: String, window: WindowState) -> String {
        if window.isClosed { return captured }
        return window.currentText ?? captured
    }

    /// Export as PDF prepares its document from the moment its save panel
    /// OPENS, with the text and the options at the command (T3f): the
    /// diagrams render while the reader picks a place. After the panel, the
    /// document to write — always drawn in the options at Save.
    enum ExportPreparation: Equatable {
        /// The one started with the panel: the same text, a theme that
        /// prepares alike (`ExportOptions.preparesLike`).
        case early
        /// Again with this text and the options at Save: the text changed (a
        /// reload or a Source Edit save while the panel was up) or the theme
        /// did (the panel's box, the window's theme); diagrams that did not
        /// change are cached by then.
        case again(String)
    }

    static func exportPreparation(captured: String, capturedOptions: ExportOptions,
                                  starting: String, options: ExportOptions) -> ExportPreparation {
        SourceEditSession.isSameText(captured, starting) && options.preparesLike(capturedOptions)
            ? .early : .again(starting)
    }

    /// Print: prepares `text` and asks `next` about the window until the
    /// panel can be shown — the document — or nil (dropped). `waitForWindow`
    /// waits for the window to change (it becomes key, a sheet ends, it
    /// closes), `pause` for a number of seconds (the reader typing); both
    /// return at once when the task is cancelled (the window closed). `now`:
    /// seconds on a clock that only moves forward (`monotonicSeconds`), read
    /// only when the loop wakes, never through a timer. `toast` ("Preparing
    /// diagrams…") is up while diagrams render — not while the panel waits,
    /// and never after the result. Print's look is decided HERE, once per
    /// print: `prepare` gets `ExportOptions.forPrint()` (the standard look,
    /// whatever the window shows) with every text it prepares.
    @MainActor
    static func preparePrint(text: String,
                             window: @MainActor () -> WindowState,
                             toast: WaitingToast? = nil,
                             now: @MainActor () -> TimeInterval,
                             prepare: @MainActor (String, ExportOptions) async -> PrintableDocument,
                             waitForWindow: @MainActor () async -> Void,
                             pause: @MainActor (TimeInterval) async -> Void) async -> PrintableDocument? {
        defer { toast?.end() }
        let options = ExportOptions.forPrint()
        let started = now()
        var text = text
        toast?.begin()
        var document = await prepare(text, options)
        var ready = now()
        var startOrReturn = started
        var typingPaused: TimeInterval = 0
        var preparations = 1
        while !Task.isCancelled {
            let times = JobTimes(sinceReady: now() - ready, sinceStartOrReturn: now() - startOrReturn,
                                 typingPaused: typingPaused)
            switch next(prepared: text, preparations: preparations, times: times, window: window()) {
            case .present:
                return document
            case .drop:
                return nil
            case .prepareAgain(let current):
                text = current
                toast?.begin()
                document = await prepare(current, options)
                ready = now()
                preparations += 1
            case .wait:
                toast?.end()
                await waitForWindow()
                // The window may be the reader's again: the key press that
                // brought it back (⌘Tab, ⌘`) came before this.
                startOrReturn = now()
            case .pauseForTyping(let seconds):
                toast?.end()
                await pause(seconds)
                typingPaused += seconds
            }
        }
        return nil
    }

    private static let clockOrigin = ContinuousClock.now

    /// Seconds on a clock that keeps counting while the Mac sleeps and that
    /// no change of the system time moves (`ContinuousClock`).
    static func monotonicSeconds() -> TimeInterval {
        let elapsed = clockOrigin.duration(to: .now)
        return Double(elapsed.components.seconds) + Double(elapsed.components.attoseconds) / 1e18
    }

    /// The document window a command belongs to: the focused scene's own
    /// window, else the main or key window if it is a document window —
    /// never a panel that happens to be key.
    static func documentWindow<Window: AnyObject>(focused: Window?, main: Window?, key: Window?,
                                                  documentWindows: [Window]) -> Window? {
        if let focused { return focused }
        return [main, key].compactMap { $0 }.first { candidate in
            documentWindows.contains { $0 === candidate }
        }
    }
}

/// Export as PDF's preparation from the moment its save panel OPENS (T3f),
/// and what the panel's end makes of it: Cancel stops it (no render starts
/// after, the one in flight ends and the page closes), Save takes its pages
/// — drawn in the options at Save, prepared again when the text or the
/// theme changed meanwhile (`exportPreparation`): a box clicked in the panel
/// never writes the early look. Both ends are ONE call, `pages(afterPanelSaving:options:)`, so the
/// app cannot take the pages without also stopping them on Cancel (R2 of
/// the review: without the cancel, Cancel rendered on for up to 20 s and no
/// test saw it).
@MainActor
final class EarlyExportPreparation {
    private let captured: String
    private let capturedOptions: ExportOptions
    private let prepare: @MainActor (String, ExportOptions) async -> PrintableDocument
    private let early: Task<PrintableDocument, Never>

    /// Starts preparing `text` in `options` (both at the command) at once.
    init(text: String, options: ExportOptions,
         prepare: @escaping @MainActor (String, ExportOptions) async -> PrintableDocument) {
        captured = text
        capturedOptions = options
        self.prepare = prepare
        early = Task { @MainActor in await prepare(text, options) }
    }

    /// The panel closed: `text` is what Save writes (the window's text then,
    /// `PrintPreparation.startingText`), nil for Cancel — whose work is
    /// cancelled, and nil comes back; `options`: the export the panel's
    /// choices ask for at Save.
    func pages(afterPanelSaving text: String?, options: ExportOptions) async -> PrintableDocument? {
        guard let text else {
            early.cancel()
            return nil
        }
        switch PrintPreparation.exportPreparation(captured: captured, capturedOptions: capturedOptions,
                                                  starting: text, options: options) {
        case .early:
            return await early.value.drawn(in: options)
        case .again(let current):
            // What the early one drew is cached; what it still draws is not
            // needed.
            early.cancel()
            return await prepare(current, options)
        }
    }

    #if DEBUG
    /// Unit tests only: the early preparation's own end.
    func earlyPagesForTesting() async -> PrintableDocument { await early.value }
    #endif
}

/// Where print's diagram pictures come from (`MermaidPDFRenderer.renderAll`
/// runs this with its offscreen web view as `render`), in one Mermaid theme
/// (`isDark`: a dark export's; light for Print and the default export — the
/// pictures, the failure marks and the outcomes are kept per theme): per
/// distinct source, once —
/// 1. a diagram whose last render FAILED (inline or offscreen, the template's
///    explicit signal) prints its source and is not rendered again;
/// 2. a picture print may use (`MermaidSnapshotStore.printPicture`: only ever
///    from a render that reported success) is used as is;
/// 3. otherwise it renders offscreen within its own limit and the
///    document's budget; the outcome is recorded — a success as a print
///    picture, a failure as a mark. A timeout records nothing: a busy
///    machine may manage it later.
/// The budget bounds the time WITHOUT an answer (the 1.17 window run, W1):
/// a render that answers — drawn or failed — takes nothing of it, however
/// long the document, so every diagram the screen can draw prints; renders
/// that time out use it up, then the rest prints as source (and is told).
/// Whatever the answers, the whole job ends after `jobLimit` (60 s): no
/// render starts later, the rest prints as source and is told.
/// Only `.rendered` pictures are returned, so a failure can never reach the
/// page generator, whichever path produced it. What printed as source only
/// for lack of time is counted, so the reader is told (`outOfTime`).
enum DiagramPictures {

    /// What `collect` found.
    struct Collected {
        /// Pictures of the distinct sources that rendered, by source.
        var pictures: [String: NSImage] = [:]
        /// Distinct diagrams without a picture only for lack of time: the
        /// budget (time without an answer) or the job's limit ran out before
        /// their render, or it timed out. A diagram that FAILED is not
        /// counted (it prints its source, as always).
        var outOfTime = 0
    }

    /// One offscreen render (`OffscreenDiagramSession.render`).
    enum Outcome: Equatable {
        case rendered(NSImage)
        /// The template reported a failed render (Mermaid's error text).
        case failed
        /// No answer in time, or no picture from WebKit: not the diagram's fault.
        case timedOut
    }

    /// What the window says after a Print or an Export in which `count`
    /// diagrams printed as their source only for lack of time; nil for none.
    /// Accepted for 1.17 (2026-11-27; the owner may still change the words).
    static func outOfTimeMessage(count: Int, exported: Bool) -> String? {
        guard count > 0 else { return nil }
        let diagrams = count == 1 ? "1 diagram" : "\(count) diagrams"
        return "\(diagrams) \(exported ? "exported" : "printed") as code: drawing \(count == 1 ? "it" : "them") took too long"
    }

    /// How long that message stays: longer than a "Copied" toast, it is a
    /// sentence to read.
    static let outOfTimeMessageDuration: TimeInterval = 4

    /// Longest offscreen render of one diagram (the 420-edge flowchart of
    /// the window run: 0.6 s offscreen, 1.4 s on screen).
    static let perDiagramTimeout: TimeInterval = 8
    /// A render is not started with less than this left of the budget.
    static let minimumTimeLeft: TimeInterval = 1
    /// The whole job's limit, answers or not: a document of 100 slow but
    /// answering diagrams must not hold Print for minutes with nothing but
    /// "Preparing diagrams…" (the rest prints as code, and is told).
    static let jobLimit: TimeInterval = 60

    @MainActor
    static func collect(sources: [String], isDark: Bool = false, budget: TimeInterval,
                        jobLimit: TimeInterval = jobLimit, now: () -> Date,
                        render: @MainActor (_ source: String, _ timeout: TimeInterval) async -> Outcome) async
        -> Collected {
        var collected = Collected()
        var seen: Set<String> = []
        guard !sources.isEmpty else { return collected }
        let jobEnd = now().addingTimeInterval(jobLimit)
        // Time spent on renders that gave no answer (`.timedOut`).
        var withoutAnswer: TimeInterval = 0
        for source in sources where seen.insert(source).inserted {
            switch MermaidSnapshotStore.printPicture(diagram: source, isDark: isDark) {
            case .picture(let image):
                collected.pictures[source] = image
                continue
            case .failed:
                continue
            case .unknown:
                break
            }
            // The job ended (Print's window closed, Export's panel
            // cancelled): no more renders, nothing to tell.
            if Task.isCancelled { break }
            let remaining = min(budget - withoutAnswer, jobEnd.timeIntervalSince(now()))
            guard remaining > minimumTimeLeft else {
                collected.outOfTime += 1
                continue
            }
            let started = now()
            switch await render(source, min(perDiagramTimeout, remaining)) {
            case .rendered(let image):
                collected.pictures[source] = image
                MermaidSnapshotStore.setPrintPicture(image, diagram: source, isDark: isDark)
                MermaidSnapshotStore.recordOutcome(rendered: true, diagram: source, isDark: isDark)
            case .failed:
                MermaidSnapshotStore.recordOutcome(rendered: false, diagram: source, isDark: isDark)
            case .timedOut:
                withoutAnswer += now().timeIntervalSince(started)
                if !Task.isCancelled { collected.outOfTime += 1 }
            }
        }
        return collected
    }
}

/// The windows whose print (`PrintManager`) or export (`PDFExportManager`,
/// its own instance) is in progress: between the command and the print panel
/// or the written PDF the diagrams render while the app stays usable, and a
/// second Print (or Export) of the same window in that time starts nothing —
/// it would put a second panel on the window, or a second save panel and a
/// second render, when both finish. Instead it shows what the first waits
/// for (`secondRequest`). Other windows print and export freely. Keyed by
/// window identity; nil = no document window.
struct PrintsInPreparation {
    private var windows: Set<ObjectIdentifier?> = []

    /// Starts a preparation for `window`; false while one already runs.
    mutating func begin(_ window: ObjectIdentifier?) -> Bool {
        windows.insert(window).inserted
    }

    mutating func end(_ window: ObjectIdentifier?) {
        windows.remove(window)
    }

    /// What a second Print / Export of a window does while its first runs:
    /// it shows what the first is waiting for — Export's save panel (brought
    /// forward), or "Preparing diagrams…" — and beeps only when neither is
    /// up (the moment the PDF is generated, the print panel itself or a sheet
    /// the print panel waits for).
    enum SecondRequest: Equatable {
        case showSavePanel
        case showWaitingToast
        case beep
    }

    static func secondRequest(savePanelIsUp: Bool, waitingForDiagrams: Bool) -> SecondRequest {
        if savePanelIsUp { return .showSavePanel }
        return waitingForDiagrams ? .showWaitingToast : .beep
    }
}

/// "Preparing diagrams…" in the window's own toast while its Print or Export
/// waits for diagrams (up to 20 s when they cannot come from the cache: a
/// dark theme, a zoomed window, diagrams never scrolled into view). Shown
/// only once the wait has lasted `delay`, so the fast path (cached pictures,
/// no diagrams) shows nothing; removed when the wait ends (the panel
/// appears, the PDF is written, nothing is delivered) — and with the window,
/// which owns the toast. A second Print / Export of the window meanwhile
/// shows it at once instead of a beep (`showNow`). It has its own state in
/// the window (`MarkdownView.waitingToastJobs`, one entry per job): a
/// transient toast shown meanwhile covers it for its 1.5 s and does not end
/// it, and Print and Export never clear each other's.
@MainActor
final class WaitingToast {
    /// Read by the window's toast (a View helper: nonisolated on older SDKs).
    nonisolated static let text = "Preparing diagrams\u{2026}"
    nonisolated static let delay: TimeInterval = 0.4

    private let setShown: (Bool) -> Void
    private let schedule: (TimeInterval, @escaping () -> Void) -> Void
    private(set) var isWaiting = false
    /// Which wait a scheduled show belongs to: one that ended and began
    /// again must not be shown early by the first one's timer.
    private var generation = 0

    init(setShown: @escaping (Bool) -> Void,
         schedule: @escaping (TimeInterval, @escaping () -> Void) -> Void = { delay, work in
             DispatchQueue.main.asyncAfter(deadline: .now() + delay) { work() }
         }) {
        self.setShown = setShown
        self.schedule = schedule
    }

    /// The wait for diagrams starts (again); nothing while it already runs.
    func begin() {
        guard !isWaiting else { return }
        isWaiting = true
        generation += 1
        let mine = generation
        schedule(Self.delay) { [weak self] in
            guard let self, self.isWaiting, self.generation == mine else { return }
            self.setShown(true)
        }
    }

    /// A second Print / Export of the window: the toast now. False when the
    /// window is not waiting for diagrams (the caller beeps).
    @discardableResult
    func showNow() -> Bool {
        guard isWaiting else { return false }
        setShown(true)
        return true
    }

    func end() {
        guard isWaiting else { return }
        isWaiting = false
        setShown(false)
    }
}

// MARK: - The window's side of Print and Export

/// The focused document's file URL for print / PDF export, so relative image
/// paths resolve against the document's folder (before #32 no document URL
/// reached the export path and every relative image printed as a placeholder).
/// Wrapped because the value is optional (untitled buffers) and the optional
/// `focusedSceneValue(_:_:)` overload is macOS 14+ — see `FocusedExportNameKey` (MarkdownExport.swift).
struct ExportDocumentLocation {
    let url: URL?
}

/// The focused document window as Print and Export as PDF need it AFTER the
/// command: their diagrams render for up to 20 s, and by then the window may
/// show other text (a reload, a Source Edit save) or be editing.
///
/// ONE instance per window: `MarkdownView` keeps it in @State, binds its
/// closures on appear (they read the view's state when CALLED) and unbinds
/// them on disappear, so nothing reads or writes a closed window's view. It
/// is published by identity (`==` is `===`): a body pass that changes
/// nothing about printing hands the menu commands the same value, like the
/// `Equatable` `SourceEditMenuState` beside it, so it invalidates no
/// command. (Closures re-created per pass were a new value every pass.)
final class ExportWindowContext: Equatable {
    /// The document window (`WindowConfigurator`); nil before it reported.
    var window: () -> NSWindow? = { nil }
    /// The text the window shows now — the saved text, == disk; nil unbound.
    var currentText: () -> String? = { nil }
    /// The window is in Source Edit now (what the menu's enabled state comes
    /// from: `SourceEditMenuState.isEditing`).
    var isEditing: () -> Bool = { false }
    /// Shows (true) or removes (false) "Preparing diagrams…" for one job
    /// (`WaitingToast.id`): a Print and an Export of the window never clear
    /// each other's.
    var setWaiting: (UUID, Bool) -> Void = { _, _ in }
    /// The theme the window shows now, its colours and fonts as the window
    /// resolved them — what Export as PDF draws when the reader asks for the
    /// document's theme (`ExportOptions.forExport`); nil unbound.
    var theme: () -> MarkdownTheme? = { nil }
    /// Shows a message in the window's toast for that many seconds
    /// (`DiagramPictures.outOfTimeMessage`).
    var showMessage: (String, TimeInterval) -> Void = { _, _ in }

    /// The window's view is gone: every closure answers "nothing".
    func unbind() {
        window = { nil }
        currentText = { nil }
        isEditing = { false }
        setWaiting = { _, _ in }
        theme = { nil }
        showMessage = { _, _ in }
    }

    static func == (lhs: ExportWindowContext, rhs: ExportWindowContext) -> Bool { lhs === rhs }
}

/// Print's wait for its window (`PrintPreparation.preparePrint`'s
/// `waitForWindow`): returns when the window becomes key, is shown again
/// (its tab selected, uncovered, restored from the Dock), a sheet on it ends
/// or it closes; when the run loop is back in its default mode after a menu,
/// a drag or an app-modal panel; or when the job's task is cancelled — never
/// on a timer, so a job waiting for its window costs nothing. Everything is
/// registered on the main actor in the same turn in which `next` looked at
/// the window: no change between the two can be missed.
@MainActor
final class WindowWake: NSObject {
    private var continuation: CheckedContinuation<Void, Never>?
    private var woken = false

    /// The window's events that may make it the reader's again.
    static let windowEvents: [NSNotification.Name] = [
        NSWindow.didBecomeKeyNotification, NSWindow.didChangeOcclusionStateNotification,
        NSWindow.didDeminiaturizeNotification, NSWindow.didEndSheetNotification,
        NSWindow.willCloseNotification,
    ]

    /// `window`: the print's document window; nil = none (the app-modal
    /// print panel waits only for a modal panel or a menu). `mode`: the run
    /// loop's mode now (a parameter for the tests).
    static func wait(for window: NSWindow?, mode: RunLoop.Mode? = RunLoop.main.currentMode) async {
        guard !Task.isCancelled else { return }
        let wake = WindowWake(window, mode: mode)
        await wake.wait()
    }

    private init(_ window: NSWindow?, mode: RunLoop.Mode?) {
        super.init()
        // No document window (the app-modal print panel): any window that
        // becomes key means the modal panel in the way is gone.
        for name in window == nil ? [NSWindow.didBecomeKeyNotification] : Self.windowEvents {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)),
                                                   name: name, object: window)
        }
        // Inside a menu, a drag or an app-modal panel the run loop runs in
        // another mode; this block runs once it is back in the default one.
        // Only then — in the default mode it would run at once, every turn.
        if let mode, mode != .default {
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                Task { @MainActor in self?.wake() }
            }
            CFRunLoopWakeUp(CFRunLoopGetMain())
        }
    }

    private func wait() async {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if woken {
                    continuation.resume()
                } else {
                    self.continuation = continuation
                }
            }
        } onCancel: {
            Task { @MainActor in self.wake() }
        }
        NotificationCenter.default.removeObserver(self)
    }

    @objc private func windowChanged(_ notification: Notification) {
        wake()
    }

    private func wake() {
        woken = true
        continuation?.resume()
        continuation = nil
    }
}

/// Notes that a window closed while its print or export was in progress.
/// Selector-based: the observation ends with the object, and nothing crosses
/// an actor (`willClose` posts on main).
final class WindowCloseWatch: NSObject {
    private(set) var didClose = false
    /// Runs once, when the window closes (Print: cancels the job).
    var onClose: (() -> Void)?

    init(_ window: NSWindow?) {
        super.init()
        guard let window else { return }
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: window)
    }

    @objc private func windowWillClose(_ notification: Notification) {
        didClose = true
        let action = onClose
        onClose = nil
        action?()
    }
}

/// A window's print slot (`PrintsInPreparation`) from ⌘P until its print
/// operation is over, released ONCE by whichever comes first:
/// - the operation's end — AppKit's `didRun` callback, printed or cancelled
///   (this object is the `runModal` delegate);
/// - the end of the sheet on the window after the panel was presented (a
///   second way out, should `didRun` never come);
/// - a drop (closed, editing, too old, nothing to print) or the window
///   closing (`end()`).
/// Kept alive by `pending` from presentation until `didRun`, so AppKit never
/// calls a freed delegate.
@MainActor
final class PrintSlot: NSObject {
    private static var pending: Set<PrintSlot> = []
    private var release: (() -> Void)?

    init(release: @escaping () -> Void) {
        self.release = release
        super.init()
    }

    /// Still held.
    var isHeld: Bool { release != nil }

    /// Frees the slot (again: nothing).
    func end() {
        NotificationCenter.default.removeObserver(self)
        let release = self.release
        self.release = nil
        release?()
    }

    /// The print panel was begun as a sheet on `window`.
    func presented(on window: NSWindow) {
        guard isHeld else { return }
        Self.pending.insert(self)
        NotificationCenter.default.addObserver(self, selector: #selector(sheetEnded(_:)),
                                               name: NSWindow.didEndSheetNotification, object: window)
    }

    @objc func printOperationDidRun(_ printOperation: NSPrintOperation, success: Bool,
                                    contextInfo: UnsafeMutableRawPointer?) {
        end()
        Self.pending.remove(self)
    }

    @objc private func sheetEnded(_ notification: Notification) {
        end()
    }
}

/// The Print / Export jobs of a window showing "Preparing diagrams…"
/// (`MarkdownView.waitingToastJobs`), apart from the window's transient
/// toasts: one entry per job (`WaitingToast`'s id), so a Print and an Export
/// never clear each other's.
struct WaitingToastJobs: Equatable {
    private var jobs: Set<UUID> = []

    var isEmpty: Bool { jobs.isEmpty }

    /// False when nothing changed.
    @discardableResult
    mutating func set(_ id: UUID, shown: Bool) -> Bool {
        shown ? jobs.insert(id).inserted : jobs.remove(id) != nil
    }

    /// What the window's toast shows: a transient toast first (it goes after
    /// its 1.5 s), else "Preparing diagrams…" while any job waits.
    static func text(transient: String?, waiting: WaitingToastJobs) -> String? {
        transient ?? (waiting.isEmpty ? nil : WaitingToast.text)
    }
}

/// When each window last got a key press — Print's "the reader is typing"
/// (`WindowState.secondsSinceKeyPress`). ONE timestamp-only local key-down
/// monitor per process (`install`, from the first document view, before that
/// view's own ⌘G / Esc monitor: monitors run in the order they were added
/// and one that consumes a key hides it from the later ones). It returns
/// every event untouched, consumes nothing, changes no state and decides
/// nothing — so constraint 10's ban (monitors that toggle per-tab state for
/// every tab) does not apply. The system-wide key-down age
/// (`CGEventSource.secondsSinceLastEventType`) was tried first: in the GUI it
/// did not follow keys typed into the window (a sawtooth of its own) and it
/// counts every app's keys.
///
/// Windows are held weakly and forgotten when they close. Main thread only
/// (key events and `willClose` arrive there).
final class KeyPressRecorder: NSObject {
    static let shared = KeyPressRecorder()

    private let now: () -> TimeInterval
    private let times = NSMapTable<NSWindow, NSNumber>.weakToStrongObjects()
    private var monitor: Any?

    /// `now`: seconds on the job's monotonic clock (`monotonicSeconds`).
    init(now: @escaping () -> TimeInterval = PrintPreparation.monotonicSeconds) {
        self.now = now
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(windowWillClose(_:)),
                                               name: NSWindow.willCloseNotification, object: nil)
    }

    /// Adds the monitor once; again: nothing.
    func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            self?.handle(event) ?? event
        }
    }

    /// The monitor's whole work: a time stamp for the event's window, and
    /// the event itself back, untouched.
    func handle(_ event: NSEvent) -> NSEvent {
        if let window = event.window { record(window) }
        return event
    }

    func record(_ window: NSWindow) {
        times.setObject(NSNumber(value: now()), forKey: window)
    }

    /// Seconds since `window` last got a key press; infinity if never (or
    /// no window).
    func secondsSinceKeyPress(in window: NSWindow?) -> TimeInterval {
        guard let window, let time = times.object(forKey: window) else { return .infinity }
        return now() - time.doubleValue
    }

    @objc private func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        times.removeObject(forKey: window)
    }

    #if DEBUG
    /// Unit tests only.
    var monitorForTesting: Any? { monitor }

    func removeMonitorForTesting() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }
    #endif
}
