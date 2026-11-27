//
//  ColumnFloor.swift
//  QuickMD
//
//  The narrowest the document column may get (T5i, 1.17).
//

import AppKit

/// The document column is never narrower than a window without sidebars
/// allows: 400 pt of list, 336 pt of text at every zoom (the list's 32 pt side
/// padding is not scaled). Up to 1.16 the window's minimum was 400 whatever
/// was shown, so Documents and Contents in a 400 pt window left a 0 pt column.
///
/// Every rule is decided here; `MarkdownView` only reads its window at the
/// moments it names and applies the answer.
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
/// - Dragging the Documents sidebar never grows the window: the drag stops
///   where the column would drop under its floor (`documentListDragLimit`).
/// - A window opened or restored narrower than its floor gets it with its
///   first size, not later (`openingRequiredContentWidth`,
///   `Moment.windowSized`).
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
    /// Documents sidebar as the reader left it. Contents counts only once
    /// the first parse found headings (the view grows the window then, as
    /// the sidebar appears); Reading Mode starts off.
    static func openingRequiredContentWidth(in defaults: UserDefaults) -> CGFloat {
        guard defaults.bool(forKey: documentListVisibleKey) else { return listWidth }
        let width = (defaults.object(forKey: documentListWidthKey) as? Double).map { CGFloat($0) }
            ?? documentListDefaultWidth
        return requiredContentWidth(sidebars: sidebarsWidth(documentList: width, contents: false))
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
        /// A sidebar was shown, hidden or got another width (headings came,
        /// reading mode ended, another window's drag). `byDragHere`: the
        /// reader drags this window's own Documents sidebar.
        case sidebarsChanged(byDragHere: Bool)
        /// The window got its first size (opened, restored at launch).
        case windowSized
        /// The window left full screen (or a tile) and has its own frame again.
        case fullScreenEnded
        /// Anything else: a tab selected, full screen entered.
        case windowChanged
    }

    /// May the window grow at `moment`? Only the visible tab, never in full
    /// screen or a tile, never for the reader's own drag and never on a tab
    /// switch (constraint 11).
    static func mayGrow(at moment: Moment, room: Room) -> Bool {
        guard room.isVisibleTab, !room.isFullScreen, !room.isChangingFullScreen else { return false }
        switch moment {
        case .sidebarsChanged(let byDragHere): return !byDragHere
        case .windowSized, .fullScreenEnded: return true
        case .windowChanged: return false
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
}

// MARK: - The window

extension ColumnFloor.Room {
    /// What `window` offers now. `isVisibleTab`: when the caller knows it
    /// (the window that just became key is its group's selected tab,
    /// whatever order AppKit updates `selectedWindow` in); nil: the group's
    /// selected window decides.
    init(_ window: NSWindow, isChangingFullScreen: Bool, isVisibleTab: Bool? = nil) {
        self.init(contentWidth: window.contentView?.frame.width ?? window.frame.width,
                  isVisibleTab: isVisibleTab ?? ((window.tabGroup?.selectedWindow ?? window) === window),
                  isFullScreen: window.styleMask.contains(.fullScreen),
                  isChangingFullScreen: isChangingFullScreen)
    }
}

extension ColumnFloor {
    /// The frame `window` should grow to at `moment` so that it has
    /// `required` points of content, or nil (`mayGrow`, `grownFrame`).
    /// `screenFrame`: the visible frame it may use — the screen it is on (or
    /// the main one) unless the caller says (tests: constraint 28).
    static func grownFrame(for window: NSWindow, required: CGFloat, at moment: Moment,
                           isChangingFullScreen: Bool, screenFrame: NSRect?? = nil) -> NSRect? {
        let room = Room(window, isChangingFullScreen: isChangingFullScreen)
        guard mayGrow(at: moment, room: room) else { return nil }
        return grownFrame(windowFrame: window.frame, contentWidth: room.contentWidth,
                          requiredContentWidth: required,
                          screenFrame: screenFrame ?? (window.screen ?? NSScreen.main)?.visibleFrame)
    }
}
