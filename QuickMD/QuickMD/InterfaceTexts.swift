import Foundation

// MARK: - Texts composed for views the tests do not compile (1.18, #69)
//
// A text the app COMPOSES (an argument goes into it, or a state picks one of
// two sentences) is built by a function the test target compiles, and the
// window, menu or toast calls that very function: a test then checks what
// the reader sees, not a copy of the site (review of #69 part 1, N1). The
// views that show these texts (`MarkdownView`, `VirtualBlockList`,
// `ChromeButtons`, `FontPickerView`, `QuickMDApp`, `TipJarManager`) are not
// compiled by the tests. Fixed sentences stay `L10n.tr("…")` at their site.
// Every function here runs when its alert, toast, menu or pill is built,
// never per document row.

/// Help ▸ Check for Updates… (GitHub / Homebrew build): the status line after
/// a check, and what a Homebrew install is told about a new version.
enum UpdateStatusText {
    /// The disabled menu item after a check that found this version current.
    /// `version` is the app's own ("1.18"), never a translated text.
    static func upToDate(version: String) -> String {
        L10n.tr("You're up to date (v\(version))")
    }

    /// The alert's title in a Homebrew install.
    static func available(version: String) -> String {
        L10n.tr("QuickMD \(version) is available")
    }

    /// How a Homebrew install is updated; the command is never translated.
    static func homebrew(command: String) -> String {
        L10n.tr("This copy was installed with Homebrew. To update it, run this in Terminal:\n\(command)")
    }
}

/// The Tip Jar's lines (App Store build).
enum TipJarText {
    /// When the App Store could not verify a purchase; `reason` is the
    /// system's own text.
    static func verificationFailed(_ reason: String) -> String {
        L10n.tr("Verification failed: \(reason)")
    }
}

/// The zoom of a document window, as the reader reads it.
enum ZoomText {
    /// "125%": the zoom pill, the Default zoom menu of Settings ▸ Fonts and
    /// the pill's tooltip. A key of its own, named for the site (it holds
    /// nothing but the number): a language writes its own percentage
    /// ("125 %" in French). The number is grouped by the locale; zooms stay
    /// below 1000%.
    static func percent(_ scale: Double) -> String {
        let percent = Int((scale * 100).rounded())
        return L10n.tr(resource: LocalizedStringResource(
            "zoom.percent", defaultValue: "\(percent)%", bundle: .atURL(L10n.tablesBundle.bundleURL),
            comment: "A zoom as a percentage: the zoom pill's text, the items of Settings ▸ Fonts ▸ Default zoom and the zoom inside the pill's tooltip. %lld is the number (125 for 125%)."))
    }

    /// The toast after ⌘+, ⌘− or ⌘0: one sentence with the number in it.
    static func toast(_ scale: Double) -> String {
        let percent = Int((scale * 100).rounded())
        return L10n.tr("Zoom \(percent)%")
    }
}

/// The toast of View ▸ Reading Mode when it turns on.
enum ReadingModeText {
    /// While editing the first Esc leaves the editor, not Reading Mode, so
    /// the hint is left out there.
    static func toast(isEditing: Bool) -> String {
        isEditing ? L10n.tr("Reading Mode") : L10n.tr("Reading Mode (Esc to exit)")
    }
}

/// The confirmation in front of a link with another application's URL
/// scheme (`shortcuts:`, `ssh:`, `vnc:`, …).
enum SchemeLinkText {
    /// The scheme with its colon, inside the key's quotation marks.
    static func title(scheme: String) -> String {
        L10n.tr("Open \u{201C}\(scheme):\u{201D} link?")
    }

    /// The whole address under the sentence, middle-truncated: a document
    /// can carry a multi-megabyte URL (a `data:` link, #32) and an alert
    /// does not scroll.
    static func message(url: URL) -> String {
        let shown = DisplayString.middleTruncated(url.absoluteString, maxLength: 200)
        return L10n.tr("This link opens another application:\n\(shown)")
    }
}

/// The document's context menu (right-click in the rendered text).
enum DocumentMenuText {
    /// "Look Up “word”" for the word under the pointer; the word is the
    /// document's own, inside the key's quotation marks.
    static func lookUp(_ word: String) -> String {
        L10n.tr("Look Up \u{201C}\(word)\u{201D}")
    }
}
