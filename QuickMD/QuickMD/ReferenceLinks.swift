import Foundation

// MARK: - Reference labels

/// CommonMark's label matching, in ONE place for every lookup (the
/// definition pre-pass that stores, the renderer, `InlineSyntaxScanner`,
/// `ReferenceLinks`): runs of whitespace — line breaks included, as in a
/// Setext title's `[link⏎text]` — become one space, the ends are trimmed,
/// and the label is Unicode case-folded, not lowercased: GitHub (cmark's
/// `utf8proc_case_fold`) matches `[ẞ]` to `[SS]:` and `[straße]` to
/// `[STRASSE]:` (`gh api markdown`, 2026-11-04). Whitespace is cmark's
/// (space, tab, line feed, line tabulation, form feed, return), so a
/// no-break space stays a character of the label.
enum ReferenceLabel {
    static func normalized<S: StringProtocol>(_ label: S) -> String {
        var collapsed = ""
        var pendingSpace = false
        var ascii = true
        for scalar in label.unicodeScalars {
            switch scalar {
            case " ", "\t", "\n", "\u{0B}", "\u{0C}", "\r":
                pendingSpace = !collapsed.isEmpty
            default:
                if pendingSpace { collapsed.append(" "); pendingSpace = false }
                if !scalar.isASCII { ascii = false }
                collapsed.unicodeScalars.append(scalar)
            }
        }
        // ASCII labels (nearly all): lowercasing IS the fold, no bridging.
        return ascii ? collapsed.lowercased() : collapsed.folding(options: .caseInsensitive, locale: nil)
    }

    /// The `]` closing a label whose text starts at `start` (just past its
    /// `[`): the first UNESCAPED one, so `[x][a\]b]` reads the label `a\]b`.
    /// An unescaped `[` inside makes it no label (CommonMark, GitHub) → nil.
    /// The label is matched as written, backslashes included
    /// (`[a\]b]: url` defines `a\]b`). `InlineSyntaxScanner.matchLabel` is
    /// the same rule over bytes.
    static func closingBracket(in text: Substring, from start: Substring.Index) -> Substring.Index? {
        var index = start
        while index < text.endIndex {
            let character = text[index]
            if character == "\\" {
                let next = text.index(after: index)
                if next < text.endIndex, MarkdownTheme.escapableChars.contains(text[next]) {
                    index = text.index(after: next)
                    continue
                }
            } else if character == "]" {
                return index
            } else if character == "[" {
                return nil
            }
            index = text.index(after: index)
        }
        return nil
    }
}

// MARK: - Reference links inside quotes, alerts and table cells

/// Rewrites reference-style links and images (`[text][id]`, `[text][]`,
/// `[text]`, `![alt][id]`, `![alt][]`, `![alt]`) whose definition exists into
/// their inline form (`[text](<url>)`), for the block kinds whose RAW markdown
/// is stored and rendered later: blockquotes, alerts, table cells and
/// headings.
///
/// Why rewrite instead of handing those renderers the definitions: paragraphs
/// are rendered inside the parser with the document's definitions, but a
/// quote, alert or table keeps its markdown and is rendered again by every
/// consumer — the views, `BlockHeightMeasurer` (whose `.exact` heights must
/// match the view), search, print — each with a definition-less
/// `MarkdownRenderer`. Resolving the references once, where the definitions
/// are known, gives every one of them the same text with no new plumbing, so
/// they cannot disagree.
///
/// The scan mirrors `MarkdownRenderer.renderInlineFormatting` where it
/// decides brackets: escapes, code spans and autolinks are copied as
/// written (they hide brackets), and links are resolved the renderer's way —
/// a bracket stack, `InlineSyntaxScanner.linkTail` at every `]` (inline,
/// full, collapsed, shortcut; an undefined full label is no link), and a
/// link deactivates the `[`s before it (the inner link wins). Images use
/// `InlineSyntaxScanner.image`'s rules. A resolved reference becomes
/// `](<url>)` right at its `]`; the text before it was already rewritten
/// by the same walk (`[![b][img]][link]`). The destination is `<url>` with
/// `\ < > ( )` backslash-escaped, which `InlineSyntaxScanner` reads back as
/// exactly `url` (an escaped paren does not count for pairing either).
enum ReferenceLinks {

    /// What the document defines: link/image definitions (ids lowercased)
    /// and footnote ids in definition order (a reference's number is its
    /// 1-based position, as `tryParseFootnoteRef` numbers it).
    private struct Sources {
        let definitions: [String: String]
        let footnoteIds: [String]
    }

