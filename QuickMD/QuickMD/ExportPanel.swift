import AppKit

// MARK: - Export as PDF: the save panel's choices (v1.17)
//
// Export as PDF's save panel carries an accessory with the reader's choices
// for the file: "Use the current theme
// (<name>)" and "Page numbers". What the boxes are, their titles and states,
// what they make of `ExportOptions` and when they are remembered is decided
// here, in a pure value (`ExportPanelChoices`); the AppKit view only shows it
// and reports the clicks (`ExportPanelAccessory`), laying out whatever boxes
// there are.
//
// The choices are remembered only when the reader SAVES: a Cancel after a
// click leaves the stored choices as they were (the reader abandoned the
// export, not the setting). Each is the defaults key that was its temporary
// switch (`ExportOptions.usesCurrentThemeKey`, `.pageNumbersKey`); read
// through `UserDefaults`, so the launch-argument form (`-exportPDFUsesCurrentTheme
// YES`, `-exportPDFPageNumbers YES`) still wins for a run, as it did.
//
// Works the same in the sandboxed build, whose panel runs out of process
// (powerbox): an accessory view is AppKit's supported way, no entitlement,
// and its state is read when the panel has closed.

/// The save panel's boxes and what they make of the export.
struct ExportPanelChoices: Equatable {

    /// A box the panel shows.
    enum BoxID: Equatable, CaseIterable {
        /// Draw the PDF in the theme the window shows (`ExportOptions.documentTheme`).
        case currentTheme
        /// Number the pages (`PageNumbers`).
        case pageNumbers
    }

    struct Box: Equatable {
        let id: BoxID
        let title: String
        let isOn: Bool
        /// The part of the title a narrow panel may shorten (a theme's
        /// name); nil: the title is shown whole.
        var name: String? = nil

        /// The title with `name` shown as `shown` (shortened to fit).
        func title(showingName shown: String) -> String {
            guard name != nil else { return title }
            switch id {
            case .currentTheme: return ExportPanelChoices.currentThemeTitle(shown)
            case .pageNumbers: return title
            }
        }
    }

    /// The name of the theme the window shows, for the box's title: the one
    /// at the command, then whichever the window shows while the panel is up
    /// (`windowShows`) — the box names the theme the export at Save draws
    /// in. Nil when the window could not say at the command (then there is
    /// no theme to offer: no box).
    private(set) var themeName: String?
    /// Draw in the window's theme.
    private(set) var usesCurrentTheme: Bool
    /// Number the pages (`ExportOptions.pageNumbersKey`).
    private(set) var pageNumbers: Bool

    init(themeName: String?, usesCurrentTheme: Bool, pageNumbers: Bool = false) {
        self.themeName = themeName
        self.usesCurrentTheme = usesCurrentTheme
        self.pageNumbers = pageNumbers
    }

    /// The choices as the panel opens: the remembered ones, for the theme the
    /// window shows at the command.
    static func atCommand(windowTheme: MarkdownTheme?, defaults: UserDefaults = .standard) -> ExportPanelChoices {
        ExportPanelChoices(themeName: windowTheme?.name,
                           usesCurrentTheme: ExportOptions.usesCurrentTheme(in: defaults),
                           pageNumbers: ExportOptions.pageNumbers(in: defaults))
    }

    /// The boxes, in the panel's order: the theme's (only when the window
    /// can name one), then the page numbers.
    var boxes: [Box] {
        var boxes: [Box] = []
        if let themeName {
            // The name as Settings ▸ Themes reads it (`ThemeName.displayName`).
            let shown = ThemeName.displayName(themeName)
            boxes.append(Box(id: .currentTheme, title: Self.currentThemeTitle(shown), isOn: usesCurrentTheme,
                             name: shown))
        }
        boxes.append(Box(id: .pageNumbers, title: Self.pageNumbersTitle, isOn: pageNumbers))
        return boxes
    }

    static var pageNumbersTitle: String { L10n.tr("Page numbers") }

    /// "Use the current theme (Nord)": the theme's name as Settings ▸ Themes
    /// reads it (Auto in the reader's language, a custom theme its own name),
    /// whole or shortened to fit (`ExportPanelAccessory.fittedTitle`).
    static func currentThemeTitle(_ shownName: String) -> String {
        L10n.tr("Use the current theme (\(shownName))")
    }

    /// The window shows the theme `name` now (switched while the panel is
    /// up): the box names it. Auto stays "Auto" while
    /// its side follows the system. Nil (the window closed) keeps the last
    /// name; a panel without the box never gets one.
    mutating func windowShows(themeName name: String?) {
        guard themeName != nil, let name else { return }
        themeName = name
    }

    /// The reader clicked `id` to `isOn`.
    mutating func set(_ id: BoxID, _ isOn: Bool) {
        switch id {
        case .currentTheme: usesCurrentTheme = isOn
        case .pageNumbers: pageNumbers = isOn
        }
    }

    /// The export these choices ask for. `windowTheme`: the theme the window
    /// shows NOW (when the panel closes; the one at the command if it closed
    /// meanwhile). Without a theme to offer there is no box and the export is
    /// the standard one. `title`: the PDF's (nil for the early
    /// preparation, which a title never changes).
    func options(windowTheme: MarkdownTheme?, title: String? = nil) -> ExportOptions {
        ExportOptions.forExport(usesCurrentTheme: themeName != nil && usesCurrentTheme, windowTheme: windowTheme,
                                pageNumbers: pageNumbers, title: title)
    }

