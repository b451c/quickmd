//
//  ColumnFloor.swift
//  QuickMD
//
//  The narrowest the document column may get (1.17).
//

import AppKit
import SwiftUI

/// The document column is never narrower than a window without sidebars
/// allows: 400 pt of list, 336 pt of text at every zoom (the list's 32 pt side
/// padding is not scaled). Up to 1.16 the window's minimum was 400 whatever
/// was shown, so Documents and Contents in a 400 pt window left a 0 pt column.
///
/// Every rule is decided here and applied to a window by its
/// `ColumnFloorController` (below); `MarkdownView` only feeds it and reads
/// the minimums.
/// - The window's minimum is 400 + the sidebars shown, at their CURRENT
///   widths (`requiredContentWidth`), and never more than the window has
///   (`minimumContentWidth`). Why: SwiftUI grows a window whose root
///   `minWidth` is above its frame by itself — to the right and past the
///   screen's edge (measured, macOS 27) — and a full-screen frame, a Split
///   View tile or a small screen cannot give more.
/// - Showing a sidebar in a window too narrow for it grows the window by what
///   is missing (`grownFrame`): to the right, moved left only as far as the
///   screen's visible frame needs, as side by side does — but never refused:
///   on a screen too small the window gets the screen's width and the column
///   takes what is left. Hiding gives nothing back (no state is kept: the
///   size is the reader's from then on).
/// - Dragging the Documents sidebar never grows a window — its width is
///   shared, so not the other windows either: the drag stops where the
///   column of any visible window would drop under its floor
///   (`documentListDragLimit`). Only a sidebar shown or hidden grows.
/// - A window opened or restored narrower than its floor gets it with its
///   first size, not later (`openingRequiredContentWidth`,
///   `Moment.windowSized`), Contents left on counted before the parse.
/// - Tabs: AppKit hands the group's frame to a tab when it is selected
///   (measured), and SwiftUI then grows that window to its own minimum —
///   so only the SELECTED tab carries its minimum and may grow the window;
///   a hidden tab's minimum is the plain 400 (`Room.isVisibleTab`). A tab
///   switch therefore never resizes the window (constraint 11); a tab that
///   needs more than the window has shows a narrower column until a sidebar
///   changes or the reader widens the window (`mayGrow`).
/// - Side by side keeps its own rule (`SideBySideLayout`: 700 + sidebars)
///   and shares the growth, the tab and the full-screen rules.
enum ColumnFloor {
    /// The list of a window without sidebars: the column's floor.
    static let listWidth: CGFloat = SideBySideLayout.standardMinimumWidth

    /// The Documents sidebar's resize handle (`SidebarResizeHandle`).
    static let documentListHandleWidth: CGFloat = 6
    /// How wide the reader may drag the Documents sidebar.
    static let documentListWidths: ClosedRange<CGFloat> = 160...500
    /// The Documents sidebar's settings, shared by every window (the keys
    /// `MarkdownView`'s `@AppStorage` reads; `RecentDocumentsSidebar`
    /// names the first).
    static let documentListVisibleKey = "isDocumentListVisible"
    static let documentListWidthKey = "documentListWidth"
    static let documentListDefaultWidth: CGFloat = 220
    /// The Contents sidebar's setting, shared by every window.
    static let contentsVisibleKey = "isToCVisible"
    /// The Contents sidebar and the divider after it.
    static let contentsWidth: CGFloat = 220
    static let contentsDividerWidth: CGFloat = 1

    /// Points of sidebars beside the document: Documents at `documentList`
    /// (nil: not shown) with its handle, Contents with its divider.
    static func sidebarsWidth(documentList: CGFloat?, contents: Bool) -> CGFloat {
        var width: CGFloat = 0
        if let documentList { width += documentList + documentListHandleWidth }
        if contents { width += contentsWidth + contentsDividerWidth }
        return width
    }

    /// The content width a window needs for the column's floor beside
    /// `sidebars` points of sidebars (outside side by side).
    static func requiredContentWidth(sidebars: CGFloat) -> CGFloat {
        listWidth + max(sidebars, 0)
    }