    /// `text` with every resolvable reference inlined. Unchanged when there is
    /// nothing defined or no `[`.
    ///
    /// `quoteBody`: `text` is a blockquote / alert body, which the renderers
    /// read through `MarkdownRenderer.joinSoftBreaks` — a paragraph's lines
    /// are ONE logical line there, so a code span or a link may span lines.
    /// Each soft-break group is scanned as that joined line; a group the scan
    /// leaves alone keeps its original lines, a changed one becomes its joined
    /// line (plus "  " when it ended in a hard break; each hard break inside
    /// it, `MarkdownRenderer.hardBreakJoin`, written back as `  ⏎`), which
    /// the renderer's join reproduces exactly. Otherwise (a table cell: one
    /// line, no soft breaks) every line is scanned as is. A task item's box
    /// (`- [x] done`) is not scanned: the box is decided on the line before
    /// its references, as the document's items decide it
    /// (`MarkdownRenderer.taskTextStart`), so `[x]: url` never turns a
    /// quote's box into a link. A display formula's lines — read on these
    /// raw lines as the renderer reads them
    /// (`MarkdownRenderer.displayFormulaLines`, `quotedBodyLines`) — are kept
    /// as written: a formula cites nothing and links nothing, in a quote as
    /// at the top level (v1.17, T5c; until then `x[^b]` in one became the
    /// number marker inside the LaTeX). So are a fenced block's lines (1.17:
    /// code, `QuotedBodyLine.code`). A formula is no line of the groups
    /// (`standIns`, as the renderer joins around it): a paragraph's text
    /// before or after it is a group of its own, scanned (1.17 review: with
    /// a formula drawn as the page draws it, beside text, the text after it
    /// was kept unscanned, `> $$x$$⏎y[^b]` drew a bare `[^b]` for a listed
    /// note, and text scanned with the formula would have joined it).
    ///
    /// Footnote references (`[^note]`) become `[^<marker>N]`
    /// (`MarkdownRenderer.numberedFootnoteMarker` + the number): Markdown has
    /// no inline form for "footnote number N", and a definition-less renderer
    /// draws that form as the same superscript a paragraph's `[^note]` gets.
    static func inlined(_ text: String, definitions: [String: String], footnoteIds: [String] = [],
                        quoteBody: Bool = false) -> String {
        var noLines: [Int]?
        return inlined(text, definitions: definitions, footnoteIds: footnoteIds, quoteBody: quoteBody,
                       lineSources: &noLines)
    }

    /// `inlined`, carrying one entry per line of `text` (`lineSources`, its
    /// source lines: `MarkdownBlock.bodySourceLines`) to the lines it
    /// returns: a group joined into one line takes its first line's entry,
    /// each hard break written back in it the entry of the line after the
    /// break. Nil: nothing to carry.
    static func inlined(_ text: String, definitions: [String: String], footnoteIds: [String] = [],
                        quoteBody: Bool = false, lineSources: inout [Int]?) -> String {
        guard !definitions.isEmpty || !footnoteIds.isEmpty, text.contains("[") else { return text }
        let sources = Sources(definitions: definitions, footnoteIds: footnoteIds)
        let lines = text.components(separatedBy: "\n")
        guard quoteBody else {
            return lines.map { inlinedLine($0, sources: sources) }.joined(separator: "\n")
        }
        let inSources = lineSources.flatMap { $0.count == lines.count ? $0 : nil }
        var outSources: [Int] = []
        let formulaLines = MarkdownRenderer.displayFormulaLines(lines)
        // The lines whose hard break the join took: a line ending in one
        // inside a code span takes none (`joinReadingCodeSpans`). The body
        // is read here before its references are written in, so a span is
        // closed where the renderer drawing the inlined body closes it with
        // these definitions and notes (a label or note holding a backtick is
        // one unit to it, 1.17 round 2).
        var taken = Set<Int>()
        let groups = MarkdownRenderer.joinSoftBreaksIndexed(
            lines, quoteBody: true, fencesAreBlocks: true,
            standIns: formulaLines.isEmpty ? nil : lines.indices.map { formulaLines.contains($0) },
            definitions: InlineDrawnWalk.Definitions(references: definitions, footnotes: footnoteIds),
            tookHardBreak: { taken.insert($0) })
        // A fenced block's lines are code (`QuotedBodyLine.code`, 1.17): no
        // reference in them is resolved, as in a code block. The join reads
        // the body as the renderer does, its fences blocks
        // (`fencesAreBlocks`): a block's group starts at its opening line and
        // holds its lines up to the next group, after its closing line.
        let fences = MarkdownBlockParser.quoteBodyFences(lines)
        var out: [String] = []
        /// Lines `range` as written (a formula's, a fenced block's).
        func keep(_ range: Range<Int>) {
            out.append(contentsOf: lines[range])
            if let inSources { outSources.append(contentsOf: inSources[range]) }
        }
        var written = 0
        for (index, group) in groups.enumerated() {
            // A formula's lines before the group: no group holds them.
            keep(written..<max(written, group.first))
            var end = index + 1 < groups.count ? groups[index + 1].first : lines.count
            if !formulaLines.isEmpty, let formula = (group.first..<end).first(where: { formulaLines.contains($0) }) {
                end = max(formula, group.first + 1)
            }
            written = end
            if formulaLines.contains(group.first) || fences.opens[group.first] || fences.inside[group.first] {
                keep(group.first..<end)
                continue
            }
            // The group's first line keeps its indentation in the body, which
            // the quote's nesting reads (an item's paragraph is the item's by
            // it); the join drops a paragraph's (`paragraphLine`) and the
            // renderer's join drops it again.
            let lead = lines[group.first].prefix { $0 == " " || $0 == "\t" }
            let line = group.line.hasPrefix(lead) ? group.line : String(lead) + group.line
            let rewritten: String
            if let text = MarkdownRenderer.taskTextStart(line) {
                rewritten = String(line[..<text]) + inlinedLine(String(line[text...]), sources: sources)
            } else {
                rewritten = inlinedLine(line, sources: sources)
            }
            if rewritten == line {
                out.append(contentsOf: lines[group.first..<end])
                if let inSources { outSources.append(contentsOf: inSources[group.first..<end]) }
            } else {
                let breaks = rewritten.replacingOccurrences(of: MarkdownRenderer.hardBreakJoin,
                                                            with: "  " + MarkdownRenderer.hardBreakJoin)
                out.append(breaks + (MarkdownRenderer.endsWithHardBreak(lines[end - 1]) ? "  " : ""))
                if let inSources {
                    // The joined line, then one line after each hard break.
                    var starts = [inSources[group.first]]
                    for index in group.first..<(end - 1) where taken.contains(index) {
                        starts.append(inSources[index + 1])
                    }
                    let count = breaks.utf8.reduce(1) { $1 == UInt8(ascii: "\n") ? $0 + 1 : $0 }
                    while starts.count < count { starts.append(starts[starts.count - 1]) }
                    outSources.append(contentsOf: starts.prefix(count))
                }
            }
        }
        keep(written..<max(written, lines.count))
        lineSources = inSources.map { _ in outSources }
        return out.joined(separator: "\n")
    }

