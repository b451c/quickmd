import AppKit

// MARK: - Export as PDF: the save panel's choices (v1.17)
//
// Export as PDF's save panel carries an accessory with the reader's choices
// for the file (owner, question 21, variant A): "Use the current theme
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
        /// Number the pages (T3c, `PageNumbers`).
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

    /// The window's theme name at the command, for the box's title; nil when
    /// the window could not say (then there is no theme to offer: no box).
    let themeName: String?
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
            boxes.append(Box(id: .currentTheme, title: Self.currentThemeTitle(themeName), isOn: usesCurrentTheme,
                             name: themeName))
        }
        boxes.append(Box(id: .pageNumbers, title: Self.pageNumbersTitle, isOn: pageNumbers))
        return boxes
    }

    static let pageNumbersTitle = "Page numbers"

    /// "Use the current theme (Nord)": the theme's own name, as Settings
    /// lists it (Auto is "Auto", a custom theme its name).
    static func currentThemeTitle(_ themeName: String) -> String {
        "Use the current theme (\(themeName))"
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
    /// the standard one. `title`: the PDF's (T3c; nil for the early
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
            let font = button.font ?? NSFont.systemFont(ofSize: NSFont.systemFontSize)
            button.sizeToFit()
            // A checkbox draws a title too long for it truncated at the END,
            // whatever its line break mode (tried: the cell's mode, an
            // attributed title's paragraph style): the theme's NAME is
            // shortened in its middle here, so the words around it, the
            // name's start and end and the closing parenthesis stay
            // readable. VoiceOver and the tooltip get the whole title.
            let room = Self.maximumWidth - 2 * Self.inset
            let chrome = button.frame.width - Self.width(of: box.title, font: font)
            button.title = Self.fittedTitle(box, font: font, width: room - chrome)
            button.setAccessibilityTitle(box.title)
            button.toolTip = box.title
            button.sizeToFit()
            let fitted = min(button.frame.width, room)
            button.frame = NSRect(x: Self.inset, y: y, width: fitted, height: button.frame.height)
            view.addSubview(button)
            buttons.insert((box.id, button), at: 0)
            y += button.frame.height + 6
            width = max(width, fitted)
        }
        view.frame = NSRect(x: 0, y: 0, width: width + 2 * Self.inset, height: y - 6 + Self.inset)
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
