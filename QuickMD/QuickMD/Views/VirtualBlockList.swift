import SwiftUI
import AppKit
import AVFAudio
#if DEBUG
import os
#endif

// MARK: - Virtualized Block List (v1.9 D1/D2/D5–D7/D10/D11)
//
// The document's block list, hosted by AppKit instead of SwiftUI.
//
// Why not `ScrollView` + `VStack`/`LazyVStack` any more:
//
//  * `LazyVStack` sizes the rows it has NOT placed by extrapolating from the
//    ones it has. Markdown rows range from a 17-pt paragraph to a 500-pt code
//    block, so the estimate swings by hundreds of points as rows are placed and
//    unplaced, every visible row shifts, the visible set changes, the estimate
//    swings again — a permanent main-thread layout loop on macOS 15
//    (constraints.md, "Scroll freeze"). Here every row's height is a NUMBER we
//    computed in advance (`BlockHeightTable`); nothing is ever extrapolated.
//  * `VStack` has nothing to estimate, but it places every row up front, which
//    costs main-thread time proportional to the document.
//  * `ScrollViewReader.scrollTo` only resolves ids that are present in the tree,
//    and macOS 13 has no `scrollPosition(id:)`, so exact programmatic scrolling
//    (ToC, search) and scroll-anchor preservation across re-parses were not
//    expressible in SwiftUI on our deployment target.
//
// `NSTableView` gives us virtualization, row reuse, `rect(ofRow:)`,
// `noteHeightOfRows(withIndexesChanged:)` and a clip view we own — which is what
// makes exact scrolling and exact anchor compensation possible. Cells host the
// UNCHANGED SwiftUI block views through `NSHostingView` (D2). Precedent for
// AppKit hosting in this app: `WindowTabbing.swift`.
//
// Feedback discipline (the reason this is not the LazyVStack estimator again):
// rows whose height the measurer can compute exactly (`RowKind.exact`) never
// report anything. Rows whose real size only exists once a view is placed
// (`.reported`: headings, images, display math, Mermaid — tables are `.exact`
// since v1.13) report their natural height ONCE per model generation; the
// coordinator applies the correction and compensates the scroll offset. No unplaced row is ever
// re-estimated, and no row's height is a function of the height we gave it (the
// hosted content is `fixedSize`d vertically, so the row height cannot feed back
// into the measured height).

#if DEBUG
// Console.app filter: subsystem == "pl.falami.studio.QuickMD" AND category == "VirtualBlockList"
private let listLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "VirtualBlockList")
private let listSignpost = OSSignposter(subsystem: "pl.falami.studio.QuickMD", category: "VirtualBlockList")
#endif

/// The room the document column has, asked for on demand — the same bridge
/// as `DocumentReadingPosition`: `MarkdownView` owns one per tab (`@State`,
/// reference identity, so nothing re-renders), the list's coordinator installs
/// `innerWidth` on every update. A parse at a new zoom in reading mode reads
/// it to measure at the column the zoom's cap will give
/// (`BlockLayout.Document.parseWidth`). Main-thread by convention.
final class DocumentColumn {
    /// The clip's whole points − 2 × the horizontal padding; 0 before the
    /// list's first layout or while it is not wired.
    var innerWidth: (() -> CGFloat)?
}

struct VirtualBlockList: NSViewRepresentable {

    /// Where a programmatic scroll parks the target row.
    enum Anchor: Equatable {
        /// Row top at the top of the content area (ToC).
        case top
        /// Row centre at the centre of the content area (search) — the focused
        /// match's, in a block taller than that area.
        case center
        /// ⌘G to another match of the SAME block: a block taller than the
        /// content area brings that match to the centre; one that fits stays.
        case match
        /// The content top this far below the block's top — a place the
        /// reader was at (Go ▸ Back / Forward, `NavigationPlace`), put back
        /// exactly as the list's own anchor restore puts it (`place`).
        case offset(CGFloat)
        /// The content top this share of the block's height below its top
        /// (a place inside the block: Go ▸ Back / Forward, a reopen), put
        /// against the list's own height of the block; while that height is
        /// an estimate the anchor keeps the share and places it again when
        /// the block reports its real height (`PlaceShare`).
        case share(CGFloat)
        /// A footnote link's line inside the block (v1.17): a note of
        /// the one footnote list at the top, the reference it came from in
        /// the middle (`FootnoteAim.contentTop`). Aimed at once when the
        /// block's view is on display, else when the jump to the block has
        /// landed (`PendingMatchAim`, as a search match).
        case footnote(FootnoteAim)

        /// A place's target as a scroll anchor.
        init(_ target: PlaceTarget) {
            switch target {
            case .offset(let offset): self = .offset(offset)
            case .share(let share): self = .share(share)
            }
        }
    }

    /// One programmatic scroll. `token` is the trigger: the coordinator acts when
    /// it changes, so re-sending the same target scrolls again and an unrelated
    /// body re-evaluation does not.
    struct ScrollRequest: Equatable {
        let blockId: String
        let anchor: Anchor
        let animated: Bool
        let token: Int
    }

    /// How wide the text column may get and how much air it has at the document's
    /// ends — the two numbers reading mode changes (v1.9).
    ///
    /// One value rather than two inputs, so a change is a single `!=` in
    /// `updateNSView` and the anchor is captured and restored exactly once for the
    /// whole switch.
    struct LayoutStyle: Equatable {
        /// Upper bound on the width a block view is laid out at. `nil` = fill the
        /// window, which is every mode but reading mode.
        let maxContentWidth: CGFloat?
        /// Visible gap above the first block and below the last one.
        let verticalPadding: CGFloat

        static let standard = LayoutStyle(maxContentWidth: nil,
                                          verticalPadding: Metrics.contentVerticalPadding)
        /// Reading mode at `fontScale`: the column cap follows the zoom
        /// (`BlockLayout.Document.readingColumnCap`), so a zoom in reading mode
        /// is a style change too — together with the parse that installs the
        /// zoomed blocks (`MarkdownView` derives it from `renderedFontScale`).
        static func reading(fontScale: CGFloat) -> LayoutStyle {
            LayoutStyle(maxContentWidth: BlockLayout.Document.readingColumnCap(fontScale: fontScale),
                        verticalPadding: Metrics.readingContentVerticalPadding)
        }

        /// The scroll view's top/bottom content inset for this style: exactly
        /// `verticalPadding`. The table has no intercell spacing (the space
        /// between blocks is part of each row, above its block — see
        /// `RowGeometry`), the first row has no space above its block, and a
        /// `.top` jump to any row puts that row's BLOCK at the content top — so
        /// the gap above the first block and above any jumped-to block is this
        /// inset, in every style.
        var edgeInset: CGFloat { verticalPadding }
    }

    /// Row content, in block order.
    let blocks: [MarkdownBlock]
    /// One height + kind per block, for a specific content width. While
    /// `table.count != blocks.count` the list keeps whatever it is already
    /// showing — a half-measured document is never displayed (D4).
    let table: BlockHeightTable
    /// Bumped by `MarkdownView` on every parse. THE signal that `blocks` are new.
    let contentVersion: Int
    /// Bumped by `MarkdownView` when a `<details>` was toggled or revealed
    /// (`DocumentContainers.version`): the rows may be others of the same
    /// parse (then the list reinstalls, carrying anchor and selection by
    /// block id), or the same rows drawn anew (the summary's control turns:
    /// a refresh, like a search change) — `BlockListUpdate`.
    var rowStateVersion: Int = 0
    let searchText: String
    let focusedBlockId: String?
    let focusedOccInBlock: Int?
    let scrollRequest: ScrollRequest?
    /// Column width cap + end padding (reading mode vs. everything else). Feeds
    /// BOTH the width the heights are measured at and the width the cells lay
    /// their content out at — one number, so the two cannot drift.
    let layoutStyle: LayoutStyle
    /// Column width − 2 × `contentHorizontalPadding`, capped by
    /// `layoutStyle.maxContentWidth`: the width a block view
    /// actually gets, and therefore the width the heights must be measured at.
    /// Written by the coordinator (never per frame during a live resize — D4).
    @Binding var contentWidth: CGFloat
    /// A `.reported` row's placed view told us its real height. `row` is the
    /// index the height belongs to; `blockId` lets the parent reject a report
    /// that arrives after a re-parse.
    let onHeightReport: (_ blockId: String, _ row: Int, _ height: CGFloat) -> Void
    /// `MarkdownView.blockView(for:)`, type-erased. Rebuilt on every body
    /// evaluation, so a fresh closure always carries the current theme, search
    /// term and focus.
    let content: (MarkdownBlock) -> AnyView
    /// The string a row's text view displays, for rows that have one (S-D2) —
    /// nil for atomic rows. Lets the document selection measure and copy rows
    /// that were never materialized (⌘A + ⌘C on a 10K-line document must not
    /// need the views). `contentVersion` is the version of the INSTALLED blocks
    /// the block comes from, so the parent can tell whether its per-id caches
    /// belong to them (block ids are positional and are reused by every parse).
    let selectableText: (_ block: MarkdownBlock, _ contentVersion: Int) -> NSAttributedString?
    /// A `.table` row's selectable string WITH its cell layout (v1.13 TS-D8):
    /// copy and the Source Edit hint map a covered range to cells through
    /// `TableTextLayout`. Same caching rule as `selectableText`.
    let selectableTable: (_ block: MarkdownBlock, _ contentVersion: Int) -> TableText?
    /// ⌘C / context-menu Copy / auto-copy (S-D10) produced this output. The parent writes it to the
    /// pasteboard and shows the toast (`MarkdownView.copySelectionToClipboard`).
    let onCopySelection: (DocumentCopyOutput) -> Void
    /// Bumped by the parent when the document should get the keyboard back
    /// (the graphic preview closed after resigning first responder). Acted on
    /// only when nothing else is focused — see `takeFocusIfWindowHasNone`.
    var focusRequest: Int = 0
    /// True while something covers the document (the graphic preview): the
    /// list then never takes keyboard focus on its own.
    var isCovered: Bool = false
    /// ⌘E's reading-position handle (v1.11 E-D1). The coordinator installs a
    /// provider that is evaluated only when asked — no per-scroll publishing.
    var readingPosition: DocumentReadingPosition?
    /// The parse's row of the block `blockId`, which this list shows as its
    /// row `listRow` (the list leaves folded sections and closed `<details>`
    /// out; -1 when the block is not in the parse) — what a place names
    /// (`readingPosition.place()`). Asked only when a place is.
    var documentRow: (_ blockId: String, _ listRow: Int) -> Int = { _, row in row }
    /// Answers "how wide is the column's room" on demand (`DocumentColumn`).
    var column: DocumentColumn?
    /// Draws a footnote landing's brief mark (v1.17); the document view
    /// owns it and cancels it at close.
    var landingMark: FootnoteLandingMarkPresenter?
    /// A footnote jump has landed, having moved the content top by that
    /// much: one that moved the reader nothing is put back out of the
    /// history (`NavigationHistory.footnoteJumpLanded`).
    var onFootnoteLanded: (FootnoteAim, CGFloat) -> Void = { _, _ in }

    typealias Metrics = BlockLayout.Document

    // MARK: NSViewRepresentable

    func makeCoordinator() -> Coordinator {
        let coordinator = Coordinator()
        // Adopt the pending request's token instead of `.min`: `makeNSView` also
        // runs when SwiftUI re-creates the representable's views (a tab moved
        // between windows, the parent's identity changed), and a coordinator that
        // starts at `.min` replays whatever ToC or search jump happens to be the
        // current value — sending the reader somewhere they left minutes ago.
        coordinator.lastScrollToken = scrollRequest?.token ?? .min
        // Adopted, not defaulted: `makeNSView` configures the scroll view from
        // the same value, so the coordinator must not think a style change is
        // pending on the first `updateNSView`.
        coordinator.layoutStyle = layoutStyle
        return coordinator
    }

    func makeNSView(context: Context) -> NSScrollView {
        let coordinator = context.coordinator

        let tableView = BlockTableView()
        tableView.dataSource = coordinator
        tableView.delegate = coordinator
        // D10 — the table must behave like a scrolling canvas, not like a list:
        // no selection, no header, no grid, no alternating bands, no type-select.
        tableView.selectionHighlightStyle = .none
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.allowsColumnSelection = false
        tableView.allowsColumnReordering = false
        tableView.allowsColumnResizing = false
        tableView.allowsTypeSelect = false
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.usesAlternatingRowBackgroundColors = false
        tableView.gridStyleMask = []
        tableView.focusRingType = .none
        // None: the space between blocks is part of each row, above its block
        // (`BlockHeightTable.spacingAbove`, `BlockLayout.Spacing`), so a row
        // rect is exactly the space above plus the block (`RowGeometry`).
        tableView.intercellSpacing = NSSize(width: 0, height: 0)
        tableView.rowSizeStyle = .custom
        tableView.usesAutomaticRowHeights = false
        // The coordinator sets the single column's width to the clip view's width
        // on every frame change (`syncColumnWidth`), because `contentWidth` — the
        // width the heights are measured at — is derived from it. Letting AppKit
        // resize it proportionally instead would make that number a consequence
        // of the column's previous width rather than of the window's.
        tableView.columnAutoresizingStyle = .noColumnAutoresizing

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("QMDBlockColumn"))
        // No `resizingMask`: with `.noColumnAutoresizing` above, AppKit never
        // resizes this column — `syncColumnWidth()` owns its width.
        column.minWidth = 1
        column.maxWidth = .greatestFiniteMagnitude
        tableView.addTableColumn(column)

        let scrollView = BlockScrollView()
        DocumentScrollView.configure(scrollView, edgeInset: layoutStyle.edgeInset, relay: scrollView.scrollerRelay)
        scrollView.documentView = tableView
        // Width follows the clip view (the table's own height is AppKit's job).
        tableView.autoresizingMask = [.width]

