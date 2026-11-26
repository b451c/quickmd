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

    // MARK: The window when the diagrams are ready

    /// Which command a preparation is for.
    enum Command: Equatable {
        /// The print panel goes on the window: it must still be there.
        case print
        /// The PDF goes to the file the reader chose: written even if the
        /// window closed meanwhile.
        case export
    }

    /// The window the command came from, as it is NOW (read through the
    /// window's live state, `ExportWindowContext`).
    struct WindowState: Equatable {
        /// The window closed while the diagrams rendered.
        var isClosed = false
        /// It is in Source Edit (Print and Export are off there: constraint 16).
        var isEditing = false
        /// The text it shows now — the saved text, == disk; nil when unknown.
        var currentText: String?
        /// An app-modal panel is up (folder access, a link confirmation, an
        /// alert) or a sheet is on the window: a print panel begun now would
        /// sit behind it.
        var isBlocked = false
    }

    /// What to do once a preparation has ended.
    enum Next: Equatable {
        /// Show the print panel, or write the PDF, with what was prepared.
        case present
        /// The window's text changed meanwhile (a reload, a Source Edit save):
        /// prepare once more with it.
        case prepareAgain(String)
        /// Look again shortly: something modal is in the way of the panel.
        case wait
        /// Nothing: the print's window closed, or the window is editing.
        case drop
    }

    /// The first preparation and ONE more for a text that changed meanwhile;
    /// after that what was prepared last is presented.
    static let maximumPreparations = 2

    /// The decision when a preparation ends (`preparations` done so far).
    static func next(_ command: Command, prepared text: String, preparations: Int,
                     window: WindowState) -> Next {
        if window.isClosed { return command == .print ? .drop : .present }
        if window.isEditing { return .drop }
        if let current = window.currentText, !SourceEditSession.isSameText(current, text),
           preparations < maximumPreparations {
            return .prepareAgain(current)
        }
        if command == .print, window.isBlocked { return .wait }
        return .present
    }

    /// Export as PDF after its save panel (which can stay up for minutes):
    /// the text to prepare — the window's text NOW — or nil when it is in
    /// Source Edit (no PDF). A window that closed meanwhile exports the text
    /// it had at the command.
    static func startingText(captured: String, window: WindowState) -> String? {
        if window.isClosed { return captured }
        if window.isEditing { return nil }
        return window.currentText ?? captured
    }

    /// Prepares `text` and asks `next` about the window until the result can
    /// be delivered: the document, or nil (dropped). `pause` is the short
    /// wait while something modal is in the way. Both commands run this.
    @MainActor
    static func prepare(for command: Command, text: String,
                        window: @MainActor () -> WindowState,
                        prepare: @MainActor (String) async -> PrintableDocument,
                        pause: @MainActor () async -> Void) async -> PrintableDocument? {
        var text = text
        var document = await prepare(text)
        var preparations = 1
        while true {
            switch next(command, prepared: text, preparations: preparations, window: window()) {
            case .present:
                return document
            case .drop:
                return nil
            case .prepareAgain(let current):
                text = current
                document = await prepare(current)
                preparations += 1
            case .wait:
                await pause()
            }
        }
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
/// second Print (or Export) of the same window in that time is refused with
/// a beep — it would put a second panel on the window, or a second save
/// panel and a second render, when both finish. Other windows print and
/// export freely. Keyed by window identity; nil = no key window.
struct PrintsInPreparation {
    private var windows: Set<ObjectIdentifier?> = []

    /// Starts a preparation for `window`; false while one already runs.
    mutating func begin(_ window: ObjectIdentifier?) -> Bool {
        windows.insert(window).inserted
    }

    mutating func end(_ window: ObjectIdentifier?) {
        windows.remove(window)
    }
}
