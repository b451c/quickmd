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
/// - Tabs: AppKit hands the group's frame to a tab when it is selected
///   (measured), and SwiftUI then grows that window to its own minimum —
///   so only the SELECTED tab carries its minimum; a hidden tab's is the
///   plain 400 (`Room.isVisibleTab`). A tab switch therefore never resizes
///   the window (constraint 11).
/// - Side by side keeps its own rule (`SideBySideLayout`: 700 + sidebars)
///   and shares the tab and full-screen rules.
enum ColumnFloor {
    /// The list of a window without sidebars: the column's floor.
    static let listWidth: CGFloat = SideBySideLayout.standardMinimumWidth

    /// The Documents sidebar's resize handle (`SidebarResizeHandle`).
    static let documentListHandleWidth: CGFloat = 6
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

    /// What the window offers the view, read at the moments the floor is
    /// decided — never per frame of a live resize.
    struct Room: Equatable {
        var contentWidth: CGFloat
        /// A window of its own, or the selected tab of its group.
        var isVisibleTab: Bool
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
}

// MARK: - The window

extension ColumnFloor.Room {
    /// What `window` offers now.
    init(_ window: NSWindow, isChangingFullScreen: Bool) {
        self.init(contentWidth: window.contentView?.frame.width ?? window.frame.width,
                  isVisibleTab: (window.tabGroup?.selectedWindow ?? window) === window,
                  isChangingFullScreen: isChangingFullScreen)
    }
}