        coordinator.attach(scrollView: scrollView, tableView: tableView)
        return scrollView
    }

    /// The list's size for SwiftUI, from AppKit's fitting size of the scroll
    /// view's own geometry — never from an Auto Layout pass over every row
    /// view in the table, which SwiftUI otherwise repeats each time a row view
    /// enters or leaves it (`ListFitting`).
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        ListFitting.size(proposedWidth: proposal.width, proposedHeight: proposal.height,
                         fitting: context.coordinator.fittingSize(of: nsView))
    }

    func updateNSView(_ nsView: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        // Closures first: an install or a refresh below builds root views from
        // them, and they must be the ones from THIS body evaluation.
        coordinator.content = content
        coordinator.onHeightReport = onHeightReport
        coordinator.documentRow = documentRow
        coordinator.setContentWidth = { width in contentWidth = width }
        coordinator.selection.selectableText = selectableText
        coordinator.selection.selectableTable = selectableTable
        coordinator.selection.onCopy = onCopySelection
        coordinator.setDocumentCovered(isCovered)
        // Covered (graphic preview, Source Edit): out of the accessibility
        // tree too — SwiftUI's `.accessibilityHidden` does not reach this
        // AppKit subtree.
        // Written only on a change: a document that is never covered never
        // has the property set at all.
        if nsView.isAccessibilityHidden() != isCovered { nsView.setAccessibilityHidden(isCovered) }
        readingPosition?.provider = { [weak coordinator] in coordinator?.readingEditorLine() }
        // The coordinator itself, held weakly: never a closure that carries
        // this view's inputs (`DocumentReadingPosition.placeProvider`).
        readingPosition?.placeProvider = coordinator
        column?.innerWidth = { [weak coordinator] in coordinator?.columnInnerWidth() ?? 0 }
        coordinator.landingMark = landingMark
        coordinator.onFootnoteLanded = onFootnoteLanded
        readingPosition?.selectionProvider = { [weak coordinator] in
            guard let coordinator,
                  let hint = coordinator.selection.sourceEditHint(
                      maxRows: SourceEditSession.selectionHintMaxRows,
                      maxLength: SourceEditSession.selectionHintMaxLength,
                      contextLength: SourceEditSession.selectionHintContextLength) else { return nil }
            return DocumentReadingPosition.selectionHint(text: hint.text, before: hint.before, after: hint.after,
                                                         rows: hint.rows, lines: hint.lines,
                                                         blocks: coordinator.blocks)
        }
        if focusRequest != coordinator.lastFocusRequest {
            coordinator.lastFocusRequest = focusRequest
            coordinator.restoreDocumentFocus()
        }
        // Before anything that builds a root view or reads a width: entering or
        // leaving reading mode changes both.
        coordinator.applyLayoutStyle(layoutStyle)
        coordinator.syncWidthIfNeeded(parentValue: contentWidth)

        // A half-measured document is never shown: keep the previous model until
        // a consistent (blocks, table) pair arrives (D4).
        if table.count == blocks.count {
            let installed = coordinator.blocks
            let update = BlockListUpdate.decide(
                contentChanged: coordinator.contentVersion != contentVersion,
                widthChanged: coordinator.table.contentWidth != table.contentWidth,
                countChanged: installed.count != blocks.count,
                rowStateChanged: coordinator.rowStateVersion != rowStateVersion,
                drawingChanged: coordinator.searchText != searchText
                    || coordinator.focusedBlockId != focusedBlockId
                    || coordinator.focusedOccInBlock != focusedOccInBlock,
                // Only after a toggle, and only when the count stayed.
                sameRowIds: { installed.elementsEqual(blocks) { $0.id == $1.id } })
            switch update {
            case .install(let rows):
                // S7: the model is replaced wholesale, never merged. The parent's
                // table is authoritative at a version/width/rows change; between
                // them the coordinator's own copy is (it holds the height reports).
                coordinator.install(blocks: blocks, table: table, contentVersion: contentVersion, rows: rows)
            case .refresh:
                // Same rows, new highlighting (or a toggle that showed or
                // hid nothing: its control turns): hand the materialized cells
                // a fresh root view. SwiftUI diffs it and `.id(block.id)` keeps
                // each block's state (loaded images, rendered diagrams).
                coordinator.refreshMaterializedRootViews()
            case .none:
                break
            }
            // Taken only with a consistent pair: a toggle that arrived while the
            // table was still being measured is compared when it lands.
            coordinator.rowStateVersion = rowStateVersion
        }
        coordinator.searchText = searchText
        coordinator.focusedBlockId = focusedBlockId
        coordinator.focusedOccInBlock = focusedOccInBlock

        if let request = scrollRequest, request.token != coordinator.lastScrollToken {
            coordinator.lastScrollToken = request.token
            coordinator.scroll(to: request)
        }
    }

    // MARK: - Coordinator

    /// Owns the installed model (blocks + height table + generation), the
    /// AppKit objects, and every write to the scroll offset.
    ///
    /// Main-thread only: every entry point is either an `NSViewRepresentable`
    /// callback, an AppKit notification or a SwiftUI preference change.
    final class Coordinator: NSObject, NSTableViewDataSource, NSTableViewDelegate, PlaceProvider {

        // MARK: Installed model

        private(set) var blocks: [MarkdownBlock] = []
        private(set) var table: BlockHeightTable = .empty
        /// `-1` until the first install, so an empty first document still installs.
        private(set) var contentVersion: Int = -1
        /// Bumped on every wholesale replace. Part of a `.reported` row's height
        /// preference, which is what makes the placed view report again after a
        /// re-measure even when its natural height happens to be unchanged.
        private(set) var generation: Int = 0
        private var rowForBlockId: [String: Int] = [:]
        /// The reader's place as this list last set it — a restore, the
        /// reading-mode toggle, a jump — by block id. While the content top is
        /// still where it was put (`placed`; or a jump to it is in flight) this
        /// IS the reader's place, and it is read instead of the geometry:
        /// - `captureAnchor`: a style toggle or a restore can move the content
        ///   top across a row boundary (24 pt of inset, an offset into the gap
        ///   above the anchored block, an offset past a placeholder), and
        ///   re-anchoring on whatever row is under it now would tie the next
        ///   layout to a DIFFERENT block — the round trip then drifts by any
        ///   difference between the two layouts in between. Keeping the block
        ///   and the offset keeps every round trip exact.
        /// - `reportHeight`: the anchored block stays put on screen
        ///   (`RowGeometry.reportAction`).
        private var anchor: ReaderAnchor?
        /// The animated scroll of a jump, and the reader's scroll that stops
        /// it (`ScrollGlide`).
        private var glide = ScrollGlide()
        /// A programmatic animated scroll is on its way to `anchor`: reports
        /// re-aim it instead of compensating a content top that is mid-flight.
        private var isJumping: Bool { glide.isRunning }
        /// `.reported` blocks whose view has told this table its height: their
        /// height is no longer an estimate (`RowGeometry.anchorPlacement`).
        private var reportedBlocks: Set<String> = []
        /// The layout style changed and the table measured for the new width
        /// is not installed yet. Meanwhile the cells re-lay out at the new
        /// width inside the old rows, and the clip origin can move without
        /// this list moving it (seen: -24.5 and -37.5 pt between leaving
        /// Reading Mode and the new table — a text view under the top inset
        /// scrolling itself visible as it resized, now prevented by
        /// `DocumentCellTextView` — which re-anchored the reader on the block
        /// above). The anchor holds through the switch whatever moves the
        /// clip; the install puts the reader back on it.
        private var isSwitchingLayout = false
        private var layoutSwitchGeneration = 0
        /// A search jump into a block taller than the content area whose match
        /// could not be located yet (`aimAtPendingMatch`).
        private var matchAim = PendingMatchAim()
        /// A footnote landing's mark: due when the jump lands, gone with the
        /// reader's scroll, the next jump or a new table (v1.17).
        private var landingMarks = FootnoteLandingMarkState()
        /// What draws it (the document view's, `VirtualBlockList.landingMark`).
        var landingMark: FootnoteLandingMarkPresenter?
        /// The content top when the footnote jump now on its way was asked
        /// for: how far it moved the reader is told when it lands
        /// (`onFootnoteLanded`; one that moved nothing is no jump).
        private var footnoteJumpStartTop: CGFloat?
        /// The clip's moves: a landing mark goes when the view is no longer
        /// where the list put it (`clipMovedUnderLandingMark`).
        private var boundsObserver: NSObjectProtocol?
        var onFootnoteLanded: (FootnoteAim, CGFloat) -> Void = { _, _ in }
        /// Scroller drags and trackpad scrolls (`PendingMatchAim.readerScrolled`).
        private var liveScrollObserver: NSObjectProtocol?
        #if DEBUG
        /// Where the last `setContentTop` left the content top, to tell a clip
        /// move this list made from one something else made (logged with the
        /// stack that made it — `clipBoundsChanged`).
        private var expectedContentTop: CGFloat?
        private var isSettingContentTop = false
        private var isLiveScrolling = false
        private var debugObservers: [NSObjectProtocol] = []
        #endif

        private struct ReaderAnchor {
            let blockId: String
            /// Where the reader is: the content top's offset below the block's
            /// top, as captured from a real layout or asked for by a jump.
            var offset: CGFloat
            /// Where the content top actually is relative to that block top:
            /// `offset`, unless the block's estimated height cannot hold it
            /// (`RowGeometry.anchorPlacement`) or AppKit clamped the scroll at
            /// an end of the document.
            var placed: CGFloat
            /// A share of the block's height still to be put against its
            /// real height (`Anchor.share` on a block whose height is an
            /// estimate); nil once it is real, and for every other anchor.
            var share: CGFloat? = nil
        }

        // MARK: Inputs refreshed per update

        var content: (MarkdownBlock) -> AnyView = { _ in AnyView(EmptyView()) }
        var onHeightReport: (String, Int, CGFloat) -> Void = { _, _, _ in }
        /// `VirtualBlockList.documentRow` (a place names the parse's row).
        var documentRow: (String, Int) -> Int = { _, row in row }
        var setContentWidth: (CGFloat) -> Void = { _ in }
        var searchText: String = ""
        var rowStateVersion = 0
        var focusedBlockId: String?
        var focusedOccInBlock: Int?
        var lastScrollToken: Int = .min
        var lastFocusRequest: Int = 0
        /// Column cap + end padding currently in force. Adopted in
        /// `makeCoordinator` and changed only through `applyLayoutStyle`, which is
        /// what keeps the cells' layout width, the published `contentWidth` and
        /// the scroll insets in agreement.
        var layoutStyle: LayoutStyle = .standard

        // MARK: AppKit

        private weak var scrollView: BlockScrollView?
        private weak var tableView: BlockTableView?

        /// The document selection (v1.11 S-D4). Owned here — one per list, i.e.
        /// one per tab — so it lives exactly as long as the rows it indexes.
        let selection = SelectionController()

        // MARK: contentWidth reporting state

        /// Last width handed to the parent. 0 = never reported, which is the one
        /// case that skips the debounce (the height table is blocked on it).
        private var reportedContentWidth: CGFloat = 0
        /// Published widths the parent's binding has not received yet
        /// (`publish` hands each over one run-loop turn later).
        private var pendingPublishes = 0
        private var widthWork: DispatchWorkItem?
        private var frameObserver: NSObjectProtocol?
        /// `updateNSView` has run at least once, so `setContentWidth` is the
        /// parent's binding rather than the placeholder no-op. A width published
        /// before that would be lost — and the height table would never be
        /// measured, leaving a permanently blank document.
        private var isWired = false

        /// AppKit's fitting size of the scroll view, asked again only when its
        /// own geometry changes (`ListFitting`).
        private var fitting = ListFitting.Cache()

        func fittingSize(of scrollView: NSScrollView) -> CGSize {
            fitting.fittingSize(for: ListFitting.Geometry(scrollView)) { scrollView.fittingSize }
        }

        deinit {
            widthWork?.cancel()
            if let frameObserver { NotificationCenter.default.removeObserver(frameObserver) }
            if let liveScrollObserver { NotificationCenter.default.removeObserver(liveScrollObserver) }
            if let boundsObserver { NotificationCenter.default.removeObserver(boundsObserver) }
            #if DEBUG
            debugObservers.forEach { NotificationCenter.default.removeObserver($0) }
            #endif
        }

        func attach(scrollView: BlockScrollView, tableView: BlockTableView) {
            self.scrollView = scrollView
            self.tableView = tableView
            selection.attach(tableView: tableView)
            selection.spacingAbove = { [weak self] row in self?.table.spacing(row) ?? 0 }
            tableView.selectionController = selection
            scrollView.selectionController = selection
            scrollView.onEndLiveResize = { [weak self] in
                self?.clipFrameChanged(afterLiveResize: true)
            }
            scrollView.onReaderScroll = { [weak self] in self?.readerScrolled() }
            scrollView.scrollerRelay.onAction = { [weak self] in self?.readerScrolled() }
            // A scroller wired after `configure` is caught here (a no-op when
            // the relay already holds its place).
            scrollView.scrollerRelay.attach(to: scrollView.verticalScroller)
            scrollView.onScrollWheel = { [weak self] event in self?.scrollWheel(event) }
            liveScrollObserver = NotificationCenter.default.addObserver(
                forName: NSScrollView.willStartLiveScrollNotification, object: scrollView, queue: nil
            ) { [weak self] _ in
                // A trackpad gesture posts this too, from inside
                // `scrollWheel` — its glide decision is `scrollWheel(_:)`'s
                // (a flick's tail must not stop a glide). Anything else is
                // the scroller: new input.
                if NSApp.currentEvent?.type == .scrollWheel {
                    self?.matchAim.readerScrolled()
                    self?.clearLandingMark()
                } else {
                    self?.readerScrolled()
                }
            }
            frameObserver = NotificationCenter.default.addObserver(
                forName: NSView.frameDidChangeNotification,
                object: scrollView.contentView, queue: nil
            ) { [weak self] _ in
                self?.clipFrameChanged(afterLiveResize: false)
            }
            boundsObserver = NotificationCenter.default.addObserver(
                forName: NSView.boundsDidChangeNotification,
                object: scrollView.contentView, queue: nil
            ) { [weak self] _ in
                self?.clipMovedUnderLandingMark()
            }
            #if DEBUG
            observeClipMoves(scrollView)
            #endif
        }

        #if DEBUG
        /// DEBUG: logs every move of the clip origin that `setContentTop` did
        /// not make — outside a jump and a live (wheel, trackpad) scroll — with
        /// the stack that made it.
        private func observeClipMoves(_ scrollView: NSScrollView) {
            let center = NotificationCenter.default
            scrollView.contentView.postsBoundsChangedNotifications = true
            debugObservers.append(center.addObserver(forName: NSView.boundsDidChangeNotification,
                                                     object: scrollView.contentView, queue: nil) { [weak self] _ in
                self?.clipBoundsChanged()
            })
            debugObservers.append(center.addObserver(forName: NSScrollView.willStartLiveScrollNotification,
                                                     object: scrollView, queue: nil) { [weak self] _ in
                self?.isLiveScrolling = true
            })
            debugObservers.append(center.addObserver(forName: NSScrollView.didEndLiveScrollNotification,
                                                     object: scrollView, queue: nil) { [weak self] _ in
                self?.isLiveScrolling = false
                self?.expectedContentTop = self?.contentTopY()
            })
        }

        private func clipBoundsChanged() {
            guard !isSettingContentTop, !isJumping, !isLiveScrolling,
                  let expected = expectedContentTop else { return }
            let top = contentTopY()
            guard abs(top - expected) > 0.5 else { return }
            expectedContentTop = top
            listLog.debug("clipMoved: content top \(expected, format: .fixed(precision: 1)) → \(top, format: .fixed(precision: 1)) NOT by setContentTop\(self.isSwitchingLayout ? " (layout switch)" : "", privacy: .public)")
            for (index, frame) in Thread.callStackSymbols.prefix(40).enumerated() {
                listLog.debug("clipMoved #\(index): \(frame, privacy: .public)")
            }
        }
        #endif

        /// One turn later: the request arrives in the same SwiftUI update that
        /// removes the overlay, whose views may still hold focus until then.
        func restoreDocumentFocus() {
            DispatchQueue.main.async { [weak self] in
                self?.tableView?.takeFocusIfWindowHasNone()
            }
            // Again a moment later: a disappearing text field (the search bar)
            // can hold first responder until SwiftUI has torn it down. A no-op
            // when the first attempt worked or anything else took focus.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                self?.tableView?.takeFocusIfWindowHasNone()
            }
        }

        func setDocumentCovered(_ covered: Bool) {
            tableView?.isDocumentCovered = covered
        }

        // MARK: - Model installation (D7 anchor preservation)

        /// The whole visible geometry of one scroll position: which row was at
        /// the top of the content area, how far below its BLOCK's top we were,
        /// and two identities for finding that row again after the document
        /// changed shape — its content fingerprint (primary) and the source line
        /// it started at (fallback, D8).
        ///
        /// The offset is from the block, not from the row's top edge: the space
        /// above a block changes with zoom (and the block's neighbours), the
        /// reader's place in the block does not. Negative when the content top
        /// is in the space above the block.
        private struct CapturedAnchor {
            let row: Int
            /// The row's block: what a toggle's install finds it by
            /// (`BlockListUpdate.Rows.otherRows`; ids are stable within a parse).
            let blockId: String
            let offsetFromBlockTop: CGFloat
            let sourceLine: Int
            let signature: String
        }

        /// `rows` says how the new rows relate to the installed ones
        /// (`BlockListUpdate`): it decides what the selection keeps and how
        /// the reader's place is found again.
        func install(blocks newBlocks: [MarkdownBlock], table newTable: BlockHeightTable,
                     contentVersion newVersion: Int, rows: BlockListUpdate.Rows) {
            guard let tableView else { return }
            #if DEBUG
            let signpostID = listSignpost.makeSignpostID()
            let state = listSignpost.beginInterval("reloadData", id: signpostID,
                                                   "rows=\(newBlocks.count)")
            let started = DispatchTime.now()
            #endif

            let anchor = captureAnchor()
            let previousBlocks = blocks
            let previousCount = blocks.count
            var newRowForBlockId: [String: Int] = [:]
            newRowForBlockId.reserveCapacity(newBlocks.count)
            for (index, block) in newBlocks.enumerated() { newRowForBlockId[block.id] = index }
            // A toggle or a fold that hides the reader's block hands the anchor
            // to the row hiding it, kept where it is on screen when it was:
            // read both block spans while the previous layout is still
            // installed (`BlockListUpdate.restoredAnchor`).
            var previousSpans: [Int: ClosedRange<CGFloat>] = [:]
            if let anchor, rows == .otherRows, newRowForBlockId[anchor.blockId] == nil,
               let carried = BlockListUpdate.carriedAnchor(
                   fromRow: anchor.row, previousId: { $0 >= 0 && $0 < previousCount ? previousBlocks[$0].id : nil },
                   newRow: { newRowForBlockId[$0] }),
               carried.previousRow < tableView.numberOfRows, anchor.row < tableView.numberOfRows {
                for row in [anchor.row, carried.previousRow] {
                    let top = blockTopY(row)
                    previousSpans[row] = top...max(top, tableView.rect(ofRow: row).maxY)
                }
            }
            let previousLayout = previousSpans.isEmpty ? nil : BlockListUpdate.PreviousLayout(
                blockSpan: { previousSpans[$0] }, topInset: scrollView?.contentInsets.top ?? 0)
            self.anchor = nil
            glide.settle()
            isSwitchingLayout = false
            matchAim.drop()
            landingMarks.dropped()
            landingMark?.cancel()
            footnoteJumpStartTop = nil
            reportedBlocks = []

            blocks = newBlocks
            table = newTable
            contentVersion = newVersion
            generation += 1
            rowForBlockId = newRowForBlockId
            // Before `reloadData`, which configures cells (atomic-row tints)
            // from it. Clears the selection on a new content version, keeps it
            // across width-only reinstalls and carries it by block id
            // across a toggle.
            selection.install(blocks: newBlocks, rowForBlockId: rowForBlockId,
                              contentVersion: newVersion, rows: rows)

            // `reloadData()` re-queries `heightOfRow` for every row (verified on
            // macOS 15 for both an unchanged and a changed row count), so no
            // separate `noteHeightOfRows` pass is needed here.
            tableView.reloadData()
            if let anchor {
                restore(anchor, previousCount: previousCount, previousBlocks: previousBlocks, rows: rows,
                        previous: previousLayout)
            } else if previousCount == 0 {
                // First content in this list. The top content inset only becomes
                // visible space once the clip view is scrolled to its minimum,
                // and AppKit leaves the origin at 0 — i.e. one inset's worth
                // already "scrolled" — until something moves it. Parking here is
                // what puts the document's top padding on screen at open.
                #if DEBUG
                listLog.debug("install: first content → parking at content top")
                #endif
                setContentTop(0, animated: false)
            } else {
                // Content existed, but where the reader was could not be read
                // (hidden tab, window not laid out yet — see `captureAnchor`).
                // Leaving the clip origin ALONE is the only safe answer: parking
                // at the top would rewind every background tab whenever something
                // global re-measures them (toggling the ToC changes every tab's
                // width), and the offset the tab already has is still the offset
                // it should show when the user switches back to it.
                #if DEBUG
                listLog.debug("install: no anchor and \(previousCount) previous rows → clip origin left unchanged")
                #endif
            }

            #if DEBUG
            listSignpost.endInterval("reloadData", state)
            let elapsedMS = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
            listLog.debug("reloadData: \(newBlocks.count) rows, version=\(newVersion), width=\(newTable.contentWidth, format: .fixed(precision: 1)), anchor=\(anchor.map { "row \($0.row)+\($0.offsetFromBlockTop)" } ?? "none", privacy: .public), \(elapsedMS, format: .fixed(precision: 2)) ms")
            #endif
        }

        /// The document y of row `row`'s BLOCK top: below the space above it.
        /// What a `.top` jump scrolls to and what the scroll anchor is relative
        /// to (`RowGeometry.topTarget`).
        private func blockTopY(_ row: Int) -> CGFloat {
            guard let tableView else { return 0 }
            return RowGeometry.topTarget(rowRect: tableView.rect(ofRow: row), spacingAbove: table.spacing(row))
        }

        /// Where the reader is, or nil when that question has no answer.
        ///
        /// The nil cases are the point of this function. Native window tabbing
        /// gives every tab its OWN `NSWindow`, and a re-measure can be triggered
        /// for all of them at once (toggling the ToC changes every tab's content
        /// width), so this runs on tabs AppKit has never laid out and on windows
        /// restored from a saved session that are not on screen yet. There,
        /// `tableView`'s row geometry is zero or stale and `row(at:)` answers −1
        /// for reasons that have nothing to do with the scroll position —
        /// which is how a hidden tab used to end up anchored on its LAST row and
        /// scrolled to the end of its document.
        private func captureAnchor(preferringLastAnchor: Bool = true) -> CapturedAnchor? {
            guard let scrollView, let tableView, !blocks.isEmpty,
                  tableView.numberOfRows > 0 else {
                #if DEBUG
                listLog.debug("captureAnchor: nil — no content")
                #endif
                return nil
            }
            // Laid out at all? An un-laid-out table has zero bounds and answers
            // every geometry query with a placeholder.
            let clipBounds = scrollView.contentView.bounds
            guard tableView.bounds.height > 0,
                  clipBounds.height > 0, clipBounds.width > 0 else {
                #if DEBUG
                listLog.debug("captureAnchor: nil — not laid out (tableH=\(tableView.bounds.height, format: .fixed(precision: 1)), clip=\(clipBounds.width, format: .fixed(precision: 1))×\(clipBounds.height, format: .fixed(precision: 1)))")
                #endif
                return nil
            }
            // On screen at all? A background tab's window is neither visible nor
            // unoccluded, and its scroll offset is whatever the user left it at —
            // which is exactly what we want to keep, untouched.
            // `isVisible` only: a window covered by another app / on another
            // Space still has a valid layout and offset, so its anchor is
            // trustworthy; a non-selected native tab is ordered out and is not.
            guard let window = scrollView.window, window.isVisible else {
                #if DEBUG
                listLog.debug("captureAnchor: nil — window not visible")
                #endif
                return nil
            }

            let top = contentTopY()
            if preferringLastAnchor, let anchor, let row = anchoredRow(contentTop: top) {
                return CapturedAnchor(row: row, blockId: blocks[row].id, offsetFromBlockTop: anchor.offset,
                                      sourceLine: blocks[row].sourceLine,
                                      signature: blocks[row].anchorSignature)
            }
            var row = tableView.row(at: NSPoint(x: 0, y: max(0, top)))
            if row < 0 {
                // −1 means "no row at that point", which is only *legitimately*
                // true when we are scrolled past the last row into the bottom
                // inset. Anywhere else it is AppKit telling us the table is not
                // in a state to answer, and anchoring on the last row would jump
                // the document to its end.
                guard top >= tableView.bounds.height - 1 else {
                    #if DEBUG
                    listLog.debug("captureAnchor: nil — row(at: \(top, format: .fixed(precision: 1))) = −1 inside a \(tableView.bounds.height, format: .fixed(precision: 1)) pt table")
                    #endif
                    return nil
                }
                row = tableView.numberOfRows - 1
                #if DEBUG
                listLog.debug("captureAnchor: past the last row → row \(row)")
                #endif
            }
            guard row >= 0, row < blocks.count else { return nil }
            return CapturedAnchor(row: row, blockId: blocks[row].id,
                                  offsetFromBlockTop: RowGeometry.anchorOffset(
                                      contentTop: top, rowRect: tableView.rect(ofRow: row),
                                      spacingAbove: table.spacing(row)),
                                  sourceLine: blocks[row].sourceLine,
                                  signature: blocks[row].anchorSignature)
        }

        /// ⌘E's target line (E-D1): the selection's first row, else the row the
        /// scroll anchor would be captured from — so a hidden / un-laid-out tab
        /// answers nil (plain file open) instead of a placeholder row.
        func readingEditorLine() -> Int? {
            DocumentReadingPosition.editorLine(selection: selection.selection,
                                               topRow: captureAnchor(preferringLastAnchor: false)?.row,
                                               blocks: blocks)
        }

        /// The reader's place for Go ▸ Back / Forward: the scroll
        /// anchor, with its row named in the PARSE's rows (`documentRow`; a
        /// block this parse does not have keeps the list's row as the hint —
        /// the content still names it). Nil exactly when `captureAnchor` is.
        /// The anchor the list last set wins while it holds, as for a
        /// restore: a jump made during a jump's glide leaves from the glide's
        /// target, and a place put back by Back reads back identically.
        /// Asked on demand only (`DocumentReadingPosition.place`).
        func currentPlace() -> NavigationPlace? {
            guard let anchor = captureAnchor() else { return nil }
            let row = documentRow(anchor.blockId, anchor.row)
            // The block's height as this list lays it out (the parent's
            // table holds the same number for the parse's row): what an
            // offset inside the block is a fraction of. The space above it
            // in THIS list (its pair of shown rows): what an offset above the
            // block is a share of.
            let height = anchor.row < table.heights.count ? table.heights[anchor.row] : 0
            return NavigationPlace(sourceLine: anchor.sourceLine, signature: anchor.signature,
                                   rowHint: row >= 0 ? row : anchor.row, offset: anchor.offsetFromBlockTop,
                                   blockHeight: height, gapAbove: table.spacing(anchor.row))
        }

        /// `previousBlocks` / `rows`: the rows the anchor was captured in and
        /// how the new ones relate to them (`install`); a style switch
        /// restores into the same rows.
        private func restore(_ anchor: CapturedAnchor, previousCount: Int,
                             previousBlocks: [MarkdownBlock] = [], rows: BlockListUpdate.Rows = .sameRows,
                             previous: BlockListUpdate.PreviousLayout? = nil) {
            guard let tableView, !blocks.isEmpty else { return }
            #if DEBUG
            var contentMatch = "signature"
            #endif
            // The decision is `BlockListUpdate.restoredAnchor` (tested): a
            // toggle (`.otherRows`) follows the block — the reader stays
            // exactly where they were, the rows above a toggled summary do
            // not move, and a block now hidden hands over to the summary
            // that hides it — never the index.
            let restored = BlockListUpdate.restoredAnchor(
                row: anchor.row, offset: anchor.offsetFromBlockTop, rows: rows,
                previousCount: previousCount, newCount: blocks.count,
                previousId: { $0 >= 0 && $0 < previousBlocks.count ? previousBlocks[$0].id : nil },
                newRow: { self.rowForBlockId[$0] },
                previous: previous,
                byContent: {
                    // The document changed shape (auto-reload inserted or
                    // removed blocks), so the row index means nothing on its own.
                    //
                    // `sourceLine` alone is not enough either: inserting a few
                    // lines above the viewport shifts every following line, so
                    // "the first block starting at or after the old line" lands
                    // on the block BEFORE the one we were on (observed as a
                    // one-block drift on auto-reload). What the reader was
                    // looking at is the block's CONTENT, so that is the identity
                    // we match on, and `sourceLine` is only the fallback for a
                    // block that was itself edited. The rule is `AnchorResolver`'s,
                    // shared with Go ▸ Back / Forward; with no answer (the
                    // document now ends before that line) the last row.
                    let found = AnchorResolver.resolve(rowHint: anchor.row, signature: anchor.signature,
                                                       sourceLine: anchor.sourceLine, in: self.blocks)
                    #if DEBUG
                    if found?.match != .hint, found?.match != .signature { contentMatch = "sourceLine" }
                    #endif
                    return found?.row ?? (self.blocks.count - 1)
                })
            let row = restored.row
            let offset = restored.offset
            guard row >= 0, row < tableView.numberOfRows else { return }
            #if DEBUG
            let matchedBy = restored.match == .content ? contentMatch : String(describing: restored.match)
            listLog.debug("restoreAnchor: by \(matchedBy, privacy: .public), row \(anchor.row) → \(row), offset=\(offset, format: .fixed(precision: 1))")
            #endif
            place(row: row, offset: offset, animated: false)
        }

        /// Puts the reader `offset` below row `row`'s block top in the CURRENT
        /// layout — or inside the block, while its estimated height cannot hold
        /// that offset (`RowGeometry.anchorPlacement`) — and makes that the
        /// list's `anchor`. Animated = a jump: `isJumping` until it lands.
        private func place(row: Int, offset: CGFloat, animated: Bool, share: CGFloat? = nil) {
            guard let tableView, let scrollView, row >= 0, row < blocks.count,
                  row < tableView.numberOfRows else { return }
            let rect = tableView.rect(ofRow: row)
            let spacing = table.spacing(row)
            let blockTop = RowGeometry.topTarget(rowRect: rect, spacingAbove: spacing)
            let placement = RowGeometry.anchorPlacement(
                offset: offset, blockHeight: RowGeometry.contentRect(rowRect: rect, spacingAbove: spacing).height,
                topInset: scrollView.contentInsets.top,
                heightIsEstimate: heightIsEstimate(row))
            var completion: (() -> Void)?
            if animated {
                let token = glide.start()
                completion = { [weak self] in
                    guard let self, self.glide.landed(token) else { return }
                    #if DEBUG
                    listLog.debug("glide landed at top \(self.contentTopY(), format: .fixed(precision: 1))")
                    #endif
                    self.aimAtPendingMatch()
                    self.jumpSettled()
                }
            } else {
                glide.settle()
            }
            let reached = setContentTop(blockTop + placement, animated: animated, completion: completion)
            anchor = ReaderAnchor(blockId: blocks[row].id, offset: offset, placed: reached - blockTop, share: share)
            #if DEBUG
            listLog.debug("place: row \(row) offset=\(offset, format: .fixed(precision: 1)) placed=\(reached - blockTop, format: .fixed(precision: 1))\(animated ? " (jump)" : "", privacy: .public)")
            #endif
        }

        /// Row `row`'s block height is an estimate its view has not
        /// corrected yet (a `.reported` row that never reported).
        private func heightIsEstimate(_ row: Int) -> Bool {
            row < table.kinds.count && table.kinds[row] == .reported && row < blocks.count
                && !reportedBlocks.contains(blocks[row].id)
        }

        /// The reader scrolled with input that starts now (scroller, scroll
        /// keys, a drag-select at the edge): a match aim is dropped and a
        /// glide in flight stops where the view is, so their scroll goes on
        /// from there — no snap to the target, no second jump when the
        /// animation would have ended (`ScrollGlide`). Runs BEFORE the
        /// input's own scroll (`BlockTableView.scrollVertically`, the
        /// live-scroll notification).
        private func readerScrolled() {
            matchAim.readerScrolled()
            clearLandingMark()
            if glide.readerScrolled() { stopGlide() }
        }

        /// A footnote landing's mark goes at once — due or shown — when the
        /// reader scrolls (the aim's rule: whatever moves the document).
        private func clearLandingMark() {
            landingMarks.readerScrolled()
            landingMark?.cancel()
        }

        /// The clip moved: with a landing mark on screen, a view no longer
        /// where the list put it (`FootnoteLandingMarkState.viewStays`) was
        /// moved by the reader — by any means — and the mark goes. The
        /// list's own glide is not looked at until it ends.
        private func clipMovedUnderLandingMark() {
            guard landingMarks.shown != nil, !isJumping else { return }
            if !landingMarks.viewStays(at: contentTopY()) { landingMark?.cancel() }
        }

        /// A jump has landed — no glide running, nothing left to aim at: a
        /// footnote jump's mark goes on now, on what the text view of its
        /// block shows (`FootnoteLandingMark.range`), so its time starts
        /// where the reader looks; and how far it moved them goes to the
        /// history (`onFootnoteLanded`: one that moved nothing is no jump).
        private func jumpSettled() {
            guard matchAim.blockId == nil, !isJumping, let target = landingMarks.landed() else { return }
            let top = contentTopY()
            // Not where this list put it: the reader moved the view while
            // the jump was on its way. No mark; the jump is one (it moved
            // them).
            let readerMoved = !landingMarks.viewStays(at: top)
            let movedBy = readerMoved ? .infinity : footnoteJumpStartTop.map { abs(top - $0) } ?? .infinity
            footnoteJumpStartTop = nil
            // A turn later: this can run inside the SwiftUI update that
            // handed over the request (nothing to glide), where the history
            // must not change.
            DispatchQueue.main.async { [weak self] in self?.onFootnoteLanded(target.aim, movedBy) }
            guard !readerMoved, let tableView, let landingMark,
                  let textView = selection.displayedTextView(for: target.blockId, in: tableView),
                  let storage = textView.textStorage,
                  let range = FootnoteLandingMark.range(for: target.aim, in: storage) else {
                landingMarks.gone()
                return
            }
            landingMark.show(range, in: textView) { [weak self] in self?.landingMarks.gone() }
        }

        /// A wheel / trackpad event, BEFORE AppKit scrolls by it: the aim
        /// rule is unchanged (`PendingMatchAim.isReaderScroll`); the glide
        /// stops only for a vertical scroll that started during it
        /// (`ScrollGlide.scrollWheel`).
        private func scrollWheel(_ event: NSEvent) {
            if PendingMatchAim.isReaderScroll(event.phase, event.momentumPhase, event.scrollingDeltaY) {
                matchAim.readerScrolled()
                clearLandingMark()
            }
            #if DEBUG
            let wasGliding = glide.isRunning
            #endif
            let stops = glide.scrollWheel(phase: event.phase, momentumPhase: event.momentumPhase,
                                          deltaX: event.scrollingDeltaX, deltaY: event.scrollingDeltaY)
            #if DEBUG
            // E2E evidence for "did the wheel arrive during the glide": its
            // order against `scrollRequest` / `place … (jump)` / `glide stopped`.
            listLog.debug("wheel: phase=\(event.phase.rawValue) momentum=\(event.momentumPhase.rawValue) dy=\(event.scrollingDeltaY, format: .fixed(precision: 1)) precise=\(event.hasPreciseScrollingDeltas) gliding=\(wasGliding) → \(stops ? "stop" : "ignore", privacy: .public)")
            #endif
            if stops { stopGlide() }
        }

        private func stopGlide() {
            guard let scrollView else { return }
            ScrollGlide.stop(scrollView.contentView)
            scrollView.reflectScrolledClipView(scrollView.contentView)
            #if DEBUG
            expectedContentTop = contentTopY()
            listLog.debug("glide stopped by the reader at top \(self.contentTopY(), format: .fixed(precision: 1))")
            #endif
        }

        /// The row of `anchor` while it still holds: a jump to it is in
        /// flight, or the content top is where it was put. Nil once the reader
        /// has scrolled away (or the anchor's block is gone).
        private func anchoredRow(contentTop: CGFloat) -> Int? {
            guard let anchor, let tableView, let row = rowForBlockId[anchor.blockId],
                  row < tableView.numberOfRows, row < blocks.count else { return nil }
            if isJumping || isSwitchingLayout { return row }
            return RowGeometry.isAt(anchorOffset: anchor.placed, contentTop: contentTop,
                                    rowRect: tableView.rect(ofRow: row), spacingAbove: table.spacing(row))
                ? row : nil
        }

        // MARK: - Height reports (D3 "reported" rows)

        /// A placed `.reported` row measured itself. Bounded, converge-once
        /// feedback: the row's height does NOT influence the measurement (the
        /// hosted content is vertically `fixedSize`d), so applying the
        /// correction cannot produce another report.
        func reportHeight(blockId: String, height: CGFloat) {
            guard height > 0 else { return }
            guard let row = rowForBlockId[blockId], row < table.heights.count else { return }
            // Defensive: an exact row cannot know better than the measurer.
            guard row < table.kinds.count, table.kinds[row] == .reported else { return }
            reportedBlocks.insert(blockId)
            guard abs(height - table.heights[row]) >= 0.5 else { return }

            // The coordinator's own table is patched SYNCHRONOUSLY so that a
            // second report for the same row in the same layout pass compares
            // against this value rather than against the estimate. The block's
            // height only: the space above it stays as measured.
            table = table.replacingHeight(height, at: row)

            // Everything that touches AppKit waits a turn. This runs from
            // `onPreferenceChange`, i.e. from INSIDE a SwiftUI layout pass, and
            // `noteHeightOfRows` + a clip-origin write both re-enter layout —
            // re-entrancy that AppKit does not promise to survive. One turn later
            // is soon enough: until then the row keeps showing the estimate,
            // which is what it was showing anyway.
            let reportedGeneration = generation
            DispatchQueue.main.async { [weak self] in
                guard let self, let tableView = self.tableView else { return }
                // The model may have been replaced (re-parse, re-measure) or this
                // block may sit at a different row by now.
                guard self.generation == reportedGeneration,
                      self.rowForBlockId[blockId] == row,
                      row < self.table.heights.count else {
                    #if DEBUG
                    listLog.debug("reportHeight: row \(row) (\(blockId, privacy: .public)) dropped — model changed")
                    #endif
                    return
                }
                let target = max(1, self.table.heights[row])
                // Delta against the height AppKit is CURRENTLY laying the row out
                // at, not against the value this particular report replaced:
                // several reports can coalesce into one turn, and the
                // compensation has to cancel the shift the table view is actually
                // about to make. `rect(ofRow:)` includes the space above the
                // block, which the report does not change.
                let applied = tableView.rect(ofRow: row).height - self.table.spacing(row)
                let delta = target - applied
                guard abs(delta) >= 0.5 else {
                    self.onHeightReport(blockId, row, target)
                    return
                }
                // Read BEFORE `noteHeightOfRows`: at the end of the document a
                // shrinking row shortens the table and AppKit clamps the clip
                // origin by itself right there — reading the content top after
                // that applied the shrink twice (the last line ended up on the
                // window's bottom edge). Which reports move the scroll offset,
                // and how: `RowGeometry.reportAction`.
                let top = self.contentTopY()
                let anchorRow = self.anchoredRow(contentTop: top)
                let action = RowGeometry.reportAction(row: row, anchorRow: anchorRow,
                                                      blockTop: self.blockTopY(row), contentTop: top)

                NSAnimationContext.beginGrouping()
                NSAnimationContext.current.duration = 0
                tableView.noteHeightOfRows(withIndexesChanged: IndexSet(integer: row))
                NSAnimationContext.endGrouping()

                switch action {
                case .keep:
                    break
                case .shift where self.isJumping || self.isSwitchingLayout, .placeAnchor:
                    // Re-aim a jump in flight at its target's new place, put the
                    // reader back on the anchor during a layout switch (the clip
                    // may have moved under it), or into the block that just
                    // reported.
                    if let anchorRow, let anchor = self.anchor {
                        // A share still waiting for this block's real height
                        // is put against it now (`PlaceShare`).
                        let next = PlaceShare.afterReport(offset: anchor.offset, share: anchor.share,
                                                          reportedRowIsAnchor: row == anchorRow,
                                                          height: self.table.heights[anchorRow])
                        self.place(row: anchorRow, offset: next.offset, animated: self.isJumping, share: next.share)
                    }
                case .shift:
                    let reached = self.setContentTop(top + delta, animated: false)
                    if let anchorRow, self.anchor != nil {
                        // Moved with the block, unless AppKit clamped it.
                        self.anchor?.placed = reached - self.blockTopY(anchorRow)
                    }
                }

                #if DEBUG
                listLog.debug("reportHeight: row \(row) (\(blockId, privacy: .public)) \(applied, format: .fixed(precision: 1)) → \(target, format: .fixed(precision: 1)) at top \(top, format: .fixed(precision: 1)), anchor row \(anchorRow ?? -1): \(String(describing: action), privacy: .public)\(self.isJumping ? " (jump)" : "", privacy: .public)")
                #endif

                // The parent holds the authoritative table (it feeds the next
                // install), so it has to learn the same number.
                self.onHeightReport(blockId, row, target)
            }
        }

        // MARK: - Programmatic scrolling (D6)

        func scroll(to request: ScrollRequest) {
            // Every jump takes a landing mark away; a footnote jump asks for
            // its own, shown when it lands (`jumpSettled`).
            var markTarget: FootnoteLandingMarkState.Target?
            if case .footnote(let aim) = request.anchor, aim.marksLanding {
                markTarget = .init(blockId: request.blockId, aim: aim)
            }
            landingMarks.requested(markTarget)
            landingMark?.cancel()
            footnoteJumpStartTop = nil
            guard let tableView, let scrollView,
                  let row = rowForBlockId[request.blockId],
                  row < tableView.numberOfRows else { return }
            if markTarget != nil { footnoteJumpStartTop = contentTopY() }
            // The jump target is the reader's anchor from here on: a block above
            // it that reports its real height while the scroll is in flight, or
            // after it landed, moves the content top with it (`reportHeight`).
            // As an offset below the block's top, what `place` takes — a place's
            // offset is handed over as is, never through a document y and back
            // (that would round, and Back would not read back exactly).
            let offset: CGFloat
            var share: CGFloat?
            var needsMatch = false
            switch request.anchor {
            case .top:
                // The block's top, below the space above it: the content inset
                // is then the gap above it, as above the document's first block.
                offset = 0
            case .offset(let placeOffset):
                offset = placeOffset
            case .share(let placeShare):
                offset = PlaceShare.offset(placeShare, inBlockOfHeight: row < table.heights.count ? table.heights[row] : 0)
                share = PlaceShare.kept(placeShare, heightIsEstimate: heightIsEstimate(row))
            case .center, .match:
                // The BLOCK's middle (not its row's, which includes the space
                // above it) at the centre of the CONTENT area (between the
                // insets), not of the clip view — with equal top/bottom insets
                // these coincide. A block taller than that area: its focused
                // match (`RowGeometry.searchTarget`).
                let insets = scrollView.contentInsets
                let contentHeight = scrollView.contentView.bounds.height - insets.top - insets.bottom
                guard let search = RowGeometry.searchTarget(rowRect: tableView.rect(ofRow: row),
                                                            spacingAbove: table.spacing(row),
                                                            visibleHeight: contentHeight,
                                                            matchMidY: focusedMatchMidY(row: row),
                                                            withinBlock: request.anchor == .match)
                else { return }
                offset = search.target - blockTopY(row)
                needsMatch = search.needsMatch
            case .footnote(let aim):
                // The line when the block's view can say where it is; else
                // the block (a note: the share of the list before it) is
                // visited for an instant to read the line there
                // (`footnoteLineByVisiting`), so the jump glides ONCE,
                // straight to it. Failing that, the block first and the line
                // once the jump has landed.
                let insets = scrollView.contentInsets
                let contentHeight = scrollView.contentView.bounds.height - insets.top - insets.bottom
                var line = footnoteLine(row: row, aim: aim)
                var noteShare: CGFloat?
                if line == nil, case .note(let number) = aim, row < blocks.count,
                   case .text(let list) = blocks[row].content {
                    noteShare = FootnoteLinks.noteShare(number, in: list)
                } else if line == nil, case .heading(let index) = aim, row < blocks.count {
                    // A quote's heading: the share of its body before it.
                    noteShare = QuotedHeadings.of(blocks[row]).first { $0.index == index }?.share
                } else if line == nil, case .anchor(let name) = aim, row < blocks.count,
                          case .text(let text) = blocks[row].content {
                    // An HTML anchor in a text row: the share of its text before it.
                    noteShare = HTMLAnchors.share(of: name, in: text)
                }
                var landing = aim.contentTop(rowRect: tableView.rect(ofRow: row), spacingAbove: table.spacing(row),
                                             visibleHeight: contentHeight, line: line, noteShare: noteShare)
                if line == nil, landing.needsAim {
                    line = footnoteLineByVisiting(row: row, aim: aim, at: landing.target)
                    if let line {
                        landing = aim.contentTop(rowRect: tableView.rect(ofRow: row), spacingAbove: table.spacing(row),
                                                 visibleHeight: contentHeight, line: line)
                    }
                }
                offset = landing.target - blockTopY(row)
                needsMatch = landing.needsAim
            }
            #if DEBUG
            listLog.debug("scrollRequest: \(request.blockId, privacy: .public) row \(row) anchor=\(String(describing: request.anchor), privacy: .public) target=\(self.blockTopY(row) + offset, format: .fixed(precision: 1))")
            #endif
            place(row: row, offset: offset, animated: request.animated, share: share)
            if case .footnote(let aim) = request.anchor, needsMatch {
                matchAim.jumped(to: request.blockId, aimingAt: aim)
            } else {
                matchAim.jumped(to: request.blockId, needsMatch: needsMatch)
            }
            if needsMatch, !isJumping {
                // No glide to wait for (not animated, or already there).
                DispatchQueue.main.async { [weak self] in
                    self?.aimAtPendingMatch()
                    self?.jumpSettled()
                }
            } else if markTarget != nil, !isJumping {
                // A footnote jump that landed at once.
                DispatchQueue.main.async { [weak self] in self?.jumpSettled() }
            }
        }

        /// The footnote line in `row` whose view is not on display: the list
        /// goes to `contentTop` for an instant — in this turn, so no frame is
        /// drawn there — lays the rows out (the row's view is built and its
        /// text laid out), reads the line and comes back, the reader's anchor
        /// untouched. The jump then glides once, straight to the line: no
        /// second aim after it lands, no correction the reader sees, and the
        /// same landing from wherever it starts (a click, Forward). Nil when
        /// the view was not built by that layout pass.
        private func footnoteLineByVisiting(row: Int, aim: FootnoteAim, at contentTop: CGFloat) -> NSRect? {
            guard let tableView else { return nil }
            let start = contentTopY()
            let keptAnchor = anchor
            _ = setContentTop(contentTop, animated: false)
            tableView.layoutSubtreeIfNeeded()
            let line = footnoteLine(row: row, aim: aim)
            _ = setContentTop(start, animated: false)
            anchor = keptAnchor
            return line
        }

        /// The focused match's middle (document y) in `row`, from its text view
        /// — nil when the row is not the focused block or its view is not on
        /// display. A row of pictures with captions registers no text view:
        /// the caption that holds the match says where it is
        /// (`RowCaptionMatch`, 1.18).
        private func focusedMatchMidY(row: Int) -> CGFloat? {
            guard let tableView, row < blocks.count, !searchText.isEmpty,
                  let occurrence = focusedOccInBlock, focusedBlockId == blocks[row].id else { return nil }
            if let textView = selection.displayedTextView(for: blocks[row].id, in: tableView) {
                guard let rect = textView.searchMatchRect(term: searchText, occurrence: occurrence) else { return nil }
                return textView.convert(rect, to: tableView).midY
            }
            guard case .imageRow = blocks[row].content,
                  let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) else { return nil }
            return RowCaptionMatch.midY(in: cell, term: searchText, to: tableView)
        }

        /// The line a footnote link aims at in `row` (v1.17), in the
        /// list's coordinates: note N's first line in the footnote list, or
        /// the first reference to note N, found in the string the block's
        /// text view laid out (`FootnoteLinks.noteStart` / `referenceRange`)
        /// — nil while that view is not on display, or the line is not in it.
        private func footnoteLine(row: Int, aim: FootnoteAim) -> NSRect? {
            guard let tableView, row < blocks.count,
                  let textView = selection.displayedTextView(for: blocks[row].id, in: tableView),
                  let storage = textView.textStorage, let layoutManager = textView.layoutManager else { return nil }
            let index: Int?
            switch aim {
            case .note(let number): index = FootnoteLinks.noteStart(number, in: storage)
            case .reference(let number): index = FootnoteLinks.referenceRange(to: number, in: storage)?.location
            case .heading(let number):
                // Its text, not the air above it (`QuotedHeadings.landingLine`).
                guard let start = QuotedHeadings.start(of: number, in: storage),
                      let line = QuotedHeadings.landingLine(at: start, in: layoutManager, storage: storage)
                else { return nil }
                let origin = textView.textContainerOrigin
                return textView.convert(line.offsetBy(dx: origin.x, dy: origin.y), to: tableView)
            case .anchor(let name):
                // An HTML anchor's line, without the air above it, as a
                // quoted heading's (v1.18, `InlineAnchorAttribute`).
                guard let start = InlineAnchorAttribute.location(of: name, in: storage),
                      let line = QuotedHeadings.landingLine(at: start, in: layoutManager, storage: storage)
                else { return nil }
                let origin = textView.textContainerOrigin
                return textView.convert(line.offsetBy(dx: origin.x, dy: origin.y), to: tableView)
            }
            guard let index, index < storage.length else { return nil }
            let glyph = layoutManager.glyphIndexForCharacter(at: index)
            guard glyph < layoutManager.numberOfGlyphs else { return nil }
            layoutManager.ensureLayout(forGlyphRange: NSRange(location: glyph, length: 1))
            let line = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
            let origin = textView.textContainerOrigin
            return textView.convert(line.offsetBy(dx: origin.x, dy: origin.y), to: tableView)
        }

        /// A search jump into a block taller than the content area landed on
        /// the block, whose view was not on display to ask where the match is:
        /// now it is — glide on to the match. The row's cells are built by
        /// the next layout pass; one is forced, and failing that it is asked
        /// again on the next turns of the run loop. A footnote link's jump
        /// (v1.17) is aimed the same way, at its line.
        private func aimAtPendingMatch(retries: Int = 2) {
            guard let blockId = matchAim.blockId else { return }
            // Not if the reader has scrolled on meanwhile (their scroll drops
            // `matchAim`; the anchor check is the belt to those braces).
            guard let tableView, let scrollView, let row = rowForBlockId[blockId],
                  anchoredRow(contentTop: contentTopY()) == row else {
                matchAim.drop()
                landingMarks.dropped()   // it did not land where it aimed
                return
            }
            let insets = scrollView.contentInsets
            let contentHeight = scrollView.contentView.bounds.height - insets.top - insets.bottom
            let footnote = matchAim.footnote
            func aimedTop() -> CGFloat? {
                guard let footnote else { return focusedMatchMidY(row: row).map { $0 - contentHeight / 2 } }
                guard let line = footnoteLine(row: row, aim: footnote) else { return nil }
                return footnote.contentTop(rowRect: tableView.rect(ofRow: row), spacingAbove: table.spacing(row),
                                           visibleHeight: contentHeight, line: line).target
            }
            var target = aimedTop()
            if target == nil {
                tableView.layoutSubtreeIfNeeded()
                target = aimedTop()
            }
            guard let target else {
                if retries > 0 {
                    DispatchQueue.main.async { [weak self] in self?.aimAtPendingMatch(retries: retries - 1) }
                } else {
                    matchAim.drop()
                    jumpSettled()   // the block is there; a mark if its view can draw one
                }
                return
            }
            matchAim.drop()
            guard abs(target - contentTopY()) > 0.5 else {
                jumpSettled()   // already there: a footnote's mark goes on now
                return
            }
            place(row: row, offset: target - blockTopY(row), animated: true)
        }

        // MARK: - Scroll offset arithmetic
        //
        // One conversion, used by capture, restore, compensation and scrolling:
        // "document y of the top edge of the content area" ⇄ "clip view bounds
        // origin". Subtracting the document view's own frame origin keeps this
        // correct whether AppKit expresses the top content inset as a negative
        // clip origin or as an offset document view.

        private func contentTopY() -> CGFloat {
            guard let scrollView, let tableView else { return 0 }
            return scrollView.contentView.bounds.origin.y
                - tableView.frame.origin.y
                + scrollView.contentInsets.top
        }

        /// Scrolls so the content top is at `documentY`, as far as AppKit's
        /// clamp allows; returns the content top it goes to. `completion` runs
        /// when it is there (at once when nothing animates).
        @discardableResult
        private func setContentTop(_ documentY: CGFloat, animated: Bool,
                                   completion: (() -> Void)? = nil) -> CGFloat {
            guard let scrollView, let tableView else {
                completion?()
                return documentY
            }
            let clipView = scrollView.contentView
            let rawY = documentY + tableView.frame.origin.y - scrollView.contentInsets.top
            // AppKit's own clamp: honours the content insets, the document
            // height and the current elasticity, so there is no hand-rolled
            // bounds arithmetic to get wrong.
            let constrained = clipView.constrainBoundsRect(
                NSRect(origin: NSPoint(x: clipView.bounds.origin.x, y: rawY),
                       size: clipView.bounds.size)).origin
            #if DEBUG
            listLog.debug("setContentTop: documentY=\(documentY, format: .fixed(precision: 1)) tableOrigin=\(tableView.frame.origin.y, format: .fixed(precision: 1)) tableH=\(tableView.frame.height, format: .fixed(precision: 1)) clipOrigin=\(clipView.bounds.origin.y, format: .fixed(precision: 1)) clipH=\(clipView.bounds.height, format: .fixed(precision: 1)) insetTop=\(scrollView.contentInsets.top, format: .fixed(precision: 1)) rawY=\(rawY, format: .fixed(precision: 1)) constrained=\(constrained.y, format: .fixed(precision: 1)) animated=\(animated)")
            #endif
            let reached = constrained.y - tableView.frame.origin.y + scrollView.contentInsets.top
            landingMarks.listMoved(to: reached)
            guard abs(constrained.y - clipView.bounds.origin.y) > 0.01
                    || abs(constrained.x - clipView.bounds.origin.x) > 0.01 else {
                completion?()
                return reached
            }

            if animated {
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = 0.25
                    context.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                    clipView.animator().setBoundsOrigin(constrained)
                }, completionHandler: { [weak scrollView, weak self] in
                    if let scrollView { scrollView.reflectScrolledClipView(scrollView.contentView) }
                    #if DEBUG
                    self?.expectedContentTop = self?.contentTopY()
                    #endif
                    completion?()
                })
                scrollView.reflectScrolledClipView(clipView)
            } else {
                #if DEBUG
                isSettingContentTop = true
                defer { isSettingContentTop = false }
                #endif
                clipView.scroll(to: constrained)
                scrollView.reflectScrolledClipView(clipView)
                completion?()
            }
            #if DEBUG
            expectedContentTop = reached
            #endif
            return reached
        }

        // MARK: - contentWidth reporting (D4)

        /// The clip view's width, floored to whole points.
        ///
        /// The quantization is load-bearing, not cosmetic. Two different
        /// thresholds used to decide the same thing: the column moved on a 0.5 pt
        /// change while `contentWidth` was published on a 1 pt change, so a
        /// fractional clip width — routine, the sidebar's `DragGesture` produces
        /// them all day — could lay the cells out up to ~1.5 pt wider than the
        /// width the heights were measured at. Text then wraps one line further
        /// than the row is tall and overflows into the block below. Flooring both
        /// makes the two numbers move together by construction: the column can
        /// only change when a publish is also due, and layout width ==
        /// measurement width exactly.
        private func quantizedClipWidth() -> CGFloat {
            guard let scrollView else { return 0 }
            return floor(scrollView.contentView.bounds.width)
        }

        /// Keeps the single column exactly as wide as the visible content area,
        /// so `column.width` is the authoritative row width.
        private func syncColumnWidth() {
            guard let tableView, let column = tableView.tableColumns.first else { return }
            let available = quantizedClipWidth()
            guard available > 0, abs(column.width - available) > 0.5 else { return }
            column.width = available
        }

        /// The width a block view gets: the visible content width minus the
        /// horizontal padding the cell applies on both sides, capped in reading
        /// mode by `layoutStyle.maxContentWidth`.
        ///
        /// Read from the CLIP VIEW, not from the column, and 0 before the first
        /// layout: `NSTableColumn`'s default width is an arbitrary non-zero
        /// number, and publishing it would measure the whole document at a
        /// nonsense width — for a 10 000-line document, seconds of TextKit work
        /// for a table that is thrown away on the next frame. `syncColumnWidth`
        /// keeps the column equal to this, so the two never disagree.
        ///
        /// This is the ONE definition of the width the heights are measured at,
        /// and `rootView(for:)` expresses the same `min` as a SwiftUI frame — so
        /// layout width == measurement width by construction, at any clip width.
        private func currentContentWidth() -> CGFloat {
            let inner = columnInnerWidth()
            guard inner != 0 else { return 0 }
            return BlockLayout.Document.columnWidth(inner: inner, cap: layoutStyle.maxContentWidth)
        }

        /// The room the column has before any cap: the clip's whole points
        /// minus the horizontal padding on both sides; 0 before the first
        /// layout.
        func columnInnerWidth() -> CGFloat {
            let available = quantizedClipWidth()
            guard available > 0 else { return 0 }
            return available - 2 * Metrics.contentHorizontalPadding
        }

        // MARK: - Layout style (reading mode)

        /// Reading mode came on or went off.
        ///
        /// Three things move together, and the order is the point:
        ///
        ///  1. the scroll view's end insets (24 pt ⇄ 48 pt),
        ///  2. the cells' layout width (`rootView(for:)` reads the new cap, so the
        ///     MATERIALIZED cells have to be re-hosted — the rest pick it up when
        ///     AppKit builds them),
        ///  3. the width the heights are measured at, published to the parent,
        ///     whose `HeightsIdentity` task re-measures and installs a new table.
        ///
        /// Between 2 and 3 the text re-wraps inside the previous row heights —
        /// the same transient a live resize has, and for the same reason (the
        /// re-measure is the expensive half). The anchor is captured before and
        /// restored after, because changing the top inset alone would slide the
        /// document by the difference.
        func applyLayoutStyle(_ style: LayoutStyle) {
            guard style != layoutStyle else { return }
            let anchor = captureAnchor()
            let previousInset = layoutStyle.edgeInset
            layoutStyle = style
            applyContentInsets()
            refreshMaterializedRootViews()
            if let anchor {
                if anchor.row == 0 {
                    // At the top the larger/smaller inset IS the visible change.
                    restore(anchor, previousCount: blocks.count)
                } else {
                    // Mid-document: keep the content visually still. Preserving
                    // `contentTopY` would shift everything by the inset delta
                    // (a 24 pt jolt on every toggle); keeping the raw clip origin
                    // means restoring the document offset minus that delta.
                    let delta = layoutStyle.edgeInset - previousInset
                    place(row: anchor.row, offset: anchor.offsetFromBlockTop - delta, animated: false)
                }
                beginLayoutSwitch()
            }
            #if DEBUG
            listLog.debug("layoutStyle: cap=\(style.maxContentWidth.map { "\(Int($0))" } ?? "none", privacy: .public) padding=\(style.verticalPadding, format: .fixed(precision: 0))")
            #endif
            // Debounced like a resize, NOT immediate: leaving reading mode brings
            // the sidebars back through a 0.2 s animation, and an immediate
            // publish would measure the whole document at the still-sidebar-less
            // width and then again at the settled one. The re-arming debounce
            // collapses entry and exit to exactly one measure each.
            scheduleWidthReport()
        }

        /// `isSwitchingLayout` until the next install — or until the width
        /// report finds nothing to re-measure, or two seconds, whichever comes
        /// first, so a switch that never brings a new table cannot pin the
        /// anchor for good.
        private func beginLayoutSwitch() {
            isSwitchingLayout = true
            layoutSwitchGeneration += 1
            let switchGeneration = layoutSwitchGeneration
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.layoutSwitchGeneration == switchGeneration else { return }
                self.isSwitchingLayout = false
            }
        }

        private func applyContentInsets() {
            guard let scrollView else { return }
            let inset = layoutStyle.edgeInset
            scrollView.contentInsets = NSEdgeInsets(top: inset, left: 0, bottom: inset, right: 0)
        }

        private var isLiveResizing: Bool {
            guard let scrollView else { return false }
            return scrollView.inLiveResize || (scrollView.window?.inLiveResize ?? false)
        }

        private func clipFrameChanged(afterLiveResize: Bool) {
            // Always immediate — the text must re-wrap live while the user drags,
            // even though the (expensive) re-measure waits for the drag to settle.
            syncColumnWidth()
            guard isWired else { return }  // the first update picks the width up
            let width = currentContentWidth()
            guard width > 0 else { return }
            // First layout: the height table cannot be produced without a width,
            // so this one does not wait for the debounce.
            if reportedContentWidth == 0 {
                publish(width: width)
                return
            }
            guard abs(width - reportedContentWidth) >= 1 else { return }
            if afterLiveResize {
                publish(width: width)
                return
            }
            scheduleWidthReport()
        }

        /// Called from every `updateNSView`, but acts only in the one case the
        /// frame-change path cannot cover: a width that already existed before
        /// this coordinator was wired (a frame change between `makeNSView` and the
        /// first update, or a re-created representable). Without it the height
        /// table would never be measured and the document would stay blank.
        ///
        /// Deliberately NOT a general fast path: dragging the sidebar re-renders
        /// the parent on every frame while being no AppKit live resize at all, so
        /// publishing from here would re-measure the whole document per frame.
        func syncWidthIfNeeded(parentValue: CGFloat) {
            isWired = true
            syncColumnWidth()
            if reportedContentWidth > 0, parentValue > 0, pendingPublishes == 0,
               abs(parentValue - reportedContentWidth) >= 1 {
                // The parent measured a parse at a width it worked out itself
                // (a zoom in reading mode, `BlockLayout.Document.parseWidth`):
                // that is the width its table has now. Take it as reported, and
                // report the real column if the window moved meanwhile.
                reportedContentWidth = parentValue
                let width = currentContentWidth()
                if width > 0, abs(width - parentValue) >= 1 { scheduleWidthReport() }
                return
            }
            guard reportedContentWidth == 0 else { return }
            let width = currentContentWidth()
            guard width > 0, !isLiveResizing else { return }
            if abs(width - parentValue) >= 1 {
                publish(width: width)
            } else {
                // The parent already measured at this width (its state outlived
                // our AppKit views) — adopt it instead of re-publishing.
                reportedContentWidth = width
            }
        }

        /// 100 ms debounce; re-arms itself while a live resize is in progress so
        /// text re-wraps live inside the stale row heights and the (expensive)
        /// re-measure happens exactly once, when the drag settles.
        private func scheduleWidthReport() {
            widthWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                guard let self else { return }
                if self.isLiveResizing {
                    self.scheduleWidthReport()
                    return
                }
                let width = self.currentContentWidth()
                guard width > 0, abs(width - self.reportedContentWidth) >= 1 else {
                    // Same width: no new table is coming to end a layout switch.
                    self.isSwitchingLayout = false
                    return
                }
                self.publish(width: width)
            }
            widthWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1, execute: work)
        }

        private func publish(width: CGFloat) {
            guard isWired else { return }
            widthWork?.cancel()
            widthWork = nil
            reportedContentWidth = width
            #if DEBUG
            listLog.debug("contentWidth: \(width, format: .fixed(precision: 1))")
            #endif
            // Never inside an AppKit layout pass — SwiftUI state, one turn later.
            pendingPublishes += 1
            DispatchQueue.main.async { [weak self] in
                self?.setContentWidth(width)
                self?.pendingPublishes -= 1
            }
        }

        // MARK: - Cell content

        /// The hosted SwiftUI tree for one row.
        ///
        /// `fixedSize(vertical:)` is load-bearing: it proposes an unspecified
        /// height to the block view, exactly as `ScrollView` used to, so
        /// resizable content (images, diagram snapshots) keeps its natural
        /// aspect instead of being squeezed into the row we guessed — and so a
        /// row's height can never influence the height reported for it.
        fileprivate func rootView(for row: Int) -> AnyView {
            let block = blocks[row]
            // `captionSpacing`, not 0: a block view whose body is a TUPLE —
            // today only `ImageBlockView` (image + italic alt caption) — has its
            // elements flattened into whatever stack contains it, and in 1.8.0
            // that stack was the document's `VStack(spacing: 8)`. Single-view
            // bodies, which is every other kind, are unaffected by the spacing.
            let base = VStack(alignment: .leading, spacing: BlockLayout.ImageBlock.captionSpacing) {
                content(block)
            }
            // The hosting view is an environment boundary (same reason
            // `\.openURL` is re-injected in `MarkdownView.hostedBlockView`):
            // this is how a text view inside the cell finds the document
            // selection and learns which row it is, with no parameter threaded
            // through every block view.
            .environment(\.blockSelection, BlockSelectionContext(controller: selection, blockId: block.id))
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .fixedSize(horizontal: false, vertical: true)

            // The reading-mode column cap, expressed as a frame so that the LAYOUT
            // SYSTEM computes `min(clipWidth − 2 · padding, cap)` — the exact
            // expression `currentContentWidth()` publishes and the heights are
            // measured with. Baking the number into a padding instead would freeze
            // it at the width it had when this root view was built, and the clip
            // width moves without a rebuild all through a live resize: the cells
            // would then wrap at a width the row heights were never measured for
            // (and NSTableView does not clip its rows). The outer frame centres
            // the capped column; with no cap both frames take the full proposal
            // and change nothing, which is exactly the 1.8.0 geometry.
            //
            // The cap the CELLS use is never narrower than the width the installed
            // height table was measured at: entering reading mode narrows the
            // column only when the 720-measured table lands, so paragraphs never
            // wrap taller than their (still wide) rows and bleed into the block
            // below. Leaving lifts the cap at once — that only creates slack
            // inside rows, never overlap — and the re-measure closes it.
            let cellCap = cellColumnCap
            let column = base
                .frame(maxWidth: cellCap, alignment: .topLeading)
                .frame(maxWidth: .infinity, alignment: .center)

            // The space above the block (`BlockLayout.Spacing`) is the row's
            // top padding, OUTSIDE the height reporter: a report is the block's
            // height alone, like every height in the table.
            let spacing = table.spacing(row)
            let reports = row < table.kinds.count && table.kinds[row] == .reported
            if reports {
                return AnyView(
                    column
                        .modifier(RowHeightReporter(blockId: block.id, generation: generation,
                                                    report: { [weak self] id, height in
                                                        self?.reportHeight(blockId: id, height: height)
                                                    }))
                        .padding(.top, spacing)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .padding(.horizontal, Metrics.contentHorizontalPadding)
                        .id(block.id)
                )
            }
            return AnyView(
                column
                    .padding(.top, spacing)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                    .padding(.horizontal, Metrics.contentHorizontalPadding)
                    .id(block.id)
            )
        }

        /// The widest the block column may lay out in a cell — see the reading-
        /// mode comment in `rootView(for:)`. Also the width of an atomic row's
        /// selection tint, so the tint covers the column and not the margins.
        private var cellColumnCap: CGFloat {
            let styleCap = layoutStyle.maxContentWidth ?? .infinity
            return table.contentWidth > 0 ? max(styleCap, table.contentWidth) : styleCap
        }

        /// Hands a cell everything about the document selection it draws itself:
        /// the column its tint spans and whether its row is tinted right now.
        private func configureSelectionTint(_ cell: BlockHostingCell, row: Int) {
            cell.selectionTintColumnCap = cellColumnCap
            cell.spacingAbove = table.spacing(row)
            cell.selectionTintLeadingInset = row >= 0 && row < blocks.count
                ? BlockLayout.ListInset.leading(listIndent: blocks[row].listIndent, contentWidth: table.contentWidth)
                : 0
            cell.isSelectionTintInsetTrailing = row >= 0 && row < blocks.count && blocks[row].isInRightToLeftList
            cell.isSelectionTinted = selection.wantsTint(row: row)
        }

        /// D11 — re-host the MATERIALIZED rows with a freshly built root view.
        /// Rows AppKit has not built a cell for yet pick up the new closure when
        /// it does.
        ///
        /// `preparedContentRect` — not just `visibleRect` — because AppKit
        /// pre-materializes cells above and below the viewport (overdraw). Those
        /// cells exist with the OLD search term baked in, and scrolling them into
        /// view does not rebuild them, so a highlight would simply be missing
        /// until they left the prepared area and came back.
        func refreshMaterializedRootViews() {
            guard let tableView else { return }
            let area = tableView.preparedContentRect.union(tableView.visibleRect)
            let range = tableView.rows(in: area)
            guard range.length > 0 else { return }
            for row in range.location..<(range.location + range.length) {
                guard row >= 0, row < blocks.count else { continue }
                guard let cell = tableView.view(atColumn: 0, row: row,
                                                makeIfNecessary: false) as? BlockHostingCell else { continue }
                cell.hostingView.rootView = rootView(for: row)
                configureSelectionTint(cell, row: row)
            }
        }

        // MARK: - NSTableViewDataSource / Delegate

        func numberOfRows(in tableView: NSTableView) -> Int { blocks.count }

        func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
            guard row >= 0, row < table.heights.count else { return 1 }
            // The space above the block, then the block. AppKit rejects
            // non-positive row heights.
            return max(1, table.rowHeight(row))
        }

        func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?,
                       row: Int) -> NSView? {
            guard row >= 0, row < blocks.count else { return nil }
            let root = rootView(for: row)
            if let cell = tableView.makeView(withIdentifier: BlockHostingCell.reuseIdentifier,
                                             owner: self) as? BlockHostingCell {
                cell.hostingView.rootView = root
                configureSelectionTint(cell, row: row)
                return cell
            }
            let cell = BlockHostingCell(rootView: root)
            configureSelectionTint(cell, row: row)
            return cell
        }

        /// Rows are content, not choices — nothing is ever selected (D10).
        func tableView(_ tableView: NSTableView,
                       selectionIndexesForProposedSelection proposedSelectionIndexes: IndexSet) -> IndexSet {
            IndexSet()
        }

        func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }
    }
}