    /// The floor a window opened now needs before its document is read: the
    /// sidebars as the reader left them. Contents counts whenever it was
    /// left on: whether the document has headings is known only
    /// after the parse, and growing then would be a visible jump; one that
    /// has none keeps the wider window (never shrink). A window that starts
    /// in Reading Mode (`ReadingMode.atOpen`) shows neither, so it needs no
    /// room for them until the reader leaves it.
    static func openingRequiredContentWidth(in defaults: UserDefaults) -> CGFloat {
        let width = (defaults.object(forKey: documentListWidthKey) as? Double).map { CGFloat($0) }
            ?? documentListDefaultWidth
        return requiredContentWidth(sidebars: layout(
            documentListVisible: defaults.bool(forKey: documentListVisibleKey), documentListWidth: width,
            contentsVisible: defaults.bool(forKey: contentsVisibleKey),
            state: WindowState(readingMode: .atOpen(in: defaults))).width)
    }

    /// What the window offers the view, read at the moments the floor is
    /// decided — never per frame of a live resize.
    struct Room: Equatable {
        var contentWidth: CGFloat
        /// A window of its own, or the selected tab of its group.
        var isVisibleTab: Bool
        /// Full screen or a Split View tile: the system decides the frame.
        var isFullScreen: Bool
        /// Between will- and did-Enter/Exit full screen: the frame is about
        /// to become one the system picks (the one from before full screen,
        /// a tile's), which may be narrower than any minimum set now.
        var isChangingFullScreen: Bool
    }

    /// The root `minWidth` for a view that needs `required` points: the
    /// need, capped at what the window has, never under 400; the plain 400
    /// in a hidden tab, during a full-screen change and before the window
    /// is known.
    static func minimumContentWidth(required: CGFloat, room: Room?) -> CGFloat {
        guard let room, room.isVisibleTab, !room.isChangingFullScreen else { return listWidth }
        return SideBySideLayout.minimumContentWidth(required: required, contentWidth: room.contentWidth)
    }

    /// Why the floor is looked at again.
    enum Moment: Equatable {
        /// A sidebar was shown or hidden (the reader's toggle, headings
        /// came, Reading Mode left): the one sidebar change that may grow.
        case sidebarShownOrHidden
        /// The Documents sidebar got another width: the reader's drag, in
        /// this window or in another (the width is shared). Never grows any
        /// window — the drag stops at every visible window's floor instead
        /// (`ColumnFloorController.documentListDragLimit`).
        case sidebarWidthChanged
        /// The window got its first size (opened, restored at launch).
        case windowSized
        /// The window left full screen (or a tile) and has its own frame again.
        case fullScreenEnded
        /// Anything else: a tab selected, full screen entered.
        case windowChanged
    }

    /// May the window grow at `moment`? Only the visible tab, never in full
    /// screen or a tile, never for a width change and never on a tab
    /// switch (constraint 11).
    static func mayGrow(at moment: Moment, room: Room) -> Bool {
        guard room.isVisibleTab, !room.isFullScreen, !room.isChangingFullScreen else { return false }
        switch moment {
        case .sidebarShownOrHidden, .windowSized, .fullScreenEnded: return true
        case .sidebarWidthChanged, .windowChanged: return false
        }
    }

    /// The frame that gives a window at `windowFrame` (content
    /// `contentWidth` wide) `requiredContentWidth`, or nil when it has it
    /// or cannot get wider. It grows to the right keeping its top and moves
    /// left only as far as `screenFrame` needs; wider than the screen it
    /// gets the screen's width. Side by side's entry uses the same growth
    /// but refuses a screen too small first (`SideBySideLayout.fit`).
    static func grownFrame(windowFrame: NSRect, contentWidth: CGFloat, requiredContentWidth: CGFloat,
                           screenFrame: NSRect?) -> NSRect? {
        let missing = (requiredContentWidth - contentWidth).rounded(.up)
        guard missing > 0 else { return nil }
        var frame = windowFrame
        frame.size.width += missing
        if let screen = screenFrame {
            if frame.width > screen.width { frame.size.width = max(screen.width, windowFrame.width) }
            if frame.maxX > screen.maxX { frame.origin.x = screen.maxX - frame.width }
            if frame.minX < screen.minX { frame.origin.x = screen.minX }
        }
        return frame.width > windowFrame.width ? frame : nil
    }

