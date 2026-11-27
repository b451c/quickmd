import XCTest
import SwiftUI

/// What the code block's copy button puts on the clipboard (T5o, 1.17):
/// a shell session's commands without their `$ ` prompts, everything else
/// as it is. Select + ⌘C and Copy Markdown keep the source text; they never
/// ask `CopiedCode`.
final class CopiedCodeTests: XCTestCase {

    private func copy(_ code: String, _ language: String = "") -> CopiedCode.Result {
        CopiedCode.text(for: code, language: language)
    }

    // MARK: - Sessions with prompts

    /// The README cases of board 3 (ReaImGui "Compile and install",
    /// indented code without a language): pasted as they were, every
    /// command failed with "$: command not found".
    func testTheReadmeCommandsLoseTheirPrompts() {
        let clone = copy("$ git clone --recursive --shallow-submodules https://github.com/cfillion/reaimgui.git")
        XCTAssertEqual(clone.text, "git clone --recursive --shallow-submodules https://github.com/cfillion/reaimgui.git")
        XCTAssertEqual(clone.commands, 1)
        let build = copy("$ meson setup build\n$ cd build\n$ ninja")
        XCTAssertEqual(build.text, "meson setup build\ncd build\nninja")
        XCTAssertEqual(build.commands, 3)
        // Leading spaces before the prompt are allowed.
        XCTAssertEqual(copy("  $ meson test").text, "meson test")
    }

    /// Lines that are neither a prompt line nor its continuation are the
    /// commands' output: left out.
    func testOutputLinesAreLeftOut() {
        let session = copy("$ ls\nREADME.md\nsrc\n$ echo hi\nhi\n", "console")
        XCTAssertEqual(session.text, "ls\necho hi")
        XCTAssertEqual(session.commands, 2)
        // A `#` line is output (or a comment) next to `$ ` prompts.
        XCTAssertEqual(copy("# install it\n$ brew install quickmd", "bash").text, "brew install quickmd")
    }

    /// A command goes on over lines ending in a backslash (an odd number of
    /// them: `\\` is a literal backslash), kept as written; nothing else
    /// continues a command (no heredoc or quote guessing).
    func testABackslashContinuesACommand() {
        let cmake = copy("$ cmake -B build \\\n    -DFOO=1 \\\n    -DBAR=2\n-- Configuring done\n$ make", "sh")
        XCTAssertEqual(cmake.text, "cmake -B build \\\n    -DFOO=1 \\\n    -DBAR=2\nmake")
        XCTAssertEqual(cmake.commands, 2)
        // Two backslashes end the line: the next line is output.
        XCTAssertEqual(copy("$ echo a\\\\\na\\").text, "echo a\\\\")
        // A heredoc's body does not start with a prompt: left out, not guessed.
        XCTAssertEqual(copy("$ cat <<EOF\nhello\nEOF\n$ pwd").text, "cat <<EOF\npwd")
        // A continuation on the block's last line just ends there.
        XCTAssertEqual(copy("$ make \\").text, "make \\")
    }

    // MARK: - Copied as it is

    /// `$VAR=1` and `$(cmd)` are no prompts: the dollar must be followed by
    /// exactly a space.
    func testDollarWordsAreNoPrompts() {
        let code = "$VAR=1\n$(cmd)\n${HOME}\n$\n$\tls"
        XCTAssertEqual(copy(code, "sh").text, code)
        XCTAssertNil(copy(code, "sh").commands)
        // Next to a real prompt they are output.
        XCTAssertEqual(copy("$ export A=1\n$A\n$(date)", "bash").text, "export A=1")
    }

    /// `#`, `%`, `>` and `PS>` are not read as prompts: in these languages
    /// a `#` line is a comment, `%` and `>` start output and PS2 lines,
    /// `PS>` is PowerShell's. A block without a `$ ` prompt is copied as it
    /// is, byte for byte.
    func testOtherPromptsAndNoPromptCopyTheBlockAsItIs() {
        for code in ["# apt update", "% ls -la", "> continued", "PS> Get-ChildItem",
                     "echo hi  \n\n", "ls\r\nout", ""] {
            let result = copy(code, "bash")
            XCTAssertEqual(result.text, code)
            XCTAssertNil(result.commands, code)
        }
    }

    /// Only an empty language and the shell-session languages, read by
    /// their first word, case-insensitive (as `colorsCodeTokens` reads a
    /// language); any other block is copied as it is.
    func testOnlyShellLanguagesAreRead() {
        for language in ["", " ", "console", "shell-session", "terminal", "sh", "shell", "bash", "zsh",
                         "Console", "BASH", "bash title=install", "zsh\t{.x}"] {
            XCTAssertEqual(copy("$ ls\nout", language).text, "ls", "```\(language)")
        }
        for language in ["python", "text", "powershell", "bashrc", "json", "ruby", "sh-session"] {
            XCTAssertEqual(copy("$ ls\nout", language).text, "$ ls\nout", "```\(language)")
            XCTAssertNil(copy("$ ls\nout", language).commands)
        }
    }

    /// A prompt with nothing after it is no command: a block of only `$ `
    /// lines holds none and is copied as it is.
    func testABlockOfOnlyPromptsIsCopiedAsItIs() {
        for code in ["$ ", "$ \n$ ", "$   "] {
            XCTAssertEqual(copy(code).text, code)
            XCTAssertNil(copy(code).commands)
        }
        // An empty prompt among commands is skipped.
        XCTAssertEqual(copy("$ ls\n$ \n$ pwd").text, "ls\npwd")
        XCTAssertEqual(copy("$ ls\n$ \n$ pwd").commands, 2)
    }

    /// A CRLF document reaches the button normalised (constraint 14: once,
    /// in `MarkdownDocument`), so its session copies like any other.
    func testACRLFDocumentCopiesItsCommands() throws {
        let source = "```console\r\n$ ls\r\nREADME.md\r\n$ pwd\r\n```\r\n"
        let blocks = MarkdownBlockParser(colorScheme: .light).parse(MarkdownDocument.normalizeLineEndings(source))
        guard case .codeBlock(let code, let language)? = blocks.first?.content else {
            return XCTFail("no code block")
        }
        XCTAssertFalse(code.unicodeScalars.contains("\r"))
        XCTAssertEqual(CopiedCode.text(for: code, language: language).text, "ls\npwd")
    }

    // MARK: - Toast

    /// The toast says how many commands were copied; without prompts it is
    /// the toast every copy shows (`DocumentClipboard.summary`).
    func testTheToastCountsCommands() {
        let locale = Locale(identifier: "en_US")
        XCTAssertEqual(CopiedCode.toast(commands: 1, locale: locale), "Copied command")
        XCTAssertEqual(CopiedCode.toast(commands: 3, locale: locale), "Copied 3 commands")
        XCTAssertEqual(CopiedCode.toast(commands: 1234, locale: locale), "Copied 1,234 commands")
    }
}