// MARK: - Height reporting

/// One row's natural height, tagged so a report is never mistaken for another's.
///
/// `generation` is why the tag matters: cells are REUSED, and
/// `onPreferenceChange` only fires when the value changes. Without the
/// generation, a row whose natural height happens to equal the value the
/// preference last carried would stay silent after a re-measure — and keep the
/// estimate. With it, every `.reported` row speaks exactly once per generation.
private struct RowHeightReport: Equatable {
    let blockId: String
    let generation: Int
    let height: CGFloat
}

private struct RowHeightPreferenceKey: PreferenceKey {
    static var defaultValue: RowHeightReport? { nil }
    static func reduce(value: inout RowHeightReport?, nextValue: () -> RowHeightReport?) {
        value = value ?? nextValue()
    }
}

/// Applied ONLY to `.reported` rows (`RowKind.reported`). Exact rows are laid
/// out by `BlockHeightMeasurer` with the real string at the real width; letting
/// them report would trade a known-exact number for a round trip.
private struct RowHeightReporter: ViewModifier {
    let blockId: String
    let generation: Int
    let report: (String, CGFloat) -> Void

    func body(content: Content) -> some View {
        content
            .background(
                GeometryReader { proxy in
                    Color.clear.preference(
                        key: RowHeightPreferenceKey.self,
                        value: RowHeightReport(blockId: blockId, generation: generation,
                                               height: proxy.size.height))
                }
            )
            .onPreferenceChange(RowHeightPreferenceKey.self) { value in
                guard let value, value.height > 0 else { return }
                report(value.blockId, value.height)
            }
    }
}