    /// The widest a drag that starts at `startWidth` may make the Documents
    /// sidebar in a window with content `contentWidth` wide, beside
    /// `otherSidebars` points (Contents), for a column that needs
    /// `columnWidth` (400; side by side 700). Where the column is already
    /// under its floor (a screen too small, a tab switched into) the
    /// sidebar may get narrower but not wider.
    static func documentListDragLimit(startWidth: CGFloat, contentWidth: CGFloat, otherSidebars: CGFloat,
                                      columnWidth: CGFloat) -> CGFloat {
        let room = contentWidth - columnWidth - otherSidebars - documentListHandleWidth
        let limit = max(room, min(startWidth, documentListWidths.upperBound))
        return min(max(limit, documentListWidths.lowerBound), documentListWidths.upperBound)
    }

    /// The width a sidebar drag gives: the width it started at plus the
    /// pointer's travel, within `range` and the drag's stop `limit`. The
    /// travel must be measured in a space that does not move with the
    /// handle (`SidebarResizeHandle`: the window's): the handle sits on the
    /// edge it moves, so in its own space every point of travel counted
    /// half and the edge fell behind the pointer (1.16 too). That space
    /// is not mirrored right to left (measured: SwiftUI puts the leading
    /// view at the window's right, global x 300 of 400, the same in a named
    /// space), while the sidebar then stands at the right with its handle on
    /// its left: moving the pointer LEFT (`travel` < 0) widens it there.
    static func draggedWidth(start: Double, travel: Double, direction: LayoutDirection,
                             range: ClosedRange<Double>, limit: Double) -> Double {
        let outward = direction == .rightToLeft ? -travel : travel
        return max(range.lowerBound, min(min(limit, range.upperBound), start + outward))
    }
}

// MARK: - The sidebars one window shows

extension ColumnFloor {
    /// What sits beside one window's column: the Documents sidebar at its
    /// width (nil: not shown), Contents or not.
    struct SidebarLayout: Equatable {
        var documentList: CGFloat?
        var contents: Bool

        var width: CGFloat { sidebarsWidth(documentList: documentList, contents: contents) }
    }

    /// What one window knows that the shared settings do not.
    struct WindowState: Equatable {
        /// Whether the document has headings (Contents shows only then);
        /// unknown before its first parse.
        enum Headings: Equatable { case unknown, none, some }
        var headings: Headings = .unknown
        /// Reading Mode: this window shows its own choice of sidebars, not
        /// the shared one.
        var readingMode = ReadingMode()
        var isSideBySide = false
    }

    /// The sidebars a window counts: the shared settings (the Documents
    /// sidebar and its width, Contents on or off) as `state` lets them show —
    /// in Reading Mode the ones the reader asked for in this window.
    /// Contents counts until the document turns out to have no headings —
    /// before the first parse too (the floor at open, no jump later).
    static func layout(documentListVisible: Bool, documentListWidth: CGFloat, contentsVisible: Bool,
                       state: WindowState) -> SidebarLayout {
        let shown = state.readingMode.shown(shared: SidebarVisibility(documentList: documentListVisible,
                                                                      contents: contentsVisible))
        return SidebarLayout(documentList: shown.documentList ? documentListWidth : nil,
                             contents: shown.contents && state.headings != .none)
    }

    /// The moment a change of the sidebars is, nil for none: a sidebar that
    /// appeared or went away, otherwise only the Documents width changed.
    static func moment(from old: SidebarLayout, to new: SidebarLayout) -> Moment? {
        guard old != new else { return nil }
        let shownOrHidden = (old.documentList == nil) != (new.documentList == nil) || old.contents != new.contents
        return shownOrHidden ? .sidebarShownOrHidden : .sidebarWidthChanged
    }
}

