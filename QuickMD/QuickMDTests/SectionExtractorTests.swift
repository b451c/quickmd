import XCTest

/// Section copy ("Copy section" on headings / ToC) regression tests.
/// The extractor takes its boundaries from parser-assigned source lines, so
/// these tests parse real markdown and derive headings exactly like
/// MarkdownView does.
final class SectionExtractorTests: XCTestCase {

    private func headings(of markdown: String) -> [ToCEntry] {
        ToCEntry.entries(of: parsed(markdown))
    }

    private func parsed(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light)).parse(markdown)
    }

    func testSectionEndsAtNextSameLevelHeading() {
        let md = """
        ## First
        content one

        ## Second
        content two
        """
        let toc = headings(of: md)
        let section = SectionExtractor.extractSection(from: md, entry: toc[0], blocks: parsed(md))
        XCTAssertEqual(section, "## First\ncontent one")
    }

    func testSectionIncludesLowerLevelSubsections() {
        let md = """
        # Top
        intro
        ## Sub
        sub content
        # Next
        """
        let toc = headings(of: md)
        let section = SectionExtractor.extractSection(from: md, entry: toc[0], blocks: parsed(md))
        XCTAssertEqual(section, "# Top\nintro\n## Sub\nsub content")
    }

    func testLastSectionRunsToEndOfFile() {
        let md = """
        ## Only
        line one
        line two
        """
        let toc = headings(of: md)
        let section = SectionExtractor.extractSection(from: md, entry: toc[0], blocks: parsed(md))
        XCTAssertEqual(section, "## Only\nline one\nline two")
    }

    func testHeadingInsideCodeFenceDoesNotBreakSectionCopy() {
        // Regression: an earlier implementation re-scanned the raw text with its
        // own heading regex and counted "#" comment lines inside code fences,
        // desynchronizing occurrence indices and copying the wrong section
        // (or nothing).
        let md = """
        # A
        ```bash
        # just a comment
        # another comment
        ```
        ## B
        content B
        ## C
        content C
        """
        let toc = headings(of: md)
        XCTAssertEqual(toc.map(\.title), ["A", "B", "C"])
        let section = SectionExtractor.extractSection(from: md, entry: toc[1], blocks: parsed(md))
        XCTAssertEqual(section, "## B\ncontent B")
    }

    func testSetextSectionBoundaries() {
        let md = """
        Title
        =====
        intro

        Second
        ======
        more
        """
        let toc = headings(of: md)
        XCTAssertEqual(toc.count, 2)
        let section = SectionExtractor.extractSection(from: md, entry: toc[0], blocks: parsed(md))
        XCTAssertEqual(section, "Title\n=====\nintro")
    }

    func testTrailingBlankLinesAreTrimmed() {
        let md = "## H\ncontent\n\n\n\n## Next"
        let toc = headings(of: md)
        let section = SectionExtractor.extractSection(from: md, entry: toc[0], blocks: parsed(md))
        XCTAssertEqual(section, "## H\ncontent")
    }

    func testUnknownEntryReturnsNil() {
        let md = "## H\ncontent"
        let toc = headings(of: md)
        let stranger = ToCEntry(id: "heading-999", level: 2, title: "X", sourceLine: 0)
        XCTAssertNil(SectionExtractor.extractSection(from: md, entry: stranger, blocks: parsed(md)))
    }

    // MARK: - Contents depth (#42)

    func testContentsDepthFiltersByLevel() {
        let toc = headings(of: "# A\n## B\n### C\n#### D\n##### E\n###### F")
        XCTAssertEqual(ToCDepth.visible(toc, maxLevel: ToCDepth.all).map(\.title), ["A", "B", "C", "D", "E", "F"])
        XCTAssertEqual(ToCDepth.visible(toc, maxLevel: 2).map(\.title), ["A", "B"])
        XCTAssertEqual(ToCDepth.visible(toc, maxLevel: 4).map(\.title), ["A", "B", "C", "D"])
        XCTAssertEqual(ToCDepth.choices.first?.maxLevel, ToCDepth.all, "All Headings is the default and first")
    }

    /// A value only `defaults write` can store (outside 2, 3, 4, 6) left both
    /// Pickers without a selected item; it reads as the nearest choice.
    func testContentsDepthOutsideTheChoicesReadsAsTheNearest() {
        let tags = Set(ToCDepth.choices.map(\.maxLevel))
        for stored in [-3, 0, 1, 2, 3, 4, 5, 6, 7, 99, Int.max, Int.min] {
            XCTAssertTrue(tags.contains(ToCDepth.normalized(stored)), "\(stored) must be a Picker tag")
        }
        XCTAssertEqual([0, 1, 2, 3, 4, 5, 6, 7, 42].map(ToCDepth.normalized), [2, 2, 2, 3, 4, 6, 6, 6, 6])
    }

    // MARK: - Heading anchors (#43)

    private func anchorHeadings(of markdown: String) -> [(id: String, text: String)] {
        let theme = MarkdownTheme.cached(for: .light)
        return HeadingAnchors.headings(of: MarkdownBlockParser(theme: theme).parse(markdown),
                                       renderer: MarkdownRenderer(theme: theme))
    }

    /// The ids GitHub's renderer gave the same headings (2026-10-29): markup
    /// is gone before the slug, repeats count like github-slugger.
    func testHeadingIdsMatchGitHub() {
        let md = """
        ## Some Header
        ## What's new in 1.2?
        ## C++ & C# notes
        ## API: `fetch()` returns **data**
        ## See [the docs](https://example.com) here
        ## Zażółć gęślą jaźń
        ## Hello  World
        ## foo_bar-baz
        ## Émoji 🎉 party
        ## Intro
        ## Intro
        ## Intro-1
        ## Intro
        ## 1. Getting Started
        ## A — B – C
        ## Ünïcödé Straße
        ## Trailing spaces ##
        ## Path/to\\file.md
        ## “Quoted” ‘text’
        ## 100% done (really!)
        ## x² Ⅳ ½ 3
        ## Love ❤️ it
        ## Family 👨‍👩‍👧 here
        ## foo \\###
        ## Ω Σ Δ
        ## 中文 标题
        ## İstanbul
        """
        let ids = HeadingAnchors.ids(for: anchorHeadings(of: md).map(\.text))
        XCTAssertEqual(ids, [
            "some-header", "whats-new-in-12", "c--c-notes", "api-fetch-returns-data",
            "see-the-docs-here", "zażółć-gęślą-jaźń", "hello--world", "foo_bar-baz",
            "émoji--party", "intro", "intro-1", "intro-1-1", "intro-2", "1-getting-started",
            "a--b--c", "ünïcödé-straße", "trailing-spaces", "pathtofilemd", "quoted-text",
            "100-done-really", "x-\u{2173}--3", "love-\u{FE0F}-it", "family-\u{200D}\u{200D}-here",
            "foo-", "ω-σ-δ", "中文-标题", "i\u{307}stanbul",
        ])
    }

    /// Titles whose rendered text changed with the 1.15 inline rules slug
    /// to GitHub's ids (`gh api markdown -f mode=markdown`, 2026-11-11):
    /// `5__6__78` (intraword `_` stays), `[a <a>b</a> c](y)` → `a-b-cy`
    /// (inner link wins), `<code>a``b</code> and <code>c</code>` →
    /// `ab-and-c`, `see <a>www.x.example</a>.` → `see-wwwxexample`,
    /// `<a>https://x.example/p</a>` → `httpsxexamplep`, `foo<em>bar</em>`.
    func testHeadingIdsFollowTheInlineRules() {
        let md = """
        ## 5__6__78
        ## [a [b](x) c](y)
        ## `a``b` and ``c``
        ## see www.x.example.
        ## <https://x.example/p>
        ## foo*bar*
        """
        XCTAssertEqual(HeadingAnchors.ids(for: anchorHeadings(of: md).map(\.text)),
                       ["5__6__78", "a-b-cy", "ab-and-c", "see-wwwxexample", "httpsxexamplep", "foobar"])
    }

    /// Character references in a heading show as their characters (GitHub
    /// decodes them before its slug) — ids from GitHub's renderer
    /// (`gh api markdown`, 2026-11-04). A code span keeps the reference, and a
    /// decoded `&#42;` is a literal `*`, not emphasis.
    func testHeadingEntitiesAreDecodedLikeGitHub() {
        let headings = anchorHeadings(of: """
        # Q&amp;A &lt;tag&gt; &#169;
        ## Tom &amp; Jerry
        ## `a &amp; b`
        ## R&amp;D &nbsp;x
        ## a &#42;b&#42;
        ## [Q&amp;A](#x) here
        ## **Tom &amp; Jerry**
        ## 5 &lt; 6
        """)
        XCTAssertEqual(headings.map(\.text), [
            "Q&A <tag> ©", "Tom & Jerry", "a &amp; b", "R&D \u{00A0}x", "a *b*",
            "Q&A here", "Tom & Jerry", "5 < 6",
        ])
        XCTAssertEqual(HeadingAnchors.ids(for: headings.map(\.text)), [
            "qa-tag-", "tom--jerry", "a-amp-b", "rd-x", "a-b", "qa-here", "tom--jerry-1", "5--6",
        ])

        // The heading view, search, print and the measurer all draw `renderHeader`.
        let renderer = MarkdownRenderer(theme: MarkdownTheme.cached(for: .light))
        let italic = renderer.renderHeader("a &#42;b&#42;", level: 2)
        XCTAssertEqual(italic.runs.count, 1, "no emphasis run from a decoded asterisk")
    }

    /// A Setext title over several lines: GitHub keeps its line breaks in
    /// the heading's text, and the id DROPS them — `Alpha⏎Beta` is
    /// `alphabeta`, after a hard break too (gfm/h1_*.html). The title was
    /// joined with spaces, which the slug made `-` (`alpha-beta`), so
    /// `[go](#alphabeta)` went nowhere. Shown — the heading, the Contents
    /// sidebar, search — each break is a space; Copy Section is the source.
    func testAMultiLineSetextTitleHasGitHubsId() {
        let md = "Alpha\nBeta\n===\n\nAlphaBeta\n===\n\nAlpha\nBeta\n---\n\nPara one\nline two\n---\n\n"
            + "One  \nTwo\\\nThree\n---\n\n**Bold\nend**\n===\n\n[go](#alphabeta)\n"
        let anchors = anchorHeadings(of: md)
        XCTAssertEqual(HeadingAnchors.ids(for: anchors.map(\.text)), [
            "alphabeta", "alphabeta-1", "alphabeta-2", "para-oneline-two", "onetwothree", "boldend",
        ])
        XCTAssertEqual(HeadingAnchors.target(forFragment: "alphabeta", in: anchors), .heading(anchors[0].id))
        XCTAssertEqual(HeadingAnchors.target(forFragment: "para-oneline-two", in: anchors),
                       .heading(anchors[3].id))

        let theme = MarkdownTheme.cached(for: .light)
        let blocks = MarkdownBlockParser(theme: theme).parse(md)
        let renderer = MarkdownRenderer(theme: theme)
        let shown = blocks.compactMap { block -> String? in
            guard case .heading(let level, let title, _) = block.content else { return nil }
            return String(renderer.renderHeader(title, level: level).characters)
        }
        XCTAssertEqual(shown, ["Alpha Beta", "AlphaBeta", "Alpha Beta", "Para one line two", "One Two Three",
                               "Bold end"])
        let entries = headings(of: md)
        XCTAssertEqual(entries.map(\.title), ["Alpha Beta", "AlphaBeta", "Alpha Beta", "Para one line two",
                                              "One Two Three", "**Bold end**"])
        XCTAssertEqual(SectionExtractor.extractSection(from: md, entry: entries[0], blocks: parsed(md)),
                       "Alpha\nBeta\n===")
        XCTAssertEqual(SectionExtractor.extractSection(from: md, entry: entries[4], blocks: parsed(md)),
                       "One  \nTwo\\\nThree\n---")
    }

    /// A line break inside a code span is a space (CommonMark), so a code
    /// span across a Setext title's break keeps one in the id: `code-span`.
    /// Outside a code span the break is dropped, also between two spans
    /// (GitHub, gfm/h6_*.html). The span kept the break, which the slug
    /// dropped: `codespan`.
    func testACodeSpanAcrossASetextBreakKeepsASpaceInTheId() {
        let md = "`code\nspan`\n===\n\n`code`\n`span`\n===\n\n``a\nb``\n===\n\nUse `a\nb` and\nmore\n---\n"
        let anchors = anchorHeadings(of: md)
        XCTAssertEqual(HeadingAnchors.ids(for: anchors.map(\.text)),
                       ["code-span", "codespan", "a-b", "use-a-b-andmore"])
        XCTAssertEqual(HeadingAnchors.target(forFragment: "code-span", in: anchors), .heading(anchors[0].id))
        XCTAssertEqual(headings(of: md).map(\.title), ["`code span`", "`code` `span`", "``a b``", "Use `a b` and more"])
    }

    /// Merge check: every consumer of a multi-line Setext title reads one
    /// text. The heading and Contents read the same: entities decoded, a
    /// link's text, and a formula's source WITH its LaTeX escapes (R14). The
    /// id's text is GitHub's (seam review S2: GitHub takes it from its inline
    /// pass, which has no math, so a formula's escapes are consumed there)
    /// with the line break kept.
    func testMultiLineSetextTitleIsOneTextForEveryConsumer() {
        let md = "Q&amp;A \\% $a\\,b$\n[the *link*](https://e.x) &lt;end&gt;\n===\n\nOne $x\\,\ny$ two\n---\n"
        let theme = MarkdownTheme.cached(for: .light)
        let blocks = MarkdownBlockParser(theme: theme).parse(md)
        let renderer = MarkdownRenderer(theme: theme)
        let shown = blocks.compactMap { block -> String? in
            guard case .heading(let level, let title, _) = block.content else { return nil }
            return String(renderer.renderHeader(title, level: level).characters)
        }
        XCTAssertEqual(shown[0], "Q&A % $a\\,b$ the link <end>")
        let anchors = anchorHeadings(of: md)
        XCTAssertEqual(anchors.map { $0.text.replacingOccurrences(of: "\n", with: " ") },
                       ["Q&A % $a,b$ the link <end>", "One $x, y$ two"])
        XCTAssertEqual(anchors[0].text, "Q&A % $a,b$\nthe link <end>")
        XCTAssertEqual(headings(of: md).map { $0.shownTitle(renderer: renderer) }, shown)
    }

    /// R18: a FULL reference link in a heading (`# [Link text][r]`) showed
    /// its source and its id kept the label (`link-textr`). Headings are
    /// stored raw and drawn by definition-less renderers, so references are
    /// inlined at parse time (`ReferenceLinks.inlinedHeading`) — the view,
    /// a click, the id, search, Contents and print all read the same title.
    /// GitHub (`gh api markdown`, 2026-11-04) links every form below, keeps
    /// the code span, and its id reads the footnote's `<sup>1</sup>` as `1`.
    func testReferenceLinksInHeadingsResolveLikeGitHub() {
        let md = """
        # [Link text][r]

        # [Coll][]

        # [Short]

        [Link
        text][r]
        ===

        # Note[^1] here

        # **[Bold][r]** and `[c][r]`

        # [A &amp; B][r]

        [r]: https://e.x/r
        [coll]: https://e.x/c
        [short]: https://e.x/s
        [^1]: Foot.
        """
        let theme = MarkdownTheme.cached(for: .light)
        let renderer = MarkdownRenderer(theme: theme)
        let blocks = MarkdownBlockParser(theme: theme).parse(md)
        let rendered = blocks.compactMap { block -> AttributedString? in
            guard case .heading(let level, let title, _) = block.content else { return nil }
            return renderer.renderHeader(title, level: level)
        }
        let shown = rendered.map { String($0.characters) }
        XCTAssertEqual(shown, ["Link text", "Coll", "Short", "Link text", "Note\u{00B9} here",
                               "Bold and [c][r]", "A & B"])
        XCTAssertEqual(rendered.map { heading in heading.runs.compactMap { $0.link?.absoluteString } }, [
            ["https://e.x/r"], ["https://e.x/c"], ["https://e.x/s"], ["https://e.x/r"],
            [FootnoteLinks.noteURL(1).absoluteString],   // the reference links to its note (v1.17)
            ["https://e.x/r"], ["https://e.x/r"],
        ])

        let anchors = anchorHeadings(of: md)
        XCTAssertEqual(HeadingAnchors.ids(for: anchors.map(\.text)), [
            "link-text", "coll", "short", "linktext", "note1-here", "bold-and-cr", "a--b",
        ])
        XCTAssertEqual(headings(of: md).map { $0.shownTitle(renderer: renderer) }, shown)
        XCTAssertEqual(SectionExtractor.extractSection(from: md, entry: headings(of: md)[0],
                                                       blocks: parsed(md)), "# [Link text][r]",
                       "copy is the source")
    }

    func testFragmentFindsItsHeading() {
        let headings = anchorHeadings(of: """
        # Guide
        ## Install Guide
        ## Intro
        ## Intro
        """)
        let id = { HeadingAnchors.headingId(forFragment: $0, in: headings) }
        XCTAssertEqual(id("install-guide"), headings[1].id)
        // Hand-written: the fragment's own slug
        XCTAssertEqual(id("Install Guide"), headings[1].id)
        XCTAssertEqual(id("Install-Guide"), headings[1].id)
        // The second "Intro" is `intro-1`
        XCTAssertEqual(id("intro"), headings[2].id)
        XCTAssertEqual(id("intro-1"), headings[3].id)
        XCTAssertNil(id("missing"))
        XCTAssertNil(id(""))
    }

    func testEmptyFragmentAndTopAreTheTopOfTheDocument() {
        // `## 🚀` slugs to "", the id `#` would otherwise match (review 2026-10-29)
        let emoji = anchorHeadings(of: "# Guide\n## 🚀\n## Usage")
        XCTAssertEqual(HeadingAnchors.target(forFragment: "", in: emoji), .top)
        XCTAssertEqual(HeadingAnchors.target(forFragment: "top", in: emoji), .top)
        XCTAssertEqual(HeadingAnchors.target(forFragment: "usage", in: emoji), .heading(emoji[2].id))
        XCTAssertEqual(HeadingAnchors.target(forFragment: "nope", in: emoji), .none)
        // A heading that claims `top` wins, as an element with that id does in a browser
        let claimed = anchorHeadings(of: "# Intro\n## Top")
        XCTAssertEqual(HeadingAnchors.target(forFragment: "top", in: claimed), .heading(claimed[1].id))
    }

    func testInDocumentFragmentOfALink() {
        let fragment = { HeadingAnchors.inDocumentFragment(of: URL(string: $0)!) }
        XCTAssertEqual(fragment("#install"), "install")
        XCTAssertEqual(fragment("#"), "")
        XCTAssertEqual(fragment("#za%C5%BC%C3%B3%C5%82%C4%87"), "zażółć")
        // The renderer's fallback for a destination URL(string:) rejects
        XCTAssertEqual(fragment("%23some%20header"), "some header")
        XCTAssertNil(fragment("other.md#install"))
        XCTAssertNil(fragment("https://example.com/#install"))
        XCTAssertNil(fragment("file:///tmp/a.md#install"))
        XCTAssertNil(fragment("docs/install"))
    }

    /// Review R3: `URL(string:)` comes first, so every destination macOS
    /// accepts keeps its URL exactly (IDN hosts included on 14+); our encoder
    /// only runs when the parse fails — on macOS 13 that includes `[` `]` in a
    /// path and a second `#`, which must still become links.
    func testLinkURLFallsBackOnlyWhenTheParseFails() throws {
        guard #available(macOS 14, *) else { throw XCTSkip("needs the strict-parse API to emulate macOS 13") }
        let strict: (String) -> URL? = { URL(string: $0, encodingInvalidCharacters: false) }
        let cases: [(String, String)] = [
            ("docs/a[1].md", "docs/a%5B1%5D.md"),
            ("https://x/?a[]=1", "https://x/?a%5B%5D=1"),
            ("a#b#c", "a#b%23c"),
            ("README.md#Install Guide", "README.md#Install%20Guide"),
            ("https://example.com/docs_(v2)#top", "https://example.com/docs_(v2)#top"),
        ]
        for (destination, expected) in cases {
            let url = try XCTUnwrap(MarkdownRenderer.linkURL(for: destination, parse: strict), destination)
            XCTAssertEqual(url.absoluteString, expected, destination)
        }
        XCTAssertEqual(try XCTUnwrap(MarkdownRenderer.linkURL(for: "a#b#c", parse: strict))
                        .fragment(percentEncoded: false), "b#c")

        // The default parse (this OS): whatever URL(string:) gives, unchanged.
        for destination in ["https://bücher.de/x", "docs/a[1].md", "https://x/?a[]=1", "README.md#Install Guide",
                            "a%20b.md#x", "mailto:a@b.c"] {
            XCTAssertEqual(MarkdownRenderer.linkURL(for: destination), URL(string: destination), destination)
        }
    }

    /// `other.md#section`: the fragment is parked for the other document's
    /// window (which takes it once laid out, or at once when already open).
    func testCrossDocumentAnchorIsHandedToTheOtherDocument() throws {
        let anchors = CrossDocumentAnchors()
        let link = try XCTUnwrap(MarkdownRenderer.linkURL(for: "other.md#Install Guide"))
        let fragment = try XCTUnwrap(CrossDocumentAnchors.fragment(of: link))
        XCTAssertEqual(fragment, "Install Guide")
        XCTAssertNil(CrossDocumentAnchors.fragment(of: try XCTUnwrap(MarkdownRenderer.linkURL(for: "other.md"))))
        XCTAssertEqual(CrossDocumentAnchors.fragment(of: try XCTUnwrap(MarkdownRenderer.linkURL(for: "other.md#"))), "",
                       "an empty fragment is the top, as in-document")

        let target = URL(fileURLWithPath: "/docs/guide/other.md")
        let posted = expectation(forNotification: CrossDocumentAnchors.requested, object: nil) { note in
            note.object as? String == "/docs/guide/other.md"
        }
        let now = Date()
        anchors.request(fragment, for: URL(fileURLWithPath: "/docs/guide/./sub/../other.md"), now: now)
        wait(for: [posted], timeout: 1)

        XCTAssertNil(anchors.take(for: URL(fileURLWithPath: "/docs/guide/another.md"), now: now))
        XCTAssertNil(anchors.take(for: nil, now: now))
        XCTAssertEqual(anchors.take(for: target, now: now.addingTimeInterval(2)), "Install Guide")
        XCTAssertNil(anchors.take(for: target, now: now), "taken once")

        anchors.request("intro", for: target, now: now)
        XCTAssertNil(anchors.take(for: target, now: now.addingTimeInterval(CrossDocumentAnchors.lifetime + 1)),
                     "a stale request never moves a window opened much later")
        XCTAssertNil(anchors.take(for: target, now: now), "and it is gone")
    }

    /// Review R4: the link may name the file through a symlinked folder while
    /// the window shows the real path (or the other way round).
    func testCrossDocumentAnchorKeyResolvesSymlinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("quickmd-anchors-\(UUID().uuidString)")
        let real = root.appendingPathComponent("real")
        try fm.createDirectory(at: real, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let file = real.appendingPathComponent("other.md")
        try "# Intro".write(to: file, atomically: false, encoding: .utf8)
        let alias = root.appendingPathComponent("alias")
        try fm.createSymbolicLink(at: alias, withDestinationURL: real)

        let anchors = CrossDocumentAnchors()
        anchors.request("intro", for: alias.appendingPathComponent("other.md"))
        XCTAssertEqual(anchors.take(for: file), "intro", "parked via the symlink, taken by the real path")
        anchors.request("intro", for: file)
        XCTAssertEqual(anchors.take(for: alias.appendingPathComponent("./other.md")), "intro")
    }

    /// A link destination becomes the same URL on every macOS: macOS 13's
    /// `URL(string:)` rejects spaces / non-ASCII (14+ encodes them), and the
    /// old 13 fallback encoded the `#` too, so `README.md#Install Guide` was a
    /// file named "README.md#Install Guide". Every result must also parse
    /// WITHOUT the OS encoding anything (strict parse on 14+), i.e. the
    /// string handed to `URL(string:)` is already valid as macOS 13 sees it.
    func testLinkURLKeepsTheFragmentDelimiterOnEveryMacOS() throws {
        func link(_ destination: String) throws -> URL {
            let url = try XCTUnwrap(MarkdownRenderer.linkURL(for: destination), destination)
            if #available(macOS 14, *) {
                XCTAssertNotNil(URL(string: url.absoluteString, encodingInvalidCharacters: false),
                                "\(destination) must not rely on the OS encoding it")
            }
            return url
        }

        let sameFile = try link("README.md#Install Guide")
        XCTAssertEqual(sameFile.relativeString, "README.md#Install%20Guide")
        XCTAssertEqual(sameFile.path, "README.md")
        XCTAssertEqual(sameFile.fragment(percentEncoded: false), "Install Guide")

        let other = try link("Zażółć notes.md#Sekcja Ł#2")
        XCTAssertEqual(other.path, "Zażółć notes.md")
        XCTAssertEqual(other.fragment(percentEncoded: false), "Sekcja Ł#2", "a later # belongs to the fragment")

        XCTAssertEqual(HeadingAnchors.inDocumentFragment(of: try link("#Install Guide")), "Install Guide")

        let web = try link("https://example.com/a b?q=x y#frag z")
        XCTAssertEqual(web.host, "example.com")
        XCTAssertEqual(web.fragment(percentEncoded: false), "frag z")

        XCTAssertEqual(try link("100% done.md").relativeString, "100%25%20done.md", "a bare % is not an escape")
        XCTAssertEqual(try link("a%20b.md#x").relativeString, "a%20b.md#x", "valid URLs are untouched")
        XCTAssertEqual(try link("https://example.com/docs_(v2)#top").absoluteString,
                       "https://example.com/docs_(v2)#top")
    }
}