// MARK: - Scroll view

/// The document's scroll view: it tells the coordinator what the reader does
/// to the document — the end of a window resize (an immediate, non-debounced
/// content-width report, so the re-measure lands within a frame or two of the
/// user letting go instead of waiting out the debounce), every wheel /
/// trackpad event before it scrolls, a scroll key or an edge drag-select
/// (`onReaderScroll`), a move of the vertical scroller (`scrollerRelay`) —
/// and hands clicks in the content insets to the selection controller.
final class BlockScrollView: NSScrollView {
    var onEndLiveResize: (() -> Void)?
    /// The reader scrolled: a scroll key or a drag-select at the edge
    /// (`BlockTableView.scrollVertically`).
    var onReaderScroll: (() -> Void)?
    /// Every wheel / trackpad event, before it scrolls (the coordinator's
    /// `scrollWheel(_:)` decides what it means for an aim and a glide).
    var onScrollWheel: ((NSEvent) -> Void)?
    /// The vertical scroller moved the document: a drag, a click in its
    /// track or a value set through accessibility (the coordinator sets
    /// `onAction`).
    let scrollerRelay = ReaderScrollerRelay()

    /// A scroller whose target / action AppKit sets (or puts back) only at a
    /// layout is caught here; an identity compare when the relay already
    /// holds its place.
    override func tile() {
        super.tile()
        scrollerRelay.attach(to: verticalScroller)
    }