    /// A heading's title with every resolvable reference inlined. Headings
    /// are stored as raw Markdown and rendered by definition-less renderers
    /// (the view, measurer, anchors, search, Contents, print), like a quote.
    /// The title is scanned as ONE run, line breaks included, because that
    /// is how `renderHeader` / `headingAnchorText` read a Setext title — a
    /// link across its break (`[Link⏎text][r]`) is one link — and the breaks
    /// stay, since the anchor drops them where the shown title has a space.
    static func inlinedHeading(_ title: String, definitions: [String: String],
                               footnoteIds: [String] = []) -> String {
        guard !definitions.isEmpty || !footnoteIds.isEmpty, title.contains("[") else { return title }
        return inlinedLine(title, sources: Sources(definitions: definitions, footnoteIds: footnoteIds),
                           lineBreaksAreSpaces: true)
    }

    /// One line (a joined quote paragraph, a cell, a heading title) with its
    /// references inlined. A formula is copied as written, as the renderer
    /// draws it before links and footnote references
    /// (`InlineMathSegmenter.Cursor`): `$[a][r]$` stays LaTeX, `$x[^a]$`
    /// gets no number marker. `lineBreaksAreSpaces`: a Setext title, whose
    /// breaks the heading shows as spaces.
    private static func inlinedLine(_ line: String, sources: Sources, lineBreaksAreSpaces: Bool = false) -> String {
        let definitions = sources.definitions
        guard line.contains("[") else { return line }
        var text = line
        text.makeContiguousUTF8()
        let utf8 = text.utf8
        let codeSpans = InlineSyntaxScanner.CodeSpanTable(text)
        let closingBrackets = InlineSyntaxScanner.NextClosingBracket(text)
        let autolinks = MarkdownRenderer.AutolinkScan()
        var out = ""
        var remaining = text[...]
        /// Which `]` closes a link: the renderer's own rule.
        var brackets = InlineSyntaxScanner.LinkBrackets<Void>()
        var formulas = InlineMathSegmenter.Cursor(text, codeSpans: codeSpans,
                                                  lineBreaksAreSpaces: lineBreaksAreSpaces)
        let pairs = InlineSyntaxScanner.PairTable(text, formulas: formulas.formulas)
        // The renderer's comment rule: once a `<!--` finds no `-->`, none can.
        var commentCloserMissing = false

        while let first = remaining.first {
            if !formulas.formulas.isEmpty,
               let formula = formulas.formula(at: utf8.distance(from: utf8.startIndex, to: remaining.startIndex)) {
                formulas.pass()
                let end = utf8.index(utf8.startIndex, offsetBy: formula.end)
                out += text[remaining.startIndex..<end]
                remaining = text[end...]
                continue
            }
            // Escapes first, as the renderer: `\[` never opens anything.
            if first == "\\", remaining.utf8.count >= 2 {  // O(1), not a Character count
                let escaped = remaining[remaining.index(after: remaining.startIndex)]
                if MarkdownTheme.escapableChars.contains(escaped) {
                    out += remaining.prefix(2)
                    remaining = remaining.dropFirst(2)
                    continue
                }
            }
            // Code spans, inline comments and autolinks hide brackets, as in
            // the renderer (a comment is copied as written: the renderer
            // draws it as nothing): `A <!-- [ --> b][r]` opens no `[`.
            if first == "`" {
                let end = codeSpans.span(at: remaining).end
                out += remaining[..<end]
                remaining = text[end...]
                continue
            }
            if first == "<", !commentCloserMissing, HTMLBlockSyntax.opensComment(remaining) {
                if let rest = HTMLBlockSyntax.skippingInlineComment(remaining) {
                    out += remaining[..<rest.startIndex]
                    remaining = rest
                    continue
                }
                commentCloserMissing = true
            }
            if first == "<", let autolink = InlineSyntaxScanner.angleAutolink(atStartOf: remaining) {
                out += remaining[..<autolink.end]
                remaining = text[autolink.end...]
                continue
            }
            if first == "h" || first == "w",
               let autolink = MarkdownRenderer.bareAutolink(remaining, in: text, scan: autolinks) {
                out += remaining[..<autolink.end]
                remaining = text[autolink.end...]
                continue
            }
            // `tryParseFootnoteRef` runs before links.
            if remaining.hasPrefix("[^"), let (numbered, rest) = footnote(remaining, sources: sources, closing: closingBrackets) {
                out += numbered
                remaining = rest
                continue
            }
            if remaining.hasPrefix("![") {
                if let inline = InlineSyntaxScanner.image(atStartOf: remaining, references: [:], pairs: pairs) {
                    out += remaining[..<inline.end]
                    remaining = remaining[inline.end...]
                    continue
                }
                if let image = InlineSyntaxScanner.image(atStartOf: remaining, references: definitions,
                                                         pairs: pairs) {
                    out += "![\(image.alt)](\(inlineDestination(image.url)))"
                    remaining = remaining[image.end...]
                    continue
                }
                out.append("!")
                remaining = remaining.dropFirst()
                continue
            }
            if first == "[" {
                let labelStart = utf8.index(after: remaining.startIndex)
                brackets.open(labelStart: labelStart, ())
                out.append("[")
                remaining = text[labelStart...]
                continue
            }
            if first == "]" {
                let afterClose = utf8.index(after: remaining.startIndex)
                if let (_, tail) = brackets.close(at: remaining.startIndex, in: text, references: definitions,
                                                  pairs: pairs) {
                    switch tail {
                    case .inline(_, let end):
                        out += text[remaining.startIndex..<end]  // the `](…)` as written
                        remaining = text[end...]
                    case .reference(let url, let end):
                        out += "](\(inlineDestination(url)))"
                        remaining = text[end...]
                    }
                    continue
                }
                out.append("]")
                remaining = text[afterClose...]
                continue
            }
            out.append(first)
            remaining = remaining.dropFirst()
        }
        return out
    }

