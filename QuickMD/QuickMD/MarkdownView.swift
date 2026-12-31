import SwiftUI
#if DEBUG
import os

// MARK: - Debug instrumentation (DEBUG builds only — stripped from Release)
//
// Console.app filter: subsystem == "pl.falami.studio.QuickMD"
// Or terminal:
//   log stream --predicate 'subsystem == "pl.falami.studio.QuickMD"' --level debug
private let viewLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "MarkdownView")
private let viewSignpost = OSSignposter(subsystem: "pl.falami.studio.QuickMD", category: "MarkdownView")
#endif

// Search highlighting helpers + TextBlockMeta/ParsedDocument live in
// DocumentSearch.swift; section copy logic lives in SectionExtractor.swift.

// MARK: - Main View

/// Main Markdown document view
/// Renders parsed markdown blocks in a scrollable container with support button
struct MarkdownView: View {
    let document: MarkdownDocument
    let documentURL: URL?
    /// The document ships inside the app (Help ▸ Acknowledgements;
    /// `BundledDocuments`): read, never edited — no Edit pill, Edit Source /
    /// Edit Side by Side / Open in External Editor disabled — and never on a
    /// recent list (`RecentDocumentsStore`); its reading place is never
    /// looked up or stored (the store's own hook asks `BundledDocuments`,
    /// `ReadingPlaces.isRemembered`). A plain value: nothing of
    /// `BundledDocuments` holds this view, so the document is released at its
    /// close like any other.
    /// Asked once per document, never per body: the text answer at init (no
    /// disk), the full one on appear and when the file moves.
    @State private var isBundledDocument: Bool
    @Environment(\.colorScheme) private var colorScheme
    /// The text currently displayed. Starts as the document's content and is
    /// refreshed from disk by FileWatcher whenever the file changes (the
    /// auto-reload half of the edit-in-your-editor roundtrip).
    @State private var currentText: String
    /// Per-document file watcher (created in onAppear, torn down in onDisappear).
    @State private var fileWatcher: DocumentFileWatch?
    /// A TextBundle's text file (#73): the open's pick, replaced only when
    /// the watcher picks again (`DocumentFileWatch`: that file went away or
    /// the package was replaced). Nil for a plain file.
    @State private var textFileName: String?
    /// The watched file disappeared from its path (moved/deleted).
    @State private var fileMissing = false
    /// What the `fileMissing` banner says (gone, or there but unreadable).
    @State private var fileProblem: FileWatcher.Problem = .missing
    @State private var cachedBlocks: [MarkdownBlock] = []
    /// The `<details>` of `cachedBlocks`: the reader's open / closed choices
    /// (by caption key, so a reload or a keystroke side by side does not
    /// close what the reader opened, even with a container added above) and
    /// the rows the list shows (`RowPresentation`, built once per
    /// parse, measurement or toggle — never per body evaluation). Nothing
    /// for a document without containers.
    @State private var containers = DocumentContainers()
    /// Incremented on every successful parse. Text blocks use it to invalidate
    /// their NSAttributedString caches — a font-size-only change leaves the
    /// characters identical, so nothing cheaper detects it reliably.
    @State private var contentVersion: Int = 0
    /// Per-text-block precomputed plain string + inline-math flag. Built once at parse
    /// time so per-render `blockView(_:)` doesn't repeatedly call
    /// `String(attributedString.characters)` and an `NSRegularExpression` on every body
    /// re-evaluation (window resize, focus return, theme switch were thrashing this).
    @State private var textBlockMeta: [String: TextBlockMeta] = [:]
    @State private var isParsing: Bool = false
    @State private var searchText: String = ""
    @State private var isSearchVisible: Bool = false
    @State private var currentMatchIndex: Int = 0
    @State private var matchBlockIds: [String] = []
    @State private var scrollTrigger: Int = 0
    @State private var graphicPreview: GraphicPreview?
    /// Bumped when the graphic preview or the search bar closes: the document
    /// list takes keyboard focus back (⌘C/⌘A/arrows) if nothing else has it.
    @State private var documentFocusRequest = 0
    @State private var keyMonitor: Any?
    /// The NSWindow hosting this view (set by `WindowConfigurator`); the key
    /// monitor uses it to ignore events addressed to other tabs' windows.
    /// WEAK: the window owns this view's graph, so a strong reference
    /// here kept every closed window with its whole document alive.
    @State private var hostWindowRef = WeakWindowRef()
    private var hostWindow: NSWindow? { hostWindowRef.window }
    /// The window closed (`releaseClosedDocument`): the view shows and
    /// keeps nothing of its document from then on. Never reset — a document
    /// opened again gets a new window and a new view.
    @State private var isClosed = false
    /// What the menu commands reach: the focused values below hold it
    /// weakly; bound in every body pass, unbound at close.
    @State private var commands = DocumentCommandRelay()
    @AppStorage(ColumnFloor.contentsVisibleKey) private var isToCVisible: Bool = false
    @AppStorage(RecentDocumentsSidebar.visibilityDefaultsKey) private var isDocumentListVisible: Bool = false
    @AppStorage(ColumnFloor.documentListWidthKey)
    private var documentListWidth = Double(ColumnFloor.documentListDefaultWidth)
    @State private var headings: [ToCEntry] = []
    /// Transient bottom toast ("Copied 12 characters", "Opened in …"). Nil = hidden.
    @State private var toastText: String?
    /// Print / Export jobs of this window showing "Preparing diagrams…"
    /// (`WaitingToastJobs`): shown while any is, under a transient toast — one
    /// shown meanwhile ends after its 1.5 s and the waiting one is back.
    @State private var waitingToastJobs = WaitingToastJobs()
    /// This window's live state for Print / Export as PDF: one instance for
    /// the window's life, bound on appear, unbound on disappear.
    @State private var exportContext = ExportWindowContext()
    /// Pre-computed focused block ID — updated only in navigateMatch/updateMatchResults
    @State private var focusedBlockId: String? = nil
    /// Pre-computed focused occurrence within the block — updated only in navigateMatch/updateMatchResults
    @State private var focusedOccInBlock: Int? = nil
    /// Last measured height per block id — lets lazily re-created NSTextView
    /// blocks start at their real height instead of a placeholder (no scroll jumps)
    @State private var heightCache = BlockHeightCache()
    /// What in-document links can name in `cachedBlocks`: found at the
    /// first link followed after a parse, kept for that parse
    /// (`contentVersion`), emptied with the document.
    @State private var linkTargets = LinkTargetCache()
    /// Debounce so that rapid typing in the search bar coalesces into a single recompute
    @State private var searchDebounce: DispatchWorkItem?
    /// Monotonic token so stale background search results are dropped (the user
    /// may have typed again while a previous computation was still running).
    @State private var searchGeneration: Int = 0
    /// What the background run that `searchGeneration` currently names was
    /// started for; nil when none is in flight. A re-parse that supersedes a
    /// typing run must keep that run's "focus the first match and scroll"
    /// landing — the reader's last action was typing, not the reload.
    @State private var searchInFlight: DocumentSearch.Trigger?
    @AppStorage("selectedTheme") private var selectedThemeName: String = "Auto"
    /// The system's light/dark choice, read by `SystemColorSchemeReader`
    /// (nil until the first report). Only used to hand a window that once had
    /// a light or dark theme back to the system — see `windowColorScheme`.
    @State private var systemColorScheme: ColorScheme?
    /// Set once this window has shown a light or dark (non-Auto) theme.
    @State private var windowSchemeWasForced = false
    /// Settings → Fonts. "" = system. Merged into the theme below (a custom
    /// theme's own families win) and part of `DocumentIdentity`, because font
    /// families are baked into the AttributedStrings at parse time.
    @AppStorage(DocumentFonts.bodyDefaultsKey) private var bodyFontFamily: String = ""
    @AppStorage(DocumentFonts.codeDefaultsKey) private var codeFontFamily: String = ""
    /// Settings ▸ Fonts ▸ Default zoom (#48), raw as stored; read it through
    /// `defaultZoom`, which normalizes whatever `defaults write` left there.
    @AppStorage(DefaultZoom.defaultsKey) private var defaultZoomSetting: Double = 1.0
    /// Settings ▸ Fonts ▸ Spacing (#67), raw as stored; read it through
    /// `bodySpacing`, which normalizes it. Merged into the theme (as the
    /// fonts are) and part of `DocumentIdentity`: the line heights are baked
    /// into the strings at parse time, so a change re-parses.
    @AppStorage(BodySpacing.defaultsKey) private var bodySpacingSetting: String = BodySpacing.standard.rawValue
    private var bodySpacing: BodySpacing { BodySpacing.normalized(bodySpacingSetting) }
    /// ⌘+ / ⌘- / ⌘0 zoom. Deliberately @State, not @AppStorage: zoom belongs to
    /// this window only. Every window starts at the Settings default; starting
    /// BOTH this and `renderedFontScale` there means a new window parses once,
    /// at the default — no 100% frame first, no second parse.
    /// This is the *requested* scale — it drives the re-parse.
    @State private var fontScale: Double
    /// The scale `cachedBlocks` was actually parsed with. Views render from
    /// this, never from `fontScale`, so headings (rendered synchronously in
    /// body) can't resize a frame ahead of body text (which waits for the
    /// background parse). Updated in the same transaction as `cachedBlocks`,
    /// so the whole document changes size in one step.
    @State private var renderedFontScale: Double
    /// The default this window last followed. A window still AT it follows a
    /// change in Settings; one the user zoomed away from keeps its size.
    /// The zoom pill compares against THIS, not the live `defaultZoom`: in the
    /// update pass that delivers a Settings change `defaultZoom` is already new
    /// while `fontScale` is still old (onChange runs after), so the live
    /// comparison would flash the pill in a window that is about to follow.
    /// Both @State values change together in onChange, after which this equals
    /// `defaultZoom` in every case.
    @State private var appliedDefaultZoom: Double
    /// ⌘⇧R — distraction-free reading: both sidebars, the top-right chrome pills
    /// and the Support/Tip Jar button step out of the way, and the text column
    /// stops at `Metrics.readingColumnCap(fontScale:)` (720 pt at 100 %, scaled
    /// with the zoom) and centres itself. The sidebars come back on demand, in
    /// this window only (⌘⇧D / ⌘⇧T, `ReadingMode.own`).
    ///
    /// @State, not @AppStorage, for the same reason as `fontScale`: it belongs to
    /// this window and this reading session. A viewer that reopens with its
    /// sidebars and buttons missing reads as broken, not as focused — unless the
    /// reader asked for exactly that in Settings: `init` starts it there, with
    /// the shared sidebars. Entered by hand, the sidebar flags themselves are
    /// never touched — it only overrides where they are USED (`shownSidebars`),
    /// so leaving it restores exactly what the reader had.
    @State private var readingMode: ReadingMode
    private var isReadingMode: Bool { readingMode.isOn }
    /// The sidebars every window shares (`@AppStorage`), as one value. The
    /// setter writes only a flag that changed: each write reaches every window.
    private var sharedSidebars: SidebarVisibility {
        get { SidebarVisibility(documentList: isDocumentListVisible, contents: isToCVisible) }
        nonmutating set {
            if newValue.documentList != isDocumentListVisible { isDocumentListVisible = newValue.documentList }
            if newValue.contents != isToCVisible { isToCVisible = newValue.contents }
        }
    }
    /// The sidebars THIS window shows: the shared ones, or its own after
    /// entering reading mode by hand (`ReadingMode` decides).
    private var shownSidebars: SidebarVisibility { readingMode.shown(shared: sharedSidebars) }
    /// The virtualized list's height table + pre-converted strings for
    /// `cachedBlocks`, produced by `BlockHeightMeasurer` (v1.9 D3/D4). Replaced
    /// wholesale, never merged — except for the single-row patches height
    /// reports apply (`applyHeightReport`). `.empty` until the first width.
    @State private var measured: MeasuredBlocks = .empty
    /// Width a block view actually gets, reported by `VirtualBlockList`'s
    /// coordinator (column width − 2 × horizontal padding). 0 until the list has
    /// had its first layout — the heights can't be measured before that.
    @State private var contentWidth: CGFloat = 0
    /// Current programmatic scroll target for the virtualized list (ToC, search).
    @State private var scrollRequest: VirtualBlockList.ScrollRequest?
    @State private var scrollRequestToken: Int = 0
    /// ⌘E's "where is the reader" question, answered by the list's coordinator
    /// on demand. A reference in @State on purpose: the coordinator fills it,
    /// nothing observes it, so scrolling never re-evaluates this body (E-D1).
    @State private var readingPosition = DocumentReadingPosition()
    /// Go ▸ Back / Forward (⌘[ / ⌘]): this tab's jumps — Contents clicks and
    /// in-document links — with where the reader was when they made each.
    /// Kept across re-parses (the places are found again when used),
    /// forgotten at close; never stored.
    @State private var history = NavigationHistory()
    /// This window's reopen where the reader stopped: the place
    /// looked up at once under the file's own spelling, the canonical key
    /// when it comes, whether an explicit navigation spoke for this open,
    /// whether the reader was shown content (`ReopenSession`).
    @State private var reopen = ReopenSession()
    /// The file whose key is being resolved (a late answer for an older
    /// name is dropped); nil until the window looked its place up.
    @State private var readingPlaceURL: URL?
    /// The list's column room, for a parse at a new zoom in reading mode.
    @State private var documentColumn = DocumentColumn()
    /// A footnote landing's brief mark (v1.17): drawn by the list,
    /// cancelled with the document's services (`stopDocumentServices`).
    @State private var landingMark = FootnoteLandingMarkPresenter()
    /// Source Edit (v1.12): the raw-Markdown editor over the rendered list, its
    /// buffer, saving and the close guard's answers. One per window, lives with
    /// the tab. Publishes only rare events (enter / leave, dirty, banner) — the
    /// body never reads anything per keystroke from it.
    @StateObject private var editSession = SourceEditSession()
    /// This window's token in `SandboxAccessManager`'s Source Edit registry,
    /// and in `RecentDocumentsStore` (a window registers its document once).
    @State private var editAccessToken = UUID()
    /// The editor's find bar height (0 = hidden): the bar sits where the pills
    /// and banners float, so they move below it (`topChromeInset`).
    @State private var editorFindBarHeight: CGFloat = 0
    /// Source Edit side by side (#55): the editor on the left, the rendered
    /// document on the right. Per tab; plain Edit always starts without it.
    @State private var isSideBySide = false
    private var isSideBySideShowing: Bool { editSession.isActive && isSideBySide }
    /// The side-by-side preview: the editor's unsaved text, shown by the
    /// rendered list only (nil = the saved text). `currentText` stays what is
    /// on disk, so print, export, reload and the session never see it.
    /// Decided ONLY by `refreshPreview` (`SideBySidePreview`).
    @State private var preview = SideBySidePreview()
    /// Paces the preview's re-parse (debounce, maximum wait, one parse at a
    /// time). A reference, so a keystroke never re-evaluates this body.
    @State private var previewScheduler = PreviewRefreshScheduler()
    /// The window's floor: both minimums — the viewer's and side by
    /// side's, never more than the window has, set from the real window at
    /// the moments the controller names, never derived in the body from a
    /// stale width (SwiftUI would grow the window past the screen) — its
    /// growth and the Documents drag stop. ONE place (`ColumnFloorController`).
    @StateObject private var columnFloor = ColumnFloorController()
    /// "Rendering…" on the preview half only once it has been pending a
    /// moment (not on every step of a live resize or a sidebar drag).
    @State private var showsPreviewPending = false
    @State private var previewPendingWork: DispatchWorkItem?
    /// The 0.3 s were up during a live resize (`didEndLiveResize` shows it).
    @State private var previewPendingOutlastedResize = false
    /// What the rendered list shows: the preview only while side by side.
    private var renderedSource: String {
        SideBySidePreview.renderedSource(isShowing: isSideBySideShowing, preview: preview.text,
                                         current: currentText)
    }
    /// The text `cachedBlocks` were parsed from. Block ids are positional, so a
    /// scroll by id is only meaningful against the blocks of the text it was
    /// computed for — the landing after Source Edit checks this (S-D10).
    @State private var installedText: String?
    /// A landing waiting for the parse of the just-saved text.
    @State private var landing = SourceEditLanding()

    /// Where this document is on disk (#73), derived: `documentURL` stays the
    /// IDENTITY (title, recents, reading place, anchors, PDF name); the file
    /// watched, reloaded, edited and handed to the external editor, the
    /// editing registry's key and the base of pictures and links come from
    /// here. For a plain file every one of them is `documentURL`, as before.
    private var location: DocumentLocation? {
        documentURL.map { DocumentLocation(documentURL: $0, textFileName: textFileName) }
    }

    /// File name suggested by the PDF export save panel (`ExportPDFCommand`).
    private var exportName: String {
        documentURL?.deletingPathExtension().lastPathComponent ?? "document"
    }