    override func scrollWheel(with event: NSEvent) {
        onScrollWheel?(event)
        super.scrollWheel(with: event)
    }
    /// Clicks in the content insets above the first / below the last row land
    /// on the clip view, whose responder chain ends here, not at the table —
    /// they still belong to the document (a click there clears the selection,
    /// a drag from there selects).
    weak var selectionController: SelectionController?

    override func viewDidEndLiveResize() {
        super.viewDidEndLiveResize()
        onEndLiveResize?()
    }

    override func mouseDown(with event: NSEvent) {
        guard let selectionController else {
            super.mouseDown(with: event)
            return
        }
        selectionController.mouseDown(with: event)
    }
}

// MARK: - Table view

/// Keyboard scrolling (D10).
///
/// Two reasons this is hand-rolled rather than delegated to AppKit:
///
///  * `NSTableView` would otherwise spend these keys on row selection and
///    type-select, and it does not implement any scrolling action itself.
///  * `NSScrollView` does not implement the `NSStandardKeyBindingResponding`
///    scroll actions either — measured on macOS 15, `responds(to:)` is false for
///    `scrollPageDown:`, `scrollPageUp:`, `scrollLineDown:`, `scrollLineUp:`,
///    `scrollToBeginningOfDocument:` and `scrollToEndOfDocument:`; calling them
///    would raise an unrecognised selector. `pageDown:`/`pageUp:` do exist but
///    were measured to be no-ops on a programmatic call.
///
/// So the distances come from the scroll view's own metrics
/// (`verticalPageScroll` is the page OVERLAP, `verticalLineScroll` the arrow-key
/// step) and the clip view is moved through `constrainBoundsRect`, which is the
/// same clamp AppKit applies to a wheel scroll.
///
/// Since v1.11 the table is THE document's first responder (S-D4): a click
/// anywhere in the document — text included, because the text views refuse
/// first responder — lands focus here, so these keys, ⌘C and ⌘A all reach it.
final class BlockTableView: NSTableView {

