import Foundation

// MARK: - What the copy button copies (1.17)
//
// A shell session written with prompts (`$ meson setup build`) pasted into a
// terminal fails: `$` is no command. The code block's copy button therefore
// copies such a session's COMMANDS: the prompt lines without their `$ `, in
// order, with the lines a trailing backslash continues; the output lines in
// between are left out. Nothing is guessed: no heredoc or open quote carries
// a command on, only the backslash. Every other block, and every block
// without a `$ ` prompt line, is copied as it is, byte for byte.
//
// Only the button asks this. Select + ⌘C copies what is selected and Copy
// Markdown the source, both as they always did.

enum CopiedCode {
    /// What the copy button puts on the clipboard.
    struct Result: Equatable {
        /// The clipboard text.
        let text: String
        /// How many commands `text` holds when prompts were taken off; nil
        /// when the block is copied as it is (the toast is then the one
        /// every copy shows, `DocumentClipboard.summary`).
        let commands: Int?
    }

    /// The languages a `$ ` prompt is read in, by the info string's first
    /// word, case-insensitive — read as `BlockTextConverter
    /// .colorsCodeTokens` reads it. An empty language (a bare fence,
    /// indented code) is read too: README sessions are mostly written so.
    static let shellLanguages: Set<String> = ["console", "shell-session", "terminal", "sh", "shell", "bash", "zsh"]

    /// The clipboard text for a code block's copy button (see the file's
    /// header). A prompt is a line's first non-space characters being
    /// exactly `$ ` (a dollar and a space): `$VAR=1`, `$(cmd)`, `${x}` and a
    /// bare `$` are none. `#` (root, but a comment in these languages), `%`
    /// (zsh, csh: also output such as curl's `% Total`), `>` (the PS2
    /// continuation, also output and quotes) and `PS>` (PowerShell) are not
    /// read as prompts. A prompt with nothing after it is no command; a
    /// block whose prompts hold none is copied as it is. Lines are split on
    /// the `\n` scalar (the document's line endings were normalised once,
    /// constraint 14; a stray `\r` stays the line's).
    static func text(for code: String, language: String) -> Result {
        let unchanged = Result(text: code, commands: nil)
        if let word = language.split(whereSeparator: { $0 == " " || $0 == "\t" }).first,
           !shellLanguages.contains(word.lowercased()) {
            return unchanged
        }
        var commands: [String] = []
        var continues = false
        for scalars in code.unicodeScalars.split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(String.UnicodeScalarView(scalars))
            if continues {
                commands[commands.count - 1] += "\n" + line
                continues = endsInContinuation(line)
                continue
            }
            guard let command = command(after: line),
                  !command.allSatisfy({ $0 == " " || $0 == "\t" }) else { continue }
            commands.append(command)
            continues = endsInContinuation(command)
        }
        guard !commands.isEmpty else { return unchanged }
        return Result(text: commands.joined(separator: "\n"), commands: commands.count)
    }

    /// The toast after the button copied `commands` commands without their
    /// prompts: "Copied command", "Copied 3 commands", "Copied 1,234
    /// commands". ONE plural key: the catalog's English "one" form has no
    /// number. `locale` groups the number (as `DocumentClipboard.summary`
    /// does) with its region's format; the plural rule stays the tables'
    /// language's whatever is passed (`L10n.lookupLocale(for:)`).
    static func toast(commands: Int, locale: Locale = L10n.locale) -> String {
        L10n.tr("Copied \(commands) commands", locale: locale)
    }

    /// What follows the prompt when `line` is a prompt line (spaces, then
    /// `$ `), else nil.
    private static func command(after line: String) -> String? {
        let rest = line.drop(while: { $0 == " " })
        guard rest.hasPrefix("$ ") else { return nil }
        return String(rest.dropFirst(2))
    }

    /// Whether a command goes on to the next line: it ends in an odd number
    /// of backslashes (`\\` is a literal backslash).
    private static func endsInContinuation(_ text: String) -> Bool {
        text.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1
    }
}