// MARK: - The window

/// What the floor reads of a document window and does to it. `NSWindow`
/// is one; the tests use a stand-in, so nothing depends on a screen.
protocol ColumnFloorWindow: AnyObject {
    var frame: NSRect { get }
    func setFrame(_ frameRect: NSRect, display flag: Bool, animate animateFlag: Bool)
    var floorContentWidth: CGFloat { get }
    /// A window of its own, or the selected tab of its group.
    var floorIsSelectedTab: Bool { get }
    /// Full screen or a Split View tile.
    var floorIsFullScreen: Bool { get }
    /// The reader can see it: on screen, not minimized, on the current
    /// Space and not fully covered (`occlusionState`).
    var floorIsSeen: Bool { get }
    /// The visible frame of the screen it is on (the main one when it is on
    /// none yet); nil without a screen.
    var floorScreenFrame: NSRect? { get }
    /// The windows of its tab group, itself included; nil outside a group.
    var floorGroup: [AnyObject]? { get }
}

extension NSWindow: ColumnFloorWindow {
    var floorContentWidth: CGFloat { contentView?.frame.width ?? frame.width }
    var floorIsSelectedTab: Bool { (tabGroup?.selectedWindow ?? self) === self }
    var floorIsFullScreen: Bool { styleMask.contains(.fullScreen) }
    var floorIsSeen: Bool { isVisible && !isMiniaturized && occlusionState.contains(.visible) }
    var floorScreenFrame: NSRect? { (screen ?? NSScreen.main)?.visibleFrame }
    var floorGroup: [AnyObject]? { tabbedWindows }
}

extension ColumnFloor.Room {
    /// What `window` offers now. `isVisibleTab`: when the caller knows it
    /// (the window that just became key is its group's selected tab,
    /// whatever order AppKit updates `selectedWindow` in); nil: the group's
    /// selected window decides.
    init(_ window: ColumnFloorWindow, isChangingFullScreen: Bool, isVisibleTab: Bool? = nil) {
        self.init(contentWidth: window.floorContentWidth,
                  isVisibleTab: isVisibleTab ?? window.floorIsSelectedTab,
                  isFullScreen: window.floorIsFullScreen,
                  isChangingFullScreen: isChangingFullScreen)
    }
}

extension ColumnFloor {
    /// The frame `window` should grow to at `moment` so that it has
    /// `required` points of content, or nil (`mayGrow`, `grownFrame`).
    /// `screenFrame`: the visible frame it may use — the window's own
    /// (`floorScreenFrame`) unless the caller says (tests: constraint 28).
    static func grownFrame(for window: ColumnFloorWindow, required: CGFloat, at moment: Moment,
                           isChangingFullScreen: Bool, screenFrame: NSRect?? = nil) -> NSRect? {
        let room = Room(window, isChangingFullScreen: isChangingFullScreen)
        guard mayGrow(at: moment, room: room) else { return nil }
        return grownFrame(windowFrame: window.frame, contentWidth: room.contentWidth,
                          requiredContentWidth: required, screenFrame: screenFrame ?? window.floorScreenFrame)
    }
}

// MARK: - One window's floor

/// One document window's floor: its two minimums (the viewer's, side by
/// side's), its growth, and the moments they are decided at — every rule
/// `ColumnFloor` decides, applied to the window, in ONE place.
/// `MarkdownView` holds one (`@StateObject`), gives it its window once it
/// has its first size (`attach`) and what only the view knows
/// (`WindowState`), and reads the minimums. The sidebars every window
/// shares are read from the settings themselves (key-value observing), so
/// showing one reaches every window with no view in between — and the
/// tests drive exactly that path (`ColumnFloorControllerTests`).
///
/// Main thread, like every caller (AppKit's window notifications, SwiftUI
/// updates, settings written by `@AppStorage`); deliberately not
/// `@MainActor` — the CI runner's older toolchain (see `WindowSizeMemory`).
final class ColumnFloorController: NSObject, ObservableObject {
    /// The root `minWidth` outside side by side (`ColumnFloor.minimumContentWidth`).
    @Published private(set) var viewerMinimum = ColumnFloor.listWidth
    /// The root `minWidth` while side by side shows.
    @Published private(set) var sideBySideMinimum = SideBySideLayout.standardMinimumWidth