    override var acceptsFirstResponder: Bool { true }

    /// The document selection. Weak: the coordinator owns it.
    weak var selectionController: SelectionController?

    // MARK: Document selection (S-D4 / S-D6)

    /// Clicks in the inter-row gaps and margins, and clicks on rows whose
    /// SwiftUI content does not consume them (`NSHostingView` forwards an
    /// unhandled `mouseDown` up the responder chain to here — verified). The
    /// same tracking loop as a click on text. Never `super`: NSTableView's own
    /// tracking would run row selection, which this table never has (D10).
    override func mouseDown(with event: NSEvent) {
        guard let selectionController else {
            super.mouseDown(with: event)
            return
        }
        selectionController.mouseDown(with: event)
    }

    /// Not `super`: NSTableView outlines the clicked row while a context menu
    /// is open ("menu row highlighting") — a list affordance, not a document's.
    override func rightMouseDown(with event: NSEvent) {
        guard let selectionController else {
            super.rightMouseDown(with: event)
            return
        }
        NSMenu.popUpContextMenu(selectionController.contextMenu(for: event), with: event, for: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let selectionController else { return super.menu(for: event) }
        return selectionController.contextMenu(for: event)
    }

    /// Edit ▸ Copy (⌘C) and the context menu's Copy: the document selection.
    @objc func copy(_ sender: Any?) {
        selectionController?.copySelection()
    }

    /// Edit ▸ Select All (⌘A): the whole document, not every row of a list.
    override func selectAll(_ sender: Any?) {
        guard let selectionController else {
            super.selectAll(sender)
            return
        }
        selectionController.selectAll()
    }

    /// Edit ▸ Speech ▸ Start Speaking: reads the document selection.
    @objc func startSpeaking(_ sender: Any?) {
        selectionController?.startSpeaking()
    }

    @objc func stopSpeaking(_ sender: Any?) {
        selectionController?.stopSpeaking()
    }

    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        guard let selectionController else { return super.validateUserInterfaceItem(item) }
        switch item.action {
        case #selector(copy(_:)), #selector(startSpeaking(_:)):
            return selectionController.hasSelection
        case #selector(stopSpeaking(_:)):
            return selectionController.isSpeaking
        case #selector(selectAll(_:)):
            return numberOfRows > 0
        default:
            return super.validateUserInterfaceItem(item)
        }
    }

    // MARK: Services (app menu ▸ Services on the selection)

    /// Offers the selection to services that take text and return nothing
    /// (Look Up in Dictionary, New Note, Search with …). Read-only document:
    /// services that REPLACE the selection are not offered.
    override func validRequestor(forSendType sendType: NSPasteboard.PasteboardType?,
                                 returnType: NSPasteboard.PasteboardType?) -> Any? {
        if let selectionController, selectionController.hasSelection, returnType == nil,
           let sendType, sendType == .string || sendType == .rtf {
            return self
        }
        return super.validRequestor(forSendType: sendType, returnType: returnType)
    }

    // MARK: Initial focus (S-D4)

    /// A freshly opened (or re-hosted) document has nothing focused — the
    /// window itself is first responder — so ⌘A/⌘C would be dead until the
    /// first click. Take focus then, and only then: never from the search
    /// field or any other control that already has it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        DispatchQueue.main.async { [weak self] in self?.takeFocusIfWindowHasNone() }
    }

    /// Something is drawn OVER the document (the graphic preview): taking
    /// focus then would send Space/arrows/⌘A to a document the reader cannot
    /// see. Set by the coordinator from `VirtualBlockList.isCovered`.
    var isDocumentCovered = false

    func takeFocusIfWindowHasNone() {
        guard !isDocumentCovered, let window, window.isKeyWindow, window.attachedSheet == nil,
              Self.isNothingFocused(window.firstResponder, in: window) else { return }
        window.makeFirstResponder(self)
    }

    /// "Nothing" = no responder, the window itself, or the SwiftUI hosting
    /// view at the root of the window (where focus lands when a focused SwiftUI
    /// control — e.g. the search field — disappears). A text field, a text
    /// view or any other control is something, and keeps its focus.
    static func isNothingFocused(_ responder: NSResponder?, in window: NSWindow) -> Bool {
        guard let responder else { return true }
        if responder === window || responder === window.contentView { return true }
        if responder is NSText || responder is NSControl || responder is BlockTableView { return false }
        return NSStringFromClass(type(of: responder)).contains("HostingView")
    }

    override func keyDown(with event: NSEvent) {
        guard enclosingScrollView != nil else {
            super.keyDown(with: event)
            return
        }
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        // ⌘/⌥/⌃ combinations belong to menus and text views, not to scrolling.
        guard flags.isDisjoint(with: [.command, .option, .control]) else {
            super.keyDown(with: event)
            return
        }

        switch event.keyCode {
        case 121:  // Page Down
            scrollVertically(by: pageDistance)
        case 116:  // Page Up
            scrollVertically(by: -pageDistance)
        case 115:  // Home
            scrollVertically(by: -Self.toTheEnd)
        case 119:  // End
            scrollVertically(by: Self.toTheEnd)
        case 125:  // ↓
            scrollVertically(by: lineDistance)
        case 126:  // ↑
            scrollVertically(by: -lineDistance)
        case 123, 124:  // ← → : the document never scrolls horizontally
            return
        case 49:  // Space / ⇧Space
            scrollVertically(by: flags.contains(.shift) ? -pageDistance : pageDistance)
        default:
            super.keyDown(with: event)
        }
    }

    /// Far enough that `constrainBoundsRect` lands exactly on the document edge.
    private static let toTheEnd: CGFloat = 1e7

    private var pageDistance: CGFloat {
        guard let scrollView = enclosingScrollView else { return 0 }
        // `verticalPageScroll` is the overlap AppKit keeps between pages.
        return max(1, scrollView.contentView.bounds.height - scrollView.verticalPageScroll)
    }

    private var lineDistance: CGFloat {
        enclosingScrollView?.verticalLineScroll ?? 10
    }

    /// The reader's own scroll (keys, a drag-select at the edge).
    func scrollVertically(by dy: CGFloat) {
        guard let scrollView = enclosingScrollView else { return }
        (scrollView as? BlockScrollView)?.onReaderScroll?()
        let clipView = scrollView.contentView
        let proposed = NSRect(origin: NSPoint(x: clipView.bounds.origin.x,
                                             y: clipView.bounds.origin.y + dy),
                              size: clipView.bounds.size)
        let target = clipView.constrainBoundsRect(proposed).origin
        guard abs(target.y - clipView.bounds.origin.y) > 0.01 else { return }
        clipView.scroll(to: target)
        scrollView.reflectScrolledClipView(clipView)
    }
}

extension BlockTableView: NSServicesMenuRequestor {
    /// Services receive the same plain text + RTF as ⌘C (one builder).
    func writeSelection(to pboard: NSPasteboard, types: [NSPasteboard.PasteboardType]) -> Bool {
        guard let output = selectionController?.selectionOutput() else { return false }
        let wanted = types.filter { $0 == .string || $0 == .rtf }
        guard !wanted.isEmpty else { return false }
        pboard.declareTypes(wanted, owner: nil)
        var wrote = false
        if wanted.contains(.string) {
            wrote = pboard.setString(output.plain, forType: .string) || wrote
        }
        if wanted.contains(.rtf),
           let data = try? output.rtf.data(from: NSRange(location: 0, length: output.rtf.length),
                                           documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            wrote = pboard.setData(data, forType: .rtf) || wrote
        }
        return wrote
    }
}

// MARK: - Cell

/// One row = one `NSHostingView` over the block's SwiftUI view (D2).
///
/// `sizingOptions = []` and a manual frame: the row height comes from the
/// measured `BlockHeightTable`, so the hosting view must not derive its own size
/// from the content (that is the feedback loop this whole design exists to
/// avoid).
final class BlockHostingCell: NSTableCellView {
    static let reuseIdentifier = NSUserInterfaceItemIdentifier("QMDBlockCell")

    let hostingView: NSHostingView<AnyView>
    /// Created on first use: most rows are never tinted.
    private var tintView: SelectionTintView?

    /// Whether the document selection covers this row and the row cannot draw
    /// the selection itself (atomic rows — S-D3 — and text rows with no text
    /// view to draw in). Set by the coordinator / selection controller.
    var isSelectionTinted = false {
        didSet {
            guard isSelectionTinted != oldValue else { return }
            if isSelectionTinted {
                if tintView == nil {
                    let tint = SelectionTintView()
                    addSubview(tint, positioned: .above, relativeTo: hostingView)
                    tintView = tint
                }
                tintView?.isHidden = false
                needsLayout = true
            } else {
                tintView?.isHidden = true
            }
        }
    }

    /// The widest the block column gets (reading mode caps it; `.infinity`
    /// otherwise) — the tint covers the column, not the side margins.
    var selectionTintColumnCap: CGFloat = .infinity {
        didSet { if selectionTintColumnCap != oldValue { needsLayout = true } }
    }

    /// The row's space above its block (`BlockHeightTable.spacing(_:)`): the
    /// tint covers the block, not the gap above it.
    var spacingAbove: CGFloat = 0 {
        didSet { if spacingAbove != oldValue { needsLayout = true } }
    }

    /// How far the block is moved in under the list item that owns it
    /// (`BlockLayout.ListInset`, what `MarkdownView.blockView` pads it by):
    /// the tint starts where the block does, not at the column's margin.
    var selectionTintLeadingInset: CGFloat = 0 {
        didSet { if selectionTintLeadingInset != oldValue { needsLayout = true } }
    }

    /// The block is moved in from the column's RIGHT edge (its list reads
    /// right to left, `MarkdownBlock.isInRightToLeftList`): the inset comes
    /// off the tint's right side.
    var isSelectionTintInsetTrailing = false {
        didSet { if isSelectionTintInsetTrailing != oldValue { needsLayout = true } }
    }

    init(rootView: AnyView) {
        hostingView = NSHostingView(rootView: rootView)
        super.init(frame: .zero)
        identifier = Self.reuseIdentifier
        hostingView.sizingOptions = []
        hostingView.translatesAutoresizingMaskIntoConstraints = true
        hostingView.autoresizingMask = [.width, .height]
        addSubview(hostingView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        hostingView.frame = bounds
        if let tintView, !tintView.isHidden {
            // Same geometry `rootView(for:)` gives the content: the horizontal
            // padding on both sides, then the column cap, centred.
            let padding = BlockLayout.Document.contentHorizontalPadding
            let width = max(0, min(bounds.width - 2 * padding, selectionTintColumnCap))
            // The block's part of the cell: below the space above it. The
            // cell is not flipped, so "below" is the lower part of `bounds`.
            var block = RowGeometry.contentRect(rowRect: NSRect(origin: .zero, size: bounds.size),
                                                spacingAbove: spacingAbove)
            if !isFlipped { block.origin.y = 0 }
            let inset = min(selectionTintLeadingInset, width)
            tintView.frame = NSRect(x: (bounds.width - width) / 2 + (isSelectionTintInsetTrailing ? 0 : inset), y: block.minY,
                                    width: width - inset, height: block.height)
        }
    }

    /// Repaint after the window's key state changed (emphasized ⇄ unemphasized).
    func redrawSelectionTint() {
        tintView?.needsDisplay = true
    }
}

/// The highlight over a selected atomic row (S-D3): the selection colour at a
/// third of its strength, so the image / diagram stays readable under it.
///
/// Drawn in AppKit, above the hosted SwiftUI content — and invisible to the
/// mouse: `hitTest` answers nil, so the Mermaid diagram's transparent preview
/// button and an image's click-to-enlarge receive their clicks exactly as
/// without a selection.
final class SelectionTintView: NSView {
    static let alpha: CGFloat = 0.35

    override var isOpaque: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let base = (window?.isKeyWindow ?? false)
            ? NSColor.selectedTextBackgroundColor
            : NSColor.unemphasizedSelectedTextBackgroundColor
        base.withAlphaComponent(Self.alpha).setFill()
        dirtyRect.intersection(bounds).fill(using: .sourceOver)
    }
}

// MARK: - Document selection (v1.11 S-D2 … S-D6, S-D11)

/// What a text view inside a cell needs to join the document selection: the
/// controller, and the block its row shows.
///
/// Travels through the SwiftUI environment (`rootView(for:)` injects it at the
/// hosting view, an environment boundary), so the block views need no new
/// parameters — any `SelfSizingTextView` in a cell registers itself under the
/// cell's block id, whatever block view hosts it.
struct BlockSelectionContext: Equatable {
    weak var controller: SelectionController?
    let blockId: String

    /// Identity, not value: a root view rebuilt for the same row (search
    /// highlighting, reading mode) must not look like a change to SwiftUI.
    static func == (lhs: BlockSelectionContext, rhs: BlockSelectionContext) -> Bool {
        lhs.controller === rhs.controller && lhs.blockId == rhs.blockId
    }
}

private struct BlockSelectionKey: EnvironmentKey {
    static let defaultValue: BlockSelectionContext? = nil
}

extension EnvironmentValues {
    /// Set per row by `VirtualBlockList.Coordinator.rootView(for:)`; nil outside
    /// the document list (print/PDF views, previews).
    var blockSelection: BlockSelectionContext? {
        get { self[BlockSelectionKey.self] }
        set { self[BlockSelectionKey.self] = newValue }
    }
}

/// Hover for the buttons a block shows under the pointer (heading copy, code
/// copy, diagram zoom). SwiftUI also reports a hover for a row that lies
/// OUTSIDE the clip view: with the pointer resting just below the window, the
/// rows the document scrolls past that point became "hovered", and no mouse
/// move ever ended it — copy icons stayed on every few headings after a
/// search jump or a keyboard scroll. So the hover counts only while the
/// pointer is really over the visible document
/// (`SelectionController.pointerIsOverVisibleDocument`), checked on every
/// move (continuous hover), so a real hover after such a report still shows.
/// Outside the document list (no `blockSelection`) it is a plain hover.
struct DocumentHover: ViewModifier {
    @Environment(\.blockSelection) private var blockSelection
    let onChange: (Bool) -> Void
    @State private var reported = false

    func body(content: Content) -> some View {
        content.onContinuousHover { phase in
            let hovering: Bool
            switch phase {
            case .active:
                hovering = blockSelection?.controller?.pointerIsOverVisibleDocument() ?? true
            case .ended:
                hovering = false
            }
            guard hovering != reported else { return }
            reported = hovering
            onChange(hovering)
        }
    }
}

extension View {
    /// `onHover` for a block's hover buttons (`DocumentHover`).
    func documentHover(perform action: @escaping (Bool) -> Void) -> some View {
        modifier(DocumentHover(onChange: action))
    }
}

