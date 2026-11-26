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

/// What the page generator receives: the document parsed for print, and a
/// picture for every Mermaid diagram that rendered.
struct PrintableDocument {
    /// The light parse at 1.0 zoom with the Settings fonts
    /// (`MarkdownBlockParser(colorScheme: .light)`): print and PDF never take
    /// the window's theme or zoom (constraints "Document fonts", "Default zoom").
    let blocks: [MarkdownBlock]
    /// Rendered diagrams by their source, as `MermaidPDFRenderer.renderAll`
    /// returns them. A source without an entry failed or ran out of time.
    let diagramImages: [String: NSImage]

    /// Only `PrintPreparation.prepare` builds one, so no caller can reach the
    /// generator with diagrams that were never asked for.
    fileprivate init(blocks: [MarkdownBlock], diagramImages: [String: NSImage]) {
        self.blocks = blocks
        self.diagramImages = diagramImages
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

    /// Parses `documentText` for print and renders its diagrams — the ONE
    /// preparation Print and Export as PDF share. `renderDiagrams` is
    /// `MermaidPDFRenderer.renderAll` in the app: asynchronous (an offscreen
    /// web view per diagram, at most 20 s per document), so the main thread
    /// stays free while it runs. A document without diagrams never asks it.
    @MainActor
    static func prepare(documentText: String,
                        renderDiagrams: @MainActor ([String]) async -> [String: NSImage]) async
        -> PrintableDocument {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse(documentText)
        let sources = diagramSources(in: blocks)
        let images = sources.isEmpty ? [:] : await renderDiagrams(sources)
        return PrintableDocument(blocks: blocks, diagramImages: images)
    }

    // MARK: Print: the window when the pages are ready

    /// The window a Print came from, as it is NOW (read through the window's
    /// live state, `ExportWindowContext`).
    struct WindowState: Equatable {
        /// The window closed while its pages were prepared.
        var isClosed = false
        /// It is in Source Edit (Print is off there: constraint 16).
        var isEditing = false
        /// The text it shows now — the saved text, == disk; nil when unknown.
        var currentText: String?
        /// The print panel may not appear now: the window is not the key
        /// window (the reader is in another window or app, on another tab, or
        /// it is minimised), an app-modal panel is up, a sheet is on it, or a
        /// menu or drag is being tracked.
        /// A panel begun then would take the keyboard from what the reader is
        /// doing (the next Return would print) or sit behind something.
        var isBlocked = false
    }

    /// What to do once the pages are prepared.
    enum Next: Equatable {
        /// Show the print panel with what was prepared.
        case present
        /// The window's text changed meanwhile (a reload, a Source Edit save):
        /// prepare again with it.
        case prepareAgain(String)
        /// Wait until the window is the reader's again (key) — or closes.
        case wait
        /// Nothing: the window closed, or it is editing.
        case drop
    }

    /// A text that keeps changing is prepared at most this often (diagram
    /// pictures are cached by then, so a preparation is cheap); then what was
    /// prepared last is presented.
    static let maximumPreparations = 3

    /// The decision when a preparation ends (`preparations` done so far) or
    /// the window changes while the panel waits.
    static func next(prepared text: String, preparations: Int, window: WindowState) -> Next {
        if window.isClosed || window.isEditing { return .drop }
        if let current = window.currentText, !SourceEditSession.isSameText(current, text),
           preparations < maximumPreparations {
            return .prepareAgain(current)
        }
        if window.isBlocked { return .wait }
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

    /// Print: prepares `text` and asks `next` about the window until the
    /// panel can be shown — the document — or nil (dropped). `pause` waits for
    /// the window to change (it becomes key, a sheet ends, it closes) and
    /// returns at once when the task is cancelled (the window closed).
    /// `toast` ("Preparing diagrams…") is up while diagrams render — not while
    /// the panel waits for the window, and never after the result.
    @MainActor
    static func preparePrint(text: String,
                             window: @MainActor () -> WindowState,
                             toast: WaitingToast? = nil,
                             prepare: @MainActor (String) async -> PrintableDocument,
                             pause: @MainActor () async -> Void) async -> PrintableDocument? {
        defer { toast?.end() }
        var text = text
        toast?.begin()
        var document = await prepare(text)
        var preparations = 1
        while !Task.isCancelled {
            switch next(prepared: text, preparations: preparations, window: window()) {
            case .present:
                return document
            case .drop:
                return nil
            case .prepareAgain(let current):
                text = current
                toast?.begin()
                document = await prepare(current)
                preparations += 1
            case .wait:
                toast?.end()
                await pause()
            }
        }
        return nil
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

/// Where print's diagram pictures come from (`MermaidPDFRenderer.renderAll`
/// runs this with its offscreen web view as `render`): per distinct source,
/// once —
/// 1. a diagram whose last render FAILED (inline or offscreen, the template's
///    explicit signal) prints its source and is not rendered again;
/// 2. a picture print may use (`MermaidSnapshotStore.printPicture`: only ever
///    from a render that reported success) is used as is;
/// 3. otherwise it renders offscreen within the document's budget; the
///    outcome is recorded — a success as a print picture, a failure as a
///    mark. A timeout records nothing: a busy machine may manage it later.
/// Only `.rendered` pictures are returned, so a failure can never reach the
/// page generator, whichever path produced it.
enum DiagramPictures {

    /// One offscreen render (`OffscreenMermaidRender`).
    enum Outcome: Equatable {
        case rendered(NSImage)
        /// The template reported a failed render (Mermaid's error text).
        case failed
        /// No answer in time, or no picture from WebKit: not the diagram's fault.
        case timedOut
    }

    /// Longest offscreen render of one diagram.
    static let perDiagramTimeout: TimeInterval = 8
    /// A render is not started with less than this left of the budget.
    static let minimumTimeLeft: TimeInterval = 1

    @MainActor
    static func collect(sources: [String], budget: TimeInterval, now: () -> Date,
                        render: @MainActor (_ source: String, _ timeout: TimeInterval) async -> Outcome) async
        -> [String: NSImage] {
        var pictures: [String: NSImage] = [:]
        var seen: Set<String> = []
        guard !sources.isEmpty else { return pictures }
        let deadline = now().addingTimeInterval(budget)
        for source in sources where seen.insert(source).inserted {
            switch MermaidSnapshotStore.printPicture(diagram: source) {
            case .picture(let image):
                pictures[source] = image
                continue
            case .failed:
                continue
            case .unknown:
                break
            }
            // The print's window closed: no more renders for it.
            if Task.isCancelled { break }
            let remaining = deadline.timeIntervalSince(now())
            guard remaining > minimumTimeLeft else { continue }
            switch await render(source, min(perDiagramTimeout, remaining)) {
            case .rendered(let image):
                pictures[source] = image
                MermaidSnapshotStore.setPrintPicture(image, diagram: source)
                MermaidSnapshotStore.recordOutcome(rendered: true, diagram: source, isDark: false)
            case .failed:
                MermaidSnapshotStore.recordOutcome(rendered: false, diagram: source, isDark: false)
            case .timedOut:
                break
            }
        }
        return pictures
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

    /// The window's view is gone: every closure answers "nothing".
    func unbind() {
        window = { nil }
        currentText = { nil }
        isEditing = { false }
        setWaiting = { _, _ in }
    }

    static func == (lhs: ExportWindowContext, rhs: ExportWindowContext) -> Bool { lhs === rhs }
}

/// Print's wait for its window (`PrintPreparation.preparePrint`'s `pause`):
/// returns when the window becomes key, a sheet on it ends or it closes; when
/// the run loop is back in its default mode after a menu, a drag or an
/// app-modal panel; or when the job's task is cancelled — never on a timer,
/// so a job waiting for its window costs nothing. Everything is registered
/// on the main actor in the same turn in which `next` looked at the window:
/// no change between the two can be missed.
@MainActor
final class WindowWake: NSObject {
    private var continuation: CheckedContinuation<Void, Never>?
    private var woken = false

    /// `window`: the print's document window; nil = none (the app-modal
    /// print panel waits only for a modal panel or a menu).
    static func wait(for window: NSWindow?) async {
        guard !Task.isCancelled else { return }
        let wake = WindowWake(window)
        await wake.wait()
    }

    private init(_ window: NSWindow?) {
        super.init()
        // No document window (the app-modal print panel): any window that
        // becomes key means the modal panel in the way is gone.
        let names = window == nil ? [NSWindow.didBecomeKeyNotification]
            : [NSWindow.didBecomeKeyNotification, NSWindow.didEndSheetNotification,
               NSWindow.willCloseNotification]
        for name in names {
            NotificationCenter.default.addObserver(self, selector: #selector(windowChanged(_:)),
                                                   name: name, object: window)
        }
        // Inside a menu, a drag or an app-modal panel the run loop runs in
        // another mode; this block runs once it is back in the default one.
        // Only then — in the default mode it would run at once, every turn.
        if let mode = RunLoop.main.currentMode, mode != .default {
            RunLoop.main.perform(inModes: [.default]) { [weak self] in
                Task { @MainActor in self?.wake() }
            }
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