    init(document: MarkdownDocument, documentURL: URL?) {
        self.document = document
        self.documentURL = documentURL
        _isBundledDocument = State(initialValue: BundledDocuments.textuallyContains(documentURL))
        _currentText = State(initialValue: document.text)
        _textFileName = State(initialValue: document.textFileName)
        // One read of the Settings default for all three zoom states (SwiftUI
        // keeps only the first view init's values, like any @State initial).
        let startZoom = DefaultZoom.current
        _fontScale = State(initialValue: startZoom)
        _renderedFontScale = State(initialValue: startZoom)
        _appliedDefaultZoom = State(initialValue: startZoom)
        // The same for Reading Mode (Settings ▸ General): on before the first
        // layout, or the window would lay out the normal one first, with
        // whatever sidebars the shared settings show.
        _readingMode = State(initialValue: ReadingMode.atOpen(in: .standard))
    }

    /// Content insets, inter-block spacing and the per-kind `.padding(.vertical:)`
    /// applied in `blockView(for:)` — see `BlockLayout.Document`. Shared with
    /// `BlockHeightMeasurer`: those outer paddings are part of a block's row
    /// height, so both sides have to read the same numbers.
    typealias Metrics = BlockLayout.Document

    /// The window's light/dark scheme: the theme's own for a light or dark
    /// theme (the title bar and controls must match the background under them),
    /// nil — the system's — for Auto. Once a window was light or dark, Auto is
    /// passed as the system's EXPLICIT scheme: `preferredColorScheme(nil)` does
    /// not give the window back (GitHub → Auto left an Auto document light on a
    /// dark Mac, macOS 27). A window that was always Auto keeps plain nil.
    private var windowColorScheme: ColorScheme? {
        if let themed = MarkdownTheme.windowColorScheme(forThemeNamed: selectedThemeName) { return themed }
        return windowSchemeWasForced ? systemColorScheme : nil
    }

    /// Resolved theme from user selection + system color scheme + Settings
    /// fonts + Settings spacing
    private var theme: MarkdownTheme {
        MarkdownTheme.theme(named: selectedThemeName, colorScheme: colorScheme)
            .resolvingFonts(defaults: DocumentFonts(body: bodyFontFamily, code: codeFontFamily))
            .withSpacing(bodySpacing)
    }

    /// `theme` as Export as PDF reads it, later, through `ExportWindowContext`
    /// (an export in the document's theme, v1.17): from live state only. The
    /// bound closure keeps a copy of this view, and a copy's `@Environment`
    /// value is the one it had when it was bound — so the scheme comes from
    /// `systemColorScheme` (an Auto window always shows the system's: plain
    /// or, once forced, explicit — see `windowColorScheme`); a light or dark
    /// theme ignores it.
    private var exportedTheme: MarkdownTheme {
        MarkdownTheme.theme(named: selectedThemeName, colorScheme: systemColorScheme ?? colorScheme)
            .resolvingFonts(defaults: DocumentFonts(body: bodyFontFamily, code: codeFontFamily))
    }

    private struct DocumentIdentity: Equatable {
        let text: String
        /// Only for a theme that follows the system (Auto, or a name that no
        /// longer resolves); nil for a light or dark theme, whose palette does
        /// not depend on it. Otherwise a window whose theme differs from the
        /// system would parse twice on open: once with the system's scheme,
        /// again after `preferredColorScheme` flips the window.
        let colorScheme: ColorScheme?
        let themeName: String
        let fonts: DocumentFonts
        let spacing: BodySpacing
        let fontScale: Double
    }

    /// Re-measure trigger for the virtualized list: a new parse (`contentVersion`)
    /// or a new column width. Everything else that changes a height — theme,
    /// fonts, zoom — goes through a re-parse and therefore bumps `contentVersion`.
    private struct HeightsIdentity: Equatable {
        let contentVersion: Int
        let contentWidth: CGFloat
    }

    /// The parse task's payload: parser output plus the height table measured at
    /// the same width, so both land in ONE main-thread transaction (D4).
    private struct ParsedAndMeasured: @unchecked Sendable {
        let parsed: ParsedDocument
        let measured: MeasuredBlocks
    }

    /// Nothing to show yet: no blocks at all, or blocks whose height table is
    /// still being measured (the virtualized list keeps its previous content
    /// until the pair is consistent, so the spinner covers the gap).
    private var isRenderPending: Bool {
        return (isParsing && cachedBlocks.isEmpty)
            || (!cachedBlocks.isEmpty && measured.table.count != cachedBlocks.count)
    }