/// The document's ONE selection and everything that edits, draws and copies it
/// (S-D4). Owned by `VirtualBlockList.Coordinator`; main-thread only (every
/// entry point is an AppKit event, a menu action or a representable update).
///
/// Why one controller and not N native selections: a selection spans rows,
/// rows are cells that come and go, and only one view can be first responder
/// — so a native selection lives in one view, dies with it on reuse, and
/// renders inactive (grey) everywhere else. Here the selection is a value
/// (`DocumentSelection`), the table is the first responder, and each
/// materialized text view draws the part of the selection that falls inside it.
final class SelectionController: NSObject {

    // MARK: Inputs (refreshed by every `updateNSView`)

    /// See `VirtualBlockList.selectableText`.
    var selectableText: (MarkdownBlock, Int) -> NSAttributedString? = { _, _ in nil }
    /// See `VirtualBlockList.selectableTable`.
    var selectableTable: (MarkdownBlock, Int) -> TableText? = { _, _ in nil }
    /// See `VirtualBlockList.onCopySelection`.
    var onCopy: (DocumentCopyOutput) -> Void = { _ in }
    /// The space above row N's block — part of its row rect (`RowGeometry`).
    /// Set once by the coordinator, which owns the height table.
    var spacingAbove: (Int) -> CGFloat = { _ in 0 }

    // MARK: Model

    private(set) var selection: DocumentSelection?
    private var blocks: [MarkdownBlock] = []
    private var rowForBlockId: [String: Int] = [:]
    private var contentVersion = Int.min
    /// Selectable-string length per row, for rows measured without a view
    /// (any off-screen row). Valid for one content version.
    private var lengthCache: [Int: Int] = [:]

    var hasSelection: Bool { !(selection?.isEmpty ?? true) }

    // MARK: AppKit

    private weak var tableView: BlockTableView?

    /// blockId → every text view attached to that block
    /// (`AttachedViewRegistry`, several per id). Only MATERIALIZED rows are
    /// here, which is what bounds every redraw to the rows on (or just off)
    /// screen.
    private var registry = AttachedViewRegistry<SelfSizingTextView>()
    private var keyObservers: [NSObjectProtocol] = []

    deinit {
        keyObservers.forEach { NotificationCenter.default.removeObserver($0) }
    }

    /// Whether the pointer is over the part of the document the reader sees
    /// (the clip view's bounds) in this list's window, with no other window
    /// above it there. `DocumentHover` asks: SwiftUI also reports a hover for
    /// a row OUTSIDE the clip view, under a pointer resting just below the
    /// window.
    func pointerIsOverVisibleDocument() -> Bool {
        guard let tableView, let window = tableView.window,
              let clipView = tableView.enclosingScrollView?.contentView else { return false }
        let screenPoint = NSEvent.mouseLocation
        guard NSWindow.windowNumber(at: screenPoint, belowWindowWithWindowNumber: 0)
                == window.windowNumber else { return false }
        let point = clipView.convert(window.convertPoint(fromScreen: screenPoint), from: nil)
        return clipView.bounds.contains(point)
    }