    private(set) weak var window: ColumnFloorWindow?
    private(set) var state = ColumnFloor.WindowState()
    /// The sidebars as last decided on.
    private(set) var layout = ColumnFloor.SidebarLayout(documentList: nil, contents: false)
    private var isChangingFullScreen = false
    private let settings: UserDefaults
    /// Where AppKit's window notifications arrive: the default centre in the
    /// app; a test's own centre in tests, so a stand-in window is never
    /// posted where AppKit's observers would take it for an `NSWindow`.
    private let notifications: NotificationCenter
    private var tokens: [NSObjectProtocol] = []
    private static let observedKeys = [ColumnFloor.documentListVisibleKey, ColumnFloor.documentListWidthKey,
                                       ColumnFloor.contentsVisibleKey]
    private static var observationContext = 0
    /// Every live controller, weakly: the windows that share the Documents
    /// width are the ones reading the same settings. Swift weak references,
    /// not an `NSHashTable`: its `allObjects` returns every live object
    /// AUTORELEASED, which kept each window's controller alive until the
    /// pool drained after any drag-stop question (measured: a closed
    /// window still stopped the drag within the same event).
    private struct Entry {
        weak var controller: ColumnFloorController?
    }
    private static var live: [Entry] = []

    init(settings: UserDefaults = .standard, notifications: NotificationCenter = .default) {
        self.settings = settings
        self.notifications = notifications
        super.init()
        Self.live.removeAll { $0.controller == nil }
        Self.live.append(Entry(controller: self))
        for key in Self.observedKeys {
            settings.addObserver(self, forKeyPath: key, options: [], context: &Self.observationContext)
        }
    }

    deinit {
        for key in Self.observedKeys {
            settings.removeObserver(self, forKeyPath: key, context: &Self.observationContext)
        }
        tokens.forEach(notifications.removeObserver)
    }

    /// The sidebars the shared settings and `state` give.
    private func currentLayout() -> ColumnFloor.SidebarLayout {
        let width = (settings.object(forKey: ColumnFloor.documentListWidthKey) as? Double).map { CGFloat($0) }
            ?? ColumnFloor.documentListDefaultWidth
        return ColumnFloor.layout(documentListVisible: settings.bool(forKey: ColumnFloor.documentListVisibleKey),
                                  documentListWidth: width,
                                  contentsVisible: settings.bool(forKey: ColumnFloor.contentsVisibleKey),
                                  state: state)
    }

    private var viewerNeed: CGFloat { ColumnFloor.requiredContentWidth(sidebars: layout.width) }
    private var sideBySideNeed: CGFloat { SideBySideLayout.requiredContentWidth(sidebars: layout.width) }

    // MARK: Inputs

    /// The window has its first size (opened, restored, a new tab): from
    /// now on this controller decides its floor, and grows it at once when
    /// it is narrower than that (`WindowConfigurator.sizeOnAttach`).
    func attach(_ window: ColumnFloorWindow, state: ColumnFloor.WindowState) {
        tokens.forEach(notifications.removeObserver)
        tokens = []
        self.window = window
        self.state = state
        layout = currentLayout()
        observeWindow(window)
        update(at: .windowSized)
    }

    /// What the view knows changed (headings, Reading Mode, side by side).
    func stateChanged(_ state: ColumnFloor.WindowState) {
        guard state != self.state else { return }
        self.state = state
        sidebarsMayHaveChanged()
    }

