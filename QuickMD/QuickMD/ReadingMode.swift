//
//  ReadingMode.swift
//  QuickMD
//
//  One window's Reading Mode and the sidebars it shows meanwhile (1.19, #80).
//

import Foundation

/// A document window's two sidebars, each shown or not: Documents (⌘⇧D) and
/// Contents (⌘⇧T). The settings every window shares are one such pair, a
/// window that entered Reading Mode by hand has its own (`ReadingMode`).
struct SidebarVisibility: Equatable {
    var documentList = false
    var contents = false

    static let hidden = SidebarVisibility()
}

/// Reading Mode in ONE window: on or off, and whose sidebars it shows while
/// it is on. That depends on how the window got there:
///
/// - OPENED in it (Settings ▸ General ▸ Open documents in Reading Mode):
///   the sidebars every window shares, read and written, as outside the mode.
///   For that reader it is the normal look of every document. Sidebars of the
///   window's own would lose Documents with the next file clicked in it.
/// - ENTERED by hand (⌘⇧R): both hidden, then on demand (since 1.19; until
///   1.18 out of reach). That choice lives HERE and never in the shared
///   settings: a sidebar shown over one page must not appear in every other
///   window, and leaving has to bring back exactly what was there before. So
///   it is forgotten on the way out, and the next entry hides both again.
///   One exception: File ▸ Open Folder… shows Documents in the shared settings
///   from any window, because an open folder belongs to the whole app.
///
/// A value, so that the view (`MarkdownView`), the window's floor
/// (`ColumnFloor.layout`) and the tests decide by the same rule.
struct ReadingMode: Equatable {
    /// Settings ▸ General ▸ Open documents in Reading Mode (off by default).
    static let opensDocumentsKey = "openDocumentsInReadingMode"

    let isOn: Bool
    /// This window's own sidebars; nil: it has the ones every window shares.
    private(set) var own: SidebarVisibility?

    private init(isOn: Bool, own: SidebarVisibility?) {
        self.isOn = isOn
        self.own = own
    }

    /// The reader enters or leaves by hand (⌘⇧R, Esc): sidebars of its own,
    /// both hidden, from here until the way out.
    init(isOn: Bool = false) {
        self.init(isOn: isOn, own: isOn ? .hidden : nil)
    }

    /// What a window opened now starts with. A START value, as Default zoom
    /// (`DefaultZoom`): read once per window, before its first layout (so no
    /// pass of the normal one comes first), and never again: ⌘⇧R toggles
    /// that window only, and a change in Settings leaves the open ones alone.
    /// The sidebars are the shared ones, so leaving keeps them as they are.
    static func atOpen(in defaults: UserDefaults) -> ReadingMode {
        ReadingMode(isOn: defaults.bool(forKey: opensDocumentsKey), own: nil)
    }

    /// Nothing asks for the reader's attention: no question about the weekly
    /// update check, no mark of a new version. Only after entering by hand; in
    /// a window opened reading, the normal look of every document for that
    /// reader, they would otherwise never be seen.
    var isQuiet: Bool { isOn && own != nil }

    /// The sidebars this window shows; `shared`: the settings every window
    /// has in common.
    func shown(shared: SidebarVisibility) -> SidebarVisibility {
        own ?? shared
    }

    /// The reader shows or hides one sidebar in this window (⌘⇧D, ⌘⇧T, a
    /// sidebar's own Hide button): in its own pair when it has one, otherwise
    /// in the settings every window shares.
    mutating func setSidebar(_ sidebar: WritableKeyPath<SidebarVisibility, Bool>, shown: Bool,
                             shared: inout SidebarVisibility) {
        if own == nil {
            shared[keyPath: sidebar] = shown
        } else {
            own?[keyPath: sidebar] = shown
        }
    }
}