    /// The panel ended: a Save remembers the boxes it showed, a Cancel
    /// nothing.
    func panelEnded(saving: Bool, defaults: UserDefaults = .standard) {
        guard saving else { return }
        if themeName != nil {
            defaults.set(usesCurrentTheme, forKey: ExportOptions.usesCurrentThemeKey)
        }
        defaults.set(pageNumbers, forKey: ExportOptions.pageNumbersKey)
    }
}

/// The save panel's accessory: a checkbox per `ExportPanelChoices.Box`, its
/// whole title as the box's accessibility title, in AppKit's own keyboard
/// order for accessories. A long theme name is shortened in the middle — the
/// accessory is never wider than `maximumWidth`, so it never widens the panel.
@MainActor
final class ExportPanelAccessory: NSObject {
    /// The view for `NSSavePanel.accessoryView`.
    let view: NSView
    /// The choices as the reader left them.
    private(set) var choices: ExportPanelChoices
    private var buttons: [(ExportPanelChoices.BoxID, NSButton)] = []

    /// Narrower than the save panel at its smallest.
    static let maximumWidth: CGFloat = 360
    static let inset: CGFloat = 12
    /// Called when a new title made the accessory wider (the panel lays its
    /// accessory out again).
    var onResize: (() -> Void)?

    /// Nil when the choices have no box (the panel shows no accessory;
    /// with the page numbers there always is one).
    init?(choices: ExportPanelChoices) {
        guard !choices.boxes.isEmpty else { return nil }
        self.choices = choices
        view = NSView()
        super.init()
        var y = Self.inset
        var width: CGFloat = 0
        for box in choices.boxes.reversed() {
            let button = NSButton(checkboxWithTitle: box.title, target: self, action: #selector(toggled(_:)))
            button.state = box.isOn ? .on : .off
            let fitted = Self.title(button, box)
            button.frame.origin = NSPoint(x: Self.inset, y: y)
            view.addSubview(button)
            buttons.insert((box.id, button), at: 0)
            y += button.frame.height + 6
            width = max(width, fitted)
        }
        view.frame = NSRect(x: 0, y: 0, width: width + 2 * Self.inset, height: y - 6 + Self.inset)
    }

    /// Titles `button` for `box` and sizes it: its width, never past the
    /// accessory's room. A checkbox draws a title too long for it truncated
    /// at the END, whatever its line break mode (tried: the cell's mode, an
    /// attributed title's paragraph style): the theme's NAME is shortened in
    /// its middle here, so the words around it, the name's start and end and
    /// the closing parenthesis stay readable. VoiceOver and the tooltip get
    /// the whole title.
    @discardableResult
    private static func title(_ button: NSButton, _ box: ExportPanelChoices.Box) -> CGFloat {
        let origin = button.frame.origin
        button.title = box.title
        let font = button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
        button.sizeToFit()
        let room = maximumWidth - 2 * inset
        let chrome = button.frame.width - width(of: box.title, font: font)
        button.title = fittedTitle(box, font: font, width: room - chrome)
        button.setAccessibilityTitle(box.title)
        button.toolTip = box.title
        button.sizeToFit()
        let fitted = min(button.frame.width, room)
        button.frame = NSRect(x: origin.x, y: origin.y, width: fitted, height: button.frame.height)
        return fitted
    }

    /// The window shows `theme` now (switched while the panel is up): the
    /// box names it — the same fitted title, the whole one for VoiceOver and
    /// the tooltip — and the accessory grows if it must (never past
    /// `maximumWidth`). Nil (the window closed) keeps the name.
    func windowShows(_ theme: MarkdownTheme?) {
        let before = choices.themeName
        choices.windowShows(themeName: theme?.name)
        guard choices.themeName != before,
              let box = choices.boxes.first(where: { $0.id == .currentTheme }),
              let button = button(.currentTheme) else { return }
        Self.title(button, box)
        let needed = (buttons.map { $0.1.frame.width }.max() ?? 0) + 2 * Self.inset
        if needed > view.frame.width {
            view.setFrameSize(NSSize(width: needed, height: view.frame.height))
            onResize?()
        }
    }

    /// `title` as drawn in `font`.
    static func width(of title: String, font: NSFont) -> CGFloat {
        ceil((title as NSString).size(withAttributes: [.font: font]).width)
    }

    /// `box`'s title when it fits `width`; else with its name shortened in
    /// the middle — the name's start and end around an ellipsis, as much of
    /// both as fits (the end gets the extra character).
    static func fittedTitle(_ box: ExportPanelChoices.Box, font: NSFont, width: CGFloat) -> String {
        guard Self.width(of: box.title, font: font) > width, let name = box.name else { return box.title }
        let characters = Array(name)
        func shortened(keeping count: Int) -> String {
            let head = count / 2, tail = count - head
            return box.title(showingName: String(characters.prefix(head)) + "\u{2026}"
                             + String(characters.suffix(tail)))
        }
        var low = 0, high = characters.count - 1
        while low < high {
            let middle = (low + high + 1) / 2
            if Self.width(of: shortened(keeping: middle), font: font) <= width { low = middle } else { high = middle - 1 }
        }
        return shortened(keeping: low)
    }

    /// The checkbox of `id` (tests: what the reader sees and clicks).
    func button(_ id: ExportPanelChoices.BoxID) -> NSButton? {
        buttons.first { $0.0 == id }?.1
    }

    @objc private func toggled(_ sender: NSButton) {
        guard let id = buttons.first(where: { $0.1 === sender })?.0 else { return }
        choices.set(id, sender.state == .on)
    }
}