/// HTML anchors as link targets (v1.18, #68 T10): `<a id>`, `<a name>`, the
/// `id` of a tag pair and of an HTML heading. Every expectation is by ROLE
/// (the block a link lands on is named by what it shows); GitHub's answers
/// for the fragment rule come from `gh api markdown` (2026-12-16, a generic
/// sample): README mode keeps an id's case and writes it `user-content-x`,
/// anchors never renumber headings (`<a id="intro">` before `# Intro`
/// leaves the heading `intro`), duplicate ids stay duplicates (the browser
/// takes the first in the document).
final class HTMLAnchorTests: XCTestCase {
    private let theme = MarkdownTheme.cached(for: .light)
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: theme) }

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    private func target(_ fragment: String, in blocks: [MarkdownBlock]) -> HeadingAnchors.Target {
        let targets = HeadingAnchors.targets(of: blocks, renderer: renderer)
        return HeadingAnchors.target(forFragment: fragment, in: targets.headings, anchors: targets.anchors)
    }

    /// What a block shows, by role: a text row's characters, a heading's
    /// title source, a quote's or an alert's body, a table's cells.
    private func shown(_ block: MarkdownBlock) -> String {
        switch block.content {
        case .text(let text): return String(text.characters)
        case .heading(_, let title, _): return title
        case .blockquote(let content, _): return content
        case .alert(_, let content): return content
        case .table(let headers, let rows, _, _): return (headers + rows.joined()).joined(separator: "|")
        default: return String(describing: block.content)
        }
    }

    /// Where a link to `#fragment` lands in `blocks`: the block (by what it
    /// shows) and the place in it; nil when the fragment names no anchor.
    private func landing(_ fragment: String, in blocks: [MarkdownBlock]) -> (shows: String, place: HTMLAnchors.Place)? {
        guard case .anchor(let anchor) = target(fragment, in: blocks) else { return nil }
        XCTAssertEqual(blocks[anchor.row].id, anchor.blockId)
        return (shown(blocks[anchor.row]), anchor.place)
    }

    /// The drawn text from where the anchor `name` stands in a text row, as
    /// the row's view finds it (`InlineAnchorAttribute.location`).
    private func textFrom(anchor name: String, in block: MarkdownBlock) throws -> String {
        guard case .text(let text) = block.content else { return "" }
        let converted = try NSAttributedString(text, including: \.documentText)
        let location = try XCTUnwrap(InlineAnchorAttribute.location(of: name, in: converted), name)
        return (converted.string as NSString).substring(from: location)
    }

    private static let everywhere = """
    <a id="readme-top"></a>

    # Project

    Intro paragraph.

    <a name="usage"></a>

    Usage text.

    ## <a name="old-style"></a>Old Style

    A paragraph with <a id="mid"></a>an anchor inside.

    - first item
    - item <a id="in-item"></a>two

    > quoted <a id="in-quote"></a>text

    > [!NOTE]
    > alert <a id="in-alert"></a>body

    | a | b |
    |---|---|
    | <a id="in-cell"></a>cell | x |

    <details>
    <summary>More</summary>

    Hidden <a id="in-details"></a>body.

    </details>

    <h2 id="own-id">HTML Heading</h2>

    Text with <span id="span-id">a span</span>.
    """

    /// Point 1: a link to an anchor lands where it stands — alone on a line
    /// (it makes no row: on the block after it, the document's top when it
    /// is the first thing), in a paragraph, a page heading, an item, a
    /// quote, an alert, a table cell, a `<details>` body; also an HTML
    /// heading's `id` and a span's.
    func testALinkLandsOnAnAnchorWhereverItStands() throws {
        let blocks = parse(Self.everywhere)
        let top = try XCTUnwrap(landing("readme-top", in: blocks))
        XCTAssertEqual(top.shows, "Project")
        XCTAssertEqual(top.place, .top)
        guard case .anchor(let first) = target("readme-top", in: blocks) else { return XCTFail("no anchor") }
        XCTAssertEqual(first.row, 0, "the first thing: the document's top")

        XCTAssertEqual(landing("usage", in: blocks)?.shows, "Usage text.")
        XCTAssertEqual(landing("usage", in: blocks)?.place, .top)
        XCTAssertEqual(landing("old-style", in: blocks)?.shows, "<a name=\"old-style\"></a>Old Style")
        XCTAssertEqual(landing("old-style", in: blocks)?.place, .top)
        XCTAssertEqual(landing("own-id", in: blocks)?.shows, "HTML Heading")
        XCTAssertEqual(landing("own-id", in: blocks)?.place, .top)

        for (name, row, from) in [("mid", "A paragraph with an anchor inside.", "an anchor inside."),
                                  ("in-details", "Hidden body.", "body."),
                                  ("span-id", "Text with a span.", "a span.")] {
            let landed = try XCTUnwrap(landing(name, in: blocks), name)
            XCTAssertEqual(landed.shows, row, name)
            XCTAssertEqual(landed.place, .inText, name)
            guard case .anchor(let anchor) = target(name, in: blocks) else { return XCTFail(name) }
            XCTAssertEqual(try textFrom(anchor: name, in: blocks[anchor.row]), from, name)
        }
        guard case .anchor(let inDetails) = target("in-details", in: blocks) else { return XCTFail("details") }
        XCTAssertNotNil(blocks[inDetails.row].container, "inside the <details>: the jump opens it")

        guard case .anchor(let item) = target("in-item", in: blocks) else { return XCTFail("item") }
        XCTAssertEqual(item.place, .inText)
        XCTAssertTrue(shown(blocks[item.row]).contains("item two"))
        XCTAssertTrue(try textFrom(anchor: "in-item", in: blocks[item.row]).hasPrefix("two"))

        for (name, holds) in [("in-quote", "quoted"), ("in-alert", "alert"), ("in-cell", "cell")] {
            let landed = try XCTUnwrap(landing(name, in: blocks), name)
            XCTAssertTrue(landed.shows.contains(holds), "\(name): \(landed.shows)")
            XCTAssertEqual(landed.place, .inText, name)
        }
        // A quote's and an alert's drawn body carry the mark: their views land on its line.
        for name in ["in-quote", "in-alert"] {
            guard case .anchor(let anchor) = target(name, in: blocks) else { return XCTFail(name) }
            switch blocks[anchor.row].content {
            case .blockquote(let content, _), .alert(_, let content):
                XCTAssertEqual(InlineAnchorAttribute.names(in: renderer.renderQuotedBody(content)), [name])
            default: XCTFail(name)
            }
        }
        XCTAssertNil(landing("nowhere", in: blocks))
        XCTAssertEqual(target("nowhere", in: blocks), .none)

        // GitHub's answers on a parsed document: an anchor never renumbers
        // the headings; the first in the document wins.
        let intro = parse("<a id=\"intro\"></a>\n\n# Intro\n\n## Intro\n\n<a id=\"Readme-Top\"></a>\n\nEnd.")
        XCTAssertEqual(landing("intro", in: intro)?.shows, "Intro")
        XCTAssertEqual(target("intro-1", in: intro), .heading(intro[1].id))
        XCTAssertEqual(landing("user-content-readme-top", in: intro)?.shows, "End.")
    }

    /// Point 2: ONE rule for names, headings and anchors alike — the first
    /// target in the document whose id is the fragment, then in any case,
    /// then without GitHub's `user-content-`, then the fragment's slug
    /// (heading ids only: an anchor's name is never slugged). Asked of the
    /// rule alone (targets built by hand, `headingsBefore` = the headings
    /// above each anchor), so it pins the rule and nothing else.
    func testTheFragmentRuleIsOneForHeadingsAndAnchors() throws {
        let headings: [(id: String, text: String)] = [("h-intro", "Intro"), ("h-intro-again", "Intro"), ("h-setup", "Setup")]
        func anchor(_ name: String, _ block: String, before: Int) -> HTMLAnchors.Anchor {
            HTMLAnchors.Anchor(name: name, blockId: block, row: 0, place: .top, headingsBefore: before)
        }
        let anchors = [anchor("intro", "a-intro", before: 0), anchor("Mixed-Case", "a-mixed", before: 2),
                       anchor("spaced name", "a-spaced", before: 2), anchor("dup", "a-dup-first", before: 2),
                       anchor("dup", "a-dup-second", before: 2), anchor("setup", "a-setup", before: 3),
                       anchor("top", "a-top", before: 3)]
        func block(_ fragment: String) -> String? {
            switch HeadingAnchors.target(forFragment: fragment, in: headings, anchors: anchors) {
            case .heading(let id): return id
            case .anchor(let anchor): return anchor.blockId
            case .top: return "TOP"
            case .none: return nil
            }
        }
        // An anchor before the heading it shares an id with wins; the
        // headings keep their own numbering (`intro-1` is the second).
        XCTAssertEqual(block("intro"), "a-intro")
        XCTAssertEqual(block("intro-1"), "h-intro-again")
        XCTAssertEqual(block("user-content-intro-1"), "h-intro-again")
        // A heading before an anchor of the same id wins.
        XCTAssertEqual(block("setup"), "h-setup")
        // Case, GitHub's prefix, a space, the first duplicate.
        for fragment in ["Mixed-Case", "mixed-case", "MIXED-CASE", "user-content-Mixed-Case", "User-Content-mixed-case"] {
            XCTAssertEqual(block(fragment), "a-mixed", fragment)
        }
        XCTAssertEqual(block("spaced name"), "a-spaced")
        XCTAssertEqual(block("Spaced Name"), "a-spaced", "any case")
        XCTAssertNil(block("spaced-name"), "an anchor's name is never slugged")
        XCTAssertEqual(block("Install Guide"), nil)
        XCTAssertEqual(block("Setup"), "h-setup")
        XCTAssertEqual(block("dup"), "a-dup-first")
        XCTAssertNil(block("user-content-"))
        // `#top` is the top unless a target claims it — an anchor too; `#` always.
        XCTAssertEqual(block("top"), "a-top")
        XCTAssertEqual(HeadingAnchors.target(forFragment: "top", in: headings), .top)
        XCTAssertEqual(block(""), "TOP")
        XCTAssertEqual(HeadingAnchors.inDocumentFragment(of: try XCTUnwrap(URL(string: "#spaced%20name"))),
                       "spaced name")
    }

    /// Point 4: an anchor draws nothing and changes nothing drawn — same
    /// characters, same runs (the mark covers a whole run: no boundary of
    /// its own), the same attributes once the mark is set aside; the mark
    /// points at the character the anchor stands before.
    func testAnAnchorChangesNothingDrawnButItsMark() throws {
        let cases: [(anchored: String, plain: String, name: String, from: String)] = [
            ("A paragraph with <a id=\"mid\"></a>an anchor inside.", "A paragraph with an anchor inside.", "mid",
             "an anchor inside."),
            ("**Bold** start <a id=\"x\"></a>*em* end", "**Bold** start *em* end", "x", "em end"),
            ("Run <a name=\"n\">anchored text</a> after", "Run anchored text after", "n", "anchored text after"),
            ("<a id=\"a\"></a><a id=\"b\"></a>Two at once", "Two at once", "b", "Two at once"),
            ("ends here<a id=\"end\"></a>", "ends here", "end", "e"),
            ("word<a id=\"w\"></a>joined", "wordjoined", "w", "joined"),
            ("café &amp; <a id=\"e\"></a>tea", "café &amp; tea", "e", "tea"),
        ]
        for item in cases {
            let anchored = renderer.renderInline(item.anchored)
            let plain = renderer.renderInline(item.plain)
            XCTAssertEqual(String(anchored.characters), String(plain.characters), item.anchored)
            XCTAssertEqual(anchored.runs.count, plain.runs.count, "no run of its own: \(item.anchored)")
            var setAside = anchored
            setAside[InlineAnchorAttribute.self] = nil
            XCTAssertEqual(setAside, plain, item.anchored)
            XCTAssertNil(plain.runs.first { $0[InlineAnchorAttribute.self] != nil }, "no anchor, no mark")
            let converted = try NSAttributedString(anchored, including: \.documentText)
            let location = try XCTUnwrap(InlineAnchorAttribute.location(of: item.name, in: converted), item.anchored)
            XCTAssertEqual((converted.string as NSString).substring(from: location), item.from, item.anchored)
        }
        // Where the row's view lands before it is on display: the share of
        // the text before the anchor.
        let share = try XCTUnwrap(HTMLAnchors.share(of: "mid", in: renderer.renderInline(cases[0].anchored)))
        XCTAssertEqual(share, CGFloat(17) / CGFloat(34), accuracy: 0.001)
        // Every name of a text, in order; tag names and values in any case.
        XCTAssertEqual(renderer.inlineAnchorNames("<A ID=one></A> x <a name='two' id=\"three\">t</a> <b id=four>b</b>"),
                       ["one", "three", "two", "four"])
        XCTAssertEqual(renderer.inlineAnchorNames("<a id=\"caf&eacute;\"></a>"), ["café"])
        // Half a pair is text and no anchor (the lane's rule); a code span is code.
        XCTAssertEqual(renderer.inlineAnchorNames("<a id=\"x\"> no closer"), [])
        XCTAssertEqual(renderer.inlineAnchorNames("`<a id=\"x\"></a>`"), [])
        XCTAssertEqual(renderer.inlineAnchorNames("<a href=\"#y\">link</a>"), [])
    }

    /// Point 1 and 4: an anchor alone on a line makes no row — the blocks
    /// are those of the document without it — and is the next block's
    /// (the last block's when nothing follows).
    func testAnAnchorAloneMakesNoRowAndBelongsToTheNextBlock() throws {
        for (anchored, plain, owner, name) in [
            ("<a id=\"x\"></a>\n\nPara one.\n\nPara two.", "Para one.\n\nPara two.", 0, "x"),
            ("Para one.\n\n<a name=\"y\"></a>\n## Title\n\nPara two.", "Para one.\n\n## Title\n\nPara two.", 1, "y"),
            ("Para one.\n\n<a id=\"end\"></a>", "Para one.", 0, "end"),
            // A row that draws nothing (an empty pair, not a wrapper line): left out, its anchor the next block's.
            ("<span id=\"sp\"></span>\n\nPara one.\n\nPara two.", "Para one.\n\nPara two.", 0, "sp"),
            ("Para one.\n\n<b id=\"bb\"></b>\n\nPara two.", "Para one.\n\nPara two.", 1, "bb"),
            // Inside a paragraph (CommonMark: the line goes on it): that paragraph's.
            ("Para one\n<a id=\"in\"></a>\ngoes on.\n\nPara two.", "Para one\ngoes on.\n\nPara two.", 0, "in"),
            ("Para one.\n\n<a id=\"p2\"></a>\n\nPara two.\n\nPara three.", "Para one.\n\nPara two.\n\nPara three.", 1, "p2"),
            ("<a id=\"readme-top\"></a>\n<!--\n*** a comment\n-->\n\n[![b](x.svg)](https://e.com)\n\nText.",
             "<!--\n*** a comment\n-->\n\n[![b](x.svg)](https://e.com)\n\nText.", 0, "readme-top"),
        ] {
            let withAnchor = parse(anchored)
            let without = parse(plain)
            XCTAssertEqual(withAnchor.map(shown), without.map(shown), anchored)
            XCTAssertEqual(withAnchor.map(\.sourceLine).count, without.count, anchored)
            XCTAssertEqual(withAnchor[owner].anchorsAbove, [name], anchored)
            XCTAssertEqual(withAnchor.enumerated().filter { !$0.element.anchorsAbove.isEmpty }.map(\.offset), [owner])
            XCTAssertTrue(without.allSatisfy { $0.anchorsAbove.isEmpty })
        }
        // An HTML heading's id is its first block's: a leading picture's.
        let pictured = parse("<h1 id=\"logo-top\" align=\"center\">\n  <img src=\"logo.png\" width=\"80\"><br>\n  Name\n</h1>")
        XCTAssertEqual(pictured.first?.anchorsAbove, ["logo-top"])
        if case .image = pictured.first?.content {} else { XCTFail("the picture comes first: \(pictured.map(shown))") }
    }

    /// Point 3: a jump to an anchor in text is aimed at its line as a
    /// heading's (no landing mark), and Go ▸ Back / Forward carry the aim
    /// as a footnote link's — nothing new is stored (constraint 33).
    func testAnAnchorJumpLandsOnItsLineAndGoesBackAndForward() throws {
        let tall = NSRect(x: 0, y: 1000, width: 600, height: 3016)
        let line = NSRect(x: 0, y: 3200, width: 600, height: 16)
        let aim = FootnoteAim.anchor("x")
        XCTAssertFalse(aim.marksLanding)
        XCTAssertEqual(aim.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: line).target, 3200)
        let blind = aim.contentTop(rowRect: tall, spacingAbove: 16, visibleHeight: 800, line: nil, noteShare: 0.5)
        XCTAssertEqual(blind.target, 1016 + 1500)
        XCTAssertTrue(blind.needsAim)
        XCTAssertNil(FootnoteLandingMark.range(for: aim, in: NSAttributedString(string: "x")))

        let blocks = parse("# Project\n\nIntro.\n\nA paragraph with an anchor inside.")
        let reading = NavigationPlace(block: blocks[0], row: 0, offset: 4)
        let to = NavigationPlace(block: blocks[2], row: 2)
        var history = NavigationHistory()
        XCTAssertTrue(history.record(from: reading, to: to, aim: .anchor("mid")))
        let back = try XCTUnwrap(history.go(.back, in: blocks))
        XCTAssertEqual(back, .init(row: 0, offset: 4))
        let forward = try XCTUnwrap(history.go(.forward, in: blocks))
        XCTAssertEqual(forward.row, 2)
        XCTAssertEqual(forward.aim, .anchor("mid"))
    }

    /// Point 3: Export as PDF jumps to the block that holds the anchor (or
    /// that it stands right before), as a heading link does.
    func testAPDFLinkToAnAnchorJumpsToItsBlock() throws {
        // Anchors as the parser leaves them (by hand: this pins the PDF's
        // side only): one right before a block, one in a text row's run.
        var blocks = parse("# Project\n\nUsage text.\n\nA paragraph with an anchor inside.")
        blocks[1] = blocks[1].withAnchorsAbove(["usage"])
        guard case .text(var text) = blocks[2].content else { return XCTFail("fixture: a text row") }
        text[InlineAnchorAttribute.self] = InlineAnchorAttribute.value([(offset: 17, names: ["mid"])])
        blocks[2] = blocks[2].replacingContent(.text(text), substitutesFormula: false)
        let anchors = PrintedLinks.Anchors(blocks: blocks, renderer: renderer)
        for (fragment, shows) in [("usage", "Usage text."), ("mid", "A paragraph with an anchor inside."),
                                  ("project", "Project")] {
            let url = try XCTUnwrap(URL(string: "#\(fragment)"))
            guard case .block(let id) = PrintedLinks.target(of: url, anchors: anchors) else {
                XCTFail(fragment)
                continue
            }
            XCTAssertEqual(blocks.first { $0.id == id }.map(shown), shows, fragment)
        }
        XCTAssertNil(PrintedLinks.target(of: try XCTUnwrap(URL(string: "#nowhere")), anchors: anchors))
    }

    /// Point 5: the byte test lets the inline pass be asked only where an
    /// `id` or `name` attribute may stand, and never misses one.
    func testTheByteTestLetsEveryAnchorThrough() {
        for text in ["<a id=\"x\"></a>", "<a  NAME = 'x'>t</a>", "<span\tid=x>y</span>", "<A ID=x></A>",
                     "<a href=\"u\" id=\"x\">l</a>", "x <a\nid=\"x\"></a>", "<a\r\nname=x></a>"] {
            XCTAssertTrue(HTMLAnchors.mayHoldAnchor(text), text)
        }
        for text in ["plain text", "grid=5 <b>x</b>", "<a href=\"u\">l</a>", "valid=1 <i>", "id=\"x\" without a tag",
                     "<a hid=x>"] {
            XCTAssertFalse(HTMLAnchors.mayHoldAnchor(text), text)
        }
    }

    /// The byte test answers as a letter-by-letter reading of the text
    /// does (the model below: after a `<`, the letters before each `=`,
    /// white space as one space, end with ` id` or ` name`), for 20 000
    /// texts made of the bytes that matter, given as Swift and as bridged
    /// strings; and on a line of megabytes it finds the anchor after a long
    /// `data:` URL and says no without a `<`.
    func testTheByteTestAnswersAsALetterByLetterReading() {
        func model(_ text: String) -> Bool {
            var tail: [UInt8] = []
            var sawTag = false
            for byte in text.utf8 {
                switch byte {
                case UInt8(ascii: "<"):
                    sawTag = true
                    tail = []
                case UInt8(ascii: "="):
                    var letters = tail[...]
                    if letters.last == UInt8(ascii: " ") { letters = letters.dropLast() }
                    if sawTag, letters.reversed().starts(with: " id".utf8.reversed())
                        || letters.reversed().starts(with: " name".utf8.reversed()) { return true }
                    tail = []
                case UInt8(ascii: " "), UInt8(ascii: "\t"), UInt8(ascii: "\n"), UInt8(ascii: "\r"):
                    if !tail.isEmpty, tail.last != UInt8(ascii: " ") { tail.append(UInt8(ascii: " ")) }
                default:
                    tail.append(byte | 0x20)
                }
            }
            return false
        }
        let pieces = ["<", "<a", "=", " ", "\t", "\n", "\r\n", " id", " ID", "id", " name", " NaMe", "name", "d",
                      "i", "x", "\"", "é", "\u{0}", "hid", " i d", "<span"]
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func next(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        var holding = 0
        for _ in 0..<20_000 {
            var text = ""
            for _ in 0..<(next(8) + 1) { text += pieces[next(pieces.count)] }
            let expected = model(text)
            if expected { holding += 1 }
            XCTAssertEqual(HTMLAnchors.mayHoldAnchor(text), expected, text.debugDescription)
            XCTAssertEqual(HTMLAnchors.mayHoldAnchor(NSString(string: text) as String), expected, text.debugDescription)
        }
        XCTAssertGreaterThan(holding, 100, "the texts reach both answers")
        XCTAssertLessThan(holding, 19_000, "the texts reach both answers")
        let url = String(repeating: "QUJD", count: 250_000)
        XCTAssertTrue(HTMLAnchors.mayHoldAnchor("<img src=\"data:image/png;base64,\(url)=\"> <a id=\"x\"></a>"))
        XCTAssertFalse(HTMLAnchors.mayHoldAnchor("<img src=\"data:image/png;base64,\(url)==\">"))
        XCTAssertFalse(HTMLAnchors.mayHoldAnchor("![logo](data:image/png;base64,\(url) id=x)"))
    }

    /// Point 5: a text with thousands of anchors draws in linear time, and
    /// the targets of a document with thousands of anchors are found in
    /// linear time (`CostScaling`, never the clock).
    func testThousandsOfAnchorsAreLinear() {
        let renderer = self.renderer
        let line = CostScaling.compare(small: 300, limit: 24) { count in
            let text = (0..<count).map { "w\($0) <a id=\"a\($0)\"></a>word" }.joined(separator: " ")
            return { _ = renderer.renderInline(text) }
        }
        XCTAssertLessThan(line.ratio, 24, "\(line)")
        let theme = self.theme
        let document = CostScaling.compare(small: 100, limit: 24) { count in
            let markdown = (0..<count).map { "<a id=\"a\($0)\"></a>\n\nPara \($0) <a id=\"b\($0)\"></a>x." }
                .joined(separator: "\n\n")
            let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
            return { _ = HeadingAnchors.targets(of: blocks, renderer: renderer) }
        }
        XCTAssertLessThan(document.ratio, 24, "\(document)")
    }

    /// The first heading block of `blocks` (by role).
    private func firstHeading(in blocks: [MarkdownBlock]) -> MarkdownBlock? {
        blocks.first { if case .heading = $0.content { return true } else { return false } }
    }

    /// A quote's anchors are read line by line as its body is drawn: a
    /// heading of the quote that stands BEFORE an anchor of its name keeps
    /// the link (as on GitHub and in 1.17), an anchor before a quoted
    /// heading takes it (GitHub's tree order). An anchor alone on a quote
    /// line, in a quoted item and in a quoted table cell is found.
    func testAQuotedHeadingBeforeAnAnchorOfItsNameKeepsTheLink() {
        let quote = parse("> ## Notes\n> text <a id=\"notes\"></a>")
        XCTAssertEqual(target("notes", in: quote), .heading(QuotedHeadings.id(block: quote[0].id, index: 0)))
        let alert = parse("> [!NOTE]\n> ## Head\n> <a id=\"head\"></a>")
        XCTAssertEqual(target("head", in: alert), .heading(QuotedHeadings.id(block: alert[0].id, index: 0)))
        let before = parse("> <a id=\"before\"></a>\n> ## Before")
        XCTAssertEqual(landing("before", in: before)?.place, .inText, "the anchor stands first")
        for (markdown, name, holds) in [("> <a id=\"qa2\"></a>\n>\n> para", "qa2", "para"),
                                        ("> - one\n> - item <a id=\"qi2\"></a>two", "qi2", "item"),
                                        ("> | a | b |\n> |---|---|\n> | <a id=\"qc\"></a>cell | x |", "qc", "cell")] {
            let landed = landing(name, in: parse(markdown))
            XCTAssertEqual(landed?.place, .inText, markdown)
            XCTAssertTrue(landed?.shows.contains(holds) ?? false, markdown)
        }
    }

    /// Code shown in a quote is code: an anchor written in a quoted fence
    /// or a quoted indented block is no target, and never takes the link of
    /// a heading below it. The same anchor as quoted text is one.
    func testAnAnchorShownAsCodeInAQuoteIsNoTarget() {
        XCTAssertEqual(target("tq", in: parse("> ~~~\n> <a id=\"tq\"></a>\n> ~~~\n\nx")), .none)
        XCTAssertEqual(target("qi", in: parse(">     <a id=\"qi\"></a>\n\nx")), .none)
        let install = parse("> ~~~\n> <a id=\"install\"></a>\n> ~~~\n\n## Install")
        XCTAssertEqual(target("install", in: install), firstHeading(in: install).map { .heading($0.id) })
        XCTAssertEqual(landing("tq", in: parse("> <a id=\"tq\"></a> text\n\nx"))?.place, .inText, "quoted text")
    }

    /// A tag may run over two lines (CommonMark raw HTML): `<a⏎id="x">` in a
    /// quote is a target as it is in a paragraph.
    func testAnAnchorTagSplitOverTwoLinesIsATarget() {
        let quote = landing("mq", in: parse("> x <a\n> id=\"mq\"></a> y"))
        XCTAssertEqual(quote?.place, .inText)
        XCTAssertEqual(quote?.shows, "x <a\nid=\"mq\"></a> y")
        XCTAssertEqual(landing("ml", in: parse("x <a\nid=\"ml\"></a> y"))?.place, .inText)
    }

    /// Anchors on a paragraph made only of pictures land on the picture: a
    /// named link around it, an `<a id href>` around it, an anchor before it
    /// on its line, the centred README logo on lines of their own.
    func testAnAnchorOnAPictureParagraphLandsOnThePicture() {
        for (markdown, name) in [
            ("<a name=\"logo\"><img src=\"a.png\"></a>\n\nx", "logo"),
            ("<a id=\"l3\" href=\"https://x.y\"><img src=\"a.png\"></a>\n\nx", "l3"),
            ("<a name=\"l4\"></a><img src=\"a.png\">\n\nx", "l4"),
            ("<p align=\"center\">\n  <a name=\"l5\"><img src=\"a.png\"></a>\n</p>\n\nx", "l5"),
            ("<p align=\"center\">\n  <a href=\"https://x.y\" id=\"l6\">\n    <img src=\"a.png\">\n  </a>\n</p>\n\nx", "l6"),
        ] {
            let blocks = parse(markdown)
            guard case .anchor(let anchor) = target(name, in: blocks) else {
                XCTFail("\(markdown): \(blocks.map(shown))")
                continue
            }
            XCTAssertEqual(anchor.place, .top, markdown)
            switch blocks[anchor.row].content {
            case .image, .imageRow: break
            default: XCTFail("\(markdown): \(shown(blocks[anchor.row]))")
            }
        }
    }

    private static let layoutIds = """
    Intro.

    <div id="box">

    Inside the box.

    </div>

    <div align="center" id="ctr">

    Centred text.

    </div>

    <p id="pp" align="center">

    Para text.

    </p>

    <details id="det">
    <summary>Summary one</summary>

    Body one.

    </details>

    <details id="det2"><summary>Summary two</summary>

    Body two.

    </details>

    <img id="pic" src="a.png" width="80">

    <p align="center" id="logo"><img src="b.png"></p>

    <p align="center" id="logo2">
      <img src="c.png">
    </p>

    End.
    """

    /// The picture a block shows (`.image`), nil for any other block.
    private func pictureURL(_ block: MarkdownBlock) -> String? {
        if case .image(let url, _, _, _) = block.content { return url }
        return nil
    }

    /// An `id` on a layout or container tag is a link target on the first
    /// block inside it (GitHub keeps each, `user-content-…`): `<div id>`,
    /// `<div align id>`, `<p id align>` on lines of their own, a
    /// `<details id>`'s summary row (on the tag's line or the next), an
    /// `<img id>`'s picture, a centred logo's `<p align id>`. Nothing drawn
    /// changes: the blocks are those of the document without the ids.
    func testAnIdOnALayoutOrContainerTagLandsOnTheFirstBlockInside() throws {
        let blocks = parse(Self.layoutIds)
        for (name, shows) in [("box", "Inside the box."), ("ctr", "Centred text."), ("pp", "Para text.")] {
            let landed = landing(name, in: blocks)
            XCTAssertEqual(landed?.shows, shows, name)
            XCTAssertEqual(landed?.place, .top, name)
        }
        for (name, caption) in [("det", "Summary one"), ("det2", "Summary two")] {
            guard case .anchor(let anchor) = target(name, in: blocks) else {
                XCTFail(name)
                continue
            }
            XCTAssertNotNil(blocks[anchor.row].opensContainer, "\(name): the summary row")
            XCTAssertTrue(shown(blocks[anchor.row]).contains(caption), "\(name): \(shown(blocks[anchor.row]))")
            XCTAssertEqual(anchor.place, .top, name)
        }
        for (name, url) in [("pic", "a.png"), ("logo", "b.png"), ("logo2", "c.png")] {
            guard case .anchor(let anchor) = target(name, in: blocks) else {
                XCTFail(name)
                continue
            }
            XCTAssertEqual(pictureURL(blocks[anchor.row]), url, name)
            XCTAssertEqual(anchor.place, .top, name)
        }
        let plain = Self.layoutIds.replacingOccurrences(of: #" id="[a-z0-9]+""#, with: "", options: .regularExpression)
        XCTAssertFalse(plain.contains("id="))
        XCTAssertEqual(blocks.map(shown), parse(plain).map(shown))
        XCTAssertEqual(blocks.map(\.sourceLine), parse(plain).map(\.sourceLine))
    }

    /// A layout tag's `id` on a line with its text (`<div id="x">text`)
    /// lands on that text, the block that starts on the tag's own line — in
    /// a list item too (the `<div>` ends the item's paragraph above it).
    func testAnIdOnALayoutLineWithTextLandsOnItsText() {
        let blocks = parse("Intro.\n\n<div id=\"inline-box\">Text on the tag's line.\n\nAfter.")
        let landed = landing("inline-box", in: blocks)
        XCTAssertTrue(landed?.shows.contains("Text on the tag's line.") ?? false, "\(String(describing: landed))")
        XCTAssertEqual(landed?.place, .top)
        // Right under a paragraph the `<div>` ends it (an HTML block):
        // the id is the box's, never the paragraph's above.
        let under = parse("Text above.\n<div id=\"box2\">\n\nInside.\n\n</div>")
        XCTAssertEqual(landing("box2", in: under)?.shows, "Inside.", "\(under.map(shown))")
        let item = parse("- item one\n  <div id=\"in-item\">goes on</div>\n- item two")
        XCTAssertEqual(item.map(shown).count, 3, "\(item.map(shown))")
        XCTAssertEqual(landing("in-item", in: item)?.shows.trimmingCharacters(in: .whitespaces), "goes on",
                       "\(item.map(shown))")
    }

    /// An empty container's `id` lands on what follows it — the document's
    /// last block when nothing does — once, however many readers see it
    /// (`<div id="e"></div>` is a pair the inline pass reads too); an empty
    /// `id` is no target.
    func testAnEmptyContainerIdLandsOnWhatFollows() {
        let blocks = parse("First.\n\n<div id=\"empty\">\n</div>\n\nNext.\n\n<div id=\"pair\"></div>\n\nLast.\n\n<div id=\"end\">\n</div>")
        XCTAssertEqual(landing("empty", in: blocks)?.shows, "Next.")
        XCTAssertEqual(landing("pair", in: blocks)?.shows, "Last.")
        XCTAssertEqual(landing("end", in: blocks)?.shows, "Last.")
        XCTAssertEqual(blocks.map(\.anchorsAbove), [[], ["empty"], ["pair", "end"]])
        XCTAssertEqual(parse("<p id=\"\" align=\"center\">\n\nText.").map(\.anchorsAbove), [[]])
    }

    /// An id on a tag of a data table written in HTML (its `<table>`, a
    /// row, a cell) is a target, on the page and in a quote or an alert, as
    /// a layout table's is: the table's cells no longer hold the tags.
    func testAnIdOnADataTablesTagIsATarget() {
        let table = ["<table id=\"prices\">", "<tr id=\"top\"><th>A</th><th>B</th></tr>",
                     "<tr id=\"r1\"><td id=\"c1\">1</td><td><a id=\"in\"></a>2</td></tr>", "</table>"]
        for prefix in ["", "> ", "> > "] {
            for head in ["", "> [!NOTE]\n"] where head.isEmpty || prefix == "> " {
                let markdown = head + table.map { prefix + $0 }.joined(separator: "\n")
                let blocks = parse(markdown)
                let anchors = HeadingAnchors.targets(of: blocks, renderer: renderer).anchors
                XCTAssertEqual(anchors.map(\.name).sorted(), ["c1", "in", "prices", "r1", "top"], markdown)
                XCTAssertEqual(landing("prices", in: blocks)?.place, prefix.isEmpty ? .top : .inText, markdown)
            }
        }
    }

    /// An id on a quote's or an alert's layout line of its own (`> <div
    /// id="box">` above the quote's text: no pair, no mark) is a target on
    /// the quote, as the page's wrapper line is; a pair on one line is read
    /// once, however many readers see it. Since the body draws such a line
    /// as its Markdown twin (v1.18 K40: a hidden line, a heading, a
    /// paragraph without its lone wrapper), the ids it no longer shows are
    /// carried through that reading (`QuotedHTMLLine`).
    func testAnIdOnAQuotedLayoutLineIsATarget() {
        for (markdown, name) in [("> <div id=\"inq\">\n>\n> quoted\n>\n> </div>", "inq"),
                                 ("> [!NOTE]\n> <div id=\"inal\">\n>\n> body\n>\n> </div>", "inal"),
                                 ("> <p id=\"qp\" align=\"center\">\n>\n> para\n>\n> </p>", "qp"),
                                 ("> <div id=\"x1\"></div>\n>\n> after", "x1"),
                                 ("> <h2 id=\"qh\">Quoted</h2>", "qh"),
                                 ("> [!TIP]\n> <h3 id=\"ah\">In an alert</h3>\n> text", "ah"),
                                 ("> <div id=\"a1\"><div id=\"a2\">\n>\n> two", "a1"),
                                 ("> <div id=\"a1\"><div id=\"a2\">\n>\n> two", "a2"),
                                 ("> <div id=\"led\">\n> led text", "led"),
                                 ("> <div id=\"kept\">\n> text\n> </div>", "kept")] {
            let blocks = parse(markdown)
            XCTAssertEqual(landing(name, in: blocks)?.place, .inText, markdown)
            XCTAssertEqual(HeadingAnchors.targets(of: blocks, renderer: renderer).anchors.filter { $0.name == name }.count, 1,
                           markdown)
        }
        XCTAssertNil(landing("qcode", in: parse("> ```\n> <div id=\"qcode\">\n> ```")), "code holds no anchor")
    }

    /// A quote whose body draws nothing is no block (#68 F1), yet its
    /// anchors stay targets (`> <div id="x">` alone left `#x`
    /// none): as the page's line that draws nothing, they stand before the
    /// block after it, the document's last block when none follows, and a
    /// link lands where it lands on the page twin. Each anchor counts once
    /// (a pair the body hides is also the inline pass's pair).
    func testTheAnchorsOfAQuoteThatDrawsNothingGoToTheBlockAfterIt() {
        for (quoted, page, names) in [
            ("> <div id=\"x\">\n\ntext", "<div id=\"x\">\n\ntext", ["x"]),
            ("text\n\n> <div id=\"x\">", "text\n\n<div id=\"x\">", ["x"]),
            ("text\n\n> <div id=\"x\">\n\nmore", "text\n\n<div id=\"x\">\n\nmore", ["x"]),
            ("> <div id=\"x\"><div id=\"y\">\n\ntext", "<div id=\"x\"><div id=\"y\">\n\ntext", ["x", "y"]),
            ("> <div id=\"x\">\n> </div>\n\ntext", "<div id=\"x\">\n</div>\n\ntext", ["x"]),
            ("> <p id=\"x\"></p>\n\ntext", "<p id=\"x\"></p>\n\ntext", ["x"]),
            ("> <a id=\"t1\"></a>\n\ntext", "<a id=\"t1\"></a>\n\ntext", ["t1"]),
            ("> > <div id=\"x\">\n\ntext", "<div id=\"x\">\n\ntext", ["x"]),
            ("## H\n\n> <div id=\"x\">\n\n## K", "## H\n\n<div id=\"x\">\n\n## K", ["x"]),
        ] {
            let blocks = parse(quoted), twin = parse(page)
            XCTAssertEqual(blocks.map(shown), twin.map(shown), quoted)
            XCTAssertEqual(blocks.map(\.anchorsAbove), twin.map(\.anchorsAbove), quoted)
            for name in names {
                XCTAssertNotNil(landing(name, in: blocks), quoted)
                XCTAssertEqual(landing(name, in: blocks)?.shows, landing(name, in: twin)?.shows, quoted)
                XCTAssertEqual(landing(name, in: blocks)?.place, landing(name, in: twin)?.place, quoted)
            }
            let targets = HeadingAnchors.targets(of: blocks, renderer: renderer).anchors
            let twinTargets = HeadingAnchors.targets(of: twin, renderer: renderer).anchors
            XCTAssertEqual(targets.map(\.name), names, quoted)
            XCTAssertEqual(targets.map(\.headingsBefore), twinTargets.map(\.headingsBefore), quoted)
        }
        // Alone in the document it has no block to stand before, as on the page.
        XCTAssertTrue(parse("> <div id=\"x\">").isEmpty)
        XCTAssertTrue(parse("<div id=\"x\">").isEmpty)
        // A quote that draws nothing and holds no anchor gives none.
        XCTAssertEqual(parse("> <b></b>\n\ntext").map(\.anchorsAbove), [[]])
    }

    /// The id of a layout opener nothing closes in a quote (`> <p
    /// id="x">Hello⏎> world`) stays a target, on the paragraph the opener
    /// laid out, as the page's (#68 T9): the opener is that paragraph's
    /// layout, never its text. On a line read on into a paragraph left
    /// open (K12) it is the paragraph's too (the page's own paragraph
    /// there, one line of the quote's). A later block's id on a line of
    /// blocks side by side is no target, as on the page.
    func testALoneLayoutOpenersIdInAQuoteLandsOnItsParagraph() throws {
        for (markdown, name, from, page) in [
            ("> <p id=\"x\">Hello\n> world", "x", "Hello world", "<p id=\"x\">Hello\nworld"),
            ("> text\n> <center id=\"c\">Hello\n> world", "c", "Hello world", "text\n<center id=\"c\">Hello\nworld"),
            ("> [!NOTE]\n> <div id=\"n\"><center>Hello\n> world", "n", "Hello world",
             "<div id=\"n\"><center>Hello\nworld"),
            ("> <p id=\"a\">one\n> <p id=\"b\">two", "b", "one two", "<p id=\"a\">one\n<p id=\"b\">two"),
        ] {
            let blocks = parse(markdown)
            guard case .anchor(let anchor) = target(name, in: blocks) else {
                XCTFail(markdown)
                continue
            }
            XCTAssertEqual(anchor.place, .inText, markdown)
            let content: String
            switch blocks[anchor.row].content {
            case .blockquote(let body, _), .alert(_, let body): content = body
            default:
                XCTFail(markdown)
                continue
            }
            let drawn = try NSAttributedString(renderer.renderQuotedBody(content), including: \.documentText)
            XCTAssertFalse(drawn.string.contains("<"), markdown)
            let location = try XCTUnwrap(InlineAnchorAttribute.location(of: name, in: drawn), markdown)
            XCTAssertTrue((drawn.string as NSString).substring(from: location).hasPrefix(from), markdown)
            XCTAssertEqual(HeadingAnchors.targets(of: blocks, renderer: renderer).anchors.map(\.name),
                           HeadingAnchors.targets(of: parse(page), renderer: renderer).anchors.map(\.name), markdown)
        }
        for markdown in ["> <p>one</p><div id=\"d\">two\n> three", "<p>one</p><div id=\"d\">two\nthree"] {
            XCTAssertEqual(HeadingAnchors.targets(of: parse(markdown), renderer: renderer).anchors.map(\.name), [],
                           markdown)
        }
    }

    /// A quote's HTML heading keeps its id where the reader sees it: a link
    /// to `#qh` lands on the heading's line, as it did while the tags were
    /// the quote's text (the drawn heading carries the mark,
    /// `InlineAnchorAttribute`), and the id stands before the heading, as
    /// the page's `<h2 id>` does (`anchorsAbove`). So does a lone wrapper's
    /// id on the paragraph it leads.
    func testAQuotedHTMLHeadingsIdLandsOnTheHeading() throws {
        for (markdown, name, from) in [("> intro\n>\n> <h2 id=\"qh\">Quoted</h2>\n> after", "qh", "Quoted"),
                                       ("> [!NOTE]\n> <h3 id=\"ah\"><a id=\"z\"></a>Title</h3>", "ah", "Title"),
                                       ("> [!NOTE]\n> <h3 id=\"ah\"><a id=\"z\"></a>Title</h3>", "z", "Title"),
                                       ("> before\n>\n> <div id=\"led\">\n> led text", "led", "led text")] {
            let blocks = parse(markdown)
            guard case .anchor(let anchor) = target(name, in: blocks) else { return XCTFail(markdown) }
            let content: String
            switch blocks[anchor.row].content {
            case .blockquote(let body, _), .alert(_, let body): content = body
            default: return XCTFail(markdown)
            }
            let drawn = try NSAttributedString(renderer.renderQuotedBody(content), including: \.documentText)
            let location = try XCTUnwrap(InlineAnchorAttribute.location(of: name, in: drawn), markdown)
            XCTAssertTrue((drawn.string as NSString).substring(from: location).hasPrefix(from), markdown)
        }
        // The heading's own id first, then the anchors of its title (GitHub's tree), then the heading.
        let alert = parse("> [!NOTE]\n> <h3 id=\"ah\"><a id=\"z\"></a>Title</h3>")
        let targets = HeadingAnchors.targets(of: alert, renderer: renderer)
        XCTAssertEqual(targets.anchors.map(\.name), ["ah", "z"])
        XCTAssertEqual(targets.anchors.map(\.headingsBefore), [0, 0])
        XCTAssertEqual(targets.headings.map(\.text), ["Title"])
        // The mark is all that differs from its Markdown twin.
        var marked = renderer.renderQuotedBody("<h3 id=\"ah\">Title</h3>\ntext")
        XCTAssertEqual(InlineAnchorAttribute.names(in: marked), ["ah"])
        marked[InlineAnchorAttribute.self] = nil
        XCTAssertEqual(marked, renderer.renderQuotedBody("### Title\ntext"))
    }

    /// Blocks side by side on one line (`<p id="a">one</p><p id="b">two</p>`)
    /// keep their ids where each block is: `#b` lands on "two", the row
    /// its own block draws, as on the twin written on two lines — never
    /// on the line's first block (the inline pass marks it in its text,
    /// `InlineAnchorAttribute`). In a quote the body draws as the twin's,
    /// marks too, and the targets are the twin's.
    func testIdsOfBlocksSideBySideLandOnTheirOwnBlocks() throws {
        let oneLine = parse("<p id=\"a\">one</p><p id=\"b\">two</p>")
        let twoLines = parse("<p id=\"a\">one</p>\n<p id=\"b\">two</p>")
        XCTAssertEqual(oneLine.map(shown), ["one", "two"])
        XCTAssertEqual(landing("a", in: oneLine)?.shows, "one")
        XCTAssertEqual(landing("b", in: oneLine)?.shows, "two")
        XCTAssertEqual(landing("b", in: twoLines)?.shows, "two")
        XCTAssertEqual(try oneLine.count == 2 ? textFrom(anchor: "b", in: oneLine[1]) : nil, "two")
        XCTAssertEqual(oneLine.map(\.anchorsAbove), [["a"], []])
        // A block that goes on below the line: its id is where its pair closes.
        let goesOn = parse("<p>one</p><p id=\"c\">two\nmore</p>")
        XCTAssertEqual(goesOn.map(\.anchorsAbove), [[], []])
        XCTAssertEqual(goesOn.count, 2)
        XCTAssertEqual(landing("c", in: goesOn)?.shows, goesOn.count == 2 ? shown(goesOn[1]) : nil)

        let quoted = "> <p id=\"qa\">one</p><p id=\"qb\">two</p>"
        let quotedTwin = "> <p id=\"qa\">one</p>\n> <p id=\"qb\">two</p>"
        func body(_ markdown: String) -> String {
            if case .blockquote(let body, _) = parse(markdown).first?.content { return body }
            return ""
        }
        let drawn = renderer.renderQuotedBody(body(quoted))
        XCTAssertEqual(InlineAnchorAttribute.names(in: drawn), ["qa", "qb"])
        XCTAssertEqual(drawn, renderer.renderQuotedBody(body(quotedTwin)))
        let targets = HeadingAnchors.targets(of: parse(quoted), renderer: renderer).anchors
        let twinTargets = HeadingAnchors.targets(of: parse(quotedTwin), renderer: renderer).anchors
        XCTAssertEqual(targets.map(\.name), ["qa", "qb"])
        XCTAssertEqual(targets.map(\.name), twinTargets.map(\.name))
        XCTAssertEqual(targets.map(\.place), twinTargets.map(\.place))
    }

    /// `QuickMD/QuickMD`, the app's sources.
    private static let sources = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent()
        .appendingPathComponent("QuickMD", isDirectory: true)

    /// A link's targets are found once per parse, at the first link
    /// followed (asked on every click, a document of thousands of anchors
    /// read all its headings and quotes again each time), kept for that
    /// parse only, and let go with the document (constraint 34). The window
    /// asks the cache with its parse's version and empties it on close.
    func testLinkTargetsAreFoundOncePerParseAndLetGoOnClose() throws {
        let cache = LinkTargetCache()
        let blocks = parse("<a id=\"top-anchor\"></a>\n\n# Title\n\nText.")
        var found = 0
        func ask(_ version: Int) -> HeadingAnchors.Targets {
            cache.targets(version: version) {
                found += 1
                return HeadingAnchors.targets(of: blocks, renderer: renderer)
            }
        }
        XCTAssertEqual(ask(1).anchors.map(\.name), ["top-anchor"])
        XCTAssertEqual(ask(1).headings.map { $0.text }, ["Title"])
        XCTAssertEqual(found, 1, "the same parse: kept")
        XCTAssertEqual(ask(2).anchors.map(\.name), ["top-anchor"])
        XCTAssertEqual(found, 2, "another parse: found again")
        cache.removeAll()
        _ = ask(2)
        XCTAssertEqual(found, 3, "emptied: nothing kept")

        let view = try String(contentsOf: Self.sources.appendingPathComponent("MarkdownView.swift"), encoding: .utf8)
        XCTAssertTrue(view.contains("linkTargets.targets(version: contentVersion) {"), "the window asks the cache")
        XCTAssertEqual(view.components(separatedBy: "HeadingAnchors.targets(of:").count - 1, 1,
                       "and finds the targets nowhere else")
        let close = try XCTUnwrap(view.range(of: "private func releaseClosedDocument() {"))
        let end = try XCTUnwrap(view.range(of: "\n    }\n", range: close.upperBound..<view.endIndex))
        let body = view[close.upperBound..<end.lowerBound]
        XCTAssertTrue(body.contains("linkTargets.removeAll()"), "the close lets the targets go")
    }
}

// MARK: - Read-on ids with a reference definition

extension HTMLAnchorTests {
    /// The id of a layout opener on a quote's line read on into a paragraph
    /// left open (K12) is a target with a reference definition in the
    /// document as without one (`ReferenceLinks.inlined` keeps the line's
    /// openers when it writes the line back).
    func testAReadOnOpenersIdInAQuoteIsATargetWithAReferenceDefinition() {
        for markdown in ["> <p id=\"a\">one\n> <p id=\"b\">two [x]",
                         "> <p id=\"a\">one\n> <p id=\"b\">two [x]\n\n[x]: http://u"] {
            guard case .anchor(let anchor) = target("b", in: parse(markdown)) else {
                XCTFail(markdown)
                continue
            }
            XCTAssertEqual(anchor.place, .inText, markdown)
        }
    }
}