    override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                               change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        guard context == &Self.observationContext else {
            super.observeValue(forKeyPath: keyPath, of: object, change: change, context: context)
            return
        }
        // Every writer is on the main thread (`@AppStorage`, Open Folder);
        // one that is not is answered there.
        guard Thread.isMainThread else {
            DispatchQueue.main.async { [weak self] in self?.sidebarsMayHaveChanged() }
            return
        }
        sidebarsMayHaveChanged()
    }

    private func sidebarsMayHaveChanged() {
        let new = currentLayout()
        guard let moment = ColumnFloor.moment(from: layout, to: new) else { return }
        layout = new
        update(at: moment)
    }

    /// AppKit's moments: a tab of this window's group selected (this one:
    /// it carries the minimum; another: this one is hidden), a full-screen
    /// change. One notification each, nothing per frame of a live resize.
    private func observeWindow(_ window: ColumnFloorWindow) {
        let center = notifications
        tokens.append(center.addObserver(forName: NSWindow.didBecomeKeyNotification, object: nil,
                                         queue: nil) { [weak self] note in
            guard let self, let window = self.window, let key = note.object as AnyObject? else { return }
            guard key === window || (window.floorGroup?.contains { $0 === key } ?? false) else { return }
            // The key window is its group's selected tab.
            self.update(at: .windowChanged, visibleTab: key === window)
        })
        for name in [NSWindow.willEnterFullScreenNotification, NSWindow.willExitFullScreenNotification] {
            tokens.append(center.addObserver(forName: name, object: window, queue: nil) { [weak self] _ in
                self?.fullScreenChangeStarts()
            })
        }
        tokens.append(center.addObserver(forName: NSWindow.didEnterFullScreenNotification, object: window,
                                         queue: nil) { [weak self] _ in
            self?.fullScreenChangeEnded(exited: false)
        })
        tokens.append(center.addObserver(forName: NSWindow.didExitFullScreenNotification, object: window,
                                         queue: nil) { [weak self] _ in
            self?.fullScreenChangeEnded(exited: true)
        })
    }

    /// A full-screen change starts: no minimum above the plain 400 until it
    /// ended — the frame the system picks (the one from before, a tile's)
    /// may be narrower, and SwiftUI would grow it past the screen's edge.
    private func fullScreenChangeStarts() {
        isChangingFullScreen = true
        viewerMinimum = ColumnFloor.listWidth
        if state.isSideBySide { sideBySideMinimum = ColumnFloor.listWidth }
    }

    /// Full screen entered (nothing to grow) or left: the window has its own
    /// frame again, and a sidebar shown in full screen may need more of it.
    private func fullScreenChangeEnded(exited: Bool) {
        isChangingFullScreen = false
        update(at: exited ? .fullScreenEnded : .windowChanged)
    }

    // MARK: Decisions

    /// The floor looked at again at `moment`. Where the moment allows it
    /// the window grows first — outside side by side to the column's floor,
    /// side by side through its growth state — then the minimums are set
    /// from what the window has NOW. A tab selected never grows (constraint
    /// 11) and leaves the growth state alone: only the minimums change.
    private func update(at moment: ColumnFloor.Moment, visibleTab: Bool? = nil) {
        guard let window else { return }
        if moment != .windowChanged {
            if state.isSideBySide {
                applySideBySideFit(sideBySideFit(at: moment))
                return
            }
            if let frame = ColumnFloor.grownFrame(for: window, required: viewerNeed, at: moment,
                                                  isChangingFullScreen: isChangingFullScreen) {
                window.setFrame(frame, display: true, animate: false)
            }
        }
        updateMinimums(visibleTab: visibleTab)
    }

    /// Both minimums from what the window has now. `sideBySide`: a
    /// side-by-side fit was just applied — on the way in it runs before the
    /// view's layout flag flips, and its minimum must be set then.
    private func updateMinimums(sideBySide: Bool = false, visibleTab: Bool? = nil) {
        guard let window else { return }
        let room = ColumnFloor.Room(window, isChangingFullScreen: isChangingFullScreen, isVisibleTab: visibleTab)
        let viewer = ColumnFloor.minimumContentWidth(required: viewerNeed, room: room)
        if viewer != viewerMinimum { viewerMinimum = viewer }
        if sideBySide || state.isSideBySide {
            let sideBySideValue = ColumnFloor.minimumContentWidth(required: sideBySideNeed, room: room)
            if sideBySideValue != sideBySideMinimum { sideBySideMinimum = sideBySideValue }
        }
    }

    // MARK: Side by side

    /// Does the window have room for side by side (`SideBySideLayout.fit`)?
    /// No window yet: nothing to measure, nothing to grow. Entering only.
    func sideBySideEntryFit() -> SideBySideLayout.Fit {
        guard let window else { return .fits }
        return SideBySideLayout.fit(windowFrame: window.frame, contentWidth: window.floorContentWidth,
                                    requiredContentWidth: sideBySideNeed, screenFrame: window.floorScreenFrame,
                                    isFullScreen: window.floorIsFullScreen)
    }

    /// Side by side after a sidebar change or the end of full screen:
    /// grows as a sidebar shown does (`ColumnFloor`: the visible tab only,
    /// clamped to the screen, never for a width change) and is never
    /// refused there — the halves take what is left.
    private func sideBySideFit(at moment: ColumnFloor.Moment) -> SideBySideLayout.Fit {
        guard let window,
              let frame = ColumnFloor.grownFrame(for: window, required: sideBySideNeed, at: moment,
                                                 isChangingFullScreen: isChangingFullScreen) else { return .fits }
        return .grow(to: frame)
    }

    /// Grows the window when `fit` says so (`WindowSizeMemory` owns what the
    /// growth means for the group: what is remembered, what is given back),
    /// then sets the minimum from what the window has now.
    func applySideBySideFit(_ fit: SideBySideLayout.Fit) {
        guard let window else {
            sideBySideMinimum = SideBySideLayout.standardMinimumWidth
            return
        }
        if case .grow(let frame) = fit {
            let before = window.frame.size
            window.setFrame(frame, display: true, animate: false)
            if let window = window as? NSWindow { WindowSizeMemory.sideBySideDidGrow(window, from: before) }
        } else if let window = window as? NSWindow {
            WindowSizeMemory.sideBySideDidShow(window)
        }
        updateMinimums(sideBySide: true)
    }

    // MARK: The Documents drag

    /// How wide a drag of the Documents sidebar starting at `start` (in this
    /// window) may make it. The width is shared, and a width change grows no
    /// window, so the drag stops where the column of ANY visible document
    /// window showing the sidebar would drop under its floor — 400, or side
    /// by side's 700, beside its Contents (`ColumnFloor.documentListDragLimit`
    /// per window, the smallest wins). Asked once as the drag starts: no
    /// window changes during it. Only a window the reader can SEE is asked:
    /// a hidden tab, a minimized window, one on another Space or
    /// fully covered is not — one window at its floor out of sight must not
    /// freeze the handle everywhere. When such a window
    /// comes back it keeps its frame (becoming key never resizes), its
    /// column is narrower until a sidebar is shown or hidden or the reader
    /// widens it, and its minimum is what it has.
    func documentListDragLimit(from start: CGFloat) -> CGFloat {
        var stop: CGFloat?
        for entry in Self.live {
            guard let peer = entry.controller, peer.settings === settings, let limit = peer.dragLimit(from: start) else {
                continue
            }
            stop = min(stop ?? limit, limit)
        }
        return stop ?? ColumnFloor.documentListWidths.upperBound
    }

    /// This window's own stop for a drag from `start`, nil when the drag
    /// does not reach its column.
    private func dragLimit(from start: CGFloat) -> CGFloat? {
        guard let window, window.floorIsSeen, window.floorIsSelectedTab, layout.documentList != nil else {
            return nil
        }
        return ColumnFloor.documentListDragLimit(
            startWidth: start, contentWidth: window.floorContentWidth,
            otherSidebars: ColumnFloor.sidebarsWidth(documentList: nil, contents: layout.contents),
            columnWidth: state.isSideBySide ? SideBySideLayout.minimumDocumentWidth : ColumnFloor.listWidth)
    }
}