    /// The window content (sidebars + document + overlays). Kept out of `body`
    /// so the modifier chain below stays inside the type-checker's budget.
    private var documentStack: some View {
        HStack(spacing: 0) {
            // Recent documents sidebar (leftmost). Entering reading mode hides
            // both sidebars at the USE SITE — their @AppStorage flags keep
            // whatever the reader chose, so leaving brings back exactly that. The
            // ones asked for meanwhile are this window's own (`shownSidebars`).
            if shownSidebars.documentList {
                RecentDocumentsSidebar(theme: theme, currentURL: documentURL, onCollapse: {
                    setSidebar(\.documentList, shown: false)
                }, onOpenFailed: { showToast($0) })
                .frame(width: documentListWidth)
                .transition(.move(edge: .leading).combined(with: .opacity))
                SidebarResizeHandle(width: $documentListWidth,
                                    minWidth: Double(ColumnFloor.documentListWidths.lowerBound),
                                    maxWidth: Double(ColumnFloor.documentListWidths.upperBound),
                                    dragLimit: { Double(columnFloor.documentListDragLimit(from: CGFloat($0))) })
            }

            // Table of Contents sidebar
            if shownSidebars.contents && !headings.isEmpty {
                TableOfContentsView(headings: headings, onSelect: { targetId in
                    selectHeading(targetId, isJump: true)
                }, onCopy: { entry in
                    copySection(entry)
                }, onCollapse: {
                    setSidebar(\.contents, shown: false)
                })
                .frame(width: ColumnFloor.contentsWidth)
                Divider()
            }

            // Main content — overlays use .overlay() to avoid blocking scroll events
            VStack(spacing: 0) {
                // Search bar at top
                if isSearchVisible {
                    SearchBar(
                        searchText: $searchText,
                        isVisible: $isSearchVisible,
                        matchCount: matchBlockIds.count,
                        currentMatch: currentMatchIndex,
                        onNext: { navigateMatch(forward: true) },
                        onPrevious: { navigateMatch(forward: false) }
                    )
                }

                HStack(spacing: 0) {
                    // Side by side: the left half is the editor's (overlay below).
                    if isSideBySideShowing {
                        Color.clear.frame(maxWidth: .infinity)
                        Divider()
                    }
                    // Our own virtualized list (v1.9): exact row heights from
                    // `measured.table`, one layout path for every document size,
                    // nothing estimated — see VirtualBlockList.swift.
                    // Closed `<details>` leave their blocks out of the list
                    // (`RowPresentation`, already built — reading it
                    // costs nothing); rows it reports are mapped back to the
                    // parse's.
                    let shown = containers.presentation
                    VirtualBlockList(
                        blocks: shown?.blocks ?? cachedBlocks,
                        table: shown?.table ?? measured.table,
                        contentVersion: contentVersion,
                        rowStateVersion: containers.version,
                        searchText: searchText,
                        focusedBlockId: focusedBlockId,
                        focusedOccInBlock: focusedOccInBlock,
                        scrollRequest: scrollRequest,
                        layoutStyle: isReadingMode ? .reading(fontScale: CGFloat(renderedFontScale)) : .standard,
                        contentWidth: $contentWidth,
                        onHeightReport: { blockId, row, height in
                            // By block id: a report measured before a toggle
                            // may arrive after it (`documentRow(ofReportedBlock:)`).
                            applyHeightReport(blockId: blockId,
                                              row: containers.documentRow(ofReportedBlock: blockId, listRow: row),
                                              height: height)
                        },
                        content: { block in AnyView(hostedBlockView(for: block)) },
                        selectableText: { block, version in
                            selectableText(for: block, installedVersion: version)
                        },
                        selectableTable: { block, version in
                            selectableTable(for: block, installedVersion: version)
                        },
                        onCopySelection: { output in copySelectionToClipboard(output) },
                        focusRequest: documentFocusRequest,
                        // Under the editor alone it stays mounted (its anchor
                        // and offset survive; a remount would park at the top)
                        // but never takes the focus back while covered, and
                        // leaves the accessibility tree meanwhile (set on the
                        // AppKit view). Side by side it is the visible preview
                        // half: not covered.
                        isCovered: graphicPreview != nil || (editSession.isActive && !isSideBySide),
                        readingPosition: readingPosition,
                        // A place names the parse's row, by block id (the
                        // rows the list leaves out are not counted).
                        documentRow: { blockId, row in
                            containers.documentRow(ofReportedBlock: blockId, listRow: row)
                        },
                        column: documentColumn,
                        landingMark: landingMark,
                        onFootnoteLanded: { aim, movedBy in
                            history.footnoteJumpLanded(aim, movedBy: movedBy,
                                                       stillWithin: NavigationHistory.oneLine(fontScale: CGFloat(renderedFontScale)))
                        }
                    )
                    .frame(maxWidth: .infinity)
                    .overlay(alignment: .center) {
                        // Side by side, the preview half says when it is being
                        // re-laid out (a toggle re-measures the whole document
                        // at the new width; until then it draws the old one).
                        if showsPreviewPending && isSideBySideShowing && isPreviewPending {
                            renderingPill
                        }
                    }
                    .onChange(of: scrollTrigger) { _ in
                        scrollFocusedMatchIntoView()
                    }
                }
            }
            .overlay {
                // Source Edit (S-D4). The FIRST overlay, so the pills, banners
                // and toast below stay above the editor. No transition and no
                // changing identity: one live `SourceEditorView` per controller
                // (an outgoing copy would take the scroll view from the new
                // one). Theme, zoom and Reading Mode reach it through `style`.
                // Side by side only ADDS siblings after the editor: its
                // identity never changes when the layout toggles.
                Group {
                    if editSession.isActive {
                        HStack(spacing: 0) {
                            SourceEditorView(controller: editSession.editor,
                                             style: .overDocument(theme: theme, fontScale: fontScale,
                                                                  shownFontScale: renderedFontScale,
                                                                  isReadingMode: isReadingMode))
                                .frame(maxWidth: .infinity)
                                .overlay(alignment: .topTrailing) { sourceEditPills }
                            // Side by side: the right half shows the list beneath.
                            if isSideBySide {
                                Divider()
                                Color.clear.frame(maxWidth: .infinity).allowsHitTesting(false)
                            }
                        }
                    }
                }
                // An animated transaction from elsewhere (a toast, a sidebar)
                // must not turn the mount or unmount into a fade.
                .transaction { $0.animation = nil }
            }
            .overlay(alignment: .topLeading) {
                // Reveal sidebar when hidden (sits at top-leading; out of the way
                // of content). Reading mode is the one state where "hidden" was
                // not the reader asking for a way back.
                if !shownSidebars.documentList && !isReadingMode {
                    Button {
                        setSidebar(\.documentList, shown: true)
                    } label: {
                        Image(systemName: "sidebar.leading")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                            .background(theme.codeBackgroundColor.opacity(0.6))
                            .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .opacity(0.5)
                    .help("Show recent documents (⇧⌘D)")
                    .padding(.top, topChromeInset)
                    .padding(.leading, 8)
                }
            }
            .overlay(alignment: .topTrailing) {
                chromeCluster
            }
            .overlay(alignment: .top) {
                // The missing-file and changed-on-disk banners can be up at
                // once (a change the buffer has not acknowledged, then the file
                // goes): stacked, never on top of each other.
                VStack(spacing: 8) {
                    // Side by side they sit BELOW the Side by Side / Save /
                    // Done row: those pills are at the window's centre then,
                    // exactly where a centred banner goes. The reserved row
                    // is a hidden pill — the pills' own height. Reading and
                    // the editor alone: where they always were (1.14.4).
                    if isSideBySideShowing && (fileMissing || editSession.externalChange) {
                        ChromePillLabel(theme: theme, title: "") {
                            Image(systemName: "checkmark").font(.system(size: 11))
                        }
                        .hidden()
                        .accessibilityHidden(true)
                    }
                    if fileMissing {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.yellow)
                            Text(fileProblem.bannerText(path: location?.contentURL.path))
                                .font(.system(size: 12))
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Button("Close Tab") {
                                EditCloseGuard.requestClose(NSApp.keyWindow)
                            }
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.regularMaterial)
                        .clipShape(Capsule())
                        .transition(.move(edge: .top).combined(with: .opacity))
                    }
                    if editSession.externalChange {
                        changedOnDiskBanner
                    }
                }
                .padding(.top, topChromeInset)
            }
            .overlay(alignment: .bottomTrailing) {
                cornerButtons
            }
            .overlay(alignment: .center) {
                // Editing: the editor is what is on screen and it is not
                // waiting for anything — the list under the editor alone is
                // hidden, and side by side the preview half shows its own
                // pill (on the list above).
                if isRenderPending && !editSession.isActive {
                    renderingPill
                }
            }
            .overlay(alignment: .bottom) {
                if let toastText = WaitingToastJobs.text(transient: toastText, waiting: waitingToastJobs) {
                    Text(toastText)
                        .font(.system(size: 13, weight: .medium))
                        .foregroundColor(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                        .background(Color.black.opacity(0.75))
                        .clipShape(Capsule())
                        .padding(.bottom, 16)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
        }
    }

    /// "Parsing…" / "Rendering…" while the list has nothing consistent to
    /// show: centred on the document, side by side on the preview half.
    private var renderingPill: some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
            // Two different waits, and on a big document they are long enough
            // to tell apart: the parser turning text into blocks, then the
            // measurer turning blocks into row heights.
            Text(isParsing ? "Parsing…" : "Rendering…")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .background(theme.codeBackgroundColor.opacity(0.85))
        .clipShape(Capsule())
        .transition(.opacity)
    }

    /// Side by side: `isRenderPending`, or a height table measured at another
    /// width than the preview half's (toggling re-measures the whole document;
    /// meanwhile the rows keep the old width — cells never lay out narrower
    /// than their measured width — and the half shows them cut off).
    private var isPreviewPending: Bool {
        isRenderPending
            || (contentWidth > 0 && !cachedBlocks.isEmpty && measured.table.count == cachedBlocks.count
                && measured.table.contentWidth != contentWidth)
    }

    /// Where the top chrome (pills, banners, the sidebar button) floats: below
    /// the search bar, or below the editor's find bar while that is showing —
    /// the find bar's own buttons sit exactly under the Save / Done pills.
    private var topChromeInset: CGFloat {
        if isSearchVisible { return 44 }
        if editSession.isActive && editorFindBarHeight > 0 { return editorFindBarHeight + 8 }
        return 8
    }

    /// The top-right pill cluster.
    ///
    /// Reading: zoom reset (while zoomed), Reload (⌘R), Edit (Source Edit,
    /// ⌥⌘E), Copy source — gone in Reading Mode, whose shortcuts (⌘0, ⌘R,
    /// ⌥⌘E, ⌘⇧C) all still work, so nothing is lost except the thing
    /// hovering over the text.
    ///
    /// Editing: `sourceEditPills`, drawn on the editor itself.
    @ViewBuilder
    private var chromeCluster: some View {
        if !editSession.isActive && !isReadingMode {
            HStack(spacing: 8) {
                // `appliedDefaultZoom`, not `defaultZoom`: no pill flash in a
                // window that follows a Settings change (see its doc comment).
                if fontScale != appliedDefaultZoom {
                    ZoomResetButton(theme: theme, fontScale: fontScale, defaultScale: appliedDefaultZoom) {
                        applyZoom(.actualSize)
                    }
                    .transition(.opacity)
                }
                if documentURL != nil {
                    ReloadDocumentButton(theme: theme) {
                        reloadManually()
                    }
                    // Help ▸ Acknowledgements (inside the app's bundle) is
                    // read, never edited: no pencil.
                    if !isBundledDocument {
                        EditSourceButton(theme: theme, window: hostWindowRef,
                                         action: { toggleSourceEdit() },
                                         sideBySideAction: { toggleSideBySide() })
                    }
                }
                CopySourceButton(theme: theme) {
                    copyToClipboard(currentText)
                }
            }
            .animation(.easeInOut(duration: 0.15), value: fontScale != appliedDefaultZoom)
            .chromeHoverCluster()
            .padding(.top, topChromeInset)
            .padding(.trailing, 24)
            .transition(.opacity)
        }
    }

    /// Editing: ONLY Side by Side, Save and Done, also in Reading Mode — a
    /// mode you can only leave by shortcut is not acceptable (S-D12).
    /// Top-right of the editor, so side by side they stay on the editing half.
    private var sourceEditPills: some View {
        HStack(spacing: 8) {
            SourceSideBySideButton(theme: theme, isSideBySide: isSideBySide) {
                toggleSideBySide()
            }
            SourceSaveButton(theme: theme, isEnabled: editSession.isDirty) {
                editSession.save()
            }
            SourceDoneButton(theme: theme) {
                editSession.requestLeave()
            }
        }
        .chromeHoverCluster()
        .padding(.top, topChromeInset)
        .padding(.trailing, 24)
    }

    /// S-D9: the file changed on disk while the buffer holds unsaved text.
    /// `currentText` already is the disk (the list shows it under the editor
    /// alone; side by side the preview keeps showing the buffer); the user
    /// decides about the buffer. Same look and place as the missing-file banner.
    private var changedOnDiskBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundColor(.yellow)
            Text("This file changed on disk while you were editing.")
                .font(.system(size: 12))
                .lineLimit(1)
            Button("Keep My Version") {
                editSession.keepMyVersion()
            }
            .controlSize(.small)
            .accessibilityIdentifier("source-keep-mine")
            Button("Load Disk Version") {
                editSession.loadDiskVersion()
            }
            .controlSize(.small)
            .accessibilityIdentifier("source-load-disk")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial)
        .clipShape(Capsule())
        .transition(.move(edge: .top).combined(with: .opacity))
    }

    /// The bottom right corner: the mark of a new version (GitHub / Homebrew
    /// build) and the Support / Tip Jar button. Both hidden while editing:
    /// they would float over the text being edited (that corner is where a
    /// long line ends), and a misclick there opens a menu or a window mid-edit.
    /// Reading Mode hides the button; the mark only when it was entered by
    /// hand (`ReadingMode.isQuiet`).
    @ViewBuilder
    private var cornerButtons: some View {
        if !editSession.isActive && !readingMode.isQuiet {
            HStack(spacing: 8) {
                #if !APPSTORE
                UpdateMark(theme: theme)
                #endif
                if !isReadingMode {
                    Group {
                        #if APPSTORE
                        TipJarButton(theme: theme)
                        #else
                        SupportButton(theme: theme)
                        #endif
                    }
                    .transition(.opacity)
                }
            }
            .padding(16)
            .transition(.opacity)
        }
    }

    /// `documentStack`, with the question about weekly update checks under it
    /// while it is asked (GitHub / Homebrew build).
    @ViewBuilder
    private var windowStack: some View {
        #if APPSTORE
        documentStack
        #else
        VStack(spacing: 0) {
            documentStack
            UpdateQuestionBar(theme: theme, isWaiting: editSession.isActive || readingMode.isQuiet)
        }
        #endif
    }

    /// `documentStack` plus the window configuration and every value the app's
    /// menu commands read from the focused document.
    ///
    /// Split out of `body` for the same reason as `documentStack` itself: with ten
    /// chained `focusedSceneValue` calls in front of the `.task`s, the whole
    /// modifier chain no longer type-checks inside the compiler's budget.
    private var configuredDocumentStack: some View {
        // This pass's view answers the commands (`DocumentCommandRelay`).
        commands.bind { perform($0) }
        return windowStack
        .disabled(graphicPreview != nil)
        // While any window is in Source Edit no picture raises the folder
        // panel by itself (`SandboxAccessManager.setEditing`, `mayRaisePanel`).
        .onChange(of: editSession.isActive) { active in
            // The text file: the URL the pictures of this window resolve
            // with (one URL, or the edited document's remote pictures stop
            // waiting for a URL that stands still).
            SandboxAccessManager.shared.setEditing(location?.contentURL, window: editAccessToken, active)
            // Source Edit let go: a TextBundle's text file another app renamed
            // meanwhile is picked again now (no false "missing" banner).
            if !active { fileWatcher?.ownershipEnded() }
        }
        .onChange(of: graphicPreview == nil) { closed in
            // Opened from the side-by-side preview while editing: the keyboard
            // goes back to the editor, not to the list — typing must land in
            // the buffer without a click.
            guard closed else { return }
            if editSession.isActive {
                editSession.focusEditor()
            } else {
                documentFocusRequest += 1
            }
        }
        .onChange(of: isSearchVisible) { visible in
            // Esc or the close button: the search field goes away with focus,
            // and ⌘A/⌘C should reach the document without a click.
            if !visible { documentFocusRequest += 1 }
        }
        .accessibilityHidden(graphicPreview != nil)
        .overlay {
            if let graphicPreview {
                GraphicPreviewOverlay(preview: graphicPreview, theme: theme) { self.graphicPreview = nil }
            }
        }
        .background(theme.backgroundColor)
        .background(WindowConfigurator(configure: { window in
            // Tabbing is set up app-wide (WindowTabbing.applyWindowPreferenceAtLaunch); the
            // window keeps SwiftUI's shared tabbingIdentifier.
            // Remembered so the process-global key monitor below can ignore
            // key events addressed to OTHER windows (tabs are separate windows).
            hostWindowRef = WeakWindowRef(window)
        }, sized: { window in
            // Opened or restored narrower than the column's floor for the
            // sidebars it shows: grown now, with its first size.
            columnFloor.attach(window, state: floorState)
        }))
        .preferredColorScheme(windowColorScheme)
        .background(SystemColorSchemeReader { systemColorScheme = $0 })
        // Keyed on the scheme actually forced, not on the theme name: a custom
        // theme whose file comes back resolves without the name changing.
        .onChange(of: MarkdownTheme.windowColorScheme(forThemeNamed: selectedThemeName)) { forced in
            if forced != nil { windowSchemeWasForced = true }
        }
        .focusedSceneValue(\.documentText, currentText)
        .focusedSceneValue(\.exportName, exportName)
        // Print / PDF resolve relative image paths against the folder of the
        // text file (a TextBundle's pictures are inside it) and recognise
        // `text.md#x` as this document's own link.
        .focusedSceneValue(\.exportDocumentLocation, ExportDocumentLocation(url: location?.contentURL))
        // Every command closure holds only the relay, weakly: what the
        // menu caches of a closed window reaches nothing of it.
        .focusedSceneValue(\.searchAction, commands.action(.find))
        .focusedSceneValue(\.toggleToCAction, commands.action(.toggleContents))
        .focusedSceneValue(\.copyDocumentAction, commands.action(.copyMarkdown))
        .focusedSceneValue(\.openInExternalEditorAction, commands.action(.openInExternalEditor))
        .focusedSceneValue(\.reloadDocumentAction, commands.action(.reload))
        .focusedSceneValue(\.toggleDocumentListAction, commands.action(.toggleDocumentList))
        .focusedSceneValue(\.zoomAction, commands.action(taking: MarkdownZoom.self))
        // Settings ▸ Fonts ▸ Default zoom changed: a window still at the old
        // default follows (no toast — the user is looking at Settings), a
        // window zoomed elsewhere keeps its size. Single-parameter onChange:
        // the two-parameter variant is macOS 14+.
        .onChange(of: defaultZoom) { newDefault in
            if fontScale == appliedDefaultZoom {
                fontScale = newDefault
            }
            appliedDefaultZoom = newDefault
        }
        .focusedSceneValue(\.toggleReadingModeAction, commands.action(.toggleReadingMode))
        // The menu item's title flips with the state, so the View menu needs the
        // flag as well as the action (⌘⇧R routes to the focused tab only).
        .focusedSceneValue(\.isReadingMode, isReadingMode)
    }

    /// `configuredDocumentStack` plus Source Edit's menu values and its leave
    /// handling — one more split for the type-checker's budget.
    private var sourceEditStack: some View {
        configuredDocumentStack
        .focusedSceneValue(\.sourceEditState,
                           SourceEditMenuState(isEditing: editSession.isActive, isDirty: editSession.isDirty,
                                               isSideBySide: isSideBySide, isBundledDocument: isBundledDocument))
        // View ▸ Fold All Sections / Unfold All Sections (⌥⇧⌘← / ⌥⇧⌘→):
        // per tab, off while the editor alone covers the list.
        .focusedSceneValue(\.foldMenuState, foldMenuState)
        .focusedSceneValue(\.foldAllAction, commands.action(taking: FoldAllCommand.self))
        // Go ▸ Back / Forward (⌘[ / ⌘]): per tab, off while editing or
        // while the picture preview covers the document.
        .focusedSceneValue(\.navigationMenuState, navigationMenuState)
        .focusedSceneValue(\.navigationAction, commands.action(taking: NavigationCommand.self))
        .focusedSceneValue(\.toggleSourceEditAction, commands.action(.toggleSourceEdit))
        .focusedSceneValue(\.toggleSideBySideAction, commands.action(.toggleSideBySide))
        .focusedSceneValue(\.saveSourceAction, commands.action(.saveSource))
        .focusedSceneValue(\.discardSourceChangesAction, commands.action(.discardSourceChanges))
        // Print / Export as PDF read this window again when their diagrams
        // are ready: its window, its text, whether it is editing — live. The
        // same instance every pass (compared by identity): no command view
        // is invalidated by a body pass (`ExportWindowContext`).
        .focusedSceneValue(\.exportWindowContext, exportContext)
        // A document can be moved or renamed while open: the session's URL
        // and the watcher follow the view's (both set on appear too), and so
        // does its row in the recent list (found through this window's token:
        // the old path no longer exists). A "file missing" from the old path
        // no longer applies.
        .onChange(of: documentURL) { url in
            isBundledDocument = BundledDocuments.contains(url)
            if let url {
                RecentDocumentsStore.shared.documentMoved(window: editAccessToken, to: url)
            }
            let moved = url.map { DocumentLocation(documentURL: $0, textFileName: textFileName) }
            editSession.environment.location = moved
            // The reading place follows the file to its new key (one key per
            // file: the old name's entry must not survive the rename).
            if let url, readingPlaceURL != nil { resolveReadingPlaceKey(for: url) }
            startWatching(moved)
            if fileMissing {
                withAnimation(.easeInOut(duration: 0.2)) { fileMissing = false }
            }
        }
        .onChange(of: editSession.lastLeave) { leave in
            if let leave { didLeaveSourceEdit(leave) }
        }
    }

    var body: some View {
        // A closed window shows — and keeps — nothing of its document.
        // Everything in `documentBody` goes with it: the list and its rows,
        // the parse and measure tasks, the focused values, every observer.
        if isClosed {
            Color.clear
        } else {
            documentBody
        }
    }

    /// `sourceEditStack` plus the moments a reader leaves the document, when
    /// its place is stored for the next opening, and the moment
    /// a background tab is shown, when a place still pending is put back.
    /// Each is one notification: nothing runs per scroll, nothing on
    /// a timer. One more split for the type-checker's budget.
    private var rememberingStack: some View {
        sourceEditStack
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            // Another tab selected, another window or app in front.
            guard let window = note.object as? NSWindow, window === hostWindow else { return }
            readerLeaves(at: .windowResignsKey)
        }
        // The window closes: stored by the close point (`DocumentWindowClosing`
        // in `documentBody`), BEFORE the document is released — never here.
        // Automatic termination is on: a quit alone is not a reliable moment.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willResignActiveNotification)) { _ in
            readerLeaves(at: .appResignsActive)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willHideNotification)) { _ in
            readerLeaves(at: .appHides)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in
            readerLeaves(at: .appTerminates)
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { note in
            // A tab restored in the background is shown now.
            guard !reopen.hasShownContent, let window = note.object as? NSWindow, window === hostWindow else { return }
            applyPendingReopen()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didChangeOcclusionStateNotification)) { note in
            // Shown without becoming key (opened behind the front window).
            guard !reopen.hasShownContent, let window = note.object as? NSWindow, window === hostWindow else { return }
            applyPendingReopen()
        }
        .onReceive(NotificationCenter.default.publisher(for: OpenFolderFlow.folderChosen)) { note in
            // File ▸ Open Folder… chosen in THIS window while it reads: the
            // list it asked for, here only when the window has sidebars of its
            // own. With the shared ones the flow has shown it already.
            guard isReadingMode, let window = note.object as? NSWindow, window === hostWindow else { return }
            setSidebar(\.documentList, shown: true)
        }
        // The window is known only after the first layout: a place whose
        // table landed before that is put back now.
        .onChange(of: hostWindow != nil) { known in
            if known { applyPendingReopen() }
        }
    }

    /// The window's content while it is open.
    private var documentBody: some View {
        rememberingStack
        .environment(\.openURL, OpenURLAction { url in
            handleLinkActivation(url)
            return .handled
        })
        // Side by side keeps the width it needs while it shows (entering grew
        // the window to it); leaving restores the column's floor (400 +
        // the sidebars shown, never more than the window has), never shrinks.
        .frame(minWidth: isSideBySideShowing ? columnFloor.sideBySideMinimum : columnFloor.viewerMinimum,
               minHeight: 300)
        // What only this window knows of its sidebars; the shared settings
        // reach the controller directly (`ColumnFloorController`).
        .onChange(of: floorState) { columnFloor.stateChanged($0) }
        .onChange(of: isSideBySideShowing && isPreviewPending) { pending in
            previewPendingWork?.cancel()
            previewPendingWork = nil
            previewPendingOutlastedResize = false
            guard pending else {
                showsPreviewPending = false
                return
            }
            let work = DispatchWorkItem {
                guard isSideBySideShowing, isPreviewPending else { return }
                // Pending 0.3 s, but inside a live resize: shown when it ends.
                guard !(hostWindow?.inLiveResize ?? false) else {
                    previewPendingOutlastedResize = true
                    return
                }
                showsPreviewPending = true
            }
            previewPendingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3, execute: work)
        }
        // The 0.3 s check fell inside a live resize and the preview is still
        // pending when it ends: show it now. A resize shorter than that never
        // shows it early — the work item has not fired yet and still will.
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didEndLiveResizeNotification)) { note in
            guard let window = note.object as? NSWindow, window === hostWindow, previewPendingOutlastedResize,
                  isSideBySideShowing, isPreviewPending else { return }
            showsPreviewPending = true
        }
        .task(id: DocumentIdentity(text: renderedSource,
                                   colorScheme: MarkdownTheme.windowColorScheme(forThemeNamed: selectedThemeName) == nil
                                       ? colorScheme : nil,
                                   themeName: selectedThemeName,
                                   fonts: DocumentFonts(body: bodyFontFamily, code: codeFontFamily),
                                   spacing: bodySpacing,
                                   fontScale: fontScale)) {
            // Source Edit only (and a preview parse left running by it): one
            // detached parse per window at a time — a toggle or a leave
            // changes the list's text while one runs, and that one cannot be
            // cancelled; a task superseded while it waits never parses.
            // Outside Source Edit nothing waits: the viewer's parses start
            // and supersede each other as they always did.
            let isEditing = editSession.isActive
            if previewScheduler.mustWait(isEditing: isEditing) {
                let queuedText = renderedSource
                await previewScheduler.waitUntilIdle(isEditing: isEditing)
                // Woken before SwiftUI re-evaluated an id the same publish
                // changed: that newer task parses — this one would be wasted.
                guard !Task.isCancelled, !isClosed, renderedSource == queuedText else { return }
            }
            let text = renderedSource
            let currentTheme = theme
            isParsing = true
            // Counted until the detached parse below has really finished —
            // `await` on it outlives a cancel. The preview scheduler publishes
            // no new buffer while any parse runs.
            let isPreviewParse = isSideBySideShowing && preview.text != nil
            let parseStart = ProcessInfo.processInfo.systemUptime
            previewScheduler.parseStarted(isPreview: isPreviewParse)
            defer {
                previewScheduler.parseFinished(duration: ProcessInfo.processInfo.systemUptime - parseStart,
                                               isPreview: isPreviewParse)
            }
            let scale = CGFloat(fontScale)
            // The width the list will lay the blocks out at. 0 before the host's
            // first layout — then the heights task below picks it up as soon as
            // the coordinator reports one. A new zoom in reading mode changes
            // the column's cap with these blocks (the style is derived from
            // `renderedFontScale`): measure at THAT column. Only a zoom: any
            // other parse keeps the list's width, which the list keeps in step
            // with the window itself.
            let listWidth = contentWidth
            let width = BlockLayout.Document.parseWidth(
                contentWidth: listWidth, inner: documentColumn.innerWidth?() ?? 0,
                readingFontScale: isReadingMode && Double(scale) != renderedFontScale ? scale : nil)
            // Keyed by the link, so valid across this re-parse.
            let imageSizes = heightCache.imageSizesSnapshot
            let out: ParsedAndMeasured = await Task.detached(priority: .userInitiated) {
                let blocks = MarkdownBlockParser(theme: currentTheme, fontScale: scale).parse(text)
                // Pre-compute per-text-block metadata on the background thread so the
                // main thread never has to do it later.
                var meta: [String: TextBlockMeta] = [:]
                for block in blocks {
                    if case .text(let attr) = block.content {
                        let plain = String(attr.characters)
                        // Same test BlockHeightMeasurer applies when meta is
                        // missing — one rule, or a measured row and the view it
                        // hosts disagree about inline math.
                        meta[block.id] = TextBlockMeta(
                            plain: plain,
                            hasInlineMath: BlockTextConverter.containsInlineMath(attr))
                    }
                }
                // Measure in the SAME task, so blocks and their heights reach the
                // main actor together and the list never has to guess (D4).
                // `math: nil` is mandatory here: the SwiftMath engine is
                // main-thread-only (thread rule in BlockHeightMeasurer.swift);
                // the rows it defers are finished on main just below.
                // No `heightSeeds`: `heightCache` is cleared for this parse, and
                // block ids are positional, so the previous document's diagram
                // heights would seed the wrong diagrams. Pictures and diagrams
                // that were shown before are computed (`imageSizes`, the SVG
                // decoder, `MermaidGeometryStore`).
                let measured = width > 0
                    ? BlockHeightMeasurer.measure(blocks: blocks, theme: currentTheme,
                                                  fontScale: scale, contentWidth: width,
                                                  imageSizes: imageSizes, math: nil)
                    : MeasuredBlocks.empty
                return ParsedAndMeasured(parsed: ParsedDocument(blocks: blocks, textMeta: meta),
                                         measured: measured)
            }.value
            // SwiftUI cancels this task when the id changes (new text, theme or
            // zoom) but the detached parse above keeps running to completion —
            // without this guard a superseded parse can land last and win, which
            // is what made repeated ⌘+/⌘- jump to arbitrary sizes. A window
            // closed meanwhile is not cancelled until the body has
            // re-rendered without the list: a result queued before that would
            // refill what the close dropped.
            guard !Task.isCancelled, !isClosed else { return }
            let parsed = out.parsed
            // A display formula SwiftMath cannot typeset would draw an empty
            // row: show its source as a ```latex code block instead. Decided
            // here, once per parse and before anything is laid out (the engine
            // is main-thread only), so every consumer of `cachedBlocks` — view,
            // measurer, search, selection, landing — sees the same block. Its
            // row is still in `mathPendingRows`; `measureMathRows` measures it
            // as code below.
            let blocks = MathRendering.swiftMath.substitutingUntypesettableMath(in: parsed.blocks)
            heightCache.removeAll()  // new content/theme — stale heights would mis-seed diagrams
            cachedBlocks = blocks
            renderedFontScale = Double(scale)
            contentVersion += 1
            // The column this parse was measured at, in the same transaction
            // as the cap that gives it — unless the list published another
            // width meanwhile (then the heights task re-measures at that one).
            if width != listWidth, contentWidth == listWidth { contentWidth = width }
            textBlockMeta = parsed.textMeta
            installedText = text
            // Inline `$…$` paragraphs and display-math rows were deferred by the
            // off-main pass; finish them here, on the main actor, before the
            // table is used for layout.
            measured = width > 0
                ? BlockHeightMeasurer.measureMathRows(out.measured.mathPendingRows,
                                                      in: out.measured, blocks: blocks,
                                                      theme: currentTheme, fontScale: scale,
                                                      contentWidth: width, math: .swiftMath)
                : .empty
            // Before anything below can ask to reveal a block (landing,
            // cross-document anchor): the containers and sections of THESE
            // blocks, the reader's choices and folds carried over.
            containers.install(blocks: blocks, contentVersion: contentVersion, table: measured.table,
                               rhythm: measured.rhythm, fontScale: scale)
            headings = ToCEntry.entries(of: blocks)
            // A landing that waited for THIS parse (Source Edit saved, then
            // left before the re-parse arrived): requested in the transaction
            // that installs the blocks, so it wins over the list's own anchor
            // restore and resolves against the new ids.
            if let target = landing.blocksInstalled(blocks) {
                requestScroll(to: target, anchor: .top, animated: false)
            }
            followCrossDocumentAnchor()
            // Where the reader stopped last time — unless one of the two above
            // (or any explicit navigation before) spoke for this open: they
            // win, through `requestScroll` (`ReopenSession.navigated`).
            applyPendingReopen()
            // The find bar's matches index the PREVIOUS parse's blocks: count
            // again over these (and the measured strings just installed).
            rerunSearchAfterReparse()
            isParsing = false
        }
        .task(id: HeightsIdentity(contentVersion: contentVersion, contentWidth: contentWidth)) {
            // Covers the two cases the parse transaction can't: the first layout
            // (no width yet when the document was parsed) and every later width
            // change (window resize, sidebar toggle or drag). Zoom, theme and
            // font changes go through a re-parse, which measures inline.
            guard contentWidth > 0, !cachedBlocks.isEmpty else { return }
            guard measured.table.count != cachedBlocks.count
                    || measured.table.contentWidth != contentWidth else { return }
            let blocks = cachedBlocks
            let currentTheme = theme
            let scale = CGFloat(renderedFontScale)
            let width = contentWidth
            let version = contentVersion
            // The first table for this parse (it was parsed before the list had
            // a width): the search ran on fallback strings, re-count it on the
            // measured ones. A width-only re-measure changes no character.
            let firstTableForParse = measured.table.count != cachedBlocks.count
            // Mermaid rows: seed from the heights the WebViews actually reported,
            // so a re-measure doesn't send every diagram back to the 200 pt default.
            let seeds = heightCache.snapshot
            // Images shown before: their rows are computed at the new width.
            let imageSizes = heightCache.imageSizesSnapshot
            // The previous pass's strings, handed back so they are only re-wrapped:
            // quote and alert bodies (off-main, `measure` — not rendered from
            // their source again) and inline-math paragraphs (the main-actor
            // step — not every `$…$` segment through SwiftMath again). Safe
            // only because this task never runs across a content change — the
            // guard below drops the result if a parse landed meanwhile, and
            // everything that alters the characters (text, theme, fonts, zoom)
            // goes through a re-parse.
            let reusableStrings = measured.converted
            // Tables with formulas are built on the main actor (v1.15); the
            // same instance is re-wrapped, never re-typeset (`measureMathRows`).
            let reusableTables = measured.tables
            let raw: MeasuredBlocks = await Task.detached(priority: .userInitiated) {
                BlockHeightMeasurer.measure(blocks: blocks, theme: currentTheme, fontScale: scale,
                                            contentWidth: width, heightSeeds: seeds,
                                            imageSizes: imageSizes, reusing: reusableStrings, math: nil)
            }.value
            // A parse that landed while we were measuring owns the state now —
            // its own transaction published a matching table. A closed window
            // takes no late table either (see the parse task).
            guard !Task.isCancelled, !isClosed, version == contentVersion else { return }
            measured = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw,
                                                          blocks: blocks, theme: currentTheme,
                                                          fontScale: scale, contentWidth: width,
                                                          math: .swiftMath,
                                                          reusing: reusableStrings,
                                                          reusingTables: reusableTables)
            containers.install(blocks: blocks, contentVersion: version, table: measured.table,
                               rhythm: measured.rhythm, fontScale: scale)
            if firstTableForParse {
                rerunSearchAfterReparse()
                followCrossDocumentAnchor()
                applyPendingReopen()
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: CrossDocumentAnchors.requested)) { note in
            // `other.md#section` clicked in another window while this one shows other.md.
            guard let documentURL, note.object as? String == CrossDocumentAnchors.key(for: documentURL) else { return }
            // The link decides where this document shows: its scroll request
            // speaks for this open (a remembered place never applies after it).
            followCrossDocumentAnchor()
        }
        .onChange(of: searchText) { newValue in
            searchDebounce?.cancel()
            // Empty search is cheap and the user expects instant clear
            if newValue.isEmpty {
                searchDebounce = nil
                updateMatchResults(for: newValue, trigger: .termChanged)
                return
            }
            let work = DispatchWorkItem {
                // Nil = no keystroke waiting (`rerunSearchAfterReparse` reads it).
                searchDebounce = nil
                updateMatchResults(for: newValue, trigger: .termChanged)
            }
            searchDebounce = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
        }
        .onAppear {
            if MarkdownTheme.windowColorScheme(forThemeNamed: selectedThemeName) != nil { windowSchemeWasForced = true }
            isBundledDocument = BundledDocuments.contains(documentURL)
            // A tab shown again answers the menu at once, before its next body pass.
            commands.bind { perform($0) }
            configureEditSession()
            bindExportContext()
            if let url = documentURL {
                // Once per window: a tab shown again, or the tabs that come
                // forward while windows close at quit, add nothing, so Clear
                // Menu / "Clear list" stay cleared.
                RecentDocumentsStore.shared.noteOpened(url, window: editAccessToken)
            }
            // Where this document was left last time (once per window).
            lookUpReadingPlace()
            startWatching(location)
            // NSEvent.addLocalMonitorForEvents is GLOBAL for the app process —
            // every visible MarkdownView (one per open tab) registers its own
            // monitor, and ALL of them fire on every keypress. So we can't
            // toggle per-view state here for shortcuts that have menu equivalents
            // (⌘F, ⌘⇧T, ⌘⇧D, ⌘⇧C) — those are routed through `@FocusedValue`
            // in QuickMDApp.swift, which correctly targets the active tab.
            //
            // Only handle the search-bar-specific keys here (⌘G next match,
            // ⇧⌘G previous, Escape close), Escape for reading mode and ⌘G / ⇧⌘G
            // for the Source Edit find bar. These already gate on per-view state
            // (`isSearchVisible`, `isReadingMode`, `editSession.isActive`), so
            // inactive tabs return the event unchanged and the active tab
            // consumes it. ⌘⇧R itself is a menu shortcut, routed through
            // `@FocusedValue` like ⌘F/⌘⇧T/⌘⇧D — a monitor would toggle every
            // open tab at once.
            // Print's typing pause reads when a key last reached this window:
            // the recorder's one timestamp-only monitor goes in before the
            // first view's own, so it sees the ⌘G / Esc this one consumes.
            KeyPressRecorder.shared.install()
            // One monitor per view: an appear without a disappear in between
            // must not leave the previous one (and the view it holds) behind.
            if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
            keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                // Every tab installs one of these monitors and ALL of them see
                // every keypress. Per-view state alone is not enough to make
                // that safe for a MODE (a reader can leave reading mode on in
                // a background tab), so gate on the event's window: only the
                // tab that owns the key window handles it.
                if let hostWindow, let eventWindow = event.window, eventWindow !== hostWindow {
                    return event
                }
                if graphicPreview != nil {
                    if event.keyCode == 53 {
                        graphicPreview = nil
                        return nil
                    }
                    return event
                }
                let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)

                if editSession.isActive {
                    // ⌘G / ⇧⌘G — exactly those, not ⌥⌘G / ⌃⌘G — go to the
                    // editor's text finder (S-D6).
                    let finderFlags = flags.intersection([.command, .shift, .option, .control])
                    if finderFlags == .command || finderFlags == [.command, .shift],
                       event.charactersIgnoringModifiers?.lowercased() == "g" {
                        if finderFlags.contains(.shift) {
                            editSession.editor.findPrevious()
                        } else {
                            editSession.editor.findNext()
                        }
                        return nil
                    }
                    // Escape: in a text view (the editor, or the find bar's
                    // field editor) it is theirs — the editor reports it to the
                    // session, the field closes the bar. With the focus
                    // anywhere else (a banner or sidebar button, nothing) the
                    // session gets it here, so Esc works wherever focus is —
                    // and never reaches Reading Mode or the search first.
                    if event.keyCode == 53 {
                        let responder = event.window?.firstResponder ?? hostWindow?.firstResponder
                        if !(responder is NSText) {
                            editSession.escape()
                            return nil
                        }
                    }
                    return event
                }

                if flags.contains(.command) && event.charactersIgnoringModifiers == "g" {
                    if isSearchVisible {
                        if flags.contains(.shift) {
                            navigateMatch(forward: false)
                        } else {
                            navigateMatch(forward: true)
                        }
                        return nil
                    }
                }
                if event.keyCode == 53 {  // Escape
                    // Search first: with both open, Escape is the reader asking
                    // to dismiss the thing they opened last, and the search bar
                    // is the only one of the two they can open from inside
                    // reading mode.
                    if isSearchVisible {
                        isSearchVisible = false
                        searchText = ""
                        return nil
                    }
                    if isReadingMode {
                        setReadingMode(false)
                        return nil
                    }
                }
                return event
            }
        }
        .onDisappear {
            stopDocumentServices()
        }
        // The window's `willClose`: the reading place is stored inside the
        // post, while the list and the blocks are all there; then, after the
        // post, the document goes (the order: `DocumentWindowClosing`).
        .modifier(DocumentWindowClosing(window: { hostWindow },
                                        beforeRelease: { readerLeaves(at: .windowCloses) },
                                        onClose: { releaseClosedDocument() }))
        #if APPSTORE
        // Rating prompt (App Store build only): counts this window's open once
        // its first parse landed (`contentVersion` only grows — reloads, zoom
        // and theme changes don't count again) and may ask after 60 s of
        // display. Not while Source Edit is up; never for Help ▸
        // Acknowledgements (not counted, not asked over).
        .modifier(ReviewPromptTrigger(isRendered: contentVersion > 0,
                                      isEditing: editSession.isActive,
                                      isBundledDocument: isBundledDocument,
                                      window: hostWindowRef))
        #else
        // Weekly update check: nothing of it before the document has been on
        // screen for a moment, so the launch stays what it was.
        .task(id: contentVersion > 0) {
            guard contentVersion > 0, (try? await Task.sleep(nanoseconds: 2_000_000_000)) != nil else { return }
            UpdateCheck.shared.documentDrawn(in: editAccessToken)
        }
        #endif
    }

    // MARK: - Closing

    /// What runs only while the view is shown: the key monitor, the file
    /// watcher, the preview's timers, the edit session's and the export
    /// context's closures. Each of them captures the view — and with it every
    /// @State storage of the document — from a place that outlives the window
    /// (the process-wide monitor list, a dispatch source). On disappear (a tab
    /// selected away; `onAppear` starts them again) and at close, which posts
    /// no disappear.
    private func stopDocumentServices() {
        commands.unbind()
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        fileWatcher?.stop()
        fileWatcher = nil
        previewScheduler.cancel()
        // A footnote landing's fade: nothing scheduled outlives the
        // window or a tab selected away.
        landingMark.cancel()
        SandboxAccessManager.shared.setEditing(location?.contentURL, window: editAccessToken, false)
        releaseEditSession()
        exportContext.unbind()
    }

    /// The window closed (`DocumentWindowClosing`). Stops what runs and drops
    /// the document's content, so that whatever still holds this view — what
    /// SwiftUI keeps of a closed window, a menu item it cached — holds nothing
    /// big; `isClosed` then takes the list, its rows and the tasks away.
    /// `currentText` stays: it is the document's own text, which SwiftUI's
    /// document holds anyway.
    private func releaseClosedDocument() {
        guard !isClosed else { return }
        stopDocumentServices()
        heightCache.removeAll()
        linkTargets.removeAll()
        cachedBlocks = []
        containers = DocumentContainers()
        textBlockMeta = [:]
        measured = .empty
        headings = []
        matchBlockIds = []
        installedText = nil
        preview = SideBySidePreview()
        landing.cancel()
        history = NavigationHistory()
        graphicPreview = nil
        isClosed = true
        // The document has left the controller by now: an access the opener
        // started through the own recent list goes once no open document
        // shows its file (the sandboxed build; nothing held otherwise). This
        // document's file was shown: an open of it is no longer in flight.
        RecentFileAccess.shared.documentClosed(documentURL)
        #if !APPSTORE
        UpdateCheck.shared.documentClosed(in: editAccessToken)
        #endif
    }

    // MARK: - Menu commands

    /// What a menu command (`DocumentCommand`, through `commands`) does here.
    private func perform(_ command: DocumentCommand) {
        switch command {
        case .find:
            findCommand()
        case .toggleContents:
            setSidebar(\.contents, shown: !shownSidebars.contents)
        case .copyMarkdown:
            copyToClipboard(currentText)
        case .openInExternalEditor:
            openInExternalEditor()
        case .reload:
            reloadManually()
        case .toggleDocumentList:
            setSidebar(\.documentList, shown: !shownSidebars.documentList)
        case .zoom(let zoom):
            applyZoom(zoom)
        case .toggleReadingMode:
            toggleReadingMode()
        case .foldAll(let foldAll):
            applyFoldAll(foldAll)
        case .navigate(let direction):
            navigate(direction)
        case .toggleSourceEdit:
            toggleSourceEdit()
        case .toggleSideBySide:
            toggleSideBySide()
        case .saveSource:
            editSession.save()
        case .discardSourceChanges:
            editSession.discardChanges()
        }
    }

    // MARK: - Auto-Reload & External Editor

    /// Auto-reload: watch this document's text file and refresh on save.
    /// Silent by default — pro users expect the viewer to be current. Replaces
    /// any watcher bound to a previous path (the document was moved or
    /// renamed). A TextBundle's package is watched too, and its text file
    /// picked again when it goes (`DocumentFileWatch`); never while Source
    /// Edit owns the file.
    private func startWatching(_ location: DocumentLocation?) {
        fileWatcher?.stop()
        fileWatcher = nil
        guard let location else { return }
        let watcher = DocumentFileWatch()
        watcher.onChange = { reloadFromDisk($0) }
        watcher.onFileMissing = {
            fileProblem = .missing
            withAnimation(.easeInOut(duration: 0.2)) { fileMissing = true }
        }
        watcher.onFileUnreadable = {
            fileProblem = .unreadable
            withAnimation(.easeInOut(duration: 0.2)) { fileMissing = true }
        }
        watcher.onLocationChange = { picked in
            textFileName = picked.textFileName
            editSession.environment.location = picked
        }
        watcher.mayRepick = { !editSession.isActive }
        // Before `start`: a pick made inside it reads this watcher.
        fileWatcher = watcher
        watcher.start(location)
    }

    /// What `reloadFromDisk` found — the ⌘R toast reports it.
    private enum DiskReload { case changed, unchanged, unreadable, ownedBySession }

    /// Re-reads the watched file and swaps the displayed text if it changed.
    /// Same decode + line-ending normalization as the initial document load.
    /// `location`: the one the watcher reports (it may have just picked a new
    /// text file); else this view's.
    @discardableResult
    private func reloadFromDisk(_ location: DocumentLocation? = nil) -> DiskReload {
        guard let reloaded = location ?? self.location else { return .unreadable }
        let url = reloaded.contentURL
        // Every reload, reading or editing: this window's local pictures look
        // again (one `stat` each when nothing changed;
        // `ImageLoader.picturesMayHaveChanged`), addressed by the folder they
        // resolve from (a re-picked text file keeps it), so every window on
        // that folder looks again. While Source Edit owns the file that
        // includes the echo of the window's own save: another program that
        // writes the SAME text (a generator re-run that also redrew a
        // picture) is indistinguishable from the echo (the session commits
        // nothing for either), and skipping it left the old picture in the
        // side-by-side preview, in the rows under the editor, after Done and
        // in other windows on the folder. The echo costs
        // one `stat` per picture row and nothing else: a look never raises
        // the folder panel (`PictureViewTests.testALookAgainNeverAsksForFolderAccess`).
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: reloaded.baseFolder)
        if editSession.isActive {
            // The session reads the disk itself and keeps the rendered text
            // equal to it through `commitText` (S-D9) — or shows the banner
            // when the buffer holds unsaved text. Touching `currentText` here
            // would race it.
            editSession.diskDidChange()
            if fileMissing && FileManager.default.fileExists(atPath: url.path) {
                withAnimation(.easeInOut(duration: 0.2)) { fileMissing = false }
            }
            return .ownedBySession
        }
        // Only the read can fail: decoding falls back to Latin-1.
        guard let data = try? Data(contentsOf: url),
              let decoded = MarkdownDocument.decode(data) else { return .unreadable }
        let text = MarkdownDocument.normalizeLineEndings(decoded)
        let changed = text != currentText
        if changed {
            currentText = text
        }
        if fileMissing {
            withAnimation(.easeInOut(duration: 0.2)) { fileMissing = false }
        }
        return changed ? .changed : .unchanged
    }

    /// ⌘R / the reload pill: re-read the file now, and restart the watcher in
    /// case it lost track of the file (some volumes and save strategies never
    /// deliver an event). Not while Source Edit shows — the session owns the
    /// disk then.
    private func reloadManually() {
        guard !editSession.isActive, let location else { return }
        // Watch first, then read: a write landing in between is caught by the
        // new watcher (at worst one more reload that finds nothing new). For a
        // missing file the watcher shows the banner and polls for its return
        // (a TextBundle's text file that went away is picked again there).
        startWatching(location)
        let current = fileWatcher?.location ?? location
        guard FileManager.default.fileExists(atPath: current.contentURL.path) else { return }
        switch reloadFromDisk(current) {
        case .changed: showToast(L10n.tr("Reloaded"))
        case .unchanged: showToast(L10n.tr("Reloaded \u{00B7} no changes"))
        case .unreadable: showToast(L10n.tr("Couldn't read the file"))
        case .ownedBySession: break
        }
    }

    /// ⌘E — hand the document off to the user's configured editor, at the line
    /// the reader is at when that editor documents a line link (v1.11 E-D1).
    private func openInExternalEditor() {
        // Two editors on one file: not while Source Edit is showing. Never a
        // document inside the app's bundle (the menu item is disabled too).
        // The text file: an editor gets `text.md`, never a TextBundle's
        // folder, and its line link carries that file's path.
        guard !editSession.isActive, !isBundledDocument, let url = location?.contentURL else { return }
        let line = readingPosition.editorLine()
        if let result = ExternalEditorManager.openInEditor(url, line: line) {
            showToast(ExternalEditorManager.toastText(for: result))
        }
    }

    // MARK: - Source Edit (v1.12)

    /// Hands the session what it needs from this view. The closures capture
    /// the view — and with it the @StateObject's storage, a cycle — so they
    /// are dropped in `onDisappear` (`releaseEditSession`) and set again here.
    /// Nothing that saves depends on them: a save uses `location` (its text
    /// file) and the window the close guard hands in (or the text view's own
    /// window).
    private func configureEditSession() {
        editSession.environment = SourceEditSession.Environment(
            location: location,
            window: { hostWindow },
            renderedText: { currentText },
            commitText: { text in
                if !SourceEditSession.isSameText(text, currentText) { currentText = text }
                // The preview compares the buffer with the saved text: a new
                // saved text (Save, an external change) can end it or start it.
                previewScheduler.flush()
            },
            toast: { showToast($0) },
            bufferChanged: {
                // Per keystroke: a timer re-armed, nothing copied.
                if isSideBySideShowing { previewScheduler.bufferChanged(length: editSession.editor.length) }
            },
            bufferReplaced: { previewScheduler.flush() }
        )
        previewScheduler.publish = { refreshPreview() }
        editSession.editor.onFindBarHeightChange = { height in
            // Reported from the scroll view's `tile()`, i.e. inside an AppKit
            // layout pass: published on the next turn, not during it.
            DispatchQueue.main.async { editorFindBarHeight = height }
        }
    }

    private func releaseEditSession() {
        editSession.environment = SourceEditSession.Environment(location: location)
        editSession.editor.onFindBarHeightChange = nil
        previewScheduler.publish = {}
    }

    /// ⌥⌘E, File ▸ Edit Source / Done Editing, the Edit pill. Entering starts
    /// at the source line being read — the selection's first row, else the
    /// top visible row (`editorLine()` is 1-based, the session 0-based).
    /// `sideBySide`: enter with the preview beside the editor (⌥⇧⌘E).
    private func toggleSourceEdit(sideBySide: Bool = false) {
        if editSession.isActive {
            editSession.requestLeave()
            return
        }
        enterSourceEdit(atLine: readingPosition.editorLine().map { $0 - 1 }, sideBySide: sideBySide,
                        folderAsked: false)
    }

    /// One attempt to enter as the reader asked; what follows a refusal is
    /// `SourceEditEntry`'s. `folderAsked`: this press already asked for the
    /// document's folder (1.18.1), so a refusal now is said, never a second
    /// panel.
    private func enterSourceEdit(atLine line: Int?, sideBySide: Bool, folderAsked: Bool) {
        // A document inside the app's bundle is never edited (its menu items
        // are disabled and it has no Edit pill; this covers every other path).
        guard graphicPreview == nil, !isBundledDocument else { return }
        // Side by side refuses BEFORE entering when the screen has no room.
        let fit = sideBySide ? columnFloor.sideBySideEntryFit() : .fits
        if fit == .tooNarrow {
            showToast(Self.tooNarrowMessage)
            return
        }
        // A rendered selection whose text is literally in its source lines is
        // selected in the editor (S-D14b); otherwise the caret goes to the line.
        let refusal = editSession.enter(atLine: line, selection: { readingPosition.selectionHint() })
        switch SourceEditEntry.next(after: refusal, folderAsked: folderAsked) {
        case .entered:
            break
        case .say(let message):
            showToast(message)
            return
        case .askForFolder:
            askForFolderThenEnter(atLine: line, sideBySide: sideBySide)
            return
        case .enterAgain, .nothing:
            return
        }
        isSideBySide = sideBySide
        // The editor alone never joins a grown group's side-by-side tabs.
        if let fit = SideBySideLayout.fitToApply(enteringSideBySide: sideBySide, fit) {
            columnFloor.applySideBySideFit(fit)
        }
        // A landing still waiting for a parse belongs to the previous session.
        landing.cancel()
        isSearchVisible = false
        searchText = ""
        editSession.focusEditor()
    }

    /// The sandbox lets this window read its document but not write it
    /// (1.18.1: reached through a read-only bookmark). The reader pressed to
    /// edit, so the document's folder is asked for (explicit, through the
    /// broker: once per folder, never inside a package), then the editor
    /// opens as they asked. Declined: nothing. Another folder granted: "no
    /// access to the folder of …", naming the document as the panel did
    /// (`SourceEditEntry`).
    private func askForFolderThenEnter(atLine line: Int?, sideBySide: Bool) {
        guard let location else { return }
        let documentName = location.documentURL.lastPathComponent
        Task { @MainActor in
            let answer = await SandboxAccessManager.shared.requestEditAccess(
                forFileAt: location.contentURL, documentName: documentName)
            switch SourceEditEntry.next(after: answer, documentName: documentName) {
            case .enterAgain:
                // The window may have closed, or editing begun, meanwhile.
                guard !isClosed, hostWindow != nil, !editSession.isActive else { return }
                enterSourceEdit(atLine: line, sideBySide: sideBySide, folderAsked: true)
            case .say(let message):
                showToast(message)
            case .entered, .askForFolder, .nothing:
                return
            }
        }
    }

    /// ⌥⇧⌘E, File ▸ Edit Side by Side / Editor Only, the Side by Side pill,
    /// Option-click on Edit. Editing: flips the layout (not while a prompt is
    /// up — beeps). Reading: enters Source Edit side by side.
    private func toggleSideBySide() {
        guard editSession.isActive else {
            toggleSourceEdit(sideBySide: true)
            return
        }
        guard editSession.mayChangeLayout() else { return }
        if !isSideBySide {
            let fit = columnFloor.sideBySideEntryFit()
            if fit == .tooNarrow {
                showToast(Self.tooNarrowMessage)
                return
            }
            columnFloor.applySideBySideFit(fit)
        }
        isSideBySide.toggle()
        if isSideBySide {
            // Recomputed from the buffer now (or when the running parse lands).
            previewScheduler.flush()
        } else {
            // Cleared at once, never after a running parse.
            previewScheduler.hide()
            endSideBySideGrowth()
        }
        editSession.focusEditor()
    }

    static var tooNarrowMessage: String { L10n.tr("Window too narrow for side by side") }

    /// What only this window knows of its sidebars
    /// (`ColumnFloorController`): whether its document has headings (unknown
    /// until the first parse lands), Reading Mode, side by side.
    private var floorState: ColumnFloor.WindowState {
        ColumnFloor.WindowState(headings: contentVersion == 0 ? .unknown : headings.isEmpty ? .none : .some,
                                readingMode: readingMode, isSideBySide: isSideBySideShowing)
    }

    /// Side by side ended in this tab (toggled off, the session left): the
    /// group gets its width back if no other tab shows side by side and the
    /// user did not resize it meanwhile (`SideBySideGrowthState`).
    private func endSideBySideGrowth() {
        guard let window = hostWindow else { return }
        WindowSizeMemory.sideBySideDidEnd(window)
    }

    /// The ONE place the preview is decided (`SideBySidePreview`), reached
    /// through `previewScheduler`: typing (debounced), replacements of the
    /// buffer or the saved text, toggling and leaving (at once, or as soon
    /// as the running parse lands).
    private func refreshPreview() {
        var next = preview
        if next.refresh(isShowing: isSideBySideShowing, buffer: { editSession.editor.text },
                        rendered: currentText) {
            preview = next
        }
    }

    /// The session left (Done, Esc, the command; after Save or Don't Save).
    /// The list gets the keyboard back; if the session saved or the caret
    /// moved off the entry line, the list lands on the block holding the
    /// caret's line — against the blocks of the CURRENT text (S-D10).
    private func didLeaveSourceEdit(_ leave: SourceEditSession.LeaveInfo) {
        documentFocusRequest += 1
        // Unsaved text is gone with the editor: back to the saved text first,
        // so the landing below waits for (or finds) the saved parse. Cleared
        // at once, never after a running parse: re-entering side by side
        // while it runs must not bring the left-over text back. (The list
        // already renders `currentText` — `renderedSource` ignores the
        // preview once the session is inactive.)
        previewScheduler.hide()
        endSideBySideGrowth()
        // `==`, as `DocumentIdentity` compares: text it calls equal is never
        // re-parsed, so waiting for a parse of it would wait forever.
        let current = installedText.map { $0 == currentText } ?? false
        if let target = landing.leave(leave, installedBlocksAreCurrent: current, blocks: cachedBlocks) {
            requestScroll(to: target, anchor: .top, animated: false)
        }
    }

    /// ⌘F: the editor's find bar while editing (S-D6), the search bar otherwise.
    private func findCommand() {
        if editSession.isActive {
            editSession.editor.showFind()
        } else {
            toggleSearch()
        }
    }

    /// A ToC click or an in-document link. While editing, the EDITOR scrolls
    /// to the heading's source line (S-D13) — under the editor alone best
    /// effort until the next save (the headings come from the saved parse)
    /// and the hidden list stays where the reader was; side by side the
    /// headings are the preview's (the buffer's) and the preview scrolls too.
    /// `isJump`: the reader's own jump, which Go ▸ Back returns from;
    /// false for a cross-document open.
    private func selectHeading(_ targetId: String, animated: Bool = true, isJump: Bool) {
        if editSession.isActive {
            if let entry = headings.first(where: { $0.id == targetId }) {
                editSession.editor.scroll(toLine: entry.sourceLine)
            }
            guard isSideBySide else { return }
        }
        // A heading inside a quote or an alert (1.17): a line of the quote's
        // row, its line brought to the top (`FootnoteAim.heading`).
        if let quoted = QuotedHeadings.split(targetId) {
            if isJump { recordJump(to: quoted.block, aim: .heading(quoted.index)) }
            requestScroll(to: quoted.block, anchor: .footnote(.heading(quoted.index)), animated: animated)
            return
        }
        if isJump { recordJump(to: targetId) }
        requestScroll(to: targetId, anchor: .top, animated: animated)
    }

    // MARK: - Go ▸ Back / Forward (v1.17)

    /// A Contents click or an in-document link to `targetId`, about to
    /// scroll: remembered with where the reader is NOW — the place is asked
    /// for here, once, never per scroll (`NavigationHistory.recordJump`).
    /// Nothing while Source Edit is active (Back is off then; the editor
    /// scrolls, and side by side the preview shows unsaved text). A
    /// ⌘-click, a click and the keyboard reach here alike: every one of them
    /// is the same Contents action or the same link handler.
    private func recordJump(to targetId: String, aim: FootnoteAim? = nil) {
        guard !editSession.isActive else { return }
        history.recordJump(toBlock: targetId, in: cachedBlocks, from: readingPosition,
                           fontScale: CGFloat(renderedFontScale), aim: aim)
    }

    /// What the Go menu may do in this tab now: off while Source Edit is
    /// active and while the picture / diagram preview covers the document.
    private var navigationMenuState: NavigationMenuState {
        NavigationMenuState(history: history, isEditing: editSession.isActive, isCovered: graphicPreview != nil)
    }

    /// Go ▸ Back / Forward (⌘[ / ⌘]). Gated by the menu's own state (a stale
    /// key equivalent does nothing). The place is found in the parse shown
    /// now and gone to by an ordinary scroll request — animated, as the jump
    /// was — so a folded section or a closed `<details>` holding it opens on
    /// the way (`requestScroll`). Beeps when no entry in that direction can
    /// be found any more (the history dropped them).
    private func navigate(_ command: NavigationCommand) {
        guard navigationMenuState.allows(command) else { return }
        // The heights of the layout shown now: a place read at another zoom
        // or width lands on the same line of its block. The space above a
        // block is the list's: the shown pair (a fold before it changes the
        // pair), the parse's pair for a block the landing reveals (it lands
        // among its own neighbours again).
        let table = measured.table
        let measuredNow = table.count == cachedBlocks.count
        guard let landing = history.go(command, in: cachedBlocks, blockHeight: { row in
                  measuredNow && row < table.heights.count ? table.heights[row] : nil
              }, gapAbove: { listGapAbove(documentRow: $0) }),
              landing.row < cachedBlocks.count else {
            NSSound.beep()
            return
        }
        // Forward to a footnote link's target aims at its line again.
        let anchor = landing.aim.map(VirtualBlockList.Anchor.footnote) ?? .init(landing.target)
        requestScroll(to: cachedBlocks[landing.row].id, anchor: anchor, animated: true)
    }

    /// The fragment of an `other.md#section` link that opened (or brought
    /// forward) this document, followed like an in-document link — once the
    /// list has a height table for these blocks: a scroll request before that
    /// finds no row and is dropped, so a new window waits for its first
    /// layout (parse transaction or the first heights task). A freshly opened
    /// window jumps without animation. Not a jump of THIS window's reader:
    /// Go ▸ Back has nothing to return to here. True when a fragment was
    /// taken (it wins over the place the reader stopped at).
    @discardableResult
    private func followCrossDocumentAnchor() -> Bool {
        guard !cachedBlocks.isEmpty, measured.table.count == cachedBlocks.count,
              let fragment = CrossDocumentAnchors.shared.take(for: documentURL) else { return false }
        followAnchor(fragment, animated: false, isJump: false)
        return true
    }

    // MARK: - Reopen where the reader stopped (v1.17)

    /// Once per window, at its first appearance: the place this document
    /// was left at, looked up AT ONCE under the file's own spelling without
    /// touching the disk (for a path with no symlink in it, in its own
    /// letter case — what Finder, the Dock, Open… and Open Recent hand over
    /// — that is the canonical key in the list's spelling), then the
    /// canonical key resolved off the main thread, which confirms it or
    /// names an alias (`ReopenSession`). The open never waits for it
    /// (constraint 27).
    private func lookUpReadingPlace() {
        guard readingPlaceURL == nil, let url = documentURL else { return }
        // Known to the store at once: a clear before the key comes refuses
        // this window too.
        ReadingPlacesStore.shared.windowOpened(editAccessToken)
        let fastKey = ReadingPlaces.key(for: url, canonicalPath: nil)
        reopen.opened(fastKey: fastKey, entry: ReadingPlacesStore.shared.entry(for: url, key: fastKey))
        resolveReadingPlaceKey(for: url)
        applyPendingReopen()
    }

    /// Resolves the canonical key of `url` (`ReadingPlacesStore.resolveKey`,
    /// its own queue). A key confirmed before (the file was renamed or moved
    /// while open) hands its place to the new key — one key per file.
    private func resolveReadingPlaceKey(for url: URL) {
        let previous = reopen.awaitKey()
        readingPlaceURL = url
        ReadingPlacesStore.resolveKey(of: url) { key in
            // A rename since: that resolution owns the key.
            guard readingPlaceURL == url else { return }
            if let previous, previous != key { ReadingPlacesStore.shared.move(from: previous, to: key) }
            reopen.keyResolved(key) { ReadingPlacesStore.shared.entry(for: url, key: $0) }
            ReadingPlacesStore.shared.window(editAccessToken, hasKey: key)
            applyPendingReopen()
        }
    }

    /// Puts the reader back at the remembered place at the one moment
    /// the list first shows this document's content — its first height
    /// table in a VISIBLE window (the parse transaction or the first heights
    /// task landed, the window became known, key or visible: a background
    /// tab restored at launch is shown). `ReopenSession.contentShown`
    /// decides, once: nothing when an explicit navigation spoke for this
    /// open (a `#fragment`, a Source Edit landing, a search, a Contents
    /// click, a link — sticky, however late the key came), while editing,
    /// or when the reader has moved; else one resolve, one scroll request,
    /// not animated. No match in the file as it is now: the top.
    private func applyPendingReopen() {
        guard !reopen.hasShownContent, !cachedBlocks.isEmpty, measured.table.count == cachedBlocks.count,
              hostWindow?.isVisible == true else { return }
        guard let entry = reopen.contentShown(isEditing: editSession.isActive, readerMoved: {
            readingPosition.place().map { !ReadingPlaces.isAtTheVeryTop($0) } ?? false
        }) else { return }
        var work = 0
        guard let found = ReadingPlaces.resolve(entry, in: cachedBlocks, work: &work),
              found.row < cachedBlocks.count else { return }
        // Inside the block a share, which the list keeps until the block's
        // real height is known (an image still loading).
        let target = ReadingPlaces.target(of: entry, gapAbove: listGapAbove(documentRow: found.row) ?? 0)
        requestScroll(to: cachedBlocks[found.row].id, anchor: .init(target), animated: false, isReopen: true)
    }

    /// The space above the parse's row `row` as the list lays it out now:
    /// the shown pair (a fold or a closed `<details>` before it changes the
    /// pair), the parse's own pair for a block a landing reveals (it lands
    /// among its own neighbours again). Nil before the first height table.
    private func listGapAbove(documentRow row: Int) -> CGFloat? {
        let table = measured.table
        guard table.count == cachedBlocks.count, row >= 0, row < table.count else { return nil }
        if let shown = containers.presentation, let listRow = shown.shownRow(ofDocumentRow: row) {
            return shown.table.spacing(listRow)
        }
        return table.spacing(row)
    }

    /// The reader leaves the document (the window resigns key — a tab
    /// deselected too —, the app resigns active or hides, the window closes,
    /// the app terminates): its place is read from the list NOW and handed
    /// to the store, which stores it for the next opening (written only
    /// when it changed) unless a clear or this file's row remove refused
    /// this window since it opened (`ReadingPlacesStore.readerLeaves`). A
    /// place only from a visible, laid-out list showing the saved text
    /// (`place()` is nil otherwise), never while Source Edit is active (the
    /// list is not what the reader is reading then) and never before a
    /// remembered place was put back (the top the document opened at is not
    /// where they stopped).
    private func readerLeaves(at point: ReadingPlacesStore.SavePoint) {
        guard let url = documentURL else { return }
        let mayTell = reopen.maySave && readingPlaceURL == url
            && !editSession.isActive && !cachedBlocks.isEmpty && measured.table.count == cachedBlocks.count
            && installedText == currentText
        let place = mayTell ? readingPosition.place() : nil
        ReadingPlacesStore.shared.readerLeaves(editAccessToken, url: url, place: place, at: point)
    }

    // MARK: - Block Rendering

    /// `blockView(for:)` plus the environment the block views would otherwise
    /// lose by being hosted in an `NSHostingView` inside a table cell.
    ///
    /// `NSViewRepresentable` is an environment boundary: nothing applied to the
    /// SwiftUI tree AROUND `VirtualBlockList` reaches the views inside its cells.
    /// The link action matters — any SwiftUI `Text` with a Foundation `.link`
    /// attribute inside a cell is opened by SwiftUI through `openURL`; without
    /// this it would bypass `handleLinkActivation` (relative paths unresolved,
    /// `.md` files opened by whatever app claims them, no confirmation for
    /// exotic schemes). The NSTextView-backed rows (text, headings, tables
    /// since v1.13) open links through their delegate's `onLink` instead.
    private func hostedBlockView(for block: MarkdownBlock) -> some View {
        blockView(for: block)
            .environment(\.openURL, OpenURLAction { url in
                handleLinkActivation(url)
                return .handled
            })
    }

    /// Opens the window-filling image / diagram preview. Focus rings are drawn
    /// by AppKit above every view, so a focused control under the overlay (the
    /// sidebar collapse button is the first responder after launch with
    /// keyboard navigation on) would keep its ring visible through the
    /// preview — drop first responder before covering the document.
    private func presentGraphicPreview(_ preview: GraphicPreview) {
        hostWindow?.makeFirstResponder(nil)
        graphicPreview = preview
    }

    @ViewBuilder
    private func blockView(for block: MarkdownBlock) -> some View {
        #if DEBUG
        let _ = viewSignpost.emitEvent("blockView", "id=\(block.id, privacy: .public)")
        #endif
        let focusedOcc = (block.id == focusedBlockId) ? focusedOccInBlock : nil
        let scale = CGFloat(renderedFontScale)
        // A block its list item owns starts at the item's text: the row is
        // padded by `listInset` (`BlockLayout.ListInset`), and a view that
        // sizes itself to the column (a picture, a diagram, the summary's
        // control) gets the column the measurer measured it in — both from
        // the width the installed table was measured at, never the live
        // width, which runs ahead of the table while it is re-measured. A
        // block at the margin (every block outside a list) keeps the live
        // width it always had.
        let listInset = BlockLayout.ListInset.leading(listIndent: block.listIndent,
                                                      contentWidth: measured.table.contentWidth)
        let measuredColumn = measured.table.contentWidth - listInset
        let column = listInset > 0 ? measuredColumn : contentWidth
        let view = Group {
            switch block.content {
            case .text(let attributedString):
                // hasInlineMath is precomputed at parse time (see textBlockMeta).
                // TextBlockView handles search highlighting (temporaryAttributes)
                // and inline math (NSTextAttachment) natively.
                let text = TextBlockView(
                    blockId: block.id,
                    attributed: attributedString,
                    hasInlineMath: textBlockMeta[block.id]?.hasInlineMath ?? false,
                    theme: theme,
                    fontScale: scale,
                    contentVersion: contentVersion,
                    searchTerm: searchText,
                    focusedOccurrence: focusedOcc,
                    // D12 — the measurer already built this string to size the
                    // row; nil until the document has been measured.
                    preconverted: measured.converted[block.id],
                    onLink: { handleLinkActivation($0) },
                    toggleToolTip: block.opensContainer.map { container in
                        { url in
                            HTMLBlockSyntax.toggledContainer(url) == container.id
                                ? ContainerDisclosureControl.toolTip(isOpen: containers.isOpen(container)) : nil
                        }
                    }
                )
                if let container = block.opensContainer {
                    // A `<details>` summary: the caption padded by the
                    // control's column — the width the measurer wrapped it
                    // at, from the same function — and the control laid OVER
                    // that column. An overlay, not an HStack sibling: an
                    // HStack re-negotiates a representable's width every
                    // pass (constraints, "Scroll freeze" rule 4), and an
                    // overlay cannot make the row taller than measured. A
                    // click on the caption toggles too, through its link.
                    let control = BlockLayout.ContainerSummary.controlColumnWidth(
                        contentWidth: measuredColumn, fontScale: scale)
                    text
                        .padding(.leading, control)
                        .overlay(alignment: .topLeading) {
                            ContainerDisclosureControl(
                                isOpen: containers.isOpen(container),
                                caption: DocumentContainers.spokenCaption(
                                    shown: measured.converted[block.id], rendered: attributedString,
                                    fallback: MarkdownBlockParser.defaultSummary(of: container.kind)),
                                theme: theme, fontScale: scale, width: control,
                                firstLineInkTop: summaryFirstLineInkTop(block, container)) {
                                toggleContainer(container.id)
                            }
                        }
                } else {
                    text
                }

            case .table(let headers, let rows, let alignments, let style):
                // One NSTextView over the measurer's own `TableText` (v1.13
                // TS-D1/TS-D3) — an `.exact` row like the text kinds.
                TableTextBlockView(headers: headers, rows: rows, alignments: alignments, style: style, theme: theme,
                                   fontScale: scale, searchText: searchText, focusedOccurrence: focusedOcc,
                                   preconverted: measured.tables[block.id],
                                   onLink: { handleLinkActivation($0) })
                    .padding(.vertical, Metrics.tableOuterVerticalPadding)

            case .codeBlock(let code, let language):
                // The copy button's toast belongs to THIS tab: a closure, not a
                // notification every open document would observe.
                CodeBlockView(code: code, language: language, theme: theme,
                              fontScale: scale, searchText: searchText, focusedOccurrence: focusedOcc,
                              onCopy: { copyCode($0) })
                    .padding(.vertical, Metrics.codeOuterVerticalPadding)

            case .image(let url, let alt, let width, let link):
                ImageBlockView(url: url, alt: alt, width: width, link: link, theme: theme, documentURL: location?.contentURL,
                               fontScale: scale, contentWidth: column, heightCache: heightCache,
                               alignment: block.drawnAlignment,
                               onEnlarge: presentGraphicPreview, onLink: { handleLinkActivation($0) })
                    .padding(.vertical, Metrics.imageOuterVerticalPadding)

            case .imageRow(let images):
                // Captions (O28) are text views of the window, with the row's
                // share of Find's highlights.
                ImageRowView(images: images, theme: theme, documentURL: location?.contentURL, fontScale: scale,
                             contentWidth: column, heightCache: heightCache, alignment: block.drawnAlignment,
                             onEnlarge: presentGraphicPreview, onLink: { handleLinkActivation($0) },
                             blockId: block.id, contentVersion: contentVersion,
                             searchTerm: searchText, focusedOccurrence: focusedOcc) { _, caption, focused in
                    RowCaptionView(attributed: caption, searchTerm: searchText, focusedOccurrence: focused,
                                   onLink: { handleLinkActivation($0) })
                }
                .padding(.vertical, Metrics.imageOuterVerticalPadding)

            case .blockquote(let content, let level):
                BlockquoteView(blockId: block.id, content: content, level: level, listInset: listInset,
                               theme: theme, fontScale: scale, contentVersion: contentVersion,
                               searchText: searchText, focusedOccurrence: focusedOcc,
                               preconverted: measured.converted[block.id],
                               onLink: { handleLinkActivation($0) })

            case .alert(let kind, let content):
                AlertBlockView(blockId: block.id, kind: kind, content: content, theme: theme,
                               fontScale: scale, contentVersion: contentVersion,
                               searchText: searchText, focusedOccurrence: focusedOcc,
                               preconverted: measured.converted[block.id],
                               onLink: { handleLinkActivation($0) })
                    .padding(.vertical, Metrics.alertOuterVerticalPadding)

            case .heading(let level, let title, _):
                HeadingBlockView(
                    id: block.id,
                    level: level,
                    title: title,
                    theme: theme,
                    fontScale: scale,
                    contentVersion: contentVersion,
                    searchText: searchText,
                    focusedOccurrence: focusedOcc,
                    onLink: { handleLinkActivation($0) },
                    onCopySection: {
                        if let entry = headings.first(where: { $0.id == block.id }) {
                            copySection(entry)
                        }
                    },
                    isReadingMode: isReadingMode,
                    opensSection: block.sectionLevel != nil,
                    itemHeading: block.itemHeading,
                    // A chevron only where the section holds something.
                    fold: containers.canFold(blockId: block.id)
                        ? HeadingBlockView.Fold(isFolded: containers.isFolded(blockId: block.id),
                                                toggle: { toggleFold(block.id) })
                        : nil,
                    alignment: block.drawnAlignment
                )

            case .mathBlock(let latex):
                // The column its row was measured in (under a list item, the
                // item's), as data: the view draws the measured layout.
                MathBlockView(latex: latex, theme: theme, fontScale: scale, columnWidth: measuredColumn)
                    .padding(.vertical, Metrics.mathOuterVerticalPadding)

            case .svgImage(let source):
                SVGBlockView(source: source, theme: theme, fontScale: scale,
                             contentWidth: column, onEnlarge: presentGraphicPreview)
                    .padding(.vertical, Metrics.imageOuterVerticalPadding)

            case .mermaidDiagram(let source):
                MermaidBlockView(blockId: block.id, source: source, theme: theme,
                                 heightCache: heightCache, fontScale: scale,
                                 contentWidth: column,
                                 onEnlarge: presentGraphicPreview)
                    .id("\(block.id)|\(scale)|\(column)|\(theme.isDark)")
                    .padding(.vertical, Metrics.mermaidOuterVerticalPadding)
            }
        }

        view
            .padding(.leading, listInset)
            .id(block.id)
    }

    // MARK: - HTML containers (`<details>`)

    /// Opens or closes container `id` of the current parse (its control, its
    /// caption's link): the presentation is rebuilt once, here, and the list
    /// reinstalls its rows or redraws them (`BlockListUpdate`).
    private func toggleContainer(_ id: Int) {
        containers.toggle(id)
    }

    /// Folds or unfolds the section under heading `blockId` (its chevron):
    /// view state of this window only — side by side too, where the
    /// preview re-parses keep it by the heading's id. The presentation is
    /// rebuilt once, here; the list reinstalls its rows and keeps the
    /// reader's place by block id (`BlockListUpdate`).
    private func toggleFold(_ blockId: String) {
        containers.toggleFold(blockId: blockId)
    }

    /// What the View menu's fold commands may do in this tab now.
    private var foldMenuState: FoldMenuState {
        FoldMenuState(canFoldAll: containers.folds.canFoldAll, hasFolds: containers.folds.hasFolds,
                      isEditing: editSession.isActive, isSideBySide: isSideBySide)
    }

    /// View ▸ Fold All Sections / Unfold All Sections. Gated by the same
    /// state as the menu (a stale key equivalent does nothing); the list
    /// keeps the reader on the heading that folded their top row.
    private func applyFoldAll(_ command: FoldAllCommand) {
        let state = foldMenuState
        switch command {
        case .foldAll: guard state.canFoldAll else { return }
        case .unfoldAll: guard state.canUnfoldAll else { return }
        }
        containers.apply(command)
    }

    /// Shows block `blockId`: opens every closed container it is inside
    /// (its innermost one and up its parents) and unfolds exactly the
    /// folded sections that hide it — one rebuild (`DocumentContainers.reveal`).
    private func revealHiddenRows(of blockId: String) {
        containers.reveal(blockId: blockId)
    }

    /// Where the measured caption's first-line capitals start, from its row's
    /// rhythm input (`BlockLayout.ContainerSummary.controlCentreY`) — nil
    /// while `block` is not this parse's summary row or not measured yet.
    private func summaryFirstLineInkTop(_ block: MarkdownBlock, _ container: HTMLContainer) -> CGFloat? {
        guard let row = containers.summaryRow(of: container), row < cachedBlocks.count,
              cachedBlocks[row].id == block.id, row < measured.rhythm.count,
              measured.table.count == cachedBlocks.count,
              measured.rhythm[row].role == .text else { return nil }
        return measured.rhythm[row].edges.inkAbove
    }

    // MARK: - Search Helpers

    private func toggleSearch() {
        // The document search cannot open over the editor (S-D6).
        guard !editSession.isActive else { return }
        isSearchVisible.toggle()
        if !isSearchVisible { searchText = "" }
    }

    // MARK: - Clipboard Helpers

    /// Copy Markdown (⌘⇧C, the Copy pill) and Copy section (heading button,
    /// ToC): plain text through the one clipboard path, with the same
    /// "Copied N characters · M words" toast as a selection copy —
    /// the count tells the reader WHAT was copied, which "Copied!" never did
    /// (a section can be one line or fifty).
    private func copyToClipboard(_ text: String) {
        showToast(DocumentClipboard.write(plain: text, rtf: nil))
    }

    /// The code block's copy button: what `CopiedCode` decided, through
    /// the same clipboard path. Commands copied without their prompts say
    /// how many ("Copied 3 commands"); a block copied as it is shows the
    /// toast every copy shows.
    private func copyCode(_ copied: CopiedCode.Result) {
        let summary = DocumentClipboard.write(plain: copied.text, rtf: nil)
        showToast(copied.commands.map { CopiedCode.toast(commands: $0) } ?? summary)
    }

    /// Copy section (heading button, Contents ▸ Copy): sliced from the text the
    /// headings were parsed from — side by side the buffer the preview shows,
    /// never the disk text at the buffer's line numbers. Reading and the
    /// editor alone: the saved text, as in 1.14.4.
    private func copySection(_ entry: ToCEntry) {
        let source = SideBySidePreview.sectionSource(isShowing: isSideBySideShowing, installed: installedText,
                                                     current: currentText)
        // The section as the chevron folds it (`SectionBounds`), read from
        // the blocks the headings came from.
        if let section = SectionExtractor.extractSection(from: source, entry: entry, blocks: cachedBlocks) {
            copyToClipboard(section)
        }
    }

    /// ⌘C / context-menu Copy / auto-copy of the document selection (v1.11 S-D8/S-D9):
    /// plain text + RTF through `DocumentClipboard.write`, and the toast says
    /// what was copied ("Copied 1,234 characters · 210 words").
    private func copySelectionToClipboard(_ output: DocumentCopyOutput) {
        showToast(DocumentClipboard.write(plain: output.plain, rtf: output.rtf))
    }

    // MARK: - Selectable strings (v1.11 S-D2)

    /// The string `block`'s text view displays — the string the document
    /// selection's offsets index into — or nil for rows without one (images,
    /// math, diagrams), which are selected whole. A table's is its
    /// `TableTextBuilder` string (v1.13 TS-D4): cells in reading order, one
    /// paragraph each.
    ///
    /// Built WITHOUT the view, so ⌘A + ⌘C works for rows that were never
    /// materialized. Each case is the same construction the block's view uses
    /// (same converter, same renderer, same theme and scale), so offsets and
    /// characters agree with what is drawn.
    ///
    /// `installedVersion` is the content version of the blocks the list is
    /// SHOWING. `measured.converted` and `textBlockMeta` are keyed by block id,
    /// and ids are positional (`text-3` exists in every parse), so the cache is
    /// only used when it belongs to the same parse; otherwise the string is
    /// converted from the block itself.
    private func selectableText(for block: MarkdownBlock, installedVersion: Int) -> NSAttributedString? {
        let scale = CGFloat(renderedFontScale)
        let cached = installedVersion == contentVersion ? measured.converted[block.id] : nil
        switch block.content {
        case .text(let attributed):
            if let cached { return cached }
            return TextBlockView.makeNSAttributedString(
                from: attributed,
                hasInlineMath: BlockTextConverter.containsInlineMath(attributed),
                theme: theme, fontScale: scale)
        case .blockquote(let content, _):
            if let cached { return cached }
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            return BlockTextConverter.quotedBody(renderer.renderQuotedBody(content, tables: .carrier),
                                                 renderer: renderer, math: .swiftMath)
        case .alert(let kind, let content):
            // The alert's TITLE is chrome, not text: only the body is selectable.
            guard !content.isEmpty else { return nil }
            if let cached { return cached }
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            return BlockTextConverter.quotedBody(renderer.renderQuotedBody(content, tables: .carrier),
                                                 renderer: renderer,
                                                 ground: MathGround.alert(kind, theme: theme), math: .swiftMath)
        case .codeBlock(let code, _):
            // The plain string the view shows until the highlight lands; the
            // highlight changes colours only, never characters.
            return BlockTextConverter.plainCode(code, theme: theme, fontScale: scale)
        case .heading(let level, let title, _):
            // Exactly what `HeadingBlockView` hands its `TextBlockView`: the
            // same `renderHeader` output through the same converter (formulas
            // typeset at the heading's size since v1.15). The measurer kept
            // it (`MeasuredBlocks.converted`): a ⌘C of a heading-heavy
            // document no longer converts every heading again.
            if let cached { return cached }
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            return BlockTextConverter.headingTitle(renderer.renderHeading(title, level: level, row: block.itemHeading),
                                                   level: level, renderer: renderer, math: .swiftMath)
        case .table:
            return selectableTable(for: block, installedVersion: installedVersion)?.string
        case .image, .imageRow, .svgImage, .mathBlock, .mermaidDiagram:
            return nil
        }
    }

    /// A `.table` block's selectable string with its cell layout (TS-D4 /
    /// TS-D8): the measurer's instance when it belongs to this parse and was
    /// built with the theme the view renders with (the strict `matches`, as
    /// `TableTextBlockView` checks it); otherwise the same builder the view
    /// falls back to. Nil for any other block.
    private func selectableTable(for block: MarkdownBlock, installedVersion: Int) -> TableText? {
        guard case .table(let headers, let rows, let alignments, let style) = block.content else { return nil }
        let scale = CGFloat(renderedFontScale)
        if installedVersion == contentVersion, let table = measured.tables[block.id],
           table.matches(headers: headers, rows: rows, alignments: alignments, style: style,
                         theme: theme, fontScale: scale) {
            return table
        }
        return TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                      theme: theme, fontScale: scale, math: .swiftMath)
    }

    /// The Settings default, normalized (never blank, never 0).
    private var defaultZoom: Double { DefaultZoom.normalized(defaultZoomSetting) }

    /// ⌘+ / ⌘− / ⌘0 (menu, shortcuts, the zoom pill). Announces the resulting
    /// level in the toast so the user always knows where the ladder stands;
    /// the top-right zoom pill keeps showing it while != the default.
    /// ⌘0 returns to the LIVE Settings default (`defaultZoom`), not to a fixed
    /// 100%; only the pill's visibility uses `appliedDefaultZoom`.
    private func applyZoom(_ zoom: MarkdownZoom) {
        let next = zoom.applied(to: fontScale, defaultScale: defaultZoom)
        fontScale = next
        showToast(ZoomText.toast(next))
    }

    // MARK: - Reading Mode

    /// ⌘⇧R (View ▸ Reading Mode) and the menu item's Exit counterpart.
    private func toggleReadingMode() {
        setReadingMode(!isReadingMode)
    }

    /// Enter or leave reading mode.
    ///
    /// The toast is shown on the way IN only, and it says how to get out: ⌘⇧R is
    /// discoverable from the menu, but a reader who has just watched every control
    /// disappear needs the answer before they start looking for it. On the way out
    /// nothing needs saying — the sidebars and pills coming back are the message.
    private func setReadingMode(_ on: Bool) {
        guard on != isReadingMode else { return }
        // Animate what is cheap to animate: the sidebars' move/opacity transitions
        // and the pills' fade. The document column re-lays out through the
        // measurer (AppKit, virtual path), which is deliberately outside this.
        // Plain assignment on purpose: an animated transaction here would also
        // reach `updateNSView` → the hosted cells' `rootView` re-assignment and
        // could animate the AppKit column's re-wrap. The sidebars and pills
        // animate through their own `.animation(value: isReadingMode)`.
        // A new value: both sidebars hidden on entry, forgotten on the way out.
        readingMode = ReadingMode(isOn: on)
        // While editing the first Esc leaves the editor, not Reading Mode —
        // the hint would be wrong there.
        if on { showToast(ReadingModeText.toast(isEditing: editSession.isActive)) }
    }

    /// Shows or hides one sidebar of this window: ⌘⇧D, ⌘⇧T, the sidebars' own
    /// Hide buttons and the button that reveals Documents. In reading mode
    /// entered by hand only this window's state changes, never the flags every
    /// window shares (`ReadingMode.setSidebar`). Animated in both cases: a
    /// sidebar is no style change of the list, so this animation never
    /// re-hosts its cells (`setReadingMode` says why the mode itself is not
    /// animated).
    private func setSidebar(_ sidebar: WritableKeyPath<SidebarVisibility, Bool>, shown: Bool) {
        var reading = readingMode
        var shared = sharedSidebars
        reading.setSidebar(sidebar, shown: shown, shared: &shared)
        withAnimation(.easeInOut(duration: 0.2)) {
            sharedSidebars = shared
            guard reading != readingMode else { return }
            readingMode = reading
            // Told now, not by the next pass's `onChange`: a window too narrow
            // for the sidebar grows before its list is laid out beside it, as
            // the shared settings make it (they reach the floor at once). One
            // pass later the document was measured twice.
            var state = floorState
            state.readingMode = reading
            columnFloor.stateChanged(state)
        }
    }

    private func showToast(_ message: String, for seconds: TimeInterval = 1.5) {
        withAnimation(.easeIn(duration: 0.15)) { toastText = message }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            withAnimation(.easeOut(duration: 0.3)) {
                if toastText == message { toastText = nil }
            }
        }
    }

    /// "Preparing diagrams…" while a Print / Export as PDF job (`id`) waits
    /// for this window's diagrams (`WaitingToast` decides when): kept up
    /// until the last job's wait ends, apart from the transient toasts.
    private func setWaitingToast(_ id: UUID, _ shown: Bool) {
        var jobs = waitingToastJobs
        guard jobs.set(id, shown: shown) else { return }
        withAnimation(shown ? .easeIn(duration: 0.15) : .easeOut(duration: 0.3)) { waitingToastJobs = jobs }
    }

    /// The closures read this view's state when Print / Export call them —
    /// as `configureEditSession`'s do, and dropped in `onDisappear` for the
    /// same reason (they capture the view and its @State storage).
    private func bindExportContext() {
        exportContext.window = { hostWindow }
        exportContext.currentText = { currentText }
        exportContext.isEditing = { editSession.isActive }
        exportContext.setWaiting = { id, shown in setWaitingToast(id, shown) }
        exportContext.theme = { exportedTheme }
        exportContext.showMessage = { message, seconds in showToast(message, for: seconds) }
    }

    // MARK: - Virtualized List Plumbing

    /// Ask the virtualized list to scroll. The token — not the target — is what
    /// the coordinator acts on, so asking twice for the same block scrolls twice
    /// and an unrelated body re-evaluation scrolls not at all.
    private func requestScroll(to blockId: String, anchor: VirtualBlockList.Anchor, animated: Bool,
                               isReopen: Bool = false) {
        // Every explicit navigation speaks for this open: a remembered place
        // never applies after it, whatever comes later.
        if !isReopen { reopen.navigated() }
        // A heading, match or anchor inside a closed `<details>` or a folded
        // section: open it (and every one around it) first, as a browser's
        // find does. The ONE place a jump reveals — Contents, links, search
        // focus, the Source Edit landing all come through here. The list
        // installs the new rows before it scrolls.
        revealHiddenRows(of: blockId)
        scrollRequestToken += 1
        scrollRequest = VirtualBlockList.ScrollRequest(blockId: blockId, anchor: anchor,
                                                      animated: animated, token: scrollRequestToken)
    }

    /// ⌘F next/previous: centre the block holding the focused match.
    ///
    /// Animated, like 1.8.0 (`withAnimation(.easeInOut(duration: 0.25))` around
    /// `proxy.scrollTo(_:anchor:.center)`): the 0.25 s glide is what tells the
    /// reader the document moved and roughly how far, where a jump-cut between
    /// two similar-looking passages does not. No delay before the request: the
    /// list resolves a row index directly (1.8.0 needed 50 ms for
    /// `ScrollViewProxy` to see ids already in the tree).
    private func scrollFocusedMatchIntoView() {
        guard let targetId = focusedBlockId else { return }
        requestScroll(to: targetId, anchor: .center, animated: true)
    }

    /// A placed `.reported` row told the list its real height (D3). The list has
    /// already applied it to its own copy and compensated the scroll offset; this
    /// keeps the parent's authoritative table in step, so the next wholesale
    /// replace doesn't hand back the estimate.
    private func applyHeightReport(blockId: String, row: Int, height: CGFloat) {
        // Reports can outlive the model they were measured in (a re-parse landed
        // in between) — the id at that row is the proof that they didn't.
        guard row >= 0, row < cachedBlocks.count, cachedBlocks[row].id == blockId else { return }
        let table = measured.table
        // A row the measurer sized exactly is not up for correction (the list
        // ignores such reports too — this is the same rule on the parent's side,
        // so a stale report can never overwrite an exact height).
        guard row < table.kinds.count, table.kinds[row] == .reported else { return }
        guard row < table.heights.count, abs(table.heights[row] - height) >= 0.5 else { return }
        // The block's height only: its space above stays as measured.
        measured = measured.replacingHeight(height, at: row)
        // The list's rows follow without being rebuilt.
        containers.replaceHeight(height, atDocumentRow: row)
    }

    /// Recompute focusedBlockId and focusedOccInBlock from currentMatchIndex
    private func updateFocusState() {
        let focus = DocumentSearch.focus(in: matchBlockIds, at: currentMatchIndex)
        focusedBlockId = focus?.blockId
        focusedOccInBlock = focus?.occurrence
    }

    private func navigateMatch(forward: Bool) {
        guard !matchBlockIds.isEmpty else { return }
        let oldBlockId = focusedBlockId
        if forward {
            currentMatchIndex = (currentMatchIndex + 1) % matchBlockIds.count
        } else {
            currentMatchIndex = (currentMatchIndex - 1 + matchBlockIds.count) % matchBlockIds.count
        }
        updateFocusState()
        switch DocumentSearch.stepScroll(from: oldBlockId, to: focusedBlockId) {
        case .toBlock:
            scrollTrigger += 1
        case .withinBlock:
            // Another match of the same block: the list brings it to the eye
            // when the block is taller than the window (a big table, a long
            // code block); a block that fits stays where it is.
            if let blockId = focusedBlockId { requestScroll(to: blockId, anchor: .match, animated: true) }
        case nil:
            break
        }
    }

    /// A new parse landed (or its first height table): re-count the current
    /// term over the new blocks without moving the document. Nothing to do
    /// when the find bar is empty, or when a keystroke is still debounced —
    /// that run reads `cachedBlocks` when it fires, so it already searches
    /// this parse, and it keeps its own "first match + scroll" landing. A
    /// typing run already in flight is superseded here (its blocks are
    /// stale), so this run inherits its landing.
    private func rerunSearchAfterReparse() {
        guard !searchText.isEmpty, searchDebounce == nil else { return }
        updateMatchResults(for: searchText,
                           trigger: searchInFlight == .termChanged ? .termChanged : .reparsed)
    }

    private func updateMatchResults(for term: String, trigger: DocumentSearch.Trigger) {
        searchGeneration += 1
        guard !term.isEmpty else {
            searchInFlight = nil
            matchBlockIds = []
            currentMatchIndex = 0
            focusedBlockId = nil
            focusedOccInBlock = nil
            return
        }

        // Match computation walks every block — too heavy for the main thread
        // on 10K-line docs. Run it detached and drop the result if the term
        // changed meanwhile. (Per-block highlight painting happens in the
        // NSTextView wrappers via temporary attributes.)
        let generation = searchGeneration
        searchInFlight = trigger
        let blocks = cachedBlocks
        // Every block is counted on the string its view shows; the measurer's
        // strings are reused (nothing rebuilt per keystroke) when they belong
        // to these blocks. `measured` is replaced in the same transaction as
        // `cachedBlocks` (or by the version-checked heights task), so a table
        // of the same length is this parse's; `computeMatches` additionally
        // checks each table string against its block.
        let measuredBlocks = measured
        let converted = measuredBlocks.table.count == blocks.count ? measuredBlocks.converted : [:]
        let currentTheme = theme
        let scale = CGFloat(renderedFontScale)
        Task.detached(priority: .userInitiated) {
            let results = DocumentSearch.computeMatches(in: blocks, term: term, converted: converted,
                                                        tables: measuredBlocks.tables,
                                                        theme: currentTheme, fontScale: scale)
            await MainActor.run {
                // A window closed meanwhile takes no late matches.
                guard generation == searchGeneration, !isClosed else { return }
                searchInFlight = nil
                let count = results.matchBlockIds.count
                matchBlockIds = results.matchBlockIds
                // Read at landing, not at dispatch: ⌘G may have moved it.
                currentMatchIndex = DocumentSearch.focusedIndex(after: trigger, previous: currentMatchIndex,
                                                                matchCount: count)
                updateFocusState()
                if DocumentSearch.scrollsToFocus(after: trigger, matchCount: count) {
                    scrollTrigger += 1
                }
            }
        }
    }

    private func handleLinkActivation(_ url: URL) {
        // A `<details>` summary's caption (`HTMLBlockSyntax.toggleURL`).
        if let container = HTMLBlockSyntax.toggledContainer(url) {
            toggleContainer(container)
            return
        }
        // In-document link (`#install`, #43). Never a file: it used to resolve
        // to the document's folder and open it in Finder.
        if let fragment = HeadingAnchors.inDocumentFragment(of: url) {
            followAnchor(fragment, isJump: true)
            return
        }

        // Web and mail links open normally
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            NSWorkspace.shared.open(url)
            return
        case nil, "file":
            break  // resolved against the document directory below
        case .some(let scheme):
            // Any other scheme (shortcuts:, ssh:, vnc:, …) launches whatever app
            // registered it. Documents are untrusted input — confirm before
            // handing control to another application.
            // The address middle-truncated (`SchemeLinkText.message`).
            if confirmOpening(title: SchemeLinkText.title(scheme: scheme),
                              message: SchemeLinkText.message(url: url),
                              cancelIsDefault: false) {
                NSWorkspace.shared.open(url)
            }
            return
        }

        // A relative path resolves from the document's folder (a TextBundle's
        // own folder: `assets/x.pdf` is inside it), an absolute one as written.
        var finalURL = url
        if let location {
            finalURL = location.resolvedLinkTarget(url)
            // This very document with a fragment (`README.md#install` inside
            // README.md, `text.md#install` inside a bundle) is the same jump
            // as `#install`
            if let fragment = url.fragment(percentEncoded: false), location.isSameDocument(finalURL) {
                followAnchor(fragment, isJump: true)
                return
            }
        }

        // Open the resolved file URL — a missing file is said at once, then
        // access (sandbox), then the program check; every failure says so
        // (`LocalLinkOpening`).
        let target = finalURL
        Task { @MainActor in await openLocalTarget(target, link: url) }
    }

    /// A local link target, opened as `LocalLinkOpening` orders it: folder
    /// access when the sandbox does not let us read it yet (a click is an
    /// explicit request), a toast when it is missing, declined or fails to
    /// open; Markdown in QuickMD, anything else after `LocalLinkSafety`.
    @MainActor
    private func openLocalTarget(_ finalURL: URL, link url: URL) async {
        let name = finalURL.lastPathComponent
        var step = LocalLinkOpening.step(for: finalURL, isSandboxed: SandboxAccessManager.isSandboxed)
        if step == .askForAccess {
            guard await SandboxAccessManager.shared.requestAccess(forFileAt: finalURL, documentURL: location?.contentURL,
                                                                  explicit: true) else {
                showToast(LocalLinkOpening.message(for: .accessDeclined, name: name))
                return
            }
            step = LocalLinkOpening.step(for: finalURL, isSandboxed: true, accessAvailable: true)
        }
        guard step == .open else {
            showToast(LocalLinkOpening.message(for: .notFound, name: name))
            return
        }
        // A failed open reports on a background queue: back to main, a toast.
        let reportFailure: (Error?) -> Void = { error in
            guard error != nil else { return }
            DispatchQueue.main.async { showToast(LocalLinkOpening.message(for: .openFailed, name: name)) }
        }

        // Ours (Markdown, a TextBundle: decided on the checked target), a
        // bundle that cannot open (a toast, never AppKit's alert), or not ours.
        let opening = LocalLinkOpening.opening(for: finalURL)
        if case .unopenable = opening {
            showToast(LocalLinkOpening.message(for: .openFailed, name: name))
        } else if case .document(let document) = opening {
            // `other.md#section`: the window that shows other.md scrolls there
            // (`Other.textbundle#section`, `Other.textbundle/text.md#section`:
            // the bundle's window, by its key).
            if let fragment = CrossDocumentAnchors.fragment(of: url) {
                CrossDocumentAnchors.shared.request(fragment, for: document)
            }
            // Force open with our own app, through the one open path (it also
            // tells the recent list about an already open document).
            DocumentOpener.open(document) { _ in
                showToast(LocalLinkOpening.message(for: .openFailed, name: name))
            }
        } else {
            // Open in the default application for that file type — after a
            // confirmation when that RUNS something (an app, a `.command`, a
            // script, an installer, an executable): one click on a link or a
            // badge must not start a program (`LocalLinkSafety`). Decided
            // here, AFTER access: the file's type can be read now (without
            // access only the extension fallback would have spoken).
            // Symlinks and aliases are resolved; what is opened is exactly
            // the file that was checked (`check.target`), never the link
            // again (no gap between the check and the open).
            let check = LocalLinkSafety.check(finalURL)
            if check.verdict == .confirm {
                guard confirmOpening(title: LocalLinkSafety.confirmationTitle(check: check),
                                     message: LocalLinkSafety.confirmationMessage(link: finalURL, check: check),
                                     cancelIsDefault: true) else { return }
                // The alert can stay up for minutes: the file must still be
                // what the reader agreed to open.
                guard LocalLinkSafety.check(finalURL) == check else {
                    NSSound.beep()
                    return
                }
            }
            NSWorkspace.shared.open(check.target, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                reportFailure(error)
            }
        }
    }

    /// The confirmation in front of a link that hands control to something
    /// else — another app's URL scheme, a program or script on disk. App-
    /// modal (`runModal`), so there is only ever one at a time. True = Open.
    /// `cancelIsDefault`: Return cancels (the program case); the scheme
    /// prompt keeps its pre-1.15 Open-first buttons.
    private func confirmOpening(title: String, message: String, cancelIsDefault: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.alertStyle = .warning
        if cancelIsDefault {
            alert.addButton(withTitle: L10n.tr("Cancel"))
            alert.addButton(withTitle: L10n.tr("Open"))
            return alert.runModal() == .alertSecondButtonReturn
        }
        alert.addButton(withTitle: L10n.tr("Open"))
        alert.addButton(withTitle: L10n.tr("Cancel"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    /// Scrolls to the heading or the HTML anchor an in-document link names,
    /// as a ToC click does (`HeadingAnchors.target`: `#` and an unclaimed
    /// `#top` are the top); an id nothing has beeps. `isJump`: a link the reader clicked here (Go ▸
    /// Back returns from it), not a cross-document open.
    ///
    /// A footnote link first (v1.17; `#fn:N` / `#fnref:N`, ids no
    /// heading can have): a reference lands on its note's line in the
    /// footnote list, a note's ↩ on the first reference to it — a jump like
    /// any in-document link. Side by side it moves the preview only, as
    /// `#top` does (the editor has no line for a note).
    private func followAnchor(_ fragment: String, animated: Bool = true, isJump: Bool) {
        let renderer = MarkdownRenderer(theme: theme, fontScale: CGFloat(renderedFontScale))
        if let footnote = FootnoteLinks.landing(forFragment: fragment, in: cachedBlocks, renderer: renderer) {
            let targetId = cachedBlocks[footnote.row].id
            if isJump { recordJump(to: targetId, aim: footnote.aim) }
            requestScroll(to: targetId, anchor: .footnote(footnote.aim), animated: animated)
            return
        }
        let targets = linkTargets.targets(version: contentVersion) {
            HeadingAnchors.targets(of: cachedBlocks, renderer: renderer)
        }
        switch HeadingAnchors.target(forFragment: fragment, in: targets.headings, anchors: targets.anchors) {
        case .heading(let id):
            selectHeading(id, animated: animated, isJump: isJump)
        case .anchor(let anchor):
            goToAnchor(anchor, animated: animated, isJump: isJump)
        case .top where !cachedBlocks.isEmpty:
            if isJump { recordJump(to: cachedBlocks[0].id) }
            requestScroll(to: cachedBlocks[0].id, anchor: .top, animated: animated)
        case .top, .none:
            NSSound.beep()
        }
    }

    /// An HTML anchor an in-document link names (v1.18, `HTMLAnchors`), gone
    /// to as a heading is: the top of the block it stands before (or of the
    /// page heading it is in), or its line in a block's drawn text
    /// (`FootnoteAim.anchor`). A jump like any link (Go ▸ Back returns from
    /// it, `recordJump`), revealing a folded section or a closed
    /// `<details>` on the way (`requestScroll`). While editing, the editor
    /// goes to the block's source line, as for a heading (`selectHeading`).
    private func goToAnchor(_ anchor: HTMLAnchors.Anchor, animated: Bool, isJump: Bool) {
        guard anchor.row < cachedBlocks.count, cachedBlocks[anchor.row].id == anchor.blockId else { return }
        if editSession.isActive {
            editSession.editor.scroll(toLine: cachedBlocks[anchor.row].sourceLine)
            guard isSideBySide else { return }
        }
        switch anchor.place {
        case .top:
            if isJump { recordJump(to: anchor.blockId) }
            requestScroll(to: anchor.blockId, anchor: .top, animated: animated)
        case .inText:
            if isJump { recordJump(to: anchor.blockId, aim: .anchor(anchor.name)) }
            requestScroll(to: anchor.blockId, anchor: .footnote(.anchor(anchor.name)), animated: animated)
        }
    }

}

// MARK: - System appearance

/// Reports the SYSTEM's light/dark choice (`NSApp.effectiveAppearance`, which a
/// window's own `preferredColorScheme` does not change) now and whenever it
/// changes — Auto at sunset, a switch in System Settings. An NSView subclass,
/// like `WindowConfigurator`'s, so the observation starts on the main thread
/// on every SDK (CI builds with an older one, where a View's methods are
/// nonisolated).
struct SystemColorSchemeReader: NSViewRepresentable {
    let onChange: (ColorScheme) -> Void

    func makeNSView(context: Context) -> NSView { ObserverView(onChange: onChange) }
    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ObserverView: NSView {
        private let onChange: (ColorScheme) -> Void
        private var observation: NSKeyValueObservation?

        init(onChange: @escaping (ColorScheme) -> Void) {
            self.onChange = onChange
            super.init(frame: .zero)
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, observation == nil else { return }
            observation = NSApp.observe(\.effectiveAppearance, options: [.initial, .new]) { [weak self] _, change in
                guard let appearance = change.newValue else { return }
                let scheme: ColorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .dark : .light
                Task { @MainActor in self?.onChange(scheme) }
            }
        }
    }
}

// MARK: - Preview

#Preview {
    MarkdownView(document: MarkdownDocument(text: """
    # Welcome to QuickMD

    This is a **bold** and *italic* text example with `inline code`.

    ## Task Lists

    - [x] Image rendering
    - [x] Syntax highlighting
    - [x] Task lists
    - [ ] Future feature

    ## Table Example

    | Feature | Status | Notes |
    |:--------|:------:|------:|
    | Headers | Done | Left |
    | Tables  | Done | Center |
    | Align   | Done | Right |

    ## Code with Highlighting

    ```swift
    func greet(_ name: String) -> String {
        let message = "Hello, \\(name)!"
        return message // Returns greeting
    }
    ```

    ![SwiftUI Logo](https://developer.apple.com/assets/elements/icons/swiftui/swiftui-96x96_2x.png)

    [Visit Apple](https://apple.com)
    """), documentURL: nil)
}

// MARK: - Container disclosure control

/// The control of a `<details>` summary row: a filled triangle (GitHub's
/// disclosure marker) in its own column left of the caption
/// (`BlockLayout.ContainerSummary.controlColumnWidth`), beside the caption's
/// first line (`controlCentreY`), pointing right when closed and down when
/// open. Every number comes from `BlockLayout.ContainerSummary`.
///
/// No text view lies under it, so it is no part of the text. The click, the
/// cursor and the tooltip belong to an AppKit view over the triangle
/// (`DisclosureHitArea`): as the view under the pointer it receives the
/// cursor updates, which the cell's hosting view would otherwise answer
/// with the arrow.
///
/// Accessibility: one button, labelled with the caption's text as the
/// caption view shows it (`DocumentContainers.spokenCaption`: formulas left
/// out, never their `$…$` source), valued "expanded" / "collapsed"; its
/// action toggles. VoiceOver then reads the caption's text view as well —
/// the button, then the text, as for any linked text beside its control.
struct ContainerDisclosureControl: View {
    let isOpen: Bool
    /// The accessibility label (`DocumentContainers.spokenCaption`).
    let caption: String
    let theme: MarkdownTheme
    let fontScale: CGFloat
    /// The control's column, `BlockLayout.ContainerSummary.controlColumnWidth`.
    let width: CGFloat
    /// See `BlockLayout.ContainerSummary.controlCentreY`.
    let firstLineInkTop: CGFloat?
    let toggle: () -> Void

    /// What a click does: the control's tooltip and the caption's. Looked
    /// up once per process: every container row of a document asks.
    static func toolTip(isOpen: Bool) -> String { isOpen ? collapseToolTip : expandToolTip }
    private static let collapseToolTip = L10n.tr("Collapse")
    private static let expandToolTip = L10n.tr("Expand")

    private typealias Metrics = BlockLayout.ContainerSummary

    var body: some View {
        // The font is resolved through the fonts' cache, the line box once
        // per font and size (`plainLine`): nothing is laid out per body.
        let font = theme.fonts.appKit(size: BlockLayout.Spacing.bodySize * fontScale)
        let lineHeight = Metrics.plainLine(font).height
        Image(systemName: "arrowtriangle.right.fill")
            .font(.system(size: Metrics.glyphSize(fontScale: fontScale)))
            .foregroundColor(theme.textColor)
            .rotationEffect(.degrees(isOpen ? 90 : 0))
            // Centred on the first line's capitals (`controlCentreY`): drawn
            // off the frame's middle to the plain line's value (no drop: the
            // frame below carries it), which moves neither the frame nor the
            // hit area.
            .offset(y: Metrics.controlCentreY(firstLineInkTop: nil, font: font) - lineHeight / 2)
            // A first line's box tall, as low as the caption's first line.
            .frame(width: width, height: lineHeight)
            .overlay(DisclosureHitArea(toolTip: Self.toolTip(isOpen: isOpen), action: toggle))
            .padding(.top, Metrics.drop(firstLineInkTop: firstLineInkTop, font: font))
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(caption)
            .accessibilityValue(isOpen ? "expanded" : "collapsed")
            .accessibilityAction { toggle() }
    }
}

/// A transparent AppKit view that is clicked (`action` on a mouse-up inside
/// it), shows the pointing hand while the pointer is over it, and has a
/// tooltip. A press on it gives the document the keyboard, as a press
/// anywhere else in a row does, but starts no selection. A Control-click or
/// a right click opens the DOCUMENT's context menu, as anywhere else in the
/// document (`SelectionController.contextMenu`: Copy and Select All — Look
/// Up only over a word, never over the triangle), and toggles nothing.
/// `ignoresDrags` (the heading fold chevron): a press that moves more than
/// `stillClickTolerance` before it is released does nothing — a drag that
/// happens to start on the control is not a click.
struct DisclosureHitArea: NSViewRepresentable {
    let toolTip: String
    var ignoresDrags = false
    let action: () -> Void

    /// How far a press may move and still count as a click (`ignoresDrags`).
    static let stillClickTolerance: CGFloat = 3

    final class HitView: NSView {
        var action: () -> Void = {}
        /// The row's document selection (`BlockSelectionContext`, from the
        /// cell's environment): who takes the keyboard on a press, and whose
        /// context menu a Control-click or right click opens.
        weak var selectionController: SelectionController?
        private var tracking: NSTrackingArea?
        /// The press was a Control-click: its menu was shown, its mouse-up
        /// toggles nothing.
        private var pressShowedMenu = false
        /// See `DisclosureHitArea.ignoresDrags`.
        var ignoresDrags = false
        /// Where the press went down, in window coordinates.
        private var pressLocation: NSPoint?

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let tracking { removeTrackingArea(tracking) }
            let area = NSTrackingArea(rect: .zero, options: [.cursorUpdate, .activeInKeyWindow, .inVisibleRect],
                                      owner: self)
            addTrackingArea(area)
            tracking = area
        }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .pointingHand) }
        override func cursorUpdate(with event: NSEvent) { NSCursor.pointingHand.set() }
        // A click in a background window acts at once, like a link.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        // Taken here, so the list starts no selection from it (and keeps the
        // one it has). The document becomes first responder all the same: a
        // press in the triangle with the find field focused left ⌘C and the
        // arrow keys in the field.
        override func mouseDown(with event: NSEvent) {
            selectionController?.takeFocusForClick()
            pressLocation = event.locationInWindow
            pressShowedMenu = event.modifierFlags.contains(.control)
            if pressShowedMenu { showContextMenu(for: event) }
        }
        override func mouseUp(with event: NSEvent) {
            guard !pressShowedMenu else {
                pressShowedMenu = false
                return
            }
            guard bounds.contains(convert(event.locationInWindow, from: nil)) else { return }
            if ignoresDrags, let start = pressLocation,
               hypot(event.locationInWindow.x - start.x, event.locationInWindow.y - start.y)
                > DisclosureHitArea.stillClickTolerance {
                return
            }
            action()
            // The rows may be re-laid out under the pointer: keep the hand.
            NSCursor.pointingHand.set()
        }
        override func rightMouseDown(with event: NSEvent) {
            guard selectionController != nil else { return super.rightMouseDown(with: event) }
            showContextMenu(for: event)
        }
        override func menu(for event: NSEvent) -> NSMenu? {
            selectionController?.contextMenu(for: event) ?? super.menu(for: event)
        }
        /// The document's menu, as `SelectionController.mouseDown` shows it
        /// for a Control-click in a row.
        private func showContextMenu(for event: NSEvent) {
            guard let selectionController else { return }
            NSMenu.popUpContextMenu(selectionController.contextMenu(for: event), with: event, for: self)
        }
    }

    func makeNSView(context: Context) -> HitView {
        let view = HitView()
        view.action = action
        view.ignoresDrags = ignoresDrags
        view.toolTip = toolTip
        view.selectionController = context.environment.blockSelection?.controller
        return view
    }

    func updateNSView(_ view: HitView, context: Context) {
        view.action = action
        view.ignoresDrags = ignoresDrags
        view.selectionController = context.environment.blockSelection?.controller
        if view.toolTip != toolTip { view.toolTip = toolTip }
    }
}
