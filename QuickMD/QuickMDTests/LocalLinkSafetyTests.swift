import XCTest

/// `LocalLinkSafety`: a link to a local program or script is confirmed
/// before `NSWorkspace.open` runs it; documents, folders, pictures and
/// Markdown files open as before. Real temp files: the verdict reads the
/// type Launch Services assigns and the executable bit.
final class LocalLinkSafetyTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LocalLinkSafetyTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    @discardableResult
    private func file(_ name: String, _ contents: String = "x", executable: Bool = false) throws -> URL {
        let url = folder.appendingPathComponent(name)
        try Data(contents.utf8).write(to: url)
        try FileManager.default.setAttributes([.posixPermissions: executable ? 0o755 : 0o644], ofItemAtPath: url.path)
        return url
    }

    private func directory(_ name: String) throws -> URL {
        let url = folder.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    func testDocumentsFoldersAndPicturesOpenAsBefore() throws {
        for name in ["notes.md", "README.markdown", "paper.pdf", "photo.png", "logo.svg", "data.csv",
                     "page.html", "letter.rtf", "archive.zip", "LICENSE", "plain.txt"] {
            XCTAssertEqual(LocalLinkSafety.verdict(for: try file(name)), .open, name)
        }
        XCTAssertEqual(LocalLinkSafety.verdict(for: try directory("docs")), .open, "a folder")
        // Executable bit on a plain document (unpacked from a ZIP): Preview
        // or TextEdit opens it, nothing runs.
        for name in ["scan.pdf", "shot.png", "readme.txt"] {
            XCTAssertEqual(LocalLinkSafety.verdict(for: try file(name, executable: true)), .open, "+x \(name)")
        }
        // A missing ordinary file: as before (NSWorkspace reports it).
        XCTAssertEqual(LocalLinkSafety.verdict(for: folder.appendingPathComponent("gone.pdf")), .open)
    }

    func testProgramsAndScriptsAreConfirmed() throws {
        for name in ["run.command", "setup.sh", "build.zsh", "tool.py", "Old.terminal", "Do.scpt",
                     "lib.jar", "Install.pkg", "Disk.dmg", "Run.applescript", "Name.tool"] {
            XCTAssertEqual(LocalLinkSafety.verdict(for: try file(name, "#!/bin/sh\necho hi\n")), .confirm, name)
        }
        for name in ["Calculator.app", "Steps.workflow", "Thing.action", "Pane.prefPane"] {
            XCTAssertEqual(LocalLinkSafety.verdict(for: try directory(name)), .confirm, name)
        }
        // By name even when it is not there (sandbox: unreadable).
        XCTAssertEqual(LocalLinkSafety.verdict(for: folder.appendingPathComponent("tools/run.command")), .confirm)
        // Extension case does not matter.
        XCTAssertEqual(LocalLinkSafety.verdict(for: try file("RUN.COMMAND")), .confirm)
    }

    /// The executable bit decides where the name says nothing.
    func testExtensionlessExecutableIsConfirmedAndItsSymlinkToo() throws {
        let tool = try file("deploy", "#!/bin/sh\necho hi\n", executable: true)
        XCTAssertEqual(LocalLinkSafety.verdict(for: tool), .confirm)
        XCTAssertEqual(LocalLinkSafety.verdict(for: try file("notes", "plain words")), .open, "no +x: a document")
        let link = folder.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
        XCTAssertEqual(LocalLinkSafety.verdict(for: link), .confirm, "a link named like a document")
    }

    // MARK: - Review 2: aliases, stored URLs, names, re-check

    private func alias(_ name: String, to target: URL) throws -> URL {
        let url = folder.appendingPathComponent(name)
        let data = try target.bookmarkData(options: .suitableForBookmarkFile,
                                           includingResourceValuesForKeys: nil, relativeTo: nil)
        try URL.writeBookmarkData(data, to: url)
        return url
    }

    /// A Finder alias is followed to its target, whatever it is named.
    func testAliasesAreResolvedAndJudgedByTheirTarget() throws {
        let tool = try file("deploy", "#!/bin/sh\necho hi\n", executable: true)
        let named = try alias("ReadMe.pdf", to: tool)
        XCTAssertEqual(try named.resourceValues(forKeys: [.isAliasFileKey]).isAliasFile, true, "fixture is an alias")
        let check = LocalLinkSafety.check(named)
        XCTAssertEqual(check.verdict, .confirm)
        XCTAssertEqual(check.target.lastPathComponent, "deploy")
        let app = try directory("Tool.app")
        XCTAssertEqual(LocalLinkSafety.verdict(for: try alias("Notes", to: app)), .confirm)
        // An alias to a document opens the document, without asking.
        let pdf = try file("paper.pdf")
        let toPDF = LocalLinkSafety.check(try alias("Paper alias", to: pdf))
        XCTAssertEqual(toPDF.verdict, .open)
        XCTAssertEqual(toPDF.target.resolvingSymlinksInPath().path, pdf.resolvingSymlinksInPath().path)
    }

    /// alias → symlink → alias → tool: followed to the end.
    func testAliasSymlinkAliasChainIsFollowed() throws {
        let tool = try file("deploy", "#!/bin/sh\n", executable: true)
        let inner = try alias("inner", to: tool)
        let link = folder.appendingPathComponent("middle.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: inner)
        let outer = try alias("outer.pdf", to: link)
        let check = LocalLinkSafety.check(outer)
        XCTAssertEqual(check.verdict, .confirm)
        XCTAssertEqual(check.target.lastPathComponent, "deploy")
    }

    /// An alias whose target is gone cannot be judged: ask.
    func testUnresolvableAliasAsks() throws {
        let doomed = try file("gone-soon.pdf")
        let dangling = try alias("Report.pdf", to: doomed)
        try FileManager.default.removeItem(at: doomed)
        XCTAssertEqual(LocalLinkSafety.verdict(for: dangling), .confirm)
    }

    /// Files whose opening follows a stored URL or runs a session/script.
    func testStoredURLsTerminalSessionsAndPythonLauncherFilesAsk() throws {
        for name in ["a.webloc", "a.inetloc", "a.fileloc", "a.afploc", "a.ftploc", "a.vncloc", "a.mailloc",
                     "a.newsloc", "a.url", "a.term", "a.pyw", "a.pyo", "a.pyz", "a.pyc"] {
            XCTAssertEqual(LocalLinkSafety.verdict(for: try file(name)), .confirm, name)
        }
    }

    /// The confirmation names the resolved file, says when the link's own
    /// name differs, and never shows bidi controls or line breaks.
    func testConfirmationNamesTheTargetSafely() throws {
        let tool = try file("deploy", "#!/bin/sh\n", executable: true)
        let link = folder.appendingPathComponent("innocent.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: tool)
        let check = LocalLinkSafety.check(link)
        XCTAssertEqual(LocalLinkSafety.confirmationTitle(check: check), "Open \u{201C}deploy\u{201D}?")
        XCTAssertEqual(LocalLinkSafety.confirmationMessage(link: link, check: check),
                       "This link opens a program or script on your Mac.\n"
                       + "\u{201C}innocent.txt\u{201D} points to \u{201C}deploy\u{201D}.")
        let direct = LocalLinkSafety.check(tool)
        XCTAssertEqual(LocalLinkSafety.confirmationMessage(link: tool, check: direct),
                       "This link opens a program or script on your Mac.")

        // RLO: `a<U+202E>txt.command` would read "adnammoc.txt".
        let spoof = try file("a\u{202E}txt.command")
        let spoofCheck = LocalLinkSafety.check(spoof)
        XCTAssertEqual(spoofCheck.verdict, .confirm)
        XCTAssertEqual(LocalLinkSafety.confirmationTitle(check: spoofCheck), "Open \u{201C}atxt.command\u{201D}?")
        XCTAssertEqual(LocalLinkSafety.displayName("x\u{2066}y\u{2069}\u{200F}z\nw\tv\u{0007}.sh"), "xyz w v.sh")
        XCTAssertEqual(LocalLinkSafety.displayName(String(repeating: "n", count: 300) + ".command").count, 80)
        XCTAssertEqual(LocalLinkSafety.displayName("👨‍👩‍👧 Report.pdf"), "👨‍👩‍👧 Report.pdf", "ZWJ emoji kept")
    }

    /// The second check after the alert sees a file that changed.
    func testCheckChangesWhenTheFileIsReplaced() throws {
        let doc = try file("report", "words")
        let before = LocalLinkSafety.check(doc)
        XCTAssertEqual(before.verdict, .open)
        XCTAssertEqual(LocalLinkSafety.check(doc), before, "stable while nothing changes")
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: doc.path)
        XCTAssertNotEqual(LocalLinkSafety.check(doc), before)
    }

    // MARK: - Opening a local target (sandbox access, missing files)

    func testLocalLinkOpeningOrder() throws {
        let doc = try file("other.md", "# Other")
        let missing = folder.appendingPathComponent("missing.md")
        let locked = try file("locked.md", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        typealias Opening = LocalLinkOpening
        // Unsandboxed: never asks; a missing file is said, an unreadable
        // one is left to `NSWorkspace.open` (its failure is said too).
        XCTAssertEqual(Opening.step(for: doc, isSandboxed: false), .open)
        XCTAssertEqual(Opening.step(for: missing, isSandboxed: false), .notFound)
        XCTAssertEqual(Opening.step(for: locked, isSandboxed: false), .open)
        // Sandboxed: a missing file is said at once (`stat` is metadata,
        // which the sandbox allows) — no panel for nothing; what exists but
        // cannot be read asks first.
        XCTAssertEqual(Opening.step(for: doc, isSandboxed: true), .open)
        XCTAssertEqual(Opening.step(for: locked, isSandboxed: true), .askForAccess)
        XCTAssertEqual(Opening.step(for: missing, isSandboxed: true), .notFound)
        XCTAssertEqual(Opening.step(for: folder.appendingPathComponent("nodir/missing.md"), isSandboxed: true),
                       .notFound, "a missing parent: no panel at a folder that does not exist")
        XCTAssertEqual(Opening.step(for: missing, isSandboxed: true, accessAvailable: true), .notFound)
        XCTAssertEqual(Opening.step(for: locked, isSandboxed: true, accessAvailable: true), .open)
        // Existence that `stat` cannot tell: ask in the sandbox (after a
        // grant, the open's own failure is said); never claim "not found".
        let unknown: (String) -> Opening.Existence = { _ in .unknown }
        XCTAssertEqual(Opening.step(for: missing, isSandboxed: true, existence: unknown), .askForAccess)
        XCTAssertEqual(Opening.step(for: missing, isSandboxed: true, accessAvailable: true, existence: unknown), .open)
        XCTAssertEqual(Opening.step(for: missing, isSandboxed: false, existence: unknown), .open)
        XCTAssertEqual(Opening.step(for: folder, isSandboxed: false), .open, "a folder link opens (Finder)")
    }

    /// `existence(atPath:)` from `stat`'s errno: missing (ENOENT, ENOTDIR)
    /// vs. cannot tell (EACCES: a folder above it we may not search).
    func testExistenceFromStat() throws {
        let doc = try file("a.md")
        XCTAssertEqual(LocalLinkOpening.existence(atPath: doc.path), .exists)
        XCTAssertEqual(LocalLinkOpening.existence(atPath: folder.path), .exists)
        XCTAssertEqual(LocalLinkOpening.existence(atPath: folder.appendingPathComponent("none.md").path), .missing)
        XCTAssertEqual(LocalLinkOpening.existence(atPath: doc.appendingPathComponent("under-a-file.md").path),
                       .missing, "ENOTDIR")
        let closed = try directory("closed")
        let inside = closed.appendingPathComponent("x.md")
        try Data("x".utf8).write(to: inside)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: closed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: closed.path) }
        XCTAssertEqual(LocalLinkOpening.existence(atPath: inside.path), .unknown, "EACCES says nothing")
    }

    func testLocalLinkFailureMessages() {
        XCTAssertEqual(LocalLinkOpening.message(for: .accessDeclined, name: "other.md"),
                       "Couldn\u{2019}t open \u{201C}other.md\u{201D} without folder access")
        XCTAssertEqual(LocalLinkOpening.message(for: .notFound, name: "missing.md"),
                       "Couldn\u{2019}t find \u{201C}missing.md\u{201D}")
        XCTAssertEqual(LocalLinkOpening.message(for: .openFailed, name: "a\u{202E}b.pdf"),
                       "Couldn\u{2019}t open \u{201C}ab.pdf\u{201D}")
    }

    /// rev-b2 finding 6 and the lead's K16: what a link that passed the
    /// existence and access steps opens, decided on the CHECKED target.
    /// A TextBundle opens (resolved) when it holds a text file by the rule,
    /// else a toast (`unopenable`); the rule's own text file at the top level
    /// of a bundle opens the BUNDLE; anything deeper or else stays a file.
    func testWhatALocalLinkOpensIsDecidedOnTheCheckedTarget() throws {
        let fm = FileManager.default
        let good = try directory("Good.textbundle")
        try Data("# G\n".utf8).write(to: good.appendingPathComponent("text.md"))
        try Data("# other\n".utf8).write(to: good.appendingPathComponent("other.md"))
        try fm.createDirectory(at: good.appendingPathComponent("assets"), withIntermediateDirectories: true)
        try Data("# deep\n".utf8).write(to: good.appendingPathComponent("assets/text.md"))
        let upper = try directory("Upper.TEXTBUNDLE")
        try Data("# U\n".utf8).write(to: upper.appendingPathComponent("Text.MD"))
        let both = try directory("Both.textbundle")
        try Data("# md\n".utf8).write(to: both.appendingPathComponent("text.md"))
        try Data("# markdown\n".utf8).write(to: both.appendingPathComponent("text.markdown"))
        let empty = try directory("Empty.textbundle")
        try fm.createDirectory(at: empty.appendingPathComponent("assets"), withIntermediateDirectories: true)
        let fake = try file("File.textbundle")
        // A link named like a bundle that resolves to one: the resolved one.
        let alias = folder.appendingPathComponent("Alias.textbundle")
        try fm.createSymbolicLink(at: alias, withDestinationURL: good)
        // One that resolves to a plain folder holding a text.md: not a bundle.
        let plain = try directory("plain")
        try Data("# p\n".utf8).write(to: plain.appendingPathComponent("text.md"))
        let disguised = folder.appendingPathComponent("Disguised.textbundle")
        try fm.createSymbolicLink(at: disguised, withDestinationURL: plain)
        let notes = try file("notes.md", "# n\n")
        let canonical = { (url: URL) in url.resolvingSymlinksInPath().standardizedFileURL.path }
        func opens(_ url: URL) -> String? {
            if case .document(let document) = LocalLinkOpening.opening(for: url) { return canonical(document) }
            return nil
        }

        XCTAssertEqual(opens(good), canonical(good))
        XCTAssertEqual(opens(upper), canonical(upper), "Text.MD in any case")
        XCTAssertEqual(opens(alias), canonical(good), "the CHECKED bundle, never the link")
        for unopenable in [empty, fake, disguised] {
            XCTAssertEqual(LocalLinkOpening.opening(for: unopenable), .unopenable, unopenable.lastPathComponent)
        }
        // K16: the rule's text file opens the bundle.
        XCTAssertEqual(opens(good.appendingPathComponent("text.md")), canonical(good))
        XCTAssertEqual(opens(upper.appendingPathComponent("Text.MD")), canonical(upper))
        XCTAssertEqual(opens(both.appendingPathComponent("text.md")), canonical(both), "md is the rule's pick")
        XCTAssertEqual(opens(alias.appendingPathComponent("text.md")), canonical(good), "through a linked bundle")
        // Another file, a deeper one, the one the rule does not pick: files.
        for file in [good.appendingPathComponent("other.md"), good.appendingPathComponent("assets/text.md"),
                     both.appendingPathComponent("text.markdown"), plain.appendingPathComponent("text.md")] {
            XCTAssertEqual(opens(file), canonical(file), file.path)
        }
        // A plain Markdown file opens as written (the URL itself, unresolved).
        XCTAssertEqual(LocalLinkOpening.opening(for: notes), .document(notes))
        // Not ours: the program check.
        XCTAssertEqual(LocalLinkOpening.opening(for: try file("paper.pdf")), .elsewhere)
        XCTAssertEqual(LocalLinkOpening.opening(for: try directory("docs")), .elsewhere)
    }

    /// The rule's file decided by the file, not by the spelling: on a
    /// case-insensitive disk `TEXT.md` names `text.md` (skipped where the
    /// disk is case-sensitive: then it is another name, not the same file).
    func testTheRulesTextFileInAnotherSpellingOpensTheBundle() throws {
        let bundle = try directory("Case.textbundle")
        try Data("# c\n".utf8).write(to: bundle.appendingPathComponent("text.md"))
        let other = bundle.appendingPathComponent("TEXT.md")
        try XCTSkipUnless(FileManager.default.fileExists(atPath: other.path), "a case-sensitive disk")
        guard case .document(let document) = LocalLinkOpening.opening(for: other) else {
            return XCTFail("TEXT.md opens a document")
        }
        XCTAssertEqual(document.resolvingSymlinksInPath().standardizedFileURL.path,
                       bundle.resolvingSymlinksInPath().standardizedFileURL.path)
    }
}