    /// `tryParseFootnoteRef` at a `[^`: the id runs to the first `]`; a known
    /// id becomes its numbered form, anything else is left to the link scan.
    private static func footnote(_ remaining: Substring, sources: Sources,
                                 closing: InlineSyntaxScanner.NextClosingBracket) -> (String, Substring)? {
        let afterBracket = remaining.dropFirst(2)
        guard let close = closing.at(orAfter: afterBracket.startIndex) else { return nil }
        let id = String(afterBracket[..<close])
        guard !id.isEmpty,
              let index = sources.footnoteIds.firstIndex(of: ReferenceLabel.normalized(id)) else { return nil }
        return ("[^\(MarkdownRenderer.numberedFootnoteMarker)\(index + 1)]", afterBracket[afterBracket.index(after: close)...])
    }

    /// `<url>`, which `InlineSyntaxScanner.linkDestination` reads back as
    /// exactly `url`: the characters that would end the pointy form or pair
    /// up with the link's own parentheses are backslash-escaped (the scanner
    /// unescapes ASCII punctuation), and so is `&` — the definition's
    /// references were decoded when it was read, a second decode must not
    /// turn a literal `&amp;` into `&`. A definition is one line, so no line
    /// break.
    private static func inlineDestination(_ url: String) -> String {
        var escaped = "<"
        for character in url {
            if "\\<>()&".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped + ">"
    }
}
