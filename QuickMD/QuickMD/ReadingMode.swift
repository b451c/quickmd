//
//  ReadingMode.swift
//  QuickMD
//
//  One window's Reading Mode and the sidebars it shows meanwhile (1.19, #80).
//

import Foundation

/// A document window's two sidebars, each shown or not: Documents (⌘⇧D) and
/// Contents (⌘⇧T). The settings every window shares are one such pair, a
/// window in Reading Mode has its own (`ReadingMode`).
struct SidebarVisibility: Equatable {
    var documentList = false
    var contents = false

    static let hidden = SidebarVisibility()
}

/// View ▸ Reading Mode (⌘⇧R) in ONE window: on or off, and the sidebars the
/// reader asked for while it is on.
///
/// Entering hides both sidebars. Until 1.18 they then stayed out of reach
/// (the menu items were disabled); since 1.19 the reader may show either in
/// this window. That choice lives HERE and never in the shared settings: a
/// sidebar shown over one page must not appear in every other window, and
/// leaving has to bring back exactly what was there before. So it is
/// forgotten on the way out, and the next entry hides both again.
///
/// A value, so that the view (`MarkdownView`), the window's floor
/// (`ColumnFloor.layout`) and the tests decide by the same rule.
struct ReadingMode: Equatable {
    /// Settings ▸ General ▸ Open documents in Reading Mode (off by default).
    static let opensDocumentsKey = "openDocumentsInReadingMode"

    let isOn: Bool
    /// The sidebars this window shows while `isOn`; both hidden on entry.
    private(set) var sidebars = SidebarVisibility.hidden

    init(isOn: Bool = false) {
        self.isOn = isOn
    }

    /// What a window opened now starts with. A START value, as Default zoom
    /// (`DefaultZoom`): read once per window, before its first layout (so no
    /// pass of the normal one comes first), and never again: ⌘⇧R toggles
    /// that window only, and a change in Settings leaves the open ones alone.
    static func atOpen(in defaults: UserDefaults) -> ReadingMode {
        ReadingMode(isOn: defaults.bool(forKey: opensDocumentsKey))
    }

    /// The sidebars a window in this mode shows; `shared`: the settings every
    /// window has in common, which decide outside Reading Mode.
    func shown(shared: SidebarVisibility) -> SidebarVisibility {
        isOn ? sidebars : shared
    }

    /// The reader shows or hides one sidebar in this window (⌘⇧D, ⌘⇧T, a
    /// sidebar's own Hide button): while reading for this window only,
    /// otherwise in the settings every window shares.
    mutating func setSidebar(_ sidebar: WritableKeyPath<SidebarVisibility, Bool>, shown: Bool,
                             shared: inout SidebarVisibility) {
        if isOn {
            sidebars[keyPath: sidebar] = shown
        } else {
            shared[keyPath: sidebar] = shown
        }
    }
}