    func attach(tableView: BlockTableView) {
        self.tableView = tableView
        guard keyObservers.isEmpty else { return }
        // Emphasized (key window) ⇄ unemphasized selection colour. Filtered by
        // window: tabs are separate windows, each with its own controller.
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.didResignKeyNotification] {
            keyObservers.append(NotificationCenter.default.addObserver(
                forName: name, object: nil, queue: nil
            ) { [weak self] note in
                guard let self, let window = note.object as? NSWindow,
                      window === self.tableView?.window else { return }
                self.redrawForKeyChange()
                if note.name == NSWindow.didBecomeKeyNotification {
                    // A tab brought to the front with nothing focused: give the
                    // document the keyboard (never taken from a control).
                    self.tableView?.takeFocusIfWindowHasNone()
                }
            })
        }
    }

    /// A new model was installed in the list (before `reloadData`).
    ///
    /// S-D11: a new content version (re-parse — reload, zoom, theme, fonts)
    /// clears the selection, because its offsets point into the OLD strings.
    /// A width-only reinstall (resize, reading mode, sidebars) keeps it: same
    /// blocks, same strings, the offsets are still valid — only the wrap moved.
    /// A toggled `<details>` (`rows == .otherRows`: same parse, other rows)
    /// carries it to the blocks' new rows when every row it touches is still
    /// shown, and clears it when part of it was hidden
    /// (`DocumentSelection.carried`).
    func install(blocks newBlocks: [MarkdownBlock], rowForBlockId newRows: [String: Int],
                 contentVersion newVersion: Int, rows: BlockListUpdate.Rows) {
        let previousBlocks = blocks
        let sameParse = newVersion == contentVersion
        blocks = newBlocks
        rowForBlockId = newRows
        contentVersion = newVersion
        // The decision is `DocumentSelection.afterInstall` (tested).
        switch DocumentSelection.afterInstall(
            selection, sameParse: sameParse, rows: rows, sameCount: previousBlocks.count == newBlocks.count,
            previousId: { $0 >= 0 && $0 < previousBlocks.count ? previousBlocks[$0].id : nil },
            newRow: { newRows[$0] }) {
        case .unchanged:
            return
        case .replaced(let next):
            // Row numbers (or the strings) changed: lengths are per row.
            lengthCache = [:]
            guard selection != nil else { return }
            selection = next
            // Text views only: the cells' tints are reconfigured by the
            // `reloadData` that follows (the table's row geometry is still the
            // old one at this point, so it is not asked about rows here).
            refreshTextViews()
        }
    }

    /// A press on a row's own control that starts no selection (the
    /// `<details>` triangle, `DisclosureHitArea`): the document still takes
    /// the keyboard, as after any press in it — ⌘C and the arrow
    /// keys then act on the document, not on the search field the reader
    /// came from.
    func takeFocusForClick() {
        guard let tableView, let window = tableView.window, window.firstResponder !== tableView else { return }
        window.makeFirstResponder(tableView)
    }

    // MARK: - Registry (S-D5)

    func register(_ view: SelfSizingTextView, blockId: String) {
        registry.add(view, for: blockId)
        // The row may have been tinted while it had no view to draw in. With
        // nothing selected no cell is tinted, so the table is not even asked —
        // this runs inside SwiftUI updates that the table's own tiling drives.
        if hasSelection, let row = rowForBlockId[blockId] { refreshTint(row: row) }
    }

    func unregister(_ view: SelfSizingTextView, blockId: String) {
        guard registry.contains(blockId, where: { $0 === view }) else { return }
        registry.remove(view, for: blockId)
        if hasSelection, let row = rowForBlockId[blockId] { refreshTint(row: row) }
    }

    /// The part of `view`'s string the selection covers (S-D5). Asked by the
    /// view itself whenever it is created or its string is replaced.
    func coveredRange(for view: SelfSizingTextView) -> NSRange? {
        guard let selection, let blockId = view.selectionBlockId,
              let row = rowForBlockId[blockId] else { return nil }
        return selection.range(inRow: row, rowLength: view.selectionTextLength)
    }

    /// Where the selection runs through a cut at `view`'s edges
    /// (`SelectionRows.joins`): the line at the cut is highlighted as the
    /// uncut text's.
    func selectionJoins(for view: SelfSizingTextView) -> SelectionJoins {
        guard let selection, let blockId = view.selectionBlockId,
              let row = rowForBlockId[blockId] else { return [] }
        return SelectionRows.joins(of: selection, row: row, blocks: blocks) { other in
            other == row ? view.selectionTextLength : rowLength(other)
        }
    }

    /// Whether `row`'s cell shows the AppKit tint: the selection covers it and
    /// the row has no text view to draw the selection in — atomic rows
    /// (S-D3), and a text-kind row whose text view has not registered (yet).
    /// Since S-D7 every text kind, headings included, draws through an
    /// NSTextView — and since v1.13 tables too (TS-D10) — so a materialized
    /// text row drops the tint as soon as its view registers (`register`).
    func wantsTint(row: Int) -> Bool {
        guard let selection, !selection.isEmpty, row >= 0, row < blocks.count else { return false }
        let block = blocks[row]
        if SelectionRows.isAtomic(block) { return selection.range(inRow: row, rowLength: 1) != nil }
        if hasAttachedView(for: block.id) { return false }
        return selection.range(inRow: row, rowLength: rowLength(row)) != nil
    }

    // MARK: - Editing the selection

    private func setSelection(_ newValue: DocumentSelection?) {
        guard newValue != selection else { return }
        selection = newValue
        refreshTextViews()
        refreshTints()
    }

    /// Hands every registered text view its covered range. A view whose range
    /// did not change does not redraw (`selectionCoveredRange.didSet`), so a
    /// drag repaints only the rows whose coverage actually moved.
    private func refreshTextViews() {
        for view in registry.allViews {
            view.selectionCoveredRange = coveredRange(for: view)
            view.selectionJoins = selectionJoins(for: view)
        }
    }

    /// Materialized cells only — `preparedContentRect` included, because AppKit
    /// keeps cells above and below the viewport that scroll in without being
    /// configured again (same reason as `refreshMaterializedRootViews`).
    private func refreshTints() {
        forEachMaterializedCell { cell, row in cell.isSelectionTinted = wantsTint(row: row) }
    }

    private func refreshTint(row: Int) {
        guard let tableView, row >= 0, row < tableView.numberOfRows, row < blocks.count,
              let cell = tableView.view(atColumn: 0, row: row, makeIfNecessary: false) as? BlockHostingCell
        else { return }
        cell.isSelectionTinted = wantsTint(row: row)
    }

    private func forEachMaterializedCell(_ body: (BlockHostingCell, Int) -> Void) {
        guard let tableView, tableView.numberOfRows > 0 else { return }
        let range = tableView.rows(in: tableView.preparedContentRect.union(tableView.visibleRect))
        guard range.length > 0 else { return }
        for row in range.location..<NSMaxRange(range) where row >= 0 && row < blocks.count {
            guard let cell = tableView.view(atColumn: 0, row: row,
                                            makeIfNecessary: false) as? BlockHostingCell else { continue }
            body(cell, row)
        }
    }

    private func redrawForKeyChange() {
        guard hasSelection else { return }
        for view in registry.allViews where view.selectionCoveredRange != nil {
            view.needsDisplay = true
        }
        forEachMaterializedCell { cell, _ in cell.redrawSelectionTint() }
    }

    // MARK: - Rows

    /// UTF-16 length of `row`'s selectable string (1 for an atomic row —
    /// `SelectionRows.isAtomic`).
    private func rowLength(_ row: Int) -> Int {
        guard row >= 0, row < blocks.count else { return 0 }
        let block = blocks[row]
        if SelectionRows.isAtomic(block) { return 1 }
        if let cached = lengthCache[row] { return cached }
        let length = selectableText(block, contentVersion)?.length ?? 0
        lengthCache[row] = length
        return length
    }

    // MARK: - Keyboard / menu (S-D4)

    /// ⌘A. Two points, so the cost does not depend on the document's size.
    func selectAll() {
        setSelection(DocumentSelection.selectAll(rowCount: blocks.count, lengths: rowLength))
        selectionGestureEnded(.selectAll)
    }

    /// S-D10: the reader finished making a selection. With "Copy selected
    /// text automatically" on, a non-empty one goes through `copySelection`
    /// — the same builder, pasteboard path and toast as ⌘C. Called ONLY from
    /// gesture ends (mouse-up, Select All); programmatic changes (install,
    /// the AX setter, search) never reach it.
    private func selectionGestureEnded(_ change: SelectionChange) {
        guard SelectionAutoCopy.shouldCopy(after: change, selection: selection,
                                           enabled: SelectionAutoCopy.isEnabled()) else { return }
        copySelection()
    }

    /// `range` of `view`'s row becomes the document selection (AX setter).
    func select(_ range: NSRange, in view: SelfSizingTextView) {
        guard let blockId = view.selectionBlockId, let row = rowForBlockId[blockId] else { return }
        let length = view.selectionTextLength
        let lower = min(max(0, range.location), length)
        let upper = min(max(lower, NSMaxRange(range)), length)
        setSelection(DocumentSelection(anchor: SelectionPoint(row: row, offset: lower),
                                       focus: SelectionPoint(row: row, offset: upper)))
    }

    /// ⌘C: exactly what is highlighted, built from the selectable strings — not
    /// from the views, most of which do not exist for a large selection.
    func copySelection() {
        guard let output = selectionOutput() else { return }
        onCopy(output)
    }

    // MARK: Speech (Edit ▸ Speech)

    /// ONE synthesizer for the app, like the system voice itself: Stop
    /// Speaking in any tab stops what another tab started. Created on the
    /// first Start Speaking — menu validation must not spin up the speech
    /// engine just to grey out an item.
    private static var speech: AVSpeechSynthesizer?

    var isSpeaking: Bool { Self.speech?.isSpeaking ?? false }

    func startSpeaking() {
        guard let text = selectionOutput()?.plain else { return }
        let synthesizer = Self.speech ?? AVSpeechSynthesizer()
        Self.speech = synthesizer
        synthesizer.stopSpeaking(at: .immediate)
        synthesizer.speak(AVSpeechUtterance(string: text))
    }

    func stopSpeaking() {
        Self.speech?.stopSpeaking(at: .immediate)
    }

    /// Source Edit's carry-over (S-D14b): see `SelectionRows.sourceEditHint`
    /// (a range inside a table now gives a hint too — TS-D10).
    func sourceEditHint(maxRows: Int, maxLength: Int, contextLength: Int)
        -> (text: String, before: String, after: String, rows: ClosedRange<Int>, lines: Range<Int>?)? {
        let version = contentVersion
        return SelectionRows.sourceEditHint(
            for: selection, blocks: blocks, maxRows: maxRows, maxLength: maxLength, contextLength: contextLength,
            text: { selectableText($0, version) },
            table: { selectableTable($0, version) },
            output: { selectionOutput()?.plain })
    }

    /// Plain text + RTF of the selection — the ONE builder behind ⌘C, the
    /// context menu, Services and Speech. Nil when nothing is selected.
    func selectionOutput() -> DocumentCopyOutput? {
        guard let selection else { return nil }
        let version = contentVersion
        let parts = SelectionRows.parts(of: selection, blocks: blocks,
                                        text: { selectableText($0, version) },
                                        table: { selectableTable($0, version) })
        guard !parts.isEmpty else { return nil }
        let output = DocumentCopyBuilder.build(parts: parts)
        return output.plain.isEmpty ? nil : output
    }

    /// Right-click / Control-click anywhere in the document (S-D6): the
    /// document's Copy and Select All — not NSTextView's editing menu, whose
    /// Copy would only know about one row.
    func contextMenu(for event: NSEvent) -> NSMenu {
        if let tableView, let window = tableView.window, window.firstResponder !== tableView {
            window.makeFirstResponder(tableView)
        }
        let menu = NSMenu()
        if let lookUp = lookUpItem(for: event) {
            menu.addItem(lookUp)
            menu.addItem(.separator())
        }
        // Explicit target: validation then asks the table (Copy is enabled iff
        // the selection is non-empty), whatever else is first responder.
        let copy = NSMenuItem(title: L10n.tr("Copy"), action: #selector(BlockTableView.copy(_:)), keyEquivalent: "")
        copy.target = tableView
        menu.addItem(copy)
        let all = NSMenuItem(title: L10n.tr("Select All"), action: #selector(BlockTableView.selectAll(_:)),
                             keyEquivalent: "")
        all.target = tableView
        menu.addItem(all)
        return menu
    }

    private final class LookUpRequest {
        weak var textView: SelfSizingTextView?
        let range: NSRange
        init(textView: SelfSizingTextView, range: NSRange) {
            self.textView = textView
            self.range = range
        }
    }

    /// "Look Up “word”" for the word under the pointer, when it is over text.
    private func lookUpItem(for event: NSEvent) -> NSMenuItem? {
        guard let hit = hit(atWindowPoint: event.locationInWindow),
              let textView = hit.textView, let local = hit.pointInTextView,
              let index = textView.selectionGlyphCharacterIndex(at: local, requireInside: true),
              let storage = textView.textStorage else { return nil }
        let word = textView.selectionRange(forProposedRange: NSRange(location: index, length: 0),
                                           granularity: .selectByWord)
        guard word.length > 0, NSMaxRange(word) <= storage.length else { return nil }
        let text = (storage.string as NSString).substring(with: word)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, text.count <= 64,
              !text.unicodeScalars.contains(where: { $0 == "\u{FFFC}" }) else { return nil }
        let item = NSMenuItem(title: DocumentMenuText.lookUp(text), action: #selector(lookUp(_:)), keyEquivalent: "")
        item.target = self
        item.representedObject = LookUpRequest(textView: textView, range: word)
        return item
    }

    @objc private func lookUp(_ sender: NSMenuItem) {
        guard let request = sender.representedObject as? LookUpRequest,
              let textView = request.textView, let storage = textView.textStorage,
              let layoutManager = textView.layoutManager,
              NSMaxRange(request.range) <= storage.length else { return }
        let glyphs = layoutManager.glyphRange(forCharacterRange: request.range, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return }
        let line = layoutManager.lineFragmentRect(forGlyphAt: glyphs.location, effectiveRange: nil)
        let location = layoutManager.location(forGlyphAt: glyphs.location)
        let origin = textView.textContainerOrigin
        textView.showDefinition(for: storage.attributedSubstring(from: request.range),
                                at: NSPoint(x: origin.x + line.minX + location.x,
                                            y: origin.y + line.minY + location.y))
    }

    // MARK: - Hit testing (S-D6)

    private struct Hit {
        let point: SelectionPoint
        /// The press landed inside an atomic row (see `DocumentSelection.dragging`).
        let isAtomic: Bool
        /// The row's text view, when the point maps through one.
        let textView: SelfSizingTextView?
        let pointInTextView: NSPoint?
        /// In the space between two blocks: `point` is the end of the row above
        /// (upper half) or the start of the row below (lower half).
        var inGap = false
    }

    /// Maps a window point to a document position THROUGH THE TABLE: row under
    /// the point → that row's registered text view → its hit-test hook
    /// (`selectionCharacterIndex(at:)`, TS-D6: TextKit's insertion index, or
    /// for a table the cell-confined one — a point in a cell's padding or
    /// beside the table snaps into the nearest cell). Never
    /// through the view that received the mouse-down, which a drag can scroll
    /// out of the prepared area and the table can recycle for another row.
    ///
    /// Points between two blocks belong to the NEARER one: a row rect is the
    /// space above its block plus the block (`RowGeometry`), and the upper half
    /// of that space maps to the end of the row before, the lower half to the
    /// start of this row — as when half the gap was in each row rect. Points
    /// above or below a row's text (an alert's title, a code block's padding)
    /// map to the start or the end of that text; points left or right of it to
    /// the line's start or end. Above the first row (its rect starts at the
    /// table's top; the first row has no space above) / below the last: the
    /// document's ends.
    private func hit(atWindowPoint windowPoint: NSPoint) -> Hit? {
        guard let tableView, !blocks.isEmpty, tableView.numberOfRows == blocks.count else { return nil }
        let point = tableView.convert(windowPoint, from: nil)
        let probeX = min(max(point.x, 0), max(0, tableView.bounds.width - 1))
        let row = tableView.row(at: NSPoint(x: probeX, y: point.y))
        guard row >= 0, row < blocks.count else {
            if point.y < tableView.rect(ofRow: 0).minY {
                return Hit(point: SelectionPoint(row: 0, offset: 0), isAtomic: false,
                           textView: nil, pointInTextView: nil)
            }
            let last = blocks.count - 1
            return Hit(point: SelectionPoint(row: last, offset: rowLength(last)), isAtomic: false,
                       textView: nil, pointInTextView: nil)
        }

        let rowRect = tableView.rect(ofRow: row)
        let spacing = spacingAbove(row)
        if row > 0, RowGeometry.belongsToPreviousRow(y: point.y, rowRect: rowRect, spacingAbove: spacing) {
            return Hit(point: SelectionPoint(row: row - 1, offset: rowLength(row - 1)), isAtomic: false,
                       textView: nil, pointInTextView: nil, inGap: true)
        }
        let inGap = row > 0 && point.y < RowGeometry.topTarget(rowRect: rowRect, spacingAbove: spacing)
        let block = blocks[row]
        let upperHalf = RowGeometry.isInUpperHalf(y: point.y, rowRect: rowRect, spacingAbove: spacing)
        if SelectionRows.isAtomic(block) {
            // Upper half of the BLOCK = before the row, lower half = after it:
            // dragging DOWN selects the row once the pointer is past its
            // middle, and so does dragging UP — symmetrical, like a very tall
            // character.
            return Hit(point: SelectionPoint(row: row, offset: upperHalf ? 0 : 1),
                       isAtomic: true, textView: nil, pointInTextView: nil, inGap: inGap)
        }

        if let textView = registeredTextView(for: block.id, in: tableView) {
            let local = textView.convert(windowPoint, from: nil)  // flipped
            let offset = SelectionRows.hitOffset(at: local, viewSize: textView.bounds.size,
                                                 length: textView.selectionTextLength,
                                                 isTable: textView is TableTextView,
                                                 characterIndex: textView.selectionCharacterIndex(at:))
            return Hit(point: SelectionPoint(row: row, offset: offset), isAtomic: false,
                       textView: textView, pointInTextView: local, inGap: inGap)
        }

        // A text-kind row with no registered text view to ask (not yet
        // registered): its whole string, by half.
        return Hit(point: SelectionPoint(row: row, offset: upperHalf ? 0 : rowLength(row)),
                   isAtomic: false, textView: nil, pointInTextView: nil, inGap: inGap)
    }

    /// What a double- (word) or triple-click (paragraph; in a table, the
    /// cell) selects, from where it was pressed. In the space between two
    /// blocks it acts where a single click there lands (`hit`): the end of
    /// the row above (upper half) or the start of the row below (lower half)
    /// — the last or the first word, as a text view selects the word next to
    /// its insertion point — and a neighbouring image, diagram or formula
    /// whole. Nil when there is nothing to select (no text view to ask).
    private func multiClickUnit(for start: Hit, clickCount: Int,
                                in tableView: NSTableView) -> (start: SelectionPoint, end: SelectionPoint)? {
        let granularity: NSSelectionGranularity = clickCount == 2 ? .selectByWord : .selectByParagraph
        let row = start.point.row
        guard row >= 0, row < blocks.count else { return nil }
        if start.inGap {
            if SelectionRows.isAtomic(blocks[row]) {
                return (SelectionPoint(row: row, offset: 0), SelectionPoint(row: row, offset: 1))
            }
            guard let textView = registeredTextView(for: blocks[row].id, in: tableView),
                  let storage = textView.textStorage,
                  let index = SelectionRows.multiClickIndex(atRowBoundary: start.point.offset,
                                                            in: storage.string as NSString) else { return nil }
            let range = textView.selectionRange(forProposedRange: NSRange(location: index, length: 0),
                                                granularity: granularity)
            return (SelectionPoint(row: row, offset: range.location),
                    SelectionPoint(row: row, offset: NSMaxRange(range)))
        }
        // Double-click = word, triple-click = paragraph, in that row — in a
        // table the cell (one paragraph per cell, TS-D7). The character is
        // checked against the hook's answer (`start`), so a click in a cell's
        // padding is about that cell, not TextKit's nearest glyph. A table
        // of a quote's body (v1.18) is a table there.
        guard let textView = start.textView, let local = start.pointInTextView,
              let index = textView.multiClickCharacterIndex(
                at: local, insertion: start.point.offset,
                inTableCell: textView is TableTextView || textView.quotedTableCharacterIndex(at: local) != nil)
        else { return nil }
        let range = textView.selectionRange(forProposedRange: NSRange(location: index, length: 0),
                                            granularity: granularity)
        return (SelectionPoint(row: row, offset: range.location), SelectionPoint(row: row, offset: NSMaxRange(range)))
    }

    /// The text view of `blockId`'s row, if it is on display in `tableView`.
    func displayedTextView(for blockId: String, in tableView: NSTableView) -> SelfSizingTextView? {
        registeredTextView(for: blockId, in: tableView)
    }

    /// Of the views attached to `blockId`, the one really on display in THIS
    /// table (a recycled view can outlive its registration by a layout pass,
    /// and several can be attached at once — `AttachedViewRegistry`).
    private func registeredTextView(for blockId: String, in tableView: NSTableView) -> SelfSizingTextView? {
        registry.displayed(for: blockId) { view in
            view.selectionController === self && view.window === tableView.window
                && !view.isHiddenOrHasHiddenAncestor && view.isDescendant(of: tableView)
        }
    }

    /// Whether any live view is attached to `blockId` — the row draws its
    /// own selection then (`wantsTint`); asked while a cell is being
    /// configured, before its view is in the table.
    private func hasAttachedView(for blockId: String) -> Bool {
        registry.contains(blockId) { $0.selectionController === self }
    }

    // MARK: - Mouse (S-D6)

    /// Pointer travel below which a press-release is a click, not a drag.
    private static let dragThreshold: CGFloat = 3

    /// The ONE tracking loop, for a press anywhere in the document: on text
    /// (`SelfSizingTextView.mouseDown`), in a gap, a margin or a row whose
    /// content did not consume the click (`BlockTableView.mouseDown`), or in
    /// the content insets (`BlockScrollView.mouseDown`).
    ///
    /// Everything it touches is re-resolved per event through `tableView`
    /// (weak) and the registry: the view that received the press may be
    /// recycled for another row by an autoscroll halfway through the drag.
    func mouseDown(with event: NSEvent) {
        guard let tableView, let window = tableView.window else { return }
        // S-D4: a click anywhere makes the table the first responder, so ⌘C
        // works after clicking a gap (it used to be disabled there).
        takeFocusForClick()
        if event.modifierFlags.contains(.control) {
            NSMenu.popUpContextMenu(contextMenu(for: event), with: event, for: tableView)
            return
        }
        guard let start = hit(atWindowPoint: event.locationInWindow) else { return }

        let clickCount = event.clickCount
        let isExtending = event.modifierFlags.contains(.shift) && selection != nil
        // Captured BEFORE the press edits the selection: a force click is not
        // a click, and restores exactly this.
        let selectionBeforePress = selection
        var anchor = start.point
        var anchorIsAtomic = start.isAtomic
        var unit: (start: SelectionPoint, end: SelectionPoint)?

        if isExtending, let existing = selection {
            // Shift-click: the focus moves, the anchor stays where it was.
            anchor = existing.anchor
            anchorIsAtomic = false
            setSelection(DocumentSelection(anchor: anchor, focus: start.point))
        } else if clickCount >= 2, let selected = multiClickUnit(for: start, clickCount: clickCount, in: tableView) {
            unit = selected
            setSelection(DocumentSelection(anchor: selected.start, focus: selected.end))
        } else {
            // A press clears the old selection at once (like a native one) and
            // parks an empty one here, for a later Shift-click to extend from.
            setSelection(DocumentSelection(collapsedAt: start.point))
        }

        let pressLocation = event.locationInWindow
        let installedVersion = contentVersion
        let wasKey = window.isKeyWindow
        var dragged = false
        var lastDrag = event
        var periodicRunning = false
        defer { if periodicRunning { NSEvent.stopPeriodicEvents() } }

        func track(_ windowPoint: NSPoint) {
            guard let focus = hit(atWindowPoint: windowPoint) else { return }
            if let unit {
                setSelection(.extending(unit: unit, to: focus.point))
            } else {
                setSelection(.dragging(from: anchor, anchorIsAtomic: anchorIsAtomic, to: focus.point))
            }
        }

        /// Scrolls if the pointer asks for it; true when it did.
        func autoscrollIfNeeded(_ drag: NSEvent) -> Bool {
            switch autoscrollRequest(at: drag.locationInWindow) {
            case .none:
                return false
            case .outside:
                self.tableView?.autoscroll(with: drag)
            case .screenEdge(let direction):
                self.tableView?.scrollVertically(by: direction * Self.edgeAutoscrollStep)
            }
            return true
        }

        enum Ending { case mouseUp, forceClick(NSEvent), abandoned }
        var ending = Ending.abandoned

        trackingLoop: while true {
            // The gesture is void when the model under it changed (auto-reload
            // re-parsed: anchor and unit index the old strings) or when
            // something modal took over (a sandbox open panel triggered by a
            // row that autoscroll brought in, the window losing key).
            func isVoid() -> Bool {
                contentVersion != installedVersion || NSApp.modalWindow != nil
                    || (wasKey && !window.isKeyWindow)
            }
            if isVoid() { break trackingLoop }
            // A timeout rather than `.distantFuture`: a nested modal session
            // can swallow the mouse-up, and nothing else would end the loop.
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .periodic, .pressure],
                                              until: Date(timeIntervalSinceNow: 0.25),
                                              inMode: .eventTracking, dequeue: true) else {
                guard NSEvent.pressedMouseButtons & 1 == 0 else { continue }
                // The button is up but no mouse-up was seen: give a queued one
                // (a slow click, a busy main thread) a short grace period, and
                // treat it as a normal release — a slow click on a link opens
                // it. Only when none arrives was the mouse-up swallowed.
                if window.nextEvent(matching: .leftMouseUp, until: Date(timeIntervalSinceNow: 0.1),
                                    inMode: .eventTracking, dequeue: true) != nil {
                    ending = .mouseUp
                }
                break trackingLoop
            }
            if isVoid() { break trackingLoop }
            switch next.type {
            case .leftMouseUp:
                ending = .mouseUp
                break trackingLoop
            case .pressure:
                // Force click (stage 2): Quick Look / Look Up, not a click.
                // Once a drag has started the pressure is the user pressing
                // harder while selecting, not a Quick Look gesture.
                if next.stage >= 2, !dragged {
                    ending = .forceClick(next)
                    break trackingLoop
                }
            case .leftMouseDragged:
                lastDrag = next
                if !dragged {
                    let dx = next.locationInWindow.x - pressLocation.x
                    let dy = next.locationInWindow.y - pressLocation.y
                    guard (dx * dx + dy * dy).squareRoot() >= Self.dragThreshold else { continue }
                    dragged = true
                }
                // Autoscroll now, then on every periodic tick while the pointer
                // stays put (no drag events arrive then).
                if autoscrollIfNeeded(next) {
                    if !periodicRunning {
                        NSEvent.startPeriodicEvents(afterDelay: 0.05, withPeriod: 0.05)
                        periodicRunning = true
                    }
                } else if periodicRunning {
                    NSEvent.stopPeriodicEvents()
                    periodicRunning = false
                }
                track(next.locationInWindow)
            case .periodic:
                guard dragged, autoscrollIfNeeded(lastDrag) else { continue }
                track(lastDrag.locationInWindow)
            default:
                continue
            }
        }

        switch ending {
        case .abandoned:
            // No click semantics: nothing opens, the selection stays as the
            // gesture left it (a re-parse has already cleared it).
            return
        case .forceClick(let pressure):
            // Not a click (and never after a drag — see `.pressure`): undo what
            // the press did to the selection and let the text view under the
            // pointer show its Quick Look / Look Up panel.
            if contentVersion == installedVersion { setSelection(selectionBeforePress) }
            if let target = hit(atWindowPoint: pressure.locationInWindow)?.textView {
                target.quickLook(with: pressure)
            }
            return
        case .mouseUp:
            break
        }

        // Only a completed gesture auto-copies — an abandoned one (re-parse,
        // modal, window lost key) or a force click returned above.
        selectionGestureEnded(.mouseGesture(isExtending: isExtending, isMultiClick: unit != nil,
                                            dragged: dragged))

        // A plain click: the selection is already cleared; a link under the
        // pointer opens through the text view's delegate, i.e. the same
        // `clickedOnLink` → `onLink` → `handleLinkActivation` path as before
        // (including the confirmation for non-web schemes).
        // A picture's caption in a row (O28) is part of an atomic row: the
        // text view under the pointer that follows this document
        // (`followingTextView`).
        if !dragged, clickCount == 1, !isExtending,
           let release = hit(atWindowPoint: event.locationInWindow),
           let textView = release.textView
                ?? (release.isAtomic ? followingTextView(atWindowPoint: event.locationInWindow) : nil),
           case let local = release.pointInTextView ?? textView.convert(event.locationInWindow, from: nil),
           let index = textView.selectionGlyphCharacterIndex(at: local, requireInside: true),
           let link = textView.textStorage?.attribute(.link, at: index, effectiveRange: nil) {
            textView.clicked(onLink: link, at: index)
        }
    }

    /// The text view under `windowPoint` that follows this controller
    /// without being registered for a row (`SelfSizingTextView
    /// .followSelection`: a picture's caption in a row, 1.18 O28), found
    /// through the table's own hit test — nil anywhere else.
    private func followingTextView(atWindowPoint windowPoint: NSPoint) -> SelfSizingTextView? {
        guard let tableView, let superview = tableView.superview else { return nil }
        var view = tableView.hitTest(superview.convert(windowPoint, from: nil))
        while let current = view, current !== tableView {
            if let textView = current as? SelfSizingTextView {
                return textView.selectionController === self && textView.selectionBlockId == nil ? textView : nil
            }
            view = current.superview
        }
        return nil
    }

    /// Points per periodic tick when autoscrolling from a screen-edge zone,
    /// where there is no "distance outside the view" to scale by.
    private static let edgeAutoscrollStep: CGFloat = 16

    private enum AutoscrollRequest {
        /// Above/below the clip view: AppKit's proportional `autoscroll(with:)`.
        case outside
        /// In the edge zone of a clip view that touches the screen edge
        /// (full screen, zoomed window): −1 = up, +1 = down.
        case screenEdge(CGFloat)
    }

    /// Whether a drag at `windowPoint` should scroll the document. Strictly
    /// outside the clip view vertically (sideways never counts — the document
    /// does not scroll horizontally), or — when the clip's edge sits on the
    /// screen's edge, so the pointer cannot get past it — inside a thin zone
    /// along that edge (`SelectionAutoscroll.screenEdgeDirection`).
    private func autoscrollRequest(at windowPoint: NSPoint) -> AutoscrollRequest? {
        guard let clipView = tableView?.enclosingScrollView?.contentView,
              let window = clipView.window else { return nil }
        let point = clipView.convert(windowPoint, from: nil)
        if point.y < clipView.bounds.minY || point.y > clipView.bounds.maxY { return .outside }
        guard let screen = window.screen else { return nil }
        let clipOnScreen = window.convertToScreen(clipView.convert(clipView.bounds, to: nil))
        let pointer = window.convertPoint(toScreen: windowPoint)
        return SelectionAutoscroll.screenEdgeDirection(clipOnScreen: clipOnScreen,
                                                       screenFrame: screen.frame,
                                                       pointer: pointer).map { .screenEdge($0) }
    }
}
