import Foundation
import SwiftUI
import AppKit

extension AttributedString.Runs.Run {
    /// The font the text views draw the run with. One reading: the SDK calls
    /// `NSFont` not `Sendable`, so each place that asks for it is a warning.
    var appKitFont: NSFont? { self[AttributeScopes.AppKitAttributes.FontAttribute.self] }
}

// MARK: - Dual-Scope Styling
//
// Rendered AttributedStrings travel down TWO pipelines:
//  • SwiftUI Text — the printable/PDF views (`PrintableTableView` included)
//    read the SwiftUI-scope attributes;
//  • NSTextView (TextBlockView, TableTextView) — text/heading/blockquote
//    blocks and on-screen table cells (since v1.13) convert via
//    `NSAttributedString(_, including: \.documentText)`
//    (`BlockTextConverter`), which only carries AppKit-scope (+ Foundation)
//    attributes and the footnote marks, which draw nothing.
// Every style the renderer sets MUST stamp both scopes, or one pipeline
// silently loses formatting. Use these helpers — never set `.font` /
// `.foregroundColor` directly in renderer code.
// The one exception is NSParagraphStyle (list indents): SwiftUI `Text` has no
// equivalent, so it is AppKit-only by necessity — see "List Indentation".
extension AttributedString {

    /// Set font in both SwiftUI and AppKit scopes. `fonts` supplies the family
    /// (body, or code when `monospaced`) — the theme's `DocumentFonts`, which
    /// already has the user's Settings choice merged in. Required on purpose:
    /// a call site that forgets it would silently render in the system font.
    mutating func setDualFont(size: CGFloat, bold: Bool = false, italic: Bool = false,
                              monospaced: Bool = false, fonts: DocumentFonts) {
        self.font = fonts.swiftUI(size: size, weight: bold ? .bold : .regular,
                                  italic: italic, monospaced: monospaced)
        self[AttributeScopes.AppKitAttributes.FontAttribute.self] =
            fonts.appKit(size: size, weight: bold ? .bold : .regular,
                         italic: italic, monospaced: monospaced)
    }

    /// Set foreground color in both scopes.
    mutating func setDualForeground(_ color: Color) {
        self.foregroundColor = color
        self[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self] = NSColor(color)
    }

    /// Set background color in both scopes (inline code chips).
    mutating func setDualBackground(_ color: Color) {
        self.backgroundColor = color
        self[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] = NSColor(color)
    }

    /// Set single underline in both scopes (links).
    mutating func setDualUnderline() {
        self.underlineStyle = .single
        self[AttributeScopes.AppKitAttributes.UnderlineStyleAttribute.self] = .single
    }

    /// Set single strikethrough in both scopes (~~text~~, checked tasks).
    mutating func setDualStrikethrough() {
        self.strikethroughStyle = .single
        self[AttributeScopes.AppKitAttributes.StrikethroughStyleAttribute.self] = .single
    }

    /// Add `points` after each character of `range` in both scopes (the gap
    /// before a list marker nested on an item line,
    /// `MarkdownRenderer.ItemLineLayout`).
    mutating func setDualKern(_ points: CGFloat, in range: Range<AttributedString.Index>) {
        self[range][AttributeScopes.SwiftUIAttributes.KerningAttribute.self] = points
        self[range][AttributeScopes.AppKitAttributes.KernAttribute.self] = points
    }

    /// A sub- or superscript's mark and its baseline offset (`ScriptRun`),
    /// the offset in both scopes: the text views read AppKit's, print's
    /// `Text` SwiftUI's. The font is the caller's (`setDualFont`).
    mutating func setDualScript(_ run: ScriptRun) {
        self[ScriptAttribute.self] = run
        let offset = run.offset
        self[AttributeScopes.SwiftUIAttributes.BaselineOffsetAttribute.self] = offset
        self[AttributeScopes.AppKitAttributes.BaselineOffsetAttribute.self] = offset
    }

    /// Set the foreground colour of `range` in both scopes (a nested task's
    /// box).
    mutating func setDualForeground(_ color: Color, in range: Range<AttributedString.Index>) {
        self[range].foregroundColor = color
        self[range][AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self] = NSColor(color)
    }
}

// MARK: - Zoom (⌘+ / ⌘- / ⌘0)

/// One step of the text-size ladder. Deliberately NOT a theme property and the
/// window's level is NOT persisted: zoom belongs to the window you're reading
/// in, so adjusting one tab leaves the others alone. Each window STARTS at the
/// default from Settings ▸ Fonts (`DefaultZoom`, #48), and ⌘0 returns to it.
enum MarkdownZoom {
    case bigger, smaller, actualSize

    static let steps: [Double] = [0.7, 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0, 2.5, 3.0]

    /// Applies this step to `current`, clamped at both ends of the ladder.
    /// Bigger / Smaller step from wherever the window is; Actual Size (⌘0)
    /// goes back to `defaultScale` — the user's default, not a fixed 100%
    /// (Safari's Actual Size does the same with its default page zoom).
    /// `defaultScale` is required on purpose: a defaulted 1.0 would let a new
    /// caller silently bring back "⌘0 = 100%".
    func applied(to current: Double, defaultScale: Double) -> Double {
        guard self != .actualSize else { return defaultScale }
        // Snap to the nearest rung first so we never get stuck between steps.
        let index = Self.steps.enumerated()
            .min(by: { abs($0.element - current) < abs($1.element - current) })?.offset ?? 0
        let target = self == .bigger ? index + 1 : index - 1
        return Self.steps[min(max(target, 0), Self.steps.count - 1)]
    }
}

/// The size every document window opens at (Settings ▸ Fonts ▸ Default zoom,
/// #48). One stored value, read by the Settings picker and by `MarkdownView`;
/// print and PDF export ignore it and always render at 1.0.
///
/// Every choice is a rung of `MarkdownZoom.steps`, so ⌘+ / ⌘− from the
/// default land on the neighbouring rungs instead of snapping first.
enum DefaultZoom {
    static let defaultsKey = "defaultZoom"
    static let choices: [Double] = [0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0]

    /// The nearest value in `choices`. A missing key reads as 0 and garbage
    /// from `defaults write` can be anything, so non-finite or non-positive
    /// values mean 1.0 — the Picker never shows an empty selection and a
    /// document never opens unreadably small. Out-of-range values clamp to the
    /// nearest end. Ties (1.05 between 1.0 and 1.1) go to the SMALLER choice;
    /// the 1e-9 tolerance keeps that true despite binary floating point.
    static func normalized(_ stored: Double) -> Double {
        guard stored.isFinite, stored > 0 else { return 1.0 }
        var best = choices[0]
        var bestDistance = abs(best - stored)
        for choice in choices.dropFirst() {
            let distance = abs(choice - stored)
            if distance < bestDistance - 1e-9 {
                best = choice
                bestDistance = distance
            }
        }
        return best
    }

    /// The stored default from `defaults`, normalized (missing key → 1.0).
    /// Separate from `current` so tests can use their own suite.
    static func stored(in defaults: UserDefaults) -> Double {
        normalized(defaults.double(forKey: defaultsKey))
    }

    /// The default for a window being created now.
    static var current: Double { stored(in: .standard) }
}

struct MarkdownRenderer: Sendable {
    let theme: MarkdownTheme
    /// ⌘+ / ⌘- zoom multiplier for this render pass. 1.0 = design sizes.
    let fontScale: CGFloat
    let referenceDefinitions: [String: String]
    let footnoteDefinitions: [(id: String, content: String)]
    /// What this renderer's inline pass reads as one unit beyond the text
    /// (`InlineDrawnWalk.Definitions`): its link definitions and the
    /// footnotes it numbers. The joins of the text it draws read code spans
    /// with them (`joinReadingCodeSpans`). Made once: a definition list
    /// reads it per definition.
    let inlineDefinitions: InlineDrawnWalk.Definitions
    /// True for a front-matter VALUE (`renderInline(_:literalBackslashes:)`):
    /// YAML has no Markdown escapes — a plain scalar's backslash is a
    /// character (`C:\_tmp`) — so `\` starts no escape there and shows as
    /// written; every other inline form still renders.
    private var escapesDisabled = false
    /// Character references (`AT&amp;T`, `&copy;`, `&#169;`) are decoded in
    /// every piece of inline TEXT this renderer draws — plain runs, emphasis,
    /// link text, image alt — as on GitHub (`HTMLEntities`, full HTML5 table),
    /// so a heading's id slugs `Q&A`, not `Q&amp;A`. AFTER inline parsing:
    /// `&#42;` is a literal `*`, never emphasis; code spans keep the reference
    /// as written. True only for a front-matter value
    /// (`renderInline(_:literalBackslashes:literalEntities:)`): GitHub shows
    /// front matter as plain text, references included.
    private var entitiesLiteral = false
    /// True only for a heading's id text (`headingAnchorText`): no formula
    /// atoms, the inline pass alone, as GitHub's id reads it.
    private var formulasDisabled = false
    /// True only for a heading's id text (`headingAnchorText`): an inline
    /// HTML comment leaves the spaces around it, as in GitHub's id
    /// (`## Install <!-- old --> guide` is `install--guide`, `## Install
    /// <!-- old -->` is `install-`). Everywhere else a comment collapses
    /// them as a browser does (`renderInlineFormatting`).
    private var commentSpacesKept = false
    /// The words of an inline image's placeholder (`tryParseImage`): nil,
    /// always in the app, is the reader's language
    /// (`ImagePlaceholderWords.shown`); another language's words only
    /// through `withImagePlaceholderWords`, for the tests that read them.
    private var imagePlaceholderWords: ImagePlaceholderWords?
    /// What the theme's spacing gives body lines (`BodySpacing`): nil when
    /// compact, the default — then no line gets anything.
    let leading: BodyLeading?

    /// `text` with its character references decoded, unless `entitiesLiteral`.
    private func decodedText(_ text: String) -> String {
        entitiesLiteral ? text : HTMLEntities.decode(text)
    }

    init(theme: MarkdownTheme, fontScale: CGFloat = 1.0, referenceDefinitions: [String: String] = [:], footnoteDefinitions: [(id: String, content: String)] = []) {
        self.theme = theme
        self.fontScale = fontScale
        self.referenceDefinitions = referenceDefinitions
        self.footnoteDefinitions = footnoteDefinitions
        self.inlineDefinitions = InlineDrawnWalk.Definitions(references: referenceDefinitions,
                                                             footnotes: footnoteDefinitions.map(\.id))
        self.leading = BodyLeading.make(spacing: theme.spacing, fontScale: fontScale, fonts: theme.fonts)
    }

    /// Print/PDF convenience: Auto palette + the user's Settings fonts.
    init(colorScheme: ColorScheme, referenceDefinitions: [String: String] = [:]) {
        self.theme = MarkdownTheme.exportTheme(for: colorScheme)
        self.fontScale = 1.0
        self.referenceDefinitions = referenceDefinitions
        self.footnoteDefinitions = []
        self.inlineDefinitions = InlineDrawnWalk.Definitions(references: referenceDefinitions, footnotes: [])
        self.leading = BodyLeading.make(spacing: theme.spacing, fontScale: fontScale, fonts: theme.fonts)
    }

    /// Scales a design-time point size to this render pass's zoom level.
    func scaled(_ size: CGFloat) -> CGFloat { size * fontScale }

    // MARK: - Main Render

    func render(_ markdown: String) -> AttributedString {
        let lines = Self.joinSoftBreaks(markdown.components(separatedBy: "\n"), definitions: inlineDefinitions)
        // Which ordered list each item is in decides its number (the list
        // counts up from its first item) and its hang (ordered items of one
        // list line up on the WIDEST displayed marker: the body font is not
        // monospaced, so "9. " and "10. " differ). The runs are known before
        // any rendering, so both are too.
        return render(joined: lines, markers: orderedMarkers(lines))
    }

    /// Renders lines that are ALREADY soft-break joined (`joinSoftBreaks`),
    /// each ordered item drawn with `markers[i]` (`orderedMarkers`).
    ///
    /// The parser's entry point: it joins and computes the markers over a
    /// whole text run, then renders the run one block at a time — so the
    /// items of a loose list, one row each, still count on and share their
    /// list's widest marker.
    ///
    /// `itemColumns[i]` (when given) is the list item that owns line `i` — a
    /// paragraph of the item after its first, or a thematic break in it
    /// (`ListNesting`): that line is drawn at the item's text column
    /// (`renderItemParagraph`, `renderItemRule`).
    ///
    /// `parents[i]` (when given) is the column of the item that owns item
    /// line `i` — a nested item's parent (`ListNesting.itemParent`): the
    /// line's marker never starts left of that item's text (`itemLineLayout`).
    /// `layouts[i]` (when given) is item line `i`'s layout for exactly that
    /// marker and parent, worked out already for its column (`itemLineLayout(itemLine:…)`):
    /// drawn as it is, not laid out twice. `levels[i]` (when given) is item
    /// line `i`'s list level — its depth in the nesting — which the walk
    /// counted it at (`orderedMarkers(levels:)`).
    ///
    /// `alignment`: the row's layout containers' (`MarkdownBlock.alignment`,
    /// #68 T3). Only a plain paragraph's line is drawn so (`aligned`): an
    /// item's line, an item's paragraph or rule, and a rule keep their
    /// side (lists are never drawn centred).
    ///
    /// `findsSides`: the document holds a right-to-left character
    /// (`TextDirection.mayHoldRightToLeft`): a plain paragraph no container
    /// lines up, whose first strong letter is right to left, ends at the
    /// column's right edge (#83). `rightToLeft[i]`: line `i` is a line of a
    /// list drawn from the right edge (`turnedRightToLeft`).
    func render(joined lines: [String], markers: [OrderedMarker?], itemColumns: [ListItemColumn?] = [],
                parents: [ListItemColumn?] = [], layouts: [ItemLineLayout?] = [],
                levels: [Int?] = [], alignment: MarkdownBlock.Alignment = .natural,
                findsSides: Bool = false, rightToLeft: [Bool] = []) -> AttributedString {
        var result = AttributedString()
        for (index, line) in lines.enumerated() {
            let turned = index < rightToLeft.count && rightToLeft[index]
            if index < itemColumns.count, let column = itemColumns[index] {
                let rendered = Self.isThematicBreak(line) ? renderItemRule(column: column)
                                                          : renderItemParagraph(line, column: column)
                result.append(turned ? Self.turnedRightToLeft(rendered) : rendered)
            } else {
                let marker = index < markers.count ? markers[index] : nil
                let rendered = renderLine(line, marker: marker,
                                          parent: index < parents.count ? parents[index] : nil,
                                          layout: index < layouts.count ? layouts[index] : nil,
                                          level: index < levels.count ? levels[index] : nil)
                if turned {
                    result.append(Self.turnedRightToLeft(rendered))
                } else if alignment != .natural, marker == nil, Self.listMarker(line) == nil, !Self.isThematicBreak(line) {
                    result.append(Self.aligned(rendered, alignment))
                } else if findsSides, alignment == .natural, marker == nil, TextDirection.mayHoldRightToLeft(line),
                          Self.listMarker(line) == nil, TextDirection.readsRightToLeft(rendered) {
                    var turned = Self.aligned(rendered, .right)
                    TextDirection.embedCode(&turned)
                    result.append(turned)
                } else {
                    result.append(rendered)
                }
            }
            result.append(AttributedString("\n"))
        }
        return result
    }

    /// A container's summary row (`<details>`'s `<summary>`, see
    /// `HTMLBlockSyntax`): the caption as one paragraph, drawn beside the
    /// disclosure control (`BlockLayout.ContainerSummary`), with a link on
    /// the text that toggles the container (`HTMLBlockSyntax.toggleURL`): a
    /// click on the caption opens or closes it, as in a browser. A link of
    /// the caption's own keeps its destination.
    ///
    /// INLINE text only (the inline pass, never `renderLine`): a summary is
    /// phrasing content, so `# Title`, `- x`, `- [ ] x`, `1. x`, `---` and
    /// `> x` draw their characters — no heading, bullet, task box, rule or
    /// list indent — while bold, code, links and formulas still work.
    func renderContainerSummary(_ markdown: String, container: Int) -> AttributedString {
        var text = renderInlineFormatting(markdown)
        leadPlainLine(&text, .summary)
        text.append(AttributedString("\n"))
        let toggle = HTMLBlockSyntax.toggleURL(for: container)
        for (link, range) in text.runs[\.link] where link == nil {
            text[range].link = toggle
        }
        return text
    }

    /// What an ordered item shows: its marker as drawn (indent spaces + "N. ")
    /// and the widest drawn marker of its list (what its text hangs under).
    struct OrderedMarker: Equatable {
        let prefix: String
        let hang: String
        /// A line with markers nested on it (`itemMarkers`, one of them
        /// ordered): each nested marker's own counted marker and its list's
        /// widest (nil: a bullet), after the line's first marker, which
        /// `prefix` and `hang` are (a bullet's glyph when it is one).
        /// `ItemLineLayout` places each of them.
        var nested: [OrderedMarker?] = []
    }

    /// For every line, the marker it is drawn with when it is an ordered
    /// item — `nil` for every other line. This walk is the ONE place that
    /// decides which list an ordered item is in, and from that its number and
    /// its hang (#61; until 1.16 the number was the source's and only the
    /// hang came from here).
    ///
    /// A list is a run of ordered items at one level with one delimiter
    /// (`.` or `)`; the other one starts a new list, as on GitHub). It
    /// counts up from its first item's number. A shallower item ends it;
    /// deeper ordered items form their own runs. Any other line:
    /// - a list item (bullet, task) continues it when indented deeper than
    ///   the run's items (`lineContinuesList`), a blank line always does;
    /// - with `ownerLevels` (the parser: one entry per line, the `listLevel`
    ///   of the item that OWNS line `i`, nil when none does) any other line
    ///   continues it only when an item at the run's level or deeper owns it.
    ///   Ownership (`ListNesting`), not indentation: a line after a hard
    ///   break sits at the margin and is still the item's, a paragraph
    ///   indented two columns under `1.` is not and ends the list;
    /// - without them (direct callers) by its indentation alone.
    ///
    /// The hang is the widest DISPLAYED marker, measured in the body font,
    /// not counted in characters: "9. " is wider than "1. " although both
    /// are three characters, and twelve `1.` items end in "12. ".
    ///
    /// A marker nested on an item line (`- 1. x`, `1. 1. a`; `itemMarkers`)
    /// is an item of its own here, one level deeper than the marker before
    /// it, right after its line's own marker: `   1. b` under `1. 1. a` is
    /// the nested list's second item (GitHub). Such a line gets ONE
    /// `OrderedMarker`: its first marker's, with every nested marker's own
    /// in `nested`.
    ///
    /// `levels` (the parser: one entry per line, an item line's depth in the
    /// nesting, `listLevel(depth:)`; nil for any other line) are the levels
    /// the runs are made of; without them (direct callers) a line's level is
    /// read from its indentation (`listLevel(for:)`, `nestedLevel`).
    ///
    /// `widths`: the pass's measured widths (`ListLayout`), which its item
    /// lines' layouts measure the same markers with — each measured once.
    func orderedMarkers(_ lines: [String], ownerLevels: [Int?]? = nil, levels: [Int?]? = nil,
                        widths shared: ItemWidths? = nil) -> [OrderedMarker?] {
        // One entry per line, plus one per nested marker after its line's.
        var entries: [WalkEntry] = []
        entries.reserveCapacity(lines.count)
        // The lines with nested markers: their markers and first entry.
        var nestedLines: [(line: Int, markers: [ListMarker], firstEntry: Int)] = []
        for (index, line) in lines.enumerated() {
            let markers = Self.itemMarkers(line)
            guard let outer = markers.first else {
                entries.append(WalkEntry(line: index, item: nil, nestedLevel: nil))
                continue
            }
            let lineLevel = index < (levels?.count ?? 0) ? levels?[index] : nil
            let firstEntry = entries.count
            entries.append(WalkEntry(line: index, item: Self.orderedItem(
                outer, level: lineLevel ?? Self.listLevel(for: line[..<outer.start])), nestedLevel: nil))
            guard markers.count > 1 else { continue }
            for (k, marker) in markers.enumerated().dropFirst() {
                let level = lineLevel.map { Self.listLevel(depth: $0 + k) } ?? Self.nestedLevel(marker, in: line)
                entries.append(WalkEntry(line: index, item: Self.orderedItem(marker, level: level), nestedLevel: level))
            }
            nestedLines.append((index, markers, firstEntry))
        }
        var out = [OrderedMarker?](repeating: nil, count: entries.count)
        let widths = shared ?? ItemWidths()
        func measured(_ prefix: String) -> CGFloat {
            if let w = widths.known[prefix] { return w }
            let w = width(of: prefix)
            widths.known[prefix] = w
            return w
        }
        for start in entries.indices {
            guard out[start] == nil, let first = entries[start].item else { continue }
            var members = [start]
            var e = start + 1
            while e < entries.count {
                let entry = entries[e]
                let i = entry.line
                if let item = entry.item {
                    if item.level < first.level { break }
                    if item.level == first.level {
                        if item.delimiter != first.delimiter { break }
                        members.append(e)
                    }
                } else if let level = entry.nestedLevel {
                    // A nested bullet: an item line at its level.
                    if level <= first.level { break }
                } else if let ownerLevels, !Self.isListItem(lines[i]) {
                    let owned = i < ownerLevels.count && (ownerLevels[i] ?? -1) >= first.level
                    if !owned && !Self.isBlankLine(lines[i]) { break }
                } else if let levels, i < levels.count, let level = levels[i] {
                    // A bullet or task line of known depth: deeper continues.
                    if level <= first.level { break }
                } else if !Self.lineContinuesList(lines[i], atLevel: first.level) {
                    break
                }
                e += 1
            }
            let indent = Self.indentSpaces(first.level)
            let prefixes = members.indices.map { indent + "\(first.number + $0). " }
            var widest = prefixes[0]
            for prefix in prefixes.dropFirst() where measured(prefix) > measured(widest) { widest = prefix }
            for (m, prefix) in zip(members, prefixes) { out[m] = OrderedMarker(prefix: prefix, hang: widest) }
        }
        guard !nestedLines.isEmpty else { return out }
        // Back to one marker per line.
        var result = [OrderedMarker?](repeating: nil, count: lines.count)
        for (e, entry) in entries.enumerated() where entry.nestedLevel == nil { result[entry.line] = out[e] }
        for nested in nestedLines {
            let counted = Array(out[nested.firstEntry..<(nested.firstEntry + nested.markers.count)])
            guard counted.contains(where: { $0 != nil }) else { continue }   // bullets only: drawn as they are
            let first = counted[0] ?? {
                let level = nested.line < (levels?.count ?? 0) ? levels?[nested.line] : nil
                let glyph = Self.drawnItem(lines[nested.line], markers: nested.markers, level: level).glyphs[0]
                return OrderedMarker(prefix: glyph, hang: glyph)
            }()
            result[nested.line] = OrderedMarker(prefix: first.prefix, hang: first.hang, nested: Array(counted.dropFirst()))
        }
        return result
    }

    /// One marker in the ordered-list walk (`orderedMarkers`): a line's own
    /// (its ordered item, nil for any other line) or one nested on an item
    /// line (`nestedLevel`: the level it counts at).
    private struct WalkEntry {
        let line: Int
        let item: OrderedItem?
        let nestedLevel: Int?
    }

    /// An ordered list item as the source has it: its level, its number
    /// (leading zeros dropped) and its delimiter — read from its marker
    /// (`ListMarker`, the ONE place a source number is read).
    private struct OrderedItem {
        let level: Int
        let number: Int
        let delimiter: Character

        /// The marker the item draws without list context: its own number.
        var ownPrefix: String { MarkdownRenderer.indentSpaces(level) + "\(number). " }
    }

    /// The ordered item `marker` is, at `level`; nil for a bullet.
    private static func orderedItem(_ marker: ListMarker, level: Int) -> OrderedItem? {
        guard case .ordered(let number, let delimiter) = marker.kind else { return nil }
        return OrderedItem(level: level, number: number, delimiter: delimiter)
    }

    /// The level a marker NESTED on an item line (`- 1. x`) counts at in
    /// the walk: the level the column it stands at gives a line indented to
    /// it (`listLevel`'s columns: a tab is 2), as `   2. b` under `1. 1. a`
    /// is read.
    private static func nestedLevel(_ marker: ListMarker, in line: String) -> Int {
        min(listLevelColumns(line[..<marker.start]) / 2, 8)
    }

    /// A blank line or a line indented deeper than the list's own items keeps
    /// a run of ordered items together (loose lists, nested content).
    private static func lineContinuesList(_ line: String, atLevel level: Int) -> Bool {
        let indent = line.prefix(while: { $0 == " " || $0 == "\t" })
        return indent.count == line.count || listLevel(for: indent) > level
    }

    // MARK: - Soft Breaks

    /// CommonMark renders a single newline inside a paragraph as a space (a
    /// soft break), not a line break. The renderer is line-based, so this
    /// pre-pass joins consecutive paragraph lines into one logical line before
    /// they reach `renderLine`. A list item also absorbs the plain lines that
    /// follow it (lazy continuation), so wrapped item text stays inside the
    /// item and gets its hanging indent instead of dropping to the left
    /// margin as a bogus paragraph. A hard break — two or more trailing
    /// spaces, or a trailing backslash — ends the visual line INSIDE the
    /// paragraph: the next line joins with `hardBreakJoin`, which the inline
    /// pass draws as the `<br>` atom. Headers, rules, and blanks always keep
    /// their own line.
    ///
    /// `definitions`: what the renderer that draws the lines reads as one
    /// unit (`InlineDrawnWalk.Definitions`): where a line ends inside a
    /// code span depends on it (`joinReadingCodeSpans`).
    static func joinSoftBreaks(_ lines: [String], definitions: InlineDrawnWalk.Definitions) -> [String] {
        joinSoftBreaksIndexed(lines, definitions: definitions).map(\.line)
    }

    /// `joinSoftBreaks`, with the index in `lines` of each joined line's FIRST
    /// input line — how the parser maps a row back to its source line.
    ///
    /// An EMPTY item (`-`, `1.`, a marker followed by nothing; CommonMark)
    /// opens no paragraph: nothing goes on lazily from it. The next line,
    /// indented to its content column, is its first text and joins the
    /// marker's line (GitHub: `-⏎  b` is `<li>b</li>`); any other line is not
    /// the item's (`-⏎b` is an empty item, then a paragraph). An empty item
    /// cannot interrupt a paragraph (`emptyItemContinuesParagraph`): `text⏎1.`
    /// is one paragraph. `ListNesting.text` reads every line the same way —
    /// change both together.
    ///
    /// Which item a PLAIN paragraph is in comes from a `ListNesting` of these
    /// lines: an item outside it that may not interrupt it is the next item
    /// (`ListNesting.itemLeavesParagraph`: `1. a⏎⏎   b⏎2. x`). That is all
    /// of it for a quote's or a footnote's body, which holds every line from
    /// its first; a document's text run may start inside an item, and the
    /// parser ends the run before such a line itself.
    ///
    /// A paragraph line loses the white space it starts with
    /// (`paragraphLine`); `quoteBody`: the lines are a quote's or an alert's
    /// body, which draws no indented code. `bodyFences`: which of `lines`
    /// open a fenced block and after which one is over
    /// (`quoteBodyFenceEdges`), read over the WHOLE body — given when
    /// `lines` is a part of it, where a fence's closing line could look
    /// like an opening one; read from `lines` when nil. `fencesAreBlocks`
    /// (a quote's or an alert's body that draws its fenced blocks as code,
    /// `QuotedBodyLine.code`): a fence is a BLOCK — its opening line is one
    /// joined line of its own that nothing joins, its other lines are no
    /// line of the join at all (never read as text, an item or a break), and
    /// the body's items go on around it as the body's nesting reads them
    /// (`QuotedBodyLists`). Without it (a footnote's text) a fence's lines
    /// join its opening line, as the quote's code span did until 1.17.
    static func joinSoftBreaksIndexed(_ lines: [String], quoteBody: Bool = false,
                                      bodyFences: (opens: [Bool], closes: [Bool])? = nil,
                                      fencesAreBlocks: Bool = false,
                                      definitions: InlineDrawnWalk.Definitions)
        -> [(line: String, first: Int)] {
        joinSoftBreaksIndexed(lines, quoteBody: quoteBody, bodyFences: bodyFences, fencesAreBlocks: fencesAreBlocks,
                              definitions: definitions, tookHardBreak: nil)
    }

    /// `tookHardBreak`: told, in order, the index of each line whose hard
    /// break joined the next line to it (the parser's row cut,
    /// `MarkdownBlockParser.flushTextBuffer`; which lines of a quote's body
    /// keep their trailing white space, `MarkdownBlockParser
    /// .keepingHardBreaks`). A hard break it does not take (the last line
    /// of a paragraph, an item before a nested one, an empty item's marker,
    /// the line right before a quote's fenced block, which starts a line of
    /// its own) draws nothing.
    ///
    /// `standIns`: the lines of a quote body's paragraphs drawn as display
    /// formulas (`joinedAroundBlocks`): no line of the join, but read by the
    /// nesting as any line, as `QuotedBodyLists` reads them — so the body's
    /// items go on around them.
    ///
    /// `headingLine`: a quote's or an alert's body, whose headings are drawn
    /// (1.17, `bodyLine`): told the index of each line that is one, as the
    /// join reads it with its items (`ListNesting`, the document's rules) —
    /// an ATX heading up to three columns past the text of the item the line
    /// is in (`> - a⏎>     ## h`), an item whose content is one (`> - ##
    /// h`: a heading row, no paragraph after it), and a Setext underline
    /// under the open paragraph that reaches the paragraph's item
    /// (`SetextUnderline.underlines`: `> - a⏎>   ---` underlines, `> - a⏎>
    /// ===` is more of the item's text). Each such line is a line of its own
    /// and ends the paragraph. Nil (a footnote's text, a paragraph outside a
    /// quote): no heading is read here.
    ///
    /// `htmlLine`: told what the join made of each line of a quote's or an
    /// alert's body that the page's HTML readers take (v1.18, K40;
    /// `QuotedHTMLLine`): a layout line, a wrapper line, `<hr>`, a one-line
    /// `<hN>` heading. Such a body (`quoteBody` with `fencesAreBlocks` or
    /// `headingLine`, so the parser's joins of the body read it as the
    /// renderer's does) reads them whether told or not; a footnote's text
    /// does not read them.
    ///
    /// A line end INSIDE a code span is no hard break (CommonMark 6.1: a
    /// line ending in a code span is a space, a backslash there a
    /// character): the backslash or the white space ending the line are
    /// kept as code and the next line joins after a space, `` `a\⏎b` `` is
    /// the code "a\ b" and `` `a␣␣⏎b` `` "a␣␣␣b" (until 1.17 both drew
    /// "a b"); so is the white space ending a line there that makes no
    /// break (CommonMark: the line ending is the one space, nothing else
    /// goes): `` `a␣⏎b` `` is "a␣␣b" (a continuation line's
    /// LEADING white space still goes, as the CommonMark reference parsers
    /// and GitHub drop it at block level). Which line
    /// ends those are is decided once per paragraph with its code spans
    /// known (`joinReadingCodeSpans`), never per line: a span closes where
    /// the inline pass closes it, lines later — read with `definitions`,
    /// what the renderer that draws the lines reads as one unit.
    ///
    /// `lineJoined`: told, in order, each place a line goes on with the
    /// joined line before it — the entry, the UTF-8 offset in it of the
    /// joint (a soft break's space, or `hardBreakJoin`) and the index of the
    /// line after it — so a reader can write a changed entry back as the
    /// lines it was made of (`ReferenceLinks.inlined`).
    static func joinSoftBreaksIndexed(_ lines: [String], quoteBody: Bool,
                                      bodyFences: (opens: [Bool], closes: [Bool])? = nil,
                                      fencesAreBlocks: Bool = false,
                                      standIns: [Bool]? = nil,
                                      headingLine: ((Int) -> Void)? = nil,
                                      htmlLine: ((Int, QuotedHTMLLine) -> Void)? = nil,
                                      definitions: InlineDrawnWalk.Definitions,
                                      lineJoined: ((_ entry: Int, _ offset: Int, _ line: Int) -> Void)? = nil,
                                      tookHardBreak: ((Int) -> Void)?)
        -> [(line: String, first: Int)] {
        joinReadingCodeSpans(lines, quoteBody: quoteBody, bodyFences: bodyFences, fencesAreBlocks: fencesAreBlocks,
                             standIns: standIns, headingLine: headingLine, htmlLine: htmlLine,
                             definitions: definitions, lineJoined: lineJoined, tookHardBreak: tookHardBreak).joined
    }

    /// `joinSoftBreaksIndexed`, also giving the lines whose end lies inside
    /// a code span (`codeLineEnds`): their trailing white space is code,
    /// which a quote's body keeps (`MarkdownBlockParser.keepingHardBreaks`),
    /// and a `<br>` line folded into one is code too (`MarkdownBlockParser
    /// .unfoldingLineBreaksInCode`).
    ///
    /// The join runs once as written; every line end it joined over that
    /// may hold code — a hard break it took (`hardBreakJoin` in the joined
    /// line) or a soft break whose line's trailing white space it dropped —
    /// is noted where it lies in its joined line, so the joined line, read
    /// once as the renderer that draws it reads it (`InlineDrawnWalk
    /// .codeSpans` with `definitions`: formulas, escapes, comments,
    /// autolinks, pictures, footnote references and links first, as there),
    /// tells which of those line ends are inside a code span. Only when one
    /// is, the join runs a second time with those lines read as code: no
    /// break, their trailing characters kept, the next line after a space.
    /// Making them so changes no span (a span's runs are backticks, and
    /// inside a span a backslash or a space is a character) and no
    /// paragraph (a hard break never ends one). The callbacks are told the
    /// pass that counts: the first pass's calls are kept and told once no
    /// second pass runs. A paragraph without such a line end, or whose
    /// joined lines holding one hold no backtick, costs what it did.
    static func joinReadingCodeSpans(_ lines: [String], quoteBody: Bool,
                                     bodyFences: (opens: [Bool], closes: [Bool])? = nil,
                                     fencesAreBlocks: Bool = false,
                                     standIns: [Bool]? = nil,
                                     headingLine: ((Int) -> Void)? = nil,
                                     htmlLine: ((Int, QuotedHTMLLine) -> Void)? = nil,
                                     definitions: InlineDrawnWalk.Definitions,
                                     lineJoined: ((_ entry: Int, _ offset: Int, _ line: Int) -> Void)? = nil,
                                     tookHardBreak: ((Int) -> Void)?)
        -> (joined: [(line: String, first: Int)], codeLineEnds: Set<Int>) {
        var events: [JoinEvent] = []
        var ends: [JoinedLineEnd] = []
        let listens = tookHardBreak != nil
        let recordHeading: ((Int) -> Void)? = headingLine.map { _ in { index in events.append(.heading(index)) } }
        let recordHTML: ((Int, QuotedHTMLLine) -> Void)? = htmlLine.map { _ in
            { index, kind in events.append(.html(index, kind)) }
        }
        let recordJoint: ((Int, Int, Int) -> Void)? = lineJoined.map { _ in
            { entry, offset, line in events.append(.joined(entry: entry, offset: offset, line: line)) }
        }
        let first = joinPass(lines, quoteBody: quoteBody, bodyFences: bodyFences, fencesAreBlocks: fencesAreBlocks,
                             standIns: standIns, headingLine: recordHeading, htmlLine: recordHTML, codeLineEnds: [],
                             lineJoined: recordJoint,
                             lineEnd: { end in
                                 ends.append(end)
                                 if listens, end.isBreak { events.append(.tookBreak(end.line)) }
                             })
        let inCode = ends.isEmpty ? [] : codeSpanLineEnds(first, ends: ends, definitions: definitions)
        guard !inCode.isEmpty else {
            for event in events {
                switch event {
                case .heading(let index): headingLine?(index)
                case .html(let index, let kind): htmlLine?(index, kind)
                case .tookBreak(let index): tookHardBreak?(index)
                case .joined(let entry, let offset, let line): lineJoined?(entry, offset, line)
                }
            }
            return (first, [])
        }
        let second = joinPass(lines, quoteBody: quoteBody, bodyFences: bodyFences, fencesAreBlocks: fencesAreBlocks,
                              standIns: standIns, headingLine: headingLine, htmlLine: htmlLine, codeLineEnds: inCode,
                              lineJoined: lineJoined,
                              lineEnd: { end in if end.isBreak { tookHardBreak?(end.line) } })
        return (second, inCode)
    }

    /// A call of the join's first pass, kept until it is known to count.
    private enum JoinEvent {
        case heading(Int)
        case html(Int, QuotedHTMLLine)
        case tookBreak(Int)
        case joined(entry: Int, offset: Int, line: Int)
    }

    /// What the join of a quote's or an alert's body made of a line the
    /// page's HTML readers take (v1.18, K40: until then such lines were
    /// joined into the paragraph around them, so `> <p>one</p>⏎> <p>two</p>`
    /// read "one two" and `> <h2>Title</h2>⏎> text` "Title text"), told by
    /// the line's index (`joinSoftBreaksIndexed(htmlLine:)`) to `bodyLine`,
    /// which makes each the line its Markdown twin is. Read as the page reads
    /// a line no item owns (`QuotedHTMLShape`); a line an item of the body
    /// owns is read as before.
    ///
    /// `ids` / `id`: the `id`s of the tags a line no longer shows (v1.18,
    /// `HTMLAnchors`) — read by the page's readers with the line, so a link
    /// to `#box` still finds `> <div id="box">` once the line draws nothing,
    /// and `#qh` the heading `> <h2 id="qh">T</h2>` makes
    /// (`quotedBodyLinesIndexed(anchors:)`).
    enum QuotedHTMLLine: Equatable {
        /// Layout tags alone that join no paragraph (`<div align="center">`
        /// over a table, a `</div>` after one): no line, as on the page.
        case hidden(ids: [String])
        /// The first line of a paragraph that an HTML boundary parted from
        /// the paragraph above (`two` under `<p>one</p>`; a layout line's
        /// own is `parted`): a paragraph break before it, as between `one`
        /// and `two` written with a blank line.
        case breaksBefore
        /// A layout line with text (`QuotedHTMLShape.layoutText`), as
        /// `breaksBefore`. Of blocks side by side (`<p>one</p><p>two</p>`,
        /// `HTMLBlockSyntax.layoutEvents`), each block before its last a
        /// paragraph of its own: `leading` their texts as the page reads
        /// them, the line's first part. As the twin written on two lines
        /// (`<p>one</p>⏎<p>two</p>`) is read, the two words never run into
        /// one. The layout openers its last block starts with that nothing
        /// closes are its layout, never its text, as on the page (#68 T9,
        /// `withoutLoneOpeners`): `<center>Hello⏎world` is "Hello world".
        /// `laterIds`: the ids of such openers on the layout lines read on
        /// into its paragraph (K12), which the page reads as lines of their
        /// own, each `id` at its line.
        case parted(leading: [String], laterIds: [String])
        /// An opening wrapper line (`<div>`, `<p align="center">`) that the
        /// paragraph under it joins, so the closer below pairs with it (K12:
        /// a tag is markup only as half of a pair in its own text). It is no
        /// line of a Setext heading's title (`<div>⏎text⏎===` is "text").
        /// A boundary too: a paragraph break before it, as `breaksBefore`.
        case wrapperLead(ids: [String])
        /// `<hr>` alone: the rule `---` is.
        case rule
        /// `<hN>title</hN>` on one line: the heading `## title` is.
        case heading(level: Int, title: String, id: String?)
    }

    /// The page's reading of a line of a quote's or an alert's body that no
    /// item owns (`QuotedHTMLLine`), from the page's own readers — no second
    /// table of names: `MarkdownBlockParser.htmlHeading` (one line, no
    /// picture, a title that draws), `HTMLBlockSyntax.containerLine` (`<hr>`,
    /// a layout line with text) and `HTMLImageSyntax.scan` (a line of layout
    /// tags alone, which the page's image path takes).
    enum QuotedHTMLShape: Equatable {
        /// `<hN>title</hN>` on its line; `id` its own (`HTMLHeading.id`).
        case heading(level: Int, title: String, id: String?)
        /// `<hr>` alone.
        case rule
        /// A layout line with text that starts with an opening layout tag
        /// (`<p>one</p>`, `<p align="center">Hello`): a paragraph starts on
        /// it. `endsAfter`: its layout tags after the text close all it
        /// opened (`<p>one</p>`), so the paragraph ends with it, as the
        /// page's close event ends it; else the next line goes on with it.
        /// `leading`: the texts of the blocks before its last when it holds
        /// blocks side by side (`<p>one</p><p>two</p>`), each a paragraph
        /// (`QuotedHTMLLine.parted`); else none.
        case layoutText(endsAfter: Bool, leading: [String])
        /// Opening layout tags alone (`<div>`, `<p align="center">`);
        /// `ids` theirs (`HTMLBlockSyntax.LayoutTag.id`), in order.
        case openingWrapper(ids: [String])
        /// Closing layout tags alone (`</div>`, `</p></div>`).
        case closingWrapper
    }

    #if DEBUG
    /// Tag-led lines of a body the join tested for a raw-text opener and
    /// an owning item, per thread: none in a body no line of which may be
    /// an HTML block line (`mayLeadHTMLBlock`).
    static let quotedHTMLLineTestsForTesting = MarkdownBlockParser.ThreadCounter()
    /// Lines of a body `quotedHTMLShape` handed to the page's lexers
    /// (`containerLine`, `HTMLImageSyntax.scan`), per thread: none for a
    /// line led by any other tag (`<br>`, `<span>`).
    static let quotedHTMLLexingsForTesting = MarkdownBlockParser.ThreadCounter()
    #endif

    /// `QuotedHTMLShape` of `lines[index]`, nil for a line the page does
    /// not read so (or reads in a way a quote does not draw: a container
    /// line, pictures, a heading over several lines, a mixed wrapper line
    /// such as `</div><div>`, a layout line that starts with a closing tag):
    /// that line is read as before. Asked only of a line that starts with
    /// `<` within three columns, outside every item and raw-text block.
    /// `align` is read by the page's readers and not applied: a quote draws
    /// no alignment (its Markdown twin has none either).
    static func quotedHTMLShape(_ lines: [String], at index: Int) -> QuotedHTMLShape? {
        let line = lines[index]
        if MarkdownBlockParser.leadsWithHeadingTag(line) {
            guard let heading = MarkdownBlockParser.htmlHeading(lines, at: index), heading.end == index + 1,
                  heading.pictures.isEmpty, !heading.title.isEmpty else { return nil }
            // A title that may draw nothing (`<h2><b></b></h2>`) is asked
            // as the page asks it (`drawnHTMLHeading`); one with a letter
            // outside its tags draws without the render.
            if MarkdownBlockParser.mayDrawNothing([heading.title]),
               !MarkdownBlockParser.setextTitleSurelyDraws(heading.title) {
                var verdicts = MarkdownBlockParser.SetextTitleVerdicts()
                guard MarkdownBlockParser.drawnHTMLHeading(heading, renderer: MarkdownRenderer(theme: .cached(for: .light)),
                                                           verdicts: &verdicts) != nil else { return nil }
            }
            return .heading(level: heading.level, title: heading.title, id: heading.id)
        }
        // Every other shape starts with a layout tag or `<hr>`: the page's
        // name test (a few characters, one lookup) turns away the other tag
        // lines (`<br>`, `<span>`, `<b>`) before the lexers read them.
        guard HTMLBlockSyntax.leadsWithContainerOrLayoutName(line.drop(while: { $0 == " " || $0 == "\t" }))
        else { return nil }
        #if DEBUG
        quotedHTMLLexingsForTesting.add()
        #endif
        if let html = HTMLBlockSyntax.containerLine(in: lines, at: index) {
            guard html.end == index + 1, !html.opensComment else { return nil }
            if html.events == [.rule] { return .rule }
            guard html.isLayoutLine, case .layout(let first)? = html.events.first, !first.isClosing else { return nil }
            var open = 0
            var texts: [String] = []
            var lastText = 0
            for (index, event) in html.events.enumerated() {
                switch event {
                case .layout(let tag): open += tag.isClosing ? -1 : 1
                case .text(let text):
                    texts.append(text)
                    lastText = index
                default: break
                }
            }
            guard !texts.isEmpty else { return nil }
            return .layoutText(endsAfter: open == 0 && lastText < html.events.count - 1, leading: texts.dropLast())
        }
        guard case .tags(let tags)? = HTMLImageSyntax.scan(line[...]), tags.images.isEmpty, !tags.lineBreakOnly,
              !tags.endsWithBreak, !tags.layout.isEmpty, tags.leadsWithLayout, !tags.opensLink,
              !tags.closesLinkAbove else { return nil }
        if tags.layout.allSatisfy({ !$0.tag.isClosing }) {
            return .openingWrapper(ids: tags.layout.compactMap(\.tag.id))
        }
        if tags.layout.allSatisfy(\.tag.isClosing) { return .closingWrapper }
        return nil
    }

    /// Whether `line` may hold blocks side by side (`spacingBlocks`): a
    /// closing tag (`</`) and an opening one (`<` and a letter) after it,
    /// which a block's end and the next block's start take. A byte scan:
    /// an item's other tag lines (`<div>text</div>`, `<p>text`) are never
    /// lexed for it (a quote of 2000 such items cost 7.6 % more with them).
    private static func mayHoldBlocksSideBySide(_ line: String) -> Bool {
        var closed = false
        var previous: UInt8 = 0
        for byte in line.utf8 {
            if previous == UInt8(ascii: "<") {
                if byte == UInt8(ascii: "/") {
                    closed = true
                } else if closed, (byte | 0x20) >= UInt8(ascii: "a"), (byte | 0x20) <= UInt8(ascii: "z") {
                    return true
                }
            }
            previous = byte
        }
        return false
    }

    /// `line`, a layout line with blocks side by side that a quote reads as
    /// before (an item owns it, or it is inside a layout paragraph left
    /// open: its tags pair in that text, K12), with one space after each of
    /// the blocks before its last (`leading`, as the page parts the line,
    /// `QuotedHTMLShape.layoutText`): it reads as its twin written one block
    /// per line in that paragraph, "one two", never "onetwo". As written
    /// when the line does not start with those blocks.
    static func spacingBlocks(_ line: String, leading: [String]) -> String {
        var rest = line.drop { $0 == " " || $0 == "\t" }
        var spaced = String(line[..<rest.startIndex])
        for block in leading {
            guard rest.hasPrefix(block) else { return line }
            spaced += block + " "
            rest = rest.dropFirst(block.count).drop { $0 == " " || $0 == "\t" }
        }
        return spaced + rest
    }

    /// `line`, a layout line's text no item owns, without the layout
    /// openers its last block starts with (after `leading`, the blocks
    /// before it, `QuotedHTMLShape.layoutText`) that nothing closes: not
    /// in `line`, nor below it (`closedBelow`, asked once per name) — the
    /// page's rule (#68 T9, `MarkdownBlockParser.withoutLoneLayoutOpeners`),
    /// so `> <center>Hello⏎> world` reads "Hello world" as its twin.
    /// `removed` is told each one. Its trailing white space stays (a hard
    /// break); as written when a block is not where the page read it.
    static func withoutLoneOpeners(_ line: String, leading: [String], closedBelow: (String) -> Bool,
                                   removed: (HTMLTag) -> Void) -> String {
        var rest = line.drop { $0 == " " || $0 == "\t" }
        for block in leading {
            guard rest.hasPrefix(block) else { return line }
            rest = rest.dropFirst(block.count).drop { $0 == " " || $0 == "\t" }
        }
        guard rest.first == "<" else { return line }
        var end = rest.endIndex
        while end > rest.startIndex, rest[rest.index(before: end)] == " " || rest[rest.index(before: end)] == "\t" {
            end = rest.index(before: end)
        }
        // Each name asked once (`<div><div>⏎…` over many lines).
        var answers: [String: Bool] = [:]
        let text = String(rest[..<end])
        let shown = MarkdownBlockParser.withoutLoneLayoutOpeners(text, closedBelow: { name in
            if let known = answers[name] { return known }
            let found = closedBelow(name)
            answers[name] = found
            return found
        }, removed: removed)
        guard shown.utf8.count != text.utf8.count else { return line }
        return String(line[..<rest.startIndex]) + shown + rest[end...]
    }

    /// A line end a join pass joined over that may be inside a code span:
    /// the joined line it continues (`entry`), the UTF-8 offset in it where
    /// the line end stands (`offset`: the `hardBreakJoin` of a hard break,
    /// the space a soft break joins with), the line it ends (`line`), and
    /// whether it is a hard break the pass took (`isBreak`) or a soft break
    /// whose line's trailing white space was dropped.
    private struct JoinedLineEnd {
        let entry: Int
        let offset: Int
        let line: Int
        let isBreak: Bool
    }

    /// The lines of a join's first pass whose noted end (`ends`, in order)
    /// lies inside a code span of its joined line, as the renderer reading
    /// it with `definitions` forms them. Each joined line holding such an
    /// end and a backtick is walked once.
    private static func codeSpanLineEnds(_ joined: [(line: String, first: Int)], ends: [JoinedLineEnd],
                                         definitions: InlineDrawnWalk.Definitions) -> Set<Int> {
        var inCode = Set<Int>()
        var start = 0
        while start < ends.count {
            let entry = ends[start].entry
            var end = start + 1
            while end < ends.count, ends[end].entry == entry { end += 1 }
            let text = joined[entry].line
            if text.utf8.contains(UInt8(ascii: "`")) {
                var spans: [Range<Int>] = []
                InlineDrawnWalk.codeSpans(in: text, definitions: definitions) { spans.append($0) }
                var span = 0
                for lineEnd in ends[start..<end] {
                    while span < spans.count, spans[span].upperBound <= lineEnd.offset { span += 1 }
                    if span < spans.count, spans[span].lowerBound < lineEnd.offset { inCode.insert(lineEnd.line) }
                }
            }
            start = end
        }
        return inCode
    }

    /// One pass of `joinSoftBreaksIndexed`: `codeLineEnds`, the lines whose
    /// end is inside a code span (no break, their trailing characters
    /// kept); `lineEnd` told each line end joined over that may be inside
    /// one (`JoinedLineEnd`), in order — every hard break taken among them;
    /// `lineJoined` (`joinSoftBreaksIndexed`) told every line end joined over.
    private static func joinPass(_ lines: [String], quoteBody: Bool,
                                 bodyFences: (opens: [Bool], closes: [Bool])?,
                                 fencesAreBlocks: Bool,
                                 standIns: [Bool]?,
                                 headingLine: ((Int) -> Void)?,
                                 htmlLine: ((Int, QuotedHTMLLine) -> Void)?,
                                 codeLineEnds: Set<Int>,
                                 lineJoined: ((Int, Int, Int) -> Void)?,
                                 lineEnd: (JoinedLineEnd) -> Void)
        -> [(line: String, first: Int)] {
        var joined: [(line: String, first: Int)] = []
        var openParagraph = false  // last joined line can absorb a continuation
        // Inside a paragraph that is not a list item's, until a blank or
        // structural line — across hard breaks too.
        var inPlainParagraph = false
        // Inside any paragraph (an item's or not): a hard break does not end
        // it, only a blank or structural line does.
        var inParagraph = false
        // The content column of the item whose OWN paragraph is open (the
        // innermost marker of its line): what an empty item is measured by.
        var itemColumn = 0
        // That item's line (nil: an empty item's first text opened the
        // paragraph): unless its text is a block that ends on its line, an
        // item it may not be interrupted by joins it
        // (`ListNesting.paragraphTakesItems`). Asked once per item line.
        var paragraphItemLine: String? {
            didSet { paragraphItemNextLine = nil }
        }
        // The paragraph's line after it, once joined: a link definition's
        // destination may stand there (`1. [x]:⏎   http://u`).
        var paragraphItemNextLine: String? {
            didSet { paragraphItemEndsBlock = nil }
        }
        var paragraphItemEndsBlock: Bool?
        func itemTextEndsBlock() -> Bool {
            guard let itemLine = paragraphItemLine else { return false }
            let endsBlock = paragraphItemEndsBlock
                ?? MarkdownBlockParser.itemTextEndsBlock(itemLine, next: paragraphItemNextLine)
            paragraphItemEndsBlock = endsBlock
            return endsBlock
        }
        func joinedParagraphLine(_ line: String) {
            if paragraphItemLine != nil, paragraphItemNextLine == nil { paragraphItemNextLine = line }
        }
        // The last joined line is an empty item and nothing came after it
        // yet: its content column.
        var emptyItemColumn: Int?
        // The items of these lines, each line read as it is joined here — a
        // quote's lazy lines as more of its paragraph (`lazyLinesGoOn`).
        var nesting = ListNesting()
        nesting.lazyLinesGoOn = quoteBody
        // A quote's or an alert's body: the lines that open a fenced block
        // and those it is over after (`quoteBodyFences`, the ONE reader of
        // a body's fences).
        // A footnote's text (no heading, no block) reads no indented code.
        let fences = quoteBody
            ? bodyFences ?? quoteBodyFenceEdges(lines, indentedCode: headingLine != nil || fencesAreBlocks)
            : (opens: [], closes: [])
        // `fencesAreBlocks`: inside a fenced block, after its opening line.
        var inBlock = false
        // The last joined line ends in a backslash hard break: its backslash
        // comes off only when the paragraph goes on after it (CommonMark: a
        // backslash at a paragraph's end, or a block's last line, is a
        // literal `\`).
        var backslashBreak = false
        // The last joined line's last line, when the white space it ended in
        // (no break) was dropped: if the next line joins it after a space,
        // that line end may be inside a code span (`lineEnd`), where the
        // white space is code.
        var droppedWhiteSpace: Int?
        // A quote's or an alert's body (the renderer's join, `headingLine`,
        // or the parser's, `fencesAreBlocks`; never a footnote's text): its
        // HTML lines no item owns are read as the page reads them
        // (`QuotedHTMLShape`, v1.18 K40) — each a paragraph boundary, a
        // heading or a rule, never more text of the paragraph above. A body
        // none of whose lines may be one (`mayLeadHTMLBlock`: `<br>`,
        // `<span>` lines) reads nothing, so its lines pay no raw-text and
        // item tests.
        let readsHTML = quoteBody && (fencesAreBlocks || headingLine != nil)
            && lines.contains(where: Self.mayLeadHTMLBlock)
        // Inside a raw-text HTML block (`<pre>` up to `</pre>`): no tag is
        // read there, as on the page (`ListNesting.lineIsRawText`).
        var rawTextTag: String?
        // An HTML line came right above the next line, a boundary on the
        // page: if that line starts a paragraph, it is told `breaksBefore`
        // (the body reader stands a blank line only where its twin needs
        // one: `breaksAfter`).
        var htmlBroke = false
        // An opening wrapper line that started the last joined line, nothing
        // joined to it yet: the next line decides whether it leads a
        // paragraph or is hidden; `ids` its tags' (`QuotedHTMLLine`).
        var wrapperLead: (index: Int, ids: [String])?
        // The last paragraph a layout line with text started (`parted`):
        // a layout line read on into it gives it its lone openers' ids.
        var partedParagraph: (index: Int, leading: [String], laterIds: [String])?
        // A layout line read on into a paragraph (K12) is no line of its
        // own as on the page: its paragraph runs on, and a closer in it
        // pairs with the line's opener, so an opener with one on a line
        // below before the next blank line stays (dropped, the closer
        // would draw). Each name's last scan: from where, the closer it
        // found or the blank line it stopped at — each line read once per
        // name however many such lines ask (`<center>x` × n: no n²).
        var closerScans: [String: (from: Int, closer: Int?, stop: Int)] = [:]
        func closerAbove(blankLine name: String, from start: Int) -> Bool {
            if let scan = closerScans[name], scan.from <= start {
                if let closer = scan.closer {
                    if closer >= start { return true }
                } else if start <= scan.stop {
                    return false
                }
            }
            var next = start
            while next < lines.count, !Self.isBlankLine(lines[next]) {
                if MarkdownBlockParser.holdsClosingTag(name, in: lines[next]) {
                    closerScans[name] = (start, next, next)
                    return true
                }
                next += 1
            }
            closerScans[name] = (start, nil, next)
            return false
        }
        // The joined line of the paragraph a wrapper or a layout line led:
        // a closing wrapper under it joins it, so its tags pair there (K12)
        // as they did when the lines were one paragraph. `ledByLayoutText`:
        // a layout line with text led it (`<p align="center">Hello`).
        var ledByHTML: Int?
        var ledByLayoutText = false
        // The joined line a paragraph starting right after a closer that
        // ended a layout line's paragraph takes (`<p>a⏎</p>⏎b`): the page
        // reads it as that HTML block's text, which no underline makes a
        // heading (`<p>a⏎</p>⏎b⏎---` is "a", "b" and a rule there).
        var afterLayoutCloser: Int?
        /// The next line (`next`) joins the last joined line after a soft
        /// break; `dropped`: that line's `droppedWhiteSpace`.
        func joinSoftly(_ text: String, of next: Int, dropped: Int?) {
            if let line = dropped {
                lineEnd(JoinedLineEnd(entry: joined.count - 1, offset: joined[joined.count - 1].line.utf8.count,
                                      line: line, isBreak: false))
            }
            lineJoined?(joined.count - 1, joined[joined.count - 1].line.utf8.count, next)
            joined[joined.count - 1].line += " " + continuationText(text)
        }
        /// The next line joins the last joined line after its hard break
        /// (`hardBreakJoin`), the line before it `line`.
        func joinAfterBreak(_ text: String, ending line: Int) {
            lineEnd(JoinedLineEnd(entry: joined.count - 1, offset: joined[joined.count - 1].line.utf8.count,
                                  line: line, isBreak: true))
            lineJoined?(joined.count - 1, joined[joined.count - 1].line.utf8.count, line + 1)
            joined[joined.count - 1].line += Self.hardBreakJoin + paragraphLine(text, first: false, quoteBody: quoteBody)
        }
        // How far the open paragraph's lines were read for a table's start
        // (`holdsTable`): each line once, however many `===` follow.
        var tableScan = (first: -1, next: 0, found: false)
        /// Whether a table starts inside the paragraph `lines[first..<end]`,
        /// header and separator rows both in it, as the block loop reads a
        /// table (`MarkdownBlockParser.startsTable`): a body draws a table as
        /// its text, so an underline under it makes no heading — `---` is a
        /// rule there, `===` text (else
        /// `> | a | b |⏎> |---|---|⏎> ---` was a heading of the whole table,
        /// Contents entry and all).
        func holdsTable(from first: Int, to end: Int) -> Bool {
            if tableScan.first != first { tableScan = (first, first, false) }
            while !tableScan.found, tableScan.next + 1 < end {
                tableScan.found = MarkdownBlockParser.startsTable(lines, at: tableScan.next)
                tableScan.next += 1
            }
            return tableScan.found
        }

        for (index, line) in lines.enumerated() {
            let breaksAfterBackslash = backslashBreak
            backslashBreak = false
            let droppedBefore = droppedWhiteSpace
            droppedWhiteSpace = nil
            if inBlock {
                // The block's code: no line of the join (`fencesAreBlocks`).
                if fences.closes[index] { inBlock = false }
                continue
            }
            // The line's end is inside a code span (`codeLineEnds`): its
            // trailing characters are code, and it ends in no break.
            let endInCode = !codeLineEnds.isEmpty && codeLineEnds.contains(index)
            if quoteBody, index > 0, fences.closes[index - 1] {
                // The fenced block is over at its closing line (CommonMark):
                // this line goes on with nothing — a paragraph, an item
                // (`2. b` too) or a block starts here, as the quote's
                // `QuoteTip` reads it (the block loop, the definitions
                // pre-pass), never more of the code's line.
                openParagraph = false
                inParagraph = false
                inPlainParagraph = false
            }
            var kind = classify(line)
            if let headingLine, kind == .paragraph, Self.startsWithHash(line),
               MarkdownBlockParser.atxHeading(line, contentColumn: nesting.contentColumn(owning: line)) != nil {
                // An ATX heading at the text of the item the line is in.
                kind = .structural
                headingLine(index)
            } else if let headingLine, kind == .structural, Self.startsWithHash(line),
                      MarkdownBlockParser.atxHeading(line) != nil {
                headingLine(index)
            }
            // The page's reading of an HTML line (`readsHTML`): asked of a
            // paragraph line that starts with `<` within three columns, that
            // no item owns, outside every raw-text block and every block of
            // the body. A line an item owns is read as before: the page goes
            // on with the item's text across most of them (review F3), and
            // parted there, a wrapper's tag lost its partner (`> - a⏎>
            // <div>⏎>   text⏎>   </div>` drew "</div>").
            var brokeAbove = htmlBroke
            htmlBroke = false
            var shape: QuotedHTMLShape?
            // A layout line read as before (an item owns it, or it is inside
            // a layout paragraph left open): the blocks before its last the
            // page parts it into (`spacingBlocks`).
            var asBeforeLeading: [String] = []
            // A layout line no item owns read on into the paragraph above
            // (K12): its lone openers go, as the page's (`withoutLoneOpeners`).
            var layoutLineReadOn = false
            if readsHTML {
                if let tag = rawTextTag {
                    if MarkdownBlockParser.closesRawText(line, tag: tag) { rawTextTag = nil }
                } else if kind == .paragraph, !(quoteBody && fences.opens[index]), standIns?[index] != true,
                          Self.leadsWithTag(line) {
                    #if DEBUG
                    quotedHTMLLineTestsForTesting.add()
                    #endif
                    if let tag = MarkdownBlockParser.rawTextOpener(line) {
                        rawTextTag = tag
                    } else if nesting.contentColumn(owning: line) == 0 {
                        shape = quotedHTMLShape(lines, at: index)
                    } else if Self.mayHoldBlocksSideBySide(line),
                              case .layoutText(_, let leading)? = quotedHTMLShape(lines, at: index) {
                        asBeforeLeading = leading
                    }
                }
                if shape != nil, shape != .closingWrapper, openParagraph || inParagraph,
                   ledByHTML == joined.count - 1, ledByLayoutText {
                    // Inside the text a layout line opened and did not close
                    // (`<p>Hello⏎<h2>T</h2>⏎</p>`): read as before, so its
                    // tags keep their partners (K12) — parted, both showed.
                    if case .layoutText(_, let leading)? = shape {
                        asBeforeLeading = leading
                        layoutLineReadOn = true
                    }
                    shape = nil
                }
                if let lead = wrapperLead {
                    wrapperLead = nil
                    if kind == .paragraph, shape == nil, !(quoteBody && fences.opens[index]), standIns?[index] != true {
                        // Paragraph text joins it below: the wrapper leads it.
                        htmlLine?(lead.index, .wrapperLead(ids: lead.ids))
                    } else {
                        // Nothing joins it (a blank line, a block, an item,
                        // another HTML line): no line, as on the page.
                        htmlLine?(lead.index, .hidden(ids: lead.ids))
                        brokeAbove = true
                        openParagraph = false
                        inParagraph = false
                        inPlainParagraph = false
                    }
                }
            }
            let markers = kind == .listItem ? itemMarkers(line) : []
            let leavesParagraph = kind == .listItem && nesting.itemLeavesParagraph(line)
            if let headingLine, inParagraph, emptyItemColumn == nil, !(quoteBody && fences.opens[index]),
               standIns?[index] != true, let underline = MarkdownBlockParser.SetextUnderline(line),
               underline.underlines(ownerColumn: nesting.openParagraphColumn),
               !nesting.paragraphIsHTML, !(inPlainParagraph && afterLayoutCloser == joined.count - 1),
               !MarkdownBlockParser.takesHTMLLine(lines, at: index - 1),
               !(joined.last.map { holdsTable(from: $0.first, to: index) } ?? false) {
                // A Setext underline under the open paragraph: a line of its
                // own, the paragraph's heading (`bodyLine`) — an item's first
                // paragraph its heading row, the item goes on. Not under an
                // HTML block's text (`ListNesting.paragraphIsHTML`, the
                // page's rule: `> text⏎> <hr>⏎> ===` is the text "text <hr>
                // ===", `---` there a rule), nor right after a line the
                // page's HTML branches take (`takesHTMLLine`: `<br>`,
                // `</div>`, `<details>`), which the page never underlines:
                // there it is more text, or a rule. Nor under a
                // table (`holdsTable`).
                if inPlainParagraph {
                    nesting.block(startingAt: line)
                } else {
                    nesting.headingEndsParagraph()
                }
                headingLine(index)
                joined.append((line, index))
                openParagraph = false
                inPlainParagraph = false
                inParagraph = false
                continue
            }
            if quoteBody, fences.opens[index] {
                // A fence opening is no paragraph continuation (CommonMark:
                // it interrupts a paragraph, and short of an item's text
                // column it ends the item, as the document's block loop
                // reads `- a⏎```⏎code⏎```` too): it starts its own line —
                // the quote's fenced block, drawn as its code span with the
                // lines it takes — and ends the items it does not reach.
                nesting.block(startingAt: line)
                emptyItemColumn = nil
                if fencesAreBlocks {
                    // The block: its opening line stands for it, nothing
                    // joins it, and the join goes on after its closing line.
                    joined.append((line, index))
                    inPlainParagraph = false
                    inParagraph = false
                    openParagraph = false
                    // Every line after an opening is its block's, up to its
                    // closing line or the body's end (`quoteBodyFences`) —
                    // none when the opening is its last (indented code of
                    // one line, 1.17).
                    inBlock = index + 1 < lines.count && !fences.closes[index]
                    continue
                }
                var text = line
                while !endInCode, text.last == " " || text.last == "\t" { text.removeLast() }
                joined.append((paragraphLine(text, first: true, quoteBody: quoteBody), index))
                inPlainParagraph = true
                inParagraph = true
                openParagraph = endInCode || !endsWithHardBreak(line)
                if openParagraph, text.utf8.count < line.utf8.count { droppedWhiteSpace = index }
                continue
            }
            if let standIns, standIns[index] {
                // A formula paragraph's line: read by the nesting as any line
                // (`ListNesting.read`, as `QuotedBodyLists` reads it: a `$$`
                // line starts a block, as the page's math branch reports it),
                // no line of the join. Never as paragraph text: `> - a⏎>
                // $$x$$⏎> b⏎> ---` went on with the item's paragraph past
                // the formula, so `---` reached no paragraph of its own and
                // drew a rule under "b", where the page ends the item at the
                // formula and draws the heading "b".
                nesting.read(line, sourceLine: index)
                emptyItemColumn = nil
                openParagraph = false
                inParagraph = false
                inPlainParagraph = false
                continue
            }
            // A layout line with text: a paragraph starts on it (below),
            // parted from the one above; true, it ends with the line.
            // `layoutLeading`: the blocks before its last (`parted`).
            var layoutParagraphEndsAfter: Bool?
            var layoutLeading: [String] = []
            if let shape {
                // Each ends the paragraph above, as on the page (a container
                // line, a heading or the image path's wrapper is a row
                // boundary there), and the nesting reads it as the page's.
                let paragraphWasOpen = openParagraph || inParagraph
                openParagraph = false
                inParagraph = false
                inPlainParagraph = false
                emptyItemColumn = nil
                var text = line
                while text.last == " " || text.last == "\t" { text.removeLast() }
                switch shape {
                case .layoutText(let endsAfter, let leading):
                    _ = nesting.containerLine(line, sourceLine: index, endsInText: true, isLayoutLine: true)
                    layoutParagraphEndsAfter = endsAfter
                    layoutLeading = leading
                case .heading(let level, let title, let id):
                    nesting.block(startingAt: line)
                    htmlLine?(index, .heading(level: level, title: title, id: id))
                    joined.append((line, index))
                    continue
                case .rule:
                    // `endsInText`: the HTML block `<hr>` opens goes on to the
                    // blank line, so no underline below it makes a heading
                    // (`<hr>⏎text⏎===` is the rule and "text ===").
                    _ = nesting.containerLine(line, sourceLine: index, endsInText: true, isLayoutLine: false)
                    htmlLine?(index, .rule)
                    joined.append((line, index))
                    continue
                case .openingWrapper(let ids):
                    // It starts the next paragraph, which a closing wrapper
                    // below may end with its partner; hidden if nothing joins
                    // it (`wrapperLead`). Its line end is no hard break: the
                    // page draws none after a wrapper.
                    nesting.block(startingAt: line)
                    joined.append((paragraphLine(text, first: true, quoteBody: quoteBody), index))
                    wrapperLead = (index, ids)
                    ledByHTML = joined.count - 1
                    ledByLayoutText = false
                    openParagraph = true
                    inParagraph = true
                    inPlainParagraph = true
                    continue
                case .closingWrapper:
                    // The end of a paragraph a wrapper or a layout line led:
                    // more of it, so the pair closes in its text, then the
                    // paragraph ends. Any other: no line.
                    nesting.block(startingAt: line)
                    if paragraphWasOpen, ledByHTML == joined.count - 1 {
                        joinSoftly(text, of: index, dropped: droppedBefore)
                        if ledByLayoutText { afterLayoutCloser = joined.count }
                    } else {
                        htmlLine?(index, .hidden(ids: []))
                        joined.append((line, index))
                    }
                    htmlBroke = true
                    continue
                }
            }
            if layoutParagraphEndsAfter != nil {
                // The nesting has read it (`ListNesting.containerLine`).
            } else if kind != .structural {
                _ = nesting.text(line, sourceLine: index, isRule: false, markers: markers)
            } else if isBlankLine(line) {
                nesting.blank()
            } else if isThematicBreak(line) {
                _ = nesting.text(line, sourceLine: index, isRule: true, markers: [])
            } else {
                nesting.block(startingAt: line)
            }
            let awaitingText = emptyItemColumn
            emptyItemColumn = nil
            guard kind != .structural else {
                joined.append((line, index))
                openParagraph = false
                inPlainParagraph = false
                inParagraph = false
                continue
            }
            // A quote's or an alert's line that is an HTML block ending on
            // that line (`<pre>x</pre>`, `ListNesting.text`): a line of its
            // own — the paragraph above ends before it (an empty item's first
            // content stays on its marker's line) — and nothing goes on with
            // it, so no underline under it or two lines on takes its tag into
            // a heading, as on the page.
            let endsHTMLBlock = quoteBody && nesting.endedHTMLBlockOnItsLine
            if endsHTMLBlock, !(awaitingText.map { MarkdownBlockParser.indentColumns(line) >= $0 } ?? false) {
                openParagraph = false
                inParagraph = false
            }

            let hardBreak = !endInCode && endsWithHardBreak(line)
            var read = asBeforeLeading.isEmpty ? line : Self.spacingBlocks(line, leading: asBeforeLeading)
            // Not where a code span from the line above goes on: there it is
            // code (the page's HTML block would have ended the paragraph).
            // Not for a reader writing the lines back (`lineJoined`,
            // `ReferenceLinks.inlined`): a line written back without its
            // openers lost them, and their ids, for every later reader.
            if layoutLineReadOn, lineJoined == nil, !codeLineEnds.contains(index - 1) {
                var ids: [String] = []
                // A later block's `id` is no target on the page either.
                read = Self.withoutLoneOpeners(read, leading: asBeforeLeading,
                                               closedBelow: { closerAbove(blankLine: $0, from: index + 1) }) {
                    if asBeforeLeading.isEmpty, let id = HTMLBlockSyntax.layoutTag($0)?.id { ids.append(id) }
                }
                if !ids.isEmpty, var parted = partedParagraph, parted.index == joined[joined.count - 1].first {
                    parted.laterIds += ids
                    partedParagraph = parted
                    htmlLine?(parted.index, .parted(leading: parted.leading, laterIds: parted.laterIds))
                }
            }
            var text = read
            while !endInCode, text.last == " " || text.last == "\t" { text.removeLast() }
            // The break is the backslash itself (the line ends in it, no white
            // space after): kept until a line of the paragraph follows. After
            // white space it is a literal `\` before a two-space break.
            let endsInBackslashBreak = hardBreak && line.hasSuffix("\\")
            /// The joined line before goes on after its hard break: a
            /// backslash break's backslash comes off.
            func continueAfterBreak() {
                if breaksAfterBackslash, joined[joined.count - 1].line.hasSuffix("\\") {
                    joined[joined.count - 1].line.removeLast()
                }
            }

            if kind == .paragraph, let column = awaitingText, MarkdownBlockParser.indentColumns(line) >= column {
                // The empty item's first text: on the marker's line, the
                // item's own paragraph from here on.
                joinSoftly(text, of: index, dropped: nil)
                inPlainParagraph = false
                itemColumn = column
                paragraphItemLine = nil
            } else if kind == .listItem, let outer = markers.first {
                // A plain paragraph takes every empty item and every item it
                // may not be interrupted by, unless the line is outside the
                // paragraph's item (`leavesParagraph`).
                let isText = leavesParagraph ? false : outer.isEmpty
                    ? emptyItemContinuesParagraph(indent: outer.column, inParagraph: inParagraph,
                                                  ownerColumn: inPlainParagraph ? 0 : itemColumn)
                    // CommonMark: only a bullet or an ordered item numbered 1
                    // may interrupt a paragraph. `1984. A year` after
                    // paragraph text is more of that text — drawn, copied and
                    // searched as such — and so is `2. b` inside an item's
                    // own paragraph (`1. a⏎   2. b` is "a 2. b": a nested
                    // list would interrupt it; else a nested
                    // item). Left of that item's text it is the next item;
                    // after an item whose text is a block that ends on its
                    // line (`1. > q`, `1. ***`) it nests, as `ListNesting`
                    // reads it.
                    : (inPlainParagraph || (inParagraph && outer.column >= itemColumn))
                        && !canInterruptParagraph(line)
                        && (inPlainParagraph || !itemTextEndsBlock())
                if isText {
                    if openParagraph {
                        joinedParagraphLine(line)
                        joinSoftly(text, of: index, dropped: droppedBefore)
                    } else if inParagraph {
                        joinedParagraphLine(line)
                        // After a hard break: the next line of the SAME
                        // paragraph, still text, its leading white space
                        // dropped (`paragraphLine`).
                        continueAfterBreak()
                        joinAfterBreak(text, ending: index - 1)
                    } else {
                        joined.append((paragraphLine(text, first: false, quoteBody: quoteBody), index))
                    }
                } else {
                    joined.append((text, index))
                    inPlainParagraph = false
                    let innermost = markers.last ?? outer
                    itemColumn = innermost.contentColumn
                    paragraphItemLine = line
                    if let headingLine, MarkdownBlockParser.atxHeading(String(line[innermost.contentStart...])) != nil {
                        // A heading row: no paragraph, no lazy line after it.
                        nesting.headingEndsParagraph()
                        headingLine(index)
                        inParagraph = false
                        openParagraph = false
                        continue
                    }
                    if innermost.isEmpty {
                        // No paragraph: no lazy line, and trailing spaces on
                        // the marker are no hard break.
                        emptyItemColumn = innermost.contentColumn
                        inParagraph = false
                        openParagraph = false
                        continue
                    }
                }
            } else if openParagraph {
                joinedParagraphLine(line)
                joinSoftly(text, of: index, dropped: droppedBefore)
            } else if inParagraph {
                joinedParagraphLine(line)
                // A line after a hard break is more of the SAME paragraph: an
                // item's stays the item's, so `2. b` after it is the next
                // item (GitHub), not text (`ListNesting` reads it so too).
                // Its leading white space is no text, and it is text whatever
                // it starts with (`paragraphLine`): the parser's cut may
                // start a row with it, which `renderLine` reads (`␣␣␣␣# x`
                // is no heading there).
                continueAfterBreak()
                joinAfterBreak(text, ending: index - 1)
            } else {
                // A paragraph's leading white space is not its text.
                joined.append((paragraphLine(text, first: true, quoteBody: quoteBody), index))
                inPlainParagraph = true
                // Parted from the paragraph above by an HTML boundary.
                if layoutParagraphEndsAfter != nil {
                    partedParagraph = (index, layoutLeading, [])
                    htmlLine?(index, .parted(leading: layoutLeading, laterIds: []))
                } else if brokeAbove {
                    htmlLine?(index, .breaksBefore)
                }
            }
            inParagraph = !endsHTMLBlock
            openParagraph = !hardBreak && !endsHTMLBlock
            backslashBreak = endsInBackslashBreak && !endsHTMLBlock
            if endsHTMLBlock { inPlainParagraph = false }
            droppedWhiteSpace = openParagraph && text.utf8.count < read.utf8.count ? index : nil
            if let endsAfter = layoutParagraphEndsAfter {
                if endsAfter {
                    // Its tags close all it opened (`<p>one</p>`): the page's
                    // close event ends the paragraph, the next line starts one.
                    openParagraph = false
                    inParagraph = false
                    inPlainParagraph = false
                    backslashBreak = false
                    droppedWhiteSpace = nil
                    htmlBroke = true
                } else {
                    // A closing wrapper below may end it with its partner.
                    ledByHTML = joined.count - 1
                    ledByLayoutText = true
                }
            }
        }
        // An opening wrapper at the body's end leads nothing.
        if let lead = wrapperLead { htmlLine?(lead.index, .hidden(ids: lead.ids)) }

        return joined
    }

    /// Whether `line` may be a line `quotedHTMLShape` reads: `<` within
    /// three columns (`leadsWithTag`), then a heading tag or a container,
    /// layout or `<hr>` name — the page's own tests, a few bytes and one
    /// lookup, never a lexer.
    private static func mayLeadHTMLBlock(_ line: String) -> Bool {
        leadsWithTag(line) && (MarkdownBlockParser.leadsWithHeadingTag(line)
            || HTMLBlockSyntax.leadsWithContainerOrLayoutName(line.drop(while: { $0 == " " || $0 == "\t" })))
    }

    /// Whether `line` starts with `<` within three columns (spaces and tabs
    /// before it): the byte test every line of a quote's body pays before
    /// the page's HTML readers are asked (`quotedHTMLShape`).
    private static func leadsWithTag(_ line: String) -> Bool {
        var columns = 0
        for byte in line.utf8 {
            switch byte {
            case UInt8(ascii: " "): columns += 1
            case UInt8(ascii: "\t"): columns += 4 - columns % 4
            case UInt8(ascii: "<"): return true
            default: return false
            }
            if columns > 3 { return false }
        }
        return false
    }

    /// Whether an EMPTY item line (`ListMarker.isEmpty`), indented `indent`
    /// columns, is text of the open paragraph rather than an item
    /// (CommonMark: an empty item cannot interrupt a paragraph). Only a
    /// paragraph the line is INSIDE can be interrupted: the line must reach
    /// the content column of the item the paragraph is in (`ownerColumn`;
    /// 0 outside lists, so `text⏎1.` is "text 1."). `- a⏎  1.` is "a 1.";
    /// short of it, the line is the next item — `- a⏎-` two items, and so
    /// is `- a⏎⏎  b⏎1.` after the item's later paragraph (GitHub). The one
    /// rule for `joinSoftBreaksIndexed` and `ListNesting.text`.
    static func emptyItemContinuesParagraph(indent: Int, inParagraph: Bool, ownerColumn: Int) -> Bool {
        inParagraph && indent >= ownerColumn
    }

    private enum LineKind {
        /// Blank, header, or horizontal rule — never joins with anything.
        case structural
        /// Bullet/ordered/task item — always starts its own joined line, but
        /// leaves its paragraph open so following plain lines merge into the
        /// item (CommonMark lazy continuation).
        case listItem
        /// Regular paragraph text — continues an open paragraph, or opens one.
        case paragraph
    }

    /// A bullet, ordered or task list item — `renderLine` renders it as one.
    static func isListItem(_ line: String) -> Bool { classify(line) == .listItem }

    /// CommonMark's blank line: nothing but spaces and tabs — the ONE blank
    /// test of the parser and the renderers. Not "any white space":
    /// `CharacterSet.whitespaces` is every Unicode space separator, so it
    /// counted a line of no-break spaces (U+00A0) blank. Such a line is
    /// paragraph text (how authors write an empty-looking paragraph): after
    /// text it continues the paragraph, alone it is a paragraph of its own;
    /// it never ends a block or separates two.
    static func isBlankLine<S: StringProtocol>(_ line: S) -> Bool {
        line.allSatisfy { $0 == " " || $0 == "\t" }
    }

    /// CommonMark's white space around block and list markers: spaces and
    /// tabs only. A no-break, em or ideographic space before a marker (or
    /// after `#`, a list marker or a rule) leaves the line paragraph text, as
    /// on GitHub; the patterns in `MarkdownTheme` say `[ \t]` for the same
    /// reason. `MarkdownBlockParser.markerLine` trims with it too.
    static let markerWhitespace = CharacterSet(charactersIn: " \t")

    /// What a hard break becomes in its paragraph's joined line: the line
    /// ending itself, the one character no source line holds. The inline pass
    /// draws it as the `<br>` atom (`lineBreak`, U+2028), so a hard break and
    /// a `<br>` are ONE line break — drawn, measured, printed, copied and
    /// searched alike, inside one paragraph at the text column. Being a
    /// line ending, CommonMark's other readers of it hold too: a code span
    /// over it reads a space (`codeSpan`), a formula never spans it
    /// (`InlineMathSegmenter`), emphasis takes it for white space. Not the
    /// `<br>` tag: inside a code span that would be drawn as written.
    static let hardBreakJoin = "\n"

    /// A paragraph line as it is drawn: without the spaces and tabs it was
    /// written with, which are no text (CommonMark strips them; GitHub draws
    /// none; until 1.17 a paragraph written 1-3 spaces in stood about 8 pt
    /// right of its neighbours and a line after a hard break kept them all),
    /// and text whatever it then starts with (`asParagraphLine`: `␣␣␣␣# x`
    /// after a definition is no heading). Which line is indented code the
    /// block parser decided before: what reaches a text row is text.
    /// A quote's body (`quoteBody`) draws no indented code, so there a
    /// paragraph's FIRST line indented four columns or more — GitHub's code
    /// block — stays as it was written. ONE rule for every text row, quote
    /// body and definition the soft-break join reads (`joinSoftBreaksIndexed`).
    static func paragraphLine(_ text: String, first: Bool, quoteBody: Bool) -> String {
        if first && quoteBody && MarkdownBlockParser.indentColumns(text) >= 4 { return text }
        return asParagraphLine(text)
    }

    /// A continuation line's text: CommonMark strips its leading spaces and
    /// tabs, and nothing else (a no-break space is text).
    private static func continuationText(_ text: String) -> String {
        String(text.drop(while: { $0 == " " || $0 == "\t" }))
    }

    /// `line` (an item line that may not interrupt a paragraph) as paragraph
    /// text: an ordered item's delimiter or a bullet backslash-escaped, so
    /// `renderLine` draws `1984. A year` (or an empty `-`) as the characters
    /// it is and never as an item. Any other line is returned as it is.
    /// (An ordered marker is drawn as `n.` whichever delimiter it had, as
    /// GitHub draws both — an HTML list.)
    static func asParagraphText(_ line: String) -> String {
        guard let marker = ListMarker.read(line) else { return line }
        var text = line
        switch marker.kind {
        case .ordered: text.insert("\\", at: line.index(before: marker.end))
        case .bullet: text.insert("\\", at: marker.start)
        }
        return text
    }

    /// `text` as one line of paragraph TEXT whatever it starts with — for
    /// every paragraph line the soft-break join emits (`paragraphLine`) and
    /// for text that is HTML content in the source and reaches the text rows
    /// (the rest of a comment block's last line, text beside `<details>`
    /// tags, a `<summary>` outside a container): every reader of a text row
    /// (`flushTextBuffer`, `joinSoftBreaks`, `renderLine`) would otherwise
    /// make `# x` a heading, `---` a rule, `- x` or `1. x` an item. Leading
    /// white space is dropped (HTML shows none); a block marker's first
    /// character is backslash-escaped, so it is drawn as itself.
    static func asParagraphLine(_ text: String) -> String {
        let line = String(text.drop(while: { $0 == " " || $0 == "\t" }))
        guard let first = line.utf8.first else { return line }
        switch classify(line) {
        case .paragraph:
            return line
        case .listItem where first >= UInt8(ascii: "0") && first <= UInt8(ascii: "9"):
            return asParagraphText(line)
        case .listItem, .structural:
            return "\\" + line
        }
    }

    /// Whether this item line may interrupt a paragraph (CommonMark): a
    /// bullet or task item, or an ordered item numbered 1 (`1.` or `1)`) —
    /// and not an empty one. Any other item line after paragraph text
    /// (`1984. was a year`) continues the paragraph: `joinSoftBreaks` makes
    /// it paragraph text, so it is no item and no block boundary.
    static func canInterruptParagraph(_ line: String) -> Bool {
        guard let marker = listMarker(line), !marker.isEmpty else { return false }
        if case .ordered(let number, _) = marker.kind { return number == 1 }
        return true
    }

    /// A thematic break (`---`, `***`, `___`, also spaced: `* * *`) —
    /// `renderLine` draws it as a rule.
    static func isThematicBreak(_ line: String) -> Bool {
        // `isRuleRun(markerLine(line))` without the trimmed copy: the scan
        // takes trailing spaces and tabs as it takes those between.
        isRuleRun(line[afterLeadingWhitespace(line)...])
    }

    /// `isThematicBreak` where the line's container starts its content at
    /// `containerColumn` (0 at the margin and in a quote's or an alert's
    /// body; an item's content column inside an item): a rule is indented
    /// three columns at most past it (CommonMark). Four or more columns past
    /// it the line is no rule — under paragraph text it goes on with the
    /// paragraph (`c⏎␣␣␣␣***⏎d` is "c *** d", GitHub), without one it is
    /// indented code (`ListNesting.readIndentedCode`). Until 1.17 any indent
    /// was a rule. Asked where the line is first decided — the block loop,
    /// `ListNesting.text`, a quote's body (`MarkdownBlockParser.quoteBody`),
    /// the definitions pre-pass, a footnote's lines, the lazy-line and
    /// paragraph-end tests — which make such a line text
    /// (`indentedRuleAsText`), so every later reader may ask `isThematicBreak`.
    /// `containerColumn` is read only for a line of a rule's shape: most
    /// lines are none, and finding the item a line reaches is not free.
    static func isThematicBreak(_ line: String, containerColumn: @autoclosure () -> Int) -> Bool {
        isThematicBreak(line) && MarkdownBlockParser.indentColumns(line) < containerColumn() + 4
    }

    /// `line` as paragraph text when it has a rule's shape but is no rule
    /// in its container (`isThematicBreak(_:containerColumn:)`), nil for any
    /// other line: its first character backslash-escaped, so every later
    /// reader of the line (the soft-break join, `renderLine`, the row cut,
    /// a quote's body) reads text, and the escape draws nothing (`\***` is
    /// "***"). The indentation stays: indented code and a quote's body read
    /// it as before.
    static func indentedRuleAsText(_ line: String, containerColumn: @autoclosure () -> Int) -> String? {
        guard isThematicBreak(line), MarkdownBlockParser.indentColumns(line) >= containerColumn() + 4 else { return nil }
        var text = line
        text.insert("\\", at: afterLeadingWhitespace(line))
        return text
    }

    /// The index after the spaces and tabs `line` starts with.
    private static func afterLeadingWhitespace(_ line: String) -> String.Index {
        let bytes = line.utf8
        var index = bytes.startIndex
        while index < bytes.endIndex, bytes[index] == UInt8(ascii: " ") || bytes[index] == UInt8(ascii: "\t") {
            bytes.formIndex(after: &index)
        }
        return index
    }

    /// Whether a line WITHOUT its leading spaces and tabs (trailing ones
    /// may stay: the scan takes them as it takes those between) is a
    /// thematic break: three or more of ONE of `*`, `-`, `_`, with any
    /// spaces or tabs between them (`* * *`, `- - -`, `**  **`). The one
    /// rule test: every reader of a rule calls it, before any list-item
    /// test (`isThematicBreak`, `listMarker`, `ListMarker.nested`). The
    /// front-matter fence and the setext underline keep their own checks.
    ///
    /// A hand-written scan over the UTF-8 bytes, not a regular expression:
    /// it is asked about every line that starts with `-` or `*` (every
    /// bullet) and fails at the first other byte, without allocating. The
    /// equivalent regex cost ~40 ms more to open an 11 400-bullet document.
    /// `ListContentTests.testTheRuleScanAnswersAsThePatternDid` pins the
    /// equivalence with that regex.
    static func isRuleRun<S: StringProtocol>(_ trimmed: S) -> Bool {
        var bytes = trimmed.utf8.makeIterator()
        guard let marker = bytes.next(),
              marker == UInt8(ascii: "*") || marker == UInt8(ascii: "-") || marker == UInt8(ascii: "_")
        else { return false }
        var count = 1
        while let byte = bytes.next() {
            if byte == marker {
                count += 1
            } else if byte != UInt8(ascii: " ") && byte != UInt8(ascii: "\t") {
                return false
            }
        }
        return count >= 3
    }

    /// Whether `line`'s first character after its indent is `#` (a byte
    /// scan): only such a line may be an ATX heading.
    private static func startsWithHash(_ line: String) -> Bool {
        line.utf8.first { $0 != UInt8(ascii: " ") && $0 != UInt8(ascii: "\t") } == UInt8(ascii: "#")
    }

    /// Must mirror the dispatch in `renderLine`, or a structural line could
    /// get glued into the paragraph before it. An ATX heading by the
    /// parser's one rule (`MarkdownBlockParser.atxHeading`: up to three
    /// columns in, `##` alone too; a byte scan, it is asked about every line),
    /// so the joining the footnote numbering reads ends a paragraph where the
    /// block loop does (`` `x⏎  ## h [^a]` ``: the reference counts).
    private static func classify(_ line: String) -> LineKind {
        if isBlankLine(line) { return .structural }
        if MarkdownBlockParser.atxHeading(line) != nil { return .structural }
        if isThematicBreak(line) { return .structural }
        if ListMarker.read(line) != nil { return .listItem }
        return .paragraph
    }

    /// The item marker `line` starts with (`ListMarker.read`), nil for a
    /// line that is no item — a thematic break (`- - -`, `* * *`) included,
    /// which is tested first.
    static func listMarker(_ line: String) -> ListMarker? {
        guard let marker = ListMarker.read(line) else { return nil }
        if marker.kind == .bullet, isRuleRun(line[marker.start...]) { return nil }
        return marker
    }

    /// The list item markers `line` opens, outermost first: one for an item
    /// line, more when an item's content starts with another marker (`- - x`,
    /// `1. - x`, `* *`: lists nested on one line, as CommonMark reads them),
    /// none for any other line (a thematic break included). At most
    /// `maxMarkersPerLine`, the deepest level `listLevel` draws; a further
    /// marker is the innermost item's text.
    static func itemMarkers(_ line: String) -> [ListMarker] {
        guard let outer = listMarker(line) else { return [] }
        var markers = [outer]
        while markers.count < maxMarkersPerLine, let next = markers[markers.count - 1].nested(in: line) {
            markers.append(next)
        }
        return markers
    }

    /// See `itemMarkers`: also what keeps a line of 50 000 `- ` (ended by
    /// text, so no rule) linear — each marker scans the rest of the line once
    /// for a rule.
    static let maxMarkersPerLine = 8

    /// Two-plus trailing spaces, or an odd run of trailing backslashes (an
    /// even run is escaped literal backslashes, e.g. `foo\\`).
    static func endsWithHardBreak(_ line: String) -> Bool {
        if line.hasSuffix("  ") { return true }
        return line.reversed().prefix(while: { $0 == "\\" }).count % 2 == 1
    }

    // MARK: - Line Rendering

    /// `marker`: what an ordered item line draws (`orderedMarkers`); nil
    /// for a line rendered without list context, which draws its own
    /// number and hangs under itself. `parent`: the column of the item that
    /// owns a nested item line (nil: none, or no list context). `layout`:
    /// the item line's layout for them, when the caller has it already.
    /// `level`: an item line's depth in the nesting (nil: read from its
    /// indentation).
    private func renderLine(_ line: String, marker: OrderedMarker? = nil, parent: ListItemColumn? = nil,
                            layout: ItemLineLayout? = nil, level: Int? = nil) -> AttributedString {
        // A heading by the parser's one rule (`atxHeading`), as `classify`
        // reads it: closing hashes dropped, up to three columns in.
        if let heading = MarkdownBlockParser.atxHeading(line) {
            return renderHeader(heading.title, level: heading.level)
        }

        // Horizontal rule — before any list reading (`- - -`).
        if Self.isThematicBreak(line) {
            return renderHorizontalRule(leads: true)
        }

        // A list item: bullet, task or ordered, empty too, with the markers
        // nested on it (`itemMarkers`). An ordered marker anywhere on the
        // line is counted by the walk (`orderedMarkers`); the layout puts
        // every marker and the text where they go (`itemLineLayout`).
        let markers = Self.itemMarkers(line)
        if !markers.isEmpty {
            let item = Self.drawnItem(line, markers: markers, level: level)
            return renderItemLine(item, layout: layout ?? itemLineLayout(line, markers: markers, ordered: marker,
                                                                         drawn: item, parent: parent, level: level))
        }

        // Empty line
        if Self.isBlankLine(line) {
            return AttributedString("\n")
        }

        // Regular paragraph
        return renderBodyLine(line, .paragraph)
    }

    /// What an item line draws without list context, from its markers
    /// (`itemMarkers`, outermost first).
    struct DrawnItem {
        /// Each marker as drawn: the first with the line's indent spaces
        /// (`"    • "`, `"1. "`), a nested one without (`"• "`, `"2. "`); a
        /// task's box (`"☐ "`, `"☑ "`) in place of its bullet. An ordered
        /// marker shows its own number here (`orderedMarkers` counts).
        var glyphs: [String]
        /// The innermost item's text: from `ListMarker.textStart` (a task's:
        /// after the box and its white space), trailing white space dropped.
        /// Empty for an empty item.
        let text: String
        /// A task item (the innermost marker): whether it is checked.
        let task: Bool?
    }

    /// `markers`: `itemMarkers(line)`, at least one. `level`: the line's list
    /// level (its depth in the nesting, `listLevel(depth:)`); nil reads it
    /// from the indentation (`listLevel(for:)`).
    static func drawnItem(_ line: String, markers: [ListMarker], level: Int? = nil) -> DrawnItem {
        let end = trailingWhitespaceStart(line)
        var glyphs: [String] = []
        glyphs.reserveCapacity(markers.count)
        for (index, marker) in markers.enumerated() {
            let lead = index == 0 ? indentSpaces(level ?? listLevel(for: line[..<marker.start])) : ""
            if index == markers.count - 1, marker.kind == .bullet, let task = taskBox(line, after: marker) {
                glyphs.append(lead + (task.checked ? "☑ " : "☐ "))
                return DrawnItem(glyphs: glyphs, text: String(line[task.text..<max(task.text, end)]), task: task.checked)
            }
            switch marker.kind {
            case .bullet: glyphs.append(lead + "• ")
            case .ordered(let number, _): glyphs.append(lead + "\(number). ")
            }
        }
        let start = markers.last?.textStart ?? end
        return DrawnItem(glyphs: glyphs, text: start < end ? expandingLeadingTabs(line, from: start, to: end) : "",
                         task: nil)
    }

    /// `line[start..<end]` (an item's drawn text) with the tabs in its
    /// leading white space turned into the spaces they stand for (tab stops
    /// every 4 columns, counted from the line's start, CommonMark): a raw tab
    /// would jump to the text view's own tab stop (`-⇥⇥x`). Only text
    /// indented five or more columns after its marker starts with white
    /// space here (`ListMarker.textStart`), and keeps it.
    private static func expandingLeadingTabs(_ line: String, from start: String.Index,
                                             to end: String.Index) -> String {
        let bytes = line.utf8
        let space = UInt8(ascii: " "), tab = UInt8(ascii: "\t")
        var index = start
        var hasTab = false
        while index < end, bytes[index] == space || bytes[index] == tab {
            if bytes[index] == tab { hasTab = true }
            bytes.formIndex(after: &index)
        }
        guard hasTab else { return String(line[start..<end]) }
        var column = 0
        var position = bytes.startIndex
        while position < start {
            column += bytes[position] == tab ? 4 - column % 4 : 1
            bytes.formIndex(after: &position)
        }
        var spaces = 0
        while position < index {
            spaces += bytes[position] == tab ? 4 - (column + spaces) % 4 : 1
            bytes.formIndex(after: &position)
        }
        return String(repeating: " ", count: spaces) + line[index..<end]
    }

    /// A task item's box after a bullet `marker` (`- [ ] text`, `* [x] text`:
    /// white space, `[`, a space or `x`/`X`, `]`, white space, then the
    /// text, as the task pattern until 1.16 read it; `ListMarkerTests` keeps
    /// that pattern as the oracle): whether it is checked and where its text
    /// starts. `- [ ]` alone is a bullet whose text is "[ ]" (GitHub).
    private static func taskBox(_ line: String, after marker: ListMarker) -> (checked: Bool, text: String.Index)? {
        guard !marker.isEmpty else { return nil }
        let bytes = line.utf8
        var index = marker.contentStart
        func next() -> UInt8? {
            guard index < bytes.endIndex else { return nil }
            defer { bytes.formIndex(after: &index) }
            return bytes[index]
        }
        guard next() == UInt8(ascii: "["), let state = next(),
              state == UInt8(ascii: " ") || state == UInt8(ascii: "x") || state == UInt8(ascii: "X"),
              next() == UInt8(ascii: "]"),
              let gap = next(), gap == UInt8(ascii: " ") || gap == UInt8(ascii: "\t") else { return nil }
        while index < bytes.endIndex, bytes[index] == UInt8(ascii: " ") || bytes[index] == UInt8(ascii: "\t") {
            bytes.formIndex(after: &index)
        }
        return (state != UInt8(ascii: " "), index)
    }

    /// Where the text of a task item line starts — after the box of its
    /// last marker, when that is a bullet (`drawnItem`'s rule) — nil for any
    /// other line. Read on the source line, before inline Markdown, as the
    /// document draws the box before the inline pass reads the text after
    /// it: a quote's references, inlined ahead of the renderer
    /// (`ReferenceLinks.inlined(quoteBody:)`), skip it the same way, so
    /// `[x]: url` never turns a box into a link.
    static func taskTextStart(_ line: String) -> String.Index? {
        guard let last = itemMarkers(line).last, last.kind == .bullet else { return nil }
        return taskBox(line, after: last)?.text
    }

    /// Where the spaces and tabs `line` ends with start (its end when none).
    private static func trailingWhitespaceStart(_ line: String) -> String.Index {
        let bytes = line.utf8
        var index = bytes.endIndex
        while index > bytes.startIndex {
            let before = bytes.index(before: index)
            guard bytes[before] == UInt8(ascii: " ") || bytes[before] == UInt8(ascii: "\t") else { break }
            index = before
        }
        return index
    }

    // MARK: - Block Renderers

    /// A heading's title as shown: a Setext title keeps its paragraph's line
    /// breaks (`MarkdownBlockParser.setextTitle`) and each reads as a space,
    /// like a soft break in a paragraph — in the heading, the Contents
    /// sidebar and search alike.
    static func shownHeadingTitle(_ title: String) -> String {
        title.replacingOccurrences(of: "\n", with: " ")
    }

    /// The text GitHub takes a heading's id from: the rendered title with a
    /// Setext title's line breaks KEPT — the slug drops them (`Alpha⏎Beta`
    /// is `alphabeta`), where the space shown would be a `-`.
    /// A footnote reference counts as its number in ASCII digits: GitHub's
    /// slug reads the heading's text, `Note<sup>1</sup>` is `note1`, and the
    /// superscript digit drawn here is not a word character for the slug.
    /// Formulas are NOT atoms here (`formulasDisabled`): GitHub finds math
    /// after its inline pass and takes the id from that pass's text, so
    /// `# $(a)_n + x_{i}$` is `an--xi` there although QuickMD shows (and
    /// Contents lists) the formula. An inline HTML comment is no text, but
    /// the spaces around it stay (`commentSpacesKept`), as in GitHub's id.
    func headingAnchorText(_ title: String) -> String {
        var githubText = self
        githubText.formulasDisabled = true
        githubText.commentSpacesKept = true
        // A heading's id never depends on the interface language.
        githubText.imagePlaceholderWords = ImagePlaceholderWords.anchorText
        // Without a key's air: it cuts a note's number before the key in two.
        let attributed = KeyCap.printed(githubText.renderInlineFormatting(title))
        var text = ""
        for run in attributed.runs {
            if let number = run[FootnoteNumberAttribute.self] {
                text += String(number)
            } else {
                text += String(attributed[run.range].characters)
            }
        }
        return text
    }

    func renderHeader(_ text: String, level: Int) -> AttributedString {
        boldLook(renderInlineFormatting(Self.shownHeadingTitle(text)), size: headerFontSize(level: level), recolors: true)
    }

    /// A BOLD CONTEXT — a heading title, a definition-list term — is bold
    /// throughout, like an emphasis over all of it, and follows the same
    /// switch (`emphasisKeepsContentLook`); the one function for both:
    /// - on (1.15): each run keeps its look and gains bold at `size` — code
    ///   stays monospaced on its chip at 13/14 of `size` (the body ratio), a
    ///   footnote number at 11/14, italic stays italic, colours stay (a link
    ///   keeps the link colour);
    /// - off: everything in the bold body font at `size`, and in the text
    ///   colour when `recolors` (headings did, terms did not — before 1.15).
    /// Only attributes change, never the characters: ids, Contents and
    /// search read the same text either way. A sub- or superscript
    /// (`ScriptAttribute`) stays one, measured in `size`: its smaller font
    /// and its offset.
    private func boldLook(_ title: AttributedString, size: CGFloat, recolors: Bool) -> AttributedString {
        guard Self.emphasisKeepsContentLook else {
            var result = AttributedString()
            for run in title.runs {
                var piece = AttributedString(title[run.range])
                let script = run[ScriptAttribute.self]
                piece.setDualFont(size: size * (script?.place.sizeFactor ?? 1), bold: true, fonts: theme.fonts)
                if let script { piece.setDualScript(ScriptRun(place: script.place, base: size)) }
                if recolors { piece.setDualForeground(theme.textColor) }
                result.append(piece)
            }
            return result
        }
        var result = AttributedString()
        for run in title.runs {
            var piece = AttributedString(title[run.range])
            let isCode = run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil
            let ratio: CGFloat = isCode ? 13.0 / 14.0 : run[FootnoteNumberAttribute.self] != nil ? 11.0 / 14.0 : 1
            let script = run[ScriptAttribute.self]
            // A slant synthesized for a family without italics counts too.
            let italic = run.appKitFont.map(DocumentFonts.isItalic) ?? false
            piece.setDualFont(size: size * ratio * (script?.place.sizeFactor ?? 1), bold: true, italic: italic,
                              monospaced: isCode, fonts: theme.fonts)
            if let script { piece.setDualScript(ScriptRun(place: script.place, base: size)) }
            result.append(piece)
        }
        if title.runs.contains(where: { $0[KeyCapAttribute.self] != nil }) { KeyCap.setAir(in: &result) }
        return result
    }

    /// A footnote's text (`renderInline` output) at the footnote list's size,
    /// 12 pt × zoom: every run keeps its own look at 12/14 of the size the
    /// inline pass gave it — bold, italic (a synthesized slant too), a code
    /// span monospaced at 13/14 of the list's size on its chip, a footnote
    /// number at 11/14 — as a paragraph's runs keep theirs at 14 pt. Until
    /// 1.17 the whole note was set in the plain body font (since 1.7), so
    /// `*important*`, `**bold**` and code faces were gone. Fonts only:
    /// characters, links and colours are untouched. A formula's run is
    /// tagged with the note's size (`FormulaTextSizeAttribute`): its formula
    /// is typeset to match the note (v1.17), not the body; and drawn in
    /// the note's ink (`FormulaTextInkAttribute`: the run's own colour, the
    /// secondary one the list gives the note).
    func footnoteLook(_ text: AttributedString) -> AttributedString {
        let ratio = scaled(12) / scaled(14)
        var result = AttributedString()
        for run in text.runs {
            var piece = AttributedString(text[run.range])
            let isCode = run[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] != nil
            let font = run.appKitFont
            let size = font.map { $0.pointSize * ratio } ?? scaled(12)
            if let font {
                let traits = font.fontDescriptor.object(forKey: .traits) as? [NSFontDescriptor.TraitKey: Any]
                let bold = font.fontDescriptor.symbolicTraits.contains(.bold)
                    || (traits?[.weight] as? CGFloat ?? 0) >= NSFont.Weight.semibold.rawValue
                piece.setDualFont(size: size, bold: bold, italic: DocumentFonts.isItalic(font),
                                  monospaced: isCode, fonts: theme.fonts)
            } else {
                piece.setDualFont(size: size, monospaced: isCode, fonts: theme.fonts)
            }
            if run[InlineFormulaAttribute.self] != nil || run[DisplayMathAttribute.self] != nil {
                piece[FormulaTextSizeAttribute.self] = size
                // And the note's ink: the colour its text is given next.
                piece[FormulaTextInkAttribute.self] = true
            }
            // A sub- or superscript's offset, measured in the note's size.
            if let script = run[ScriptAttribute.self] {
                piece.setDualScript(ScriptRun(place: script.place, base: script.base * ratio))
            }
            result.append(piece)
        }
        if text.runs.contains(where: { $0[KeyCapAttribute.self] != nil }) { KeyCap.setAir(in: &result) }
        return result
    }

    /// Point size of a level-`level` heading at this renderer's scale.
    func headerFontSize(level: Int) -> CGFloat {
        let sizes: [CGFloat] = [32, 26, 22, 18, 16, 14]
        // Safety guard: ensure level is within bounds to prevent crash
        let safeLevel = max(1, min(level, 6))
        return scaled(sizes[safeLevel - 1])
    }

    /// The AppKit font `renderHeader` sets on a heading's text (the same
    /// `DocumentFonts.appKit` call `setDualFont(bold: true)` makes; code spans
    /// and footnote numbers are smaller, italic runs keep their slant).
    /// `HeadingBlockView` aligns its copy button to this font's first
    /// baseline; read here rather than back from the AttributedString run.
    func headerAppKitFont(level: Int) -> NSFont {
        theme.fonts.appKit(size: headerFontSize(level: level), weight: .bold)
    }

    /// Inline-renders a quoted body — a blockquote or a GFM alert — into ONE
    /// AttributedString: soft breaks joined first (a single newline inside a
    /// quote paragraph reads as a space, CommonMark), then each remaining line
    /// inline-rendered and joined with newlines. A blank line becomes a single
    /// space so it still occupies a line.
    ///
    /// Shared by `BlockquoteView`, `AlertBlockView` and `BlockHeightMeasurer`:
    /// the measured string has to be the rendered string, character for
    /// character, or the row height is wrong.
    ///
    /// A paragraph that is only `$$…$$` formulas (`quotedBodyLines`) becomes
    /// one line per formula: its source on one line, tagged with
    /// `DisplayMathAttribute`, which `BlockTextConverter.makeMathString`
    /// typesets as a display formula.
    ///
    /// The lines are `renderedQuotedBodyLines`', which print draws one by
    /// one: a list line is drawn as a list line outside a quote (1.17), a
    /// fenced block as its code lines on a box (`quotedCode`, 1.17), a
    /// thematic break as the dash rule (`QuotedBodyLine.rule`, 1.17).
    ///
    /// `tables`: what a table's stand-in line holds (`QuotedTableStandIn`):
    /// its cells for a reader of the rendered body (Find, footnote links),
    /// one carrier character for a body that goes straight into the
    /// converter (`BlockTextConverter.quotedBody`), whose splice replaces the
    /// stand-in whole — the converted string is the same either way.
    func renderQuotedBody(_ content: String, tables: QuotedTableStandIn = .cells) -> AttributedString {
        var result = AttributedString()
        let lines = quotedBodyRows(content, tables: tables)
        for (index, line) in lines.enumerated() {
            result.append(line.text)
            if index < lines.count - 1 {
                result.append(AttributedString("\n"))
            }
        }
        return result
    }

    /// Every shown line of a quote or alert body (`quotedBodyLines`) and how
    /// it is drawn — screen, measurer and search (`renderQuotedBody`) and
    /// print (`PrintableBlockquoteView`, `PrintableAlertView`) alike: a blank
    /// line as one space, a display formula as its tagged source, a line of
    /// text as inline Markdown — unless the body holds list lines.
    ///
    /// A list inside a quote or an alert is drawn as a list outside one
    /// (1.17; until then its lines showed "- [ ]", "- " and the typed
    /// numbers): an item line with its marker counted and hung by
    /// `orderedMarkers`, a bullet or a task box, its text at the item's
    /// column (`listItemColumn`), an item's later paragraph at that text —
    /// the same `ListLayout` the document's rows use, fed by the same
    /// nesting (`ListNesting.read`, one pass over the body's lines). Which
    /// lines are items is the soft-break join's decision, the document's own
    /// rule (`joinSoftBreaksIndexed`: only a bullet or `1.` with text
    /// interrupts a paragraph; `2. x` or an empty `-` after paragraph text
    /// is more of that text). What only looks like an item stays the text it
    /// was: a line inside a fenced block of the body (`fenceOpening` /
    /// `closesFence`, as the parser's `QuoteTip` reads the quote's fences),
    /// a code span, `-x`. Every other line is the quote text it always was.
    func renderedQuotedBodyLines(_ content: String) -> [(line: QuotedBodyLine, text: AttributedString)] {
        quotedBodyRows(content).map { ($0.line, $0.text) }
    }

    /// `renderedQuotedBodyLines` with, for a display formula under a list
    /// item, that item's column (v1.17): the formula is drawn in the item's
    /// column, as a `$$` block under an item at the top level is — its
    /// line carries the item's text x as its paragraph's indents
    /// (`displayMathLine(_:under:)`), which the converter keeps, so it is
    /// fitted to and centred in that column; print indents it by the item's
    /// characters (`printedQuotedBody`). Until then it was centred on the
    /// quote's whole body.
    private func quotedBodyRows(_ content: String, tables standIn: QuotedTableStandIn = .cells)
        -> [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)] {
        // The ids of HTML lines the body no longer shows (v1.18 K40), by
        // source line: those standing on a line it draws — a heading's own
        // (`> <h2 id="qh">T</h2>`), a wrapper's dropped from the paragraph
        // it leads — are marked there (`markingAnchors`), as the inline pass
        // marked them while the tags were the line's text, so a link lands
        // on that line, not on the quote's top.
        var carried: [Int: [String]] = [:]
        let body = Self.quotedBodyLinesIndexed(content, definitions: inlineDefinitions,
                                               anchors: HTMLAnchors.mayHoldAnchor(content)
                                                   ? { carried[$0, default: []] += $1 } : nil)
        let hasItem = body.lines.contains { entry in
            switch entry.line {
            case .text(let text), .heading(_, _, let text): return Self.isListItem(text)
            default: return false
            }
        }
        let lists = hasItem ? QuotedBodyLists(body, renderer: self) : nil
        // Settings ▸ Spacing: each kind of line takes its `BodyLeading.Kind`
        // where it is drawn — text `.quoteText` (an item's lines theirs,
        // `QuotedBodyLists`), a rule `.rule`, lines of space `.linesOfSpace`;
        // a display formula, a code box (`.code`: exactly Compact's box) and
        // a blank row take no line — the blank row is the paragraph break,
        // one rhythm unit (`quotedParagraphBreak`). A new kind of body line
        // (a heading in a quote: `.heading`, no line) is a new case here,
        // drawn with its kind.
        var headings = 0
        var formulas = 0
        var tables = 0
        var rows: [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)]
        let paragraphBreak = body.lines.contains { $0.line == .blank } ? quotedParagraphBreak() : AttributedString()
        rows = body.lines.enumerated().map { row, entry in
            switch entry.line {
            case .blank:
                return (entry.line, paragraphBreak, nil)
            case .text(let text):
                var shown = lists?.render(row: row, text, renderer: self) ?? quoteTextLine(text)
                if let names = carried[entry.first] { Self.markingAnchors(names, atStartOf: &shown) }
                return (entry.line, shown, nil)
            case .emptyLines(let count):
                return (entry.line, emptyLines(count), nil)
            case .displayMath(let latex):
                formulas += 1
                guard let column = lists?.column(ofRow: row) else { return (entry.line, displayMathLine(latex), nil) }
                return (entry.line, displayMathLine(latex, under: column), column)
            case .code(let lines, let language):
                // A block a list item of the body owns (at its text column)
                // stands at the item's text, as its later paragraph does.
                let column = lists?.column(ofRow: row)
                return (entry.line, quotedCode(lines, language: language, under: column), column)
            case .table(let table):
                // As a code box: at an owning item's text, the box's air
                // between it and the body's lines, none at the body's edge
                // — which the splice decides from what is drawn above and
                // below it (`BlockTextConverter.splicingQuotedTables`), not
                // from the row's index: a row that draws nothing is no line.
                tables += 1
                let column = lists?.column(ofRow: row)
                let air = scaled(BlockLayout.QuotedCode.air)
                return (entry.line, quotedTable(table.headers, table.rows, table.alignments, style: table.style,
                                                under: column, airAbove: air, airBelow: air, standIn: standIn), column)
            case .rule:
                // A rule an item of the body owns runs from the item's text,
                // as outside a quote (`renderItemRule`); else the body's.
                let column = lists?.column(ofRow: row)
                return (entry.line, column.map { renderItemRule(column: $0) } ?? renderHorizontalRule(leads: true), column)
            case .heading(let level, let title, let source):
                // A heading row with its item's marker, a heading an item of
                // the body owns at the item's text, else at the body's —
                // marked with its place (`QuotedHeadingAttribute`).
                defer { headings += 1 }
                if let lists, var shown = lists.renderHeading(row: row, level: level, title: title, source: source,
                                                              renderer: self) {
                    shown.text[QuotedHeadingAttribute.self] = headings
                    if let names = carried[entry.first] { Self.markingAnchors(names, atStartOf: &shown.text) }
                    return (entry.line, shown.text, shown.column)
                }
                var heading = quotedHeading(renderHeader(title, level: level), level: level)
                heading[QuotedHeadingAttribute.self] = headings
                if let names = carried[entry.first] { Self.markingAnchors(names, atStartOf: &heading) }
                return (entry.line, heading, nil)
            }
        }
        if tables > 0 { Self.droppingTablesWithoutCells(&rows, paragraphBreak: quotedParagraphBreak) }
        // A paragraph that draws nothing (#68 F1: `> <b></b>`) is no line,
        // nor is the paragraph break before it (after it, when it opens
        // the body): the body draws as with a comment there, whose lines
        // the parser leaves out of it.
        if rows.contains(where: { row in
            if case .text = row.line { return Self.drawsNothing(row.text) }
            return false
        }) {
            rows = Self.droppingParagraphsThatDrawNothing(rows)
        }
        // A display formula's air first: a heading's reads it.
        if formulas > 0 { spacingQuotedFormulas(&rows) }
        // Seam: the Spacing setting reads a row's kind here (a heading's
        // line keeps the air below, not a Comfortable line).
        if headings > 0 { spacingQuotedHeadings(&rows) }
        return rows
    }

    /// `text` with the anchors `names` marked at its start
    /// (`InlineAnchorAttribute`): on its first run, as the inline pass marks
    /// one — the whole run, so no boundary changes — before the anchors
    /// already marked there.
    private static func markingAnchors(_ names: [String], atStartOf text: inout AttributedString) {
        guard let first = text.runs.first else { return }
        let marked = first[InlineAnchorAttribute.self].map(InlineAnchorAttribute.entries) ?? []
        text[first.range][InlineAnchorAttribute.self] = InlineAnchorAttribute.value([(0, names)] + marked)
    }

    /// `rows` without each text line that draws nothing (`drawsNothing`)
    /// and the paragraph break before it — the one after it when nothing
    /// is kept before it — so a body of `a`, an empty paragraph and `b`
    /// draws `a`, one break, `b`, and one that is only such paragraphs
    /// draws no line at all.
    private static func droppingParagraphsThatDrawNothing(
        _ rows: [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)]
    ) -> [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)] {
        var kept: [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)] = []
        kept.reserveCapacity(rows.count)
        var dropsNextBreak = false
        for row in rows {
            if case .text = row.line, drawsNothing(row.text) {
                if kept.last?.line == .blank {
                    kept.removeLast()
                } else {
                    dropsNextBreak = true
                }
                continue
            }
            if dropsNextBreak {
                dropsNextBreak = false
                if row.line == .blank { continue }
            }
            kept.append(row)
        }
        return kept
    }

    /// `rows` without the tables that show no cell (blank headers and no
    /// rows, `TableTextBuilder.shownCells` empty): such a table draws
    /// nothing and adds no height, in the window and in print — a body's
    /// table is carried by its cells' characters, and this one has none
    /// (the page draws an empty 16 pt box: a box of no band would need a
    /// carrier and a drawing of its own). Where it stood between two lines
    /// it reads as the paragraph break it is on the page (the lines above
    /// and below it stay two paragraphs, `> before⏎> | | |⏎> |---|---|⏎>
    /// after` draws as `> before⏎>⏎> after`); next to a paragraph break or
    /// at the body's first or last line, as nothing. Its line stays in the
    /// body's lines (`quotedBodyLines`), so the lines around it are read as
    /// the page reads them (its nesting: a block on its header line).
    private static func droppingTablesWithoutCells(
        _ rows: inout [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)],
        paragraphBreak: () -> AttributedString) {
        func showsNoCell(_ line: QuotedBodyLine) -> Bool {
            guard case .table(let table) = line else { return false }
            return table.rows.isEmpty && !table.headers.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        }
        guard rows.contains(where: { showsNoCell($0.line) }) else { return }
        var kept: [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)] = []
        kept.reserveCapacity(rows.count + 1)
        // A table was just left out.
        var leftOut = false
        for row in rows {
            if showsNoCell(row.line) {
                leftOut = true
                continue
            }
            if leftOut {
                leftOut = false
                if row.line == .blank {
                    // A second paragraph break in a row, or the body's first line.
                    if kept.isEmpty || kept.last?.line == .blank { continue }
                } else if let last = kept.last, last.line != .blank {
                    kept.append((.blank, paragraphBreak(), nil))
                }
            }
            kept.append(row)
        }
        // Nor the body's last line.
        if leftOut, kept.last?.line == .blank { kept.removeLast() }
        rows = kept
    }

    /// Each display formula's air in a quote's or an alert's body (1.17):
    /// the quote's paragraph break (`Spacing.quoteParagraphBreak`,
    /// whole points at every zoom) between its line and the body's line
    /// above and below it — text, a list line, a line of `<br>`s, a rule, a
    /// heading (whose own air counts it, `spacingQuotedHeadings`) — where
    /// the `$$` block's unscaled 8 pt was. Beside a code box it is that
    /// break and the box's own air (`BlockLayout.QuotedCode.air` at the
    /// zoom, the code lines' paragraph spacing) together.
    /// A blank `>` line beside a formula is a paragraph break of the
    /// source, not a line of the body: it takes no height
    /// (`BlockLayout.QuotedHeading.collapse`, as beside a quoted heading;
    /// its space stays in the text for copy and selection) and the
    /// formula's air is that much less, so `a / $$x$$ / b` and `a / blank /
    /// $$x$$ / blank / b` draw alike. Two formulas in a row are one break
    /// apart: the upper one's air below gives it, the lower one keeps none
    /// above. None at the body's start or end — the quote's padding is
    /// there; TextKit drops a text's first and last paragraph spacing
    /// anyway, and print (`printedQuotedBody`) reads the same 0, so the page
    /// no longer adds the `$$` block's air there (it did until 1.17).
    /// Written on the formula's line (`QuotedFormulaAirAttribute`) for the
    /// converter, print and a heading beside it.
    private func spacingQuotedFormulas(
        _ rows: inout [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)]) {
        let paragraphBreak = BlockLayout.Spacing.quoteParagraphBreak(fontScale: fontScale)
        func isFormula(_ row: Int) -> Bool {
            if case .displayMath = rows[row].line { return true }
            return false
        }
        /// From `row` on in `step`'s direction: the formula's air on that
        /// side, the blank lines there collapsed (nil: the body's edge).
        func air(from row: Int, step: Int) -> (blanks: Int, next: Int?) {
            var blanks = 0
            var index = row
            while rows.indices.contains(index), rows[index].line == .blank {
                rows[index].text = BlockLayout.QuotedHeading.collapse(rows[index].text)
                blanks += 1
                index += step
            }
            return (blanks, rows.indices.contains(index) ? index : nil)
        }
        func less(_ blanks: Int) -> CGFloat {
            max(0, paragraphBreak - CGFloat(blanks) * BlockLayout.QuotedHeading.collapsedLine)
        }
        for row in rows.indices where isFormula(row) {
            let up = air(from: row - 1, step: -1)
            let down = air(from: row + 1, step: 1)
            let above = up.next.map { isFormula($0) ? 0 : less(up.blanks) } ?? 0
            let below = down.next == nil ? 0 : less(down.blanks)
            rows[row].text[QuotedFormulaAirAttribute.self] = .init(above: above, below: below)
        }
    }

    /// Each heading line's air in a quote's or an alert's body (1.17): the
    /// paragraph spacing above and below it that puts the pair it is in at
    /// the rhythm's distance (`BlockLayout.Spacing.quotedHeading`) —
    /// from the last baseline above (or a box's edge: a code block, a
    /// display formula) to the heading's cap top, and from its last
    /// baseline to the next line's cap top (or box edge). The air the
    /// lines already have is TextKit's (`defaultLineHeight`,
    /// `defaultBaselineOffset` of their fonts, the paragraph spacing they
    /// carry) and, in Comfortable, their line's: a body line's box is
    /// taller (`minimumLineHeight`, the extra above the glyphs) and its
    /// glyphs raised by half the extra (`BodyLeading.baselineOffset`), so
    /// the pair's distance is the same in both spacings; the heading's own
    /// line is no body line (`.heading`). A blank `>` line between a heading and its neighbour is a
    /// paragraph break of the source, not a line of the body: it takes no
    /// height there (`BlockLayout.QuotedHeading.collapse`), so it changes
    /// nothing — its space stays in the text (copy, selection) — and a
    /// line of `<br>`s (`emptyLines`, drawn space) is counted as air. Two
    /// headings in a row: the lower one's air above is the pair's, the
    /// upper one keeps none below. None at the body's start or end (the
    /// quote's padding).
    private func spacingQuotedHeadings(
        _ rows: inout [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)]) {
        typealias Role = BlockLayout.Spacing.Role
        let metrics = NSLayoutManager()
        let body = theme.fonts.appKit(size: scaled(14))
        func descent(_ font: NSFont) -> CGFloat {
            metrics.defaultLineHeight(for: font) - metrics.defaultBaselineOffset(for: font)
        }
        func overCap(_ font: NSFont) -> CGFloat { metrics.defaultBaselineOffset(for: font) - font.capHeight }
        func style(_ row: Int) -> NSParagraphStyle? {
            BlockLayout.QuotedHeading.paragraphStyle(of: rows[row].text)
        }
        /// From `row` on in `step`'s direction: the height of the empty
        /// lines (`<br>`s) and the first line that is neither one nor a
        /// blank line (nil: the body's end); the blank lines are collapsed.
        func blanks(from row: Int, step: Int) -> (height: CGFloat, next: Int?) {
            var height: CGFloat = 0
            var index = row
            while rows.indices.contains(index) {
                switch rows[index].line {
                case .blank:
                    rows[index].text = BlockLayout.QuotedHeading.collapse(rows[index].text)
                    height += BlockLayout.QuotedHeading.collapsedLine
                case .emptyLines(let count):
                    height += emptyLinesHeight(count, rows[index].text, metrics: metrics)
                default: return (height, index)
                }
                index += step
            }
            return (height, nil)
        }
        /// A body line's box and raise in its spacing (Compact: none).
        func bodyLine(_ row: Int) -> (extra: CGFloat, raise: CGFloat) {
            guard let leading, let height = style(row)?.minimumLineHeight, height > 0 else { return (0, 0) }
            let extra = max(0, height - metrics.defaultLineHeight(for: body))
            return (extra, CGFloat(leading.baselineOffset(forLineHeight: height) ?? 0))
        }
        /// A line's role and the air it has on the heading's side: under it
        /// (`below`) or over it.
        func neighbour(_ row: Int, below: Bool) -> (role: Role, air: CGFloat) {
            switch rows[row].line {
            case .heading(let level, _, _):
                let font = headerAppKitFont(level: level)
                return (.heading(level: level), below ? descent(font) : overCap(font))
            case .code, .table:
                return (.box, scaled(BlockLayout.QuotedCode.air))
            case .displayMath:
                // Its air on the heading's side (`spacingQuotedFormulas`).
                let air = rows[row].text.runs.first?[QuotedFormulaAirAttribute.self]
                return (.box, (below ? air?.below : air?.above) ?? BlockLayout.Math.verticalPadding)
            default:
                let own = below ? style(row)?.paragraphSpacing ?? 0 : style(row)?.paragraphSpacingBefore ?? 0
                let line = bodyLine(row)
                return (.text, (below ? descent(body) + line.raise : overCap(body) + line.extra - line.raise) + own)
            }
        }
        for row in rows.indices {
            guard case .heading(let level, _, _) = rows[row].line else { continue }
            let font = headerAppKitFont(level: level)
            let role = Role.heading(level: level)
            var above: CGFloat = 0
            let up = blanks(from: row - 1, step: -1)
            if let upper = up.next {
                let previous = neighbour(upper, below: true)
                above = BlockLayout.Spacing.quotedHeading(after: previous.role, for: role,
                                                          air: previous.air + up.height + overCap(font),
                                                          fontScale: fontScale)
            }
            var below: CGFloat = 0
            let down = blanks(from: row + 1, step: 1)
            if let lower = down.next {
                let next = neighbour(lower, below: false)
                if case .heading = next.role {
                    below = 0
                } else {
                    below = BlockLayout.Spacing.quotedHeading(after: role, for: next.role,
                                                              air: descent(font) + down.height + next.air,
                                                              fontScale: fontScale)
                }
            }
            let existing = style(row)
            let spaced = (existing?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            spaced.paragraphSpacingBefore = above
            spaced.paragraphSpacing = below
            if let container = try? AttributeContainer([.paragraphStyle: spaced], including: \.appKit) {
                rows[row].text.mergeAttributes(container, mergePolicy: .keepNew)
            }
        }
    }

    /// The window height of a line of `count` `<br>`s (`emptyLines`, its
    /// drawn `text`) in a quote's body: what a heading's air counts for it
    /// (`spacingQuotedHeadings`) and what print gives back to that air when
    /// it leaves the line out (`printedQuotedBody`) — one formula, so the two
    /// cannot drift.
    private func emptyLinesHeight(_ count: Int, _ text: AttributedString, metrics: NSLayoutManager) -> CGFloat {
        let line = max(BlockLayout.QuotedHeading.paragraphStyle(of: text)?.minimumLineHeight ?? 0,
                       metrics.defaultLineHeight(for: theme.fonts.appKit(size: scaled(14))))
        return CGFloat(max(1, count)) * line
    }

    /// The rows of `rows` that are lines of `<br>`s whose height a heading's
    /// air counted (`spacingQuotedHeadings`): in a run of blank and `<br>`
    /// lines with a line on both sides, one of them a heading. At the body's
    /// start or end the run is no heading's air (the heading has none on
    /// that side) and its `<br>` lines are drawn space of their own.
    private static func emptyLinesInHeadingAir(
        _ rows: [(line: QuotedBodyLine, text: AttributedString, column: ListItemColumn?)]) -> Set<Int> {
        func isEmptyLines(_ row: Int) -> Bool {
            if case .emptyLines = rows[row].line { return true }
            return false
        }
        func isHeading(_ row: Int) -> Bool {
            if case .heading = rows[row].line { return true }
            return false
        }
        func isSpace(_ row: Int) -> Bool { rows[row].line == .blank || isEmptyLines(row) }
        var counted = Set<Int>()
        var index = 0
        while index < rows.count {
            guard isSpace(index) else { index += 1; continue }
            var end = index
            while end + 1 < rows.count, isSpace(end + 1) { end += 1 }
            if index > 0, end + 1 < rows.count, isHeading(index - 1) || isHeading(end + 1) {
                counted.formUnion((index...end).filter(isEmptyLines))
            }
            index = end + 1
        }
        return counted
    }

    /// A blank line of a quote's or an alert's body (`QuotedBodyLine.blank`,
    /// nested quotes, a quoted list's loose items and an alert's
    /// paragraphs alike): one space — still a line of the text (copy,
    /// selection, search) — whose line box is the paragraph break's height
    /// at this zoom (`BlockLayout.Spacing.quoteParagraphBreak`), in both
    /// spacings (a paragraph break never asks `BodyLeading.follows`). The
    /// window, the measurer and print's model (`printedQuotedBody`) read
    /// this one line.
    private func quotedParagraphBreak() -> AttributedString {
        let height = BlockLayout.Spacing.quoteParagraphBreak(fontScale: fontScale)
        let style = NSMutableParagraphStyle()
        style.minimumLineHeight = height
        style.maximumLineHeight = height
        var line = AttributedString(" ")
        if let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) {
            line.mergeAttributes(container, mergePolicy: .keepNew)
        }
        return line
    }

    /// A heading of a quote's or an alert's body (`QuotedBodyLine.heading`)
    /// as its line: `title` (a heading's look, `renderHeader`, or a heading
    /// row's marker and title, or a heading under an item); the air it
    /// keeps from the body's lines around it is the pair's, set once the
    /// body's lines are known (`spacingQuotedHeadings`). Its formulas are
    /// typeset at the heading's size, as a heading's (`level`;
    /// `FormulaTextSizeAttribute`: the body's text says 14).
    private func quotedHeading(_ title: AttributedString, level: Int) -> AttributedString {
        var result = title
        let size = headerFontSize(level: level)
        for run in title.runs where run[InlineFormulaAttribute.self] != nil {
            result[run.range][FormulaTextSizeAttribute.self] = size
        }
        return result
    }

    /// One line a printed quote or alert body draws (`printedQuotedBody`).
    enum PrintedQuoteLine: Equatable {
        /// A blank source line (a paragraph break).
        case blank
        /// A shown line as drawn: inline Markdown, a list line with its
        /// marker, box and hang, or a rule's dash line (one clipped line,
        /// `PrintedText.Hanging.wraps`) (`renderedQuotedBodyLines`).
        case text(AttributedString)
        /// A display formula; `top` / `bottom`: its padding on paper, the
        /// window's air (`QuotedFormulaAirAttribute`, the quote's paragraph
        /// break; 0 under another formula and at the body's edge) at print's
        /// size less the stack's gap (`BlockLayout.QuotedHeading.printedAir`);
        /// `indent`: under a list item, where print draws the item's text
        /// (its characters' width: print ignores the paragraph style), 0
        /// elsewhere.
        case formula(latex: String, top: CGFloat, bottom: CGFloat, indent: CGFloat)
        /// A fenced block (1.17): its lines as the window shows them
        /// (newlines between them, leading spaces kept), printed as a code
        /// block prints its code (`PrintedQuotedCodeBlock`: print's code
        /// font, ink and box, never the window's); `indent`: where its box
        /// starts, the window's (`QuotedCodeBox.leading`: the owning item's
        /// text x, 0 at the body's margin; print draws an item's text at
        /// that x, `PrintedText`); `box`: which fenced block of the body it
        /// is, from 0 — where its token colours are in the block's printed
        /// ink (`PrintedCodeInk.colours(ofBox:)`: the window's syntax
        /// colours on paper, made once per block by the page generator).
        case code(String, indent: CGFloat, box: Int)
        /// A heading of the body (1.17): its line as the window draws it (a
        /// heading row with its marker, hanging; under an item at the item's
        /// text), a print run of its own (`PrintedText.quoteRuns`) with the
        /// window's air around it at print's size
        /// (`BlockLayout.QuotedHeading.printedPadding`); `level`:
        /// the size its formulas are typeset at.
        case heading(AttributedString, level: Int)
        /// A table of the body (v1.18): its cells, printed as a table row
        /// prints (`PrintableTableView`: print's table look, rules and
        /// page cuts); `indent`: where it starts, the window's (the owning
        /// item's text x, 0 at the body's margin).
        case table(headers: [String], rows: [[String]], alignments: [TextAlignment], style: TableStyle, indent: CGFloat)
    }

    /// What print and PDF draw for a quote's or an alert's body, line by
    /// line: the screen's lines (`renderedQuotedBodyLines`). Both print views
    /// (`PrintableBlockquoteView`, `PrintableAlertView`) iterate this and only
    /// choose fonts, colours and frames — the drawn text is decided HERE,
    /// because MarkdownExport.swift is outside the test target by design and
    /// a view that rendered the source line itself (`renderInline`, as until
    /// 1.17) would print "- [ ]" and the typed numbers again unnoticed
    /// (`QuoteListTests` pins this).
    func printedQuotedBody(_ content: String) -> [PrintedQuoteLine] {
        let rendered = quotedBodyRows(content)
        // A line of `<br>`s a heading's air counted prints as nothing: its
        // height goes back to that air (below). Printed as a line it came on
        // top of the air: a stack gap and a line of print's text more than
        // the window, which counts it in the air (`> # A⏎>⏎>
        // <br>⏎>⏎> # B` 7 pt taller on paper than `> # A⏎> # B`, the same
        // height in the window).
        let inHeadingAir = rendered.contains { if case .heading = $0.line { return true }; return false }
            ? Self.emptyLinesInHeadingAir(rendered) : []
        let metrics = inHeadingAir.isEmpty ? nil : NSLayoutManager()
        var boxes = 0
        return rendered.enumerated().compactMap { index, line in
            switch line.line {
            case .blank:
                // Next to a heading a blank line is no line (its air is the
                // heading's, `spacingQuotedHeadings`).
                return BlockLayout.QuotedHeading.isCollapsed(line.text) ? nil : .blank
            case .emptyLines:
                return inHeadingAir.contains(index) ? nil : .text(line.text)
            case .text:
                return .text(line.text)
            case .displayMath(let latex):
                // An item's later paragraph prints at its characters (`underItem`).
                let indent = line.column.map { width(of: Self.indentSpaces($0.level + 1)) } ?? 0
                let air = line.text.runs.first?[QuotedFormulaAirAttribute.self]
                /// The window's air on one side on paper: with the collapsed
                /// blank lines there, which print leaves out (`.blank`
                /// above), less the stack's gap — unless a heading is beyond
                /// them: its printed air gives the blank lines back and takes
                /// the stack's gap, so the formula's share is the rest of
                /// the pair's distance (`printedFormulaAir`). None stays none
                /// (under another formula: the upper one's air gives them
                /// back).
                func printed(_ air: CGFloat, from row: Int, step: Int) -> CGFloat {
                    guard air > 0 else { return 0 }
                    var restored: CGFloat = 0
                    var row = row
                    while rendered.indices.contains(row), rendered[row].line == .blank {
                        if BlockLayout.QuotedHeading.isCollapsed(rendered[row].text) {
                            restored += BlockLayout.QuotedHeading.collapsedLine
                        }
                        row += step
                    }
                    if rendered.indices.contains(row), case .heading = rendered[row].line {
                        // The heading's air on the formula's side, as its
                        // printed line carries it (`.heading` below: the
                        // collapsed lines given back).
                        let style = BlockLayout.QuotedHeading.paragraphStyle(of: rendered[row].text)
                        let own = (step < 0 ? style?.paragraphSpacing : style?.paragraphSpacingBefore) ?? 0
                        return BlockLayout.QuotedHeading.printedFormulaAir(air, besideHeadingAir: own + restored)
                    }
                    return BlockLayout.QuotedHeading.printedAir(air + restored)
                }
                return .formula(latex: latex,
                                top: printed(air?.above ?? 0, from: index - 1, step: -1),
                                bottom: printed(air?.below ?? 0, from: index + 1, step: 1), indent: indent)
            case .code:
                // The characters only: print's code look is a printed code
                // block's, none of the window's attributes.
                defer { boxes += 1 }
                return .code(String(line.text.characters), indent: line.column?.textIndent ?? 0, box: boxes)
            case .table(let table):
                return .table(headers: table.headers, rows: table.rows, alignments: table.alignments,
                              style: table.style, indent: line.column?.textIndent ?? 0)
            case .rule:
                // The window's rule line, printed as a rule outside a quote
                // prints (its text; under an item, hung at the item's text).
                return .text(line.text)
            case .heading(let level, _, _):
                // A collapsed blank line beside it prints as nothing: its
                // point is the heading's air again, on the side whose air
                // counted it (`spacingQuotedHeadings`: none under a heading
                // with another heading next below it). Every one of the run
                // of blank lines and `<br>` lines on that side, as the
                // window's air counts them (counting only the one next to the
                // heading, "blank, <br>, blank" lost a point on paper);
                // a `<br>` line it counted gives back its whole height.
                /// The air the collapsed blank lines and the counted `<br>`
                /// lines took from `row` on in `step`'s direction, up to the
                /// first line that is neither one, whether that line is a
                /// heading, and whether the run holds a `<br>` line the air
                /// did not count (drawn space at the body's edge, printed as
                /// a line: `BesideDrawnBreaks`).
                func collapsed(from row: Int, step: Int) -> (air: CGFloat, endsAtHeading: Bool, drawnBreaks: Bool) {
                    var air: CGFloat = 0
                    var drawnBreaks = false
                    var row = row
                    while rendered.indices.contains(row) {
                        switch rendered[row].line {
                        case .blank:
                            if BlockLayout.QuotedHeading.isCollapsed(rendered[row].text) {
                                air += BlockLayout.QuotedHeading.collapsedLine
                            }
                        case .emptyLines(let count):
                            if let metrics, inHeadingAir.contains(row) {
                                air += emptyLinesHeight(count, rendered[row].text, metrics: metrics)
                            } else {
                                drawnBreaks = true
                            }
                        case .heading:
                            return (air, true, drawnBreaks)
                        default:
                            return (air, false, drawnBreaks)
                        }
                        row += step
                    }
                    return (air, false, drawnBreaks)
                }
                let above = collapsed(from: index - 1, step: -1)
                let below = collapsed(from: index + 1, step: 1)
                var heading = BlockLayout.QuotedHeading.restoringCollapsedLines(
                    line.text, above: above.air, below: below.endsAtHeading ? 0 : below.air)
                // Beside `<br>` lines drawn as space (at the body's edge,
                // no air of its own there): print's stack gap would stand
                // it off further than the window does.
                if above.drawnBreaks || below.drawnBreaks {
                    heading[BlockLayout.QuotedHeading.BesideDrawnBreaks.self] =
                        .init(above: above.drawnBreaks, below: below.drawnBreaks)
                }
                return .heading(heading, level: level)
            }
        }
    }

    /// The list lines of a quote or alert body: which shown line is an item,
    /// which an item's paragraph, which the quote's own text, and the
    /// `ListLayout` that places them. Built only for a body with an item
    /// line; one pass over its lines.
    private struct QuotedBodyLists {
        private enum Role { case item, owned(ListNesting.Owner), text }
        private let roles: [Role]
        private let layout: ListLayout

        init(_ body: (raw: [String], lines: [(line: QuotedBodyLine, first: Int)]), renderer: MarkdownRenderer) {
            // The body's fenced blocks: the opening line starts a block, the
            // lines after it, its closing one included, are its code.
            let read = MarkdownBlockParser.quoteBodyFences(body.raw)
            var (opensFence, inFence) = (read.opens, read.inside)
            // A table (v1.18) as the page's definitions pre-pass reports one
            // to its nesting: a block starting on its header line, its other
            // lines no line of the nesting (`MarkdownBlockParser.tableEnd`).
            for entry in body.lines {
                guard case .table(let table) = entry.line else { continue }
                opensFence[entry.first] = true
                for line in (entry.first + 1)..<table.end { inFence[line] = true }
            }
            // Who owns each source line, and how deep each item line is drawn
            // and under which item: the document's nesting, read line by line
            // as the definitions pre-pass reads a document. (`itemDepth` and
            // `itemParent` describe the line just read when it is an item
            // line — the only lines they are looked up for.)
            var nesting = MarkdownBlockParser.QuoteBodyItems.bodyNesting()
            var owners = [ListNesting.Owner?](repeating: nil, count: body.raw.count)
            var depths = [Int?](repeating: nil, count: body.raw.count)
            var parents = [ListNesting.Owner?](repeating: nil, count: body.raw.count)
            for (index, line) in body.raw.enumerated() where !inFence[index] {
                if opensFence[index] {
                    owners[index] = nesting.block(startingAt: line)
                } else {
                    owners[index] = nesting.read(line, sourceLine: index)
                    depths[index] = nesting.itemDepth
                    parents[index] = nesting.itemParent
                }
            }
            // The shown lines as the ordered walk reads them: an item line,
            // a paragraph line, a blank; a formula or a fenced block stands
            // in for a block (its code may look like an item: `- x`).
            var lines: [String] = []
            var lineOwners: [ListNesting.Owner?] = []
            var lineLevels: [Int?] = []
            var itemRows: [Int: Int] = [:]
            var nestedItemRows: [(row: Int, parent: ListNesting.Owner)] = []
            var roles: [Role] = []
            for (row, entry) in body.lines.enumerated() {
                var level: Int?
                switch entry.line {
                case .blank:
                    lines.append("")
                    lineOwners.append(nil)
                    roles.append(.text)
                case .displayMath, .code, .emptyLines, .table:
                    // A display formula, a fenced block (`entry.first`: its
                    // opening line), a table (its header line) or a line of
                    // space stands in for its
                    // block or paragraph, owned as the document's
                    // (`MarkdownBlockParser`); under the item that owns it, a
                    // formula or a fenced block is drawn in its column.
                    lines.append(MarkdownBlockParser.blockStandIn)
                    lineOwners.append(owners[entry.first])
                    roles.append(owners[entry.first].map(Role.owned) ?? .text)
                case .rule(let source):
                    // The ordered walk reads the line as written (a rule
                    // ends a run unless an item owns it); its item, if any,
                    // draws it in its column.
                    lines.append(source)
                    lineOwners.append(owners[entry.first])
                    roles.append(owners[entry.first].map(Role.owned) ?? .text)
                case .heading(_, _, let source) where MarkdownRenderer.isListItem(source):
                    // A heading row: the item line it stands on, counted.
                    lines.append(source)
                    lineOwners.append(nil)
                    itemRows[entry.first] = row
                    level = depths[entry.first].map(MarkdownRenderer.listLevel(depth:))
                    if let parent = parents[entry.first] { nestedItemRows.append((row, parent)) }
                    roles.append(.item)
                case .heading:
                    // A heading stands in for its block, owned as the
                    // document's heading is (an item goes on past it).
                    lines.append(MarkdownBlockParser.blockStandIn)
                    lineOwners.append(owners[entry.first])
                    roles.append(owners[entry.first].map(Role.owned) ?? .text)
                case .text(let text):
                    if MarkdownRenderer.isListItem(text) {
                        lines.append(text)
                        lineOwners.append(nil)
                        itemRows[entry.first] = row
                        level = depths[entry.first].map(MarkdownRenderer.listLevel(depth:))
                        if let parent = parents[entry.first] { nestedItemRows.append((row, parent)) }
                        roles.append(.item)
                    } else {
                        lines.append(text)
                        lineOwners.append(owners[entry.first])
                        roles.append(owners[entry.first].map(Role.owned) ?? .text)
                    }
                }
                lineLevels.append(level)
            }
            self.roles = roles
            self.layout = ListLayout(renderer, lines: lines, owners: lineOwners, itemRows: itemRows,
                                     levels: lineLevels, nestedItemRows: nestedItemRows)
        }

        /// Shown line `row` (`text`): an item line with its counted marker,
        /// an item's paragraph at its text, anything else as quote text.
        func render(row: Int, _ text: String, renderer: MarkdownRenderer) -> AttributedString {
            switch roles[row] {
            case .item:
                return renderer.renderLine(text, marker: layout.markers[row], parent: layout.parentColumn(atRow: row),
                                           layout: layout.itemLayout(atRow: row), level: layout.level(atRow: row))
            case .owned(let owner):
                guard let column = layout.column(ofItem: owner) else { return renderer.quoteTextLine(text) }
                return renderer.renderItemParagraph(text, column: column)
            case .text:
                return renderer.quoteTextLine(text)
            }
        }

        /// Heading line `row` (`QuotedBodyLine.heading`) as drawn, with the
        /// column of the item that owns it: a heading row's marker and title
        /// (`source` its item line), an owned heading at its item's text;
        /// nil for a heading of the body's own text.
        func renderHeading(row: Int, level: Int, title: String, source: String,
                           renderer: MarkdownRenderer) -> (text: AttributedString, column: ListItemColumn?)? {
            switch roles[row] {
            case .item:
                // The item's heading row as the document draws one
                // (`renderHeading(_:level:row:)`): its marker in the
                // heading's size and weight, the title after it.
                let headingRow = renderer.itemHeadingRow(
                    source, level: level, marker: layout.markers[row], parent: layout.parentColumn(atRow: row),
                    layout: layout.itemLayout(atRow: row), listLevel: layout.level(atRow: row))
                return (renderer.quotedHeading(renderer.renderHeading(title, level: level, row: headingRow),
                                               level: level), nil)
            case .owned(let owner):
                guard let column = layout.column(ofItem: owner) else { return nil }
                // A heading: no body line (`BodyLeading.Kind.heading`).
                return (renderer.quotedHeading(renderer.underItem(renderer.renderHeader(title, level: level),
                                                                  column: column, line: .heading),
                                               level: level), column)
            case .text:
                return nil
            }
        }

        /// The column of the item that owns shown line `row` (a display
        /// formula's), nil when no item owns it.
        func column(ofRow row: Int) -> ListItemColumn? {
            guard case .owned(let owner) = roles[row] else { return nil }
            return layout.column(ofItem: owner)
        }
    }

    /// The ordered markers, the nested items' parents, the item lines'
    /// layouts and the item columns of one run of shown lines — a
    /// document's text rows with every other block standing in
    /// (`MarkdownBlockParser.renderPendingRows`), or a quote's or an alert's
    /// body (`renderedQuotedBodyLines`): THE one place either is worked out
    /// from who owns which line (`ListNesting.Owner`) and how deep each item
    /// line is drawn (`ListNesting.itemDepth` / `itemParent`).
    ///
    /// What keeps an ordered list going past a line that is not a list item
    /// is OWNERSHIP, never its indentation alone: a paragraph indented two
    /// columns under `1.` is not the item's and ends the list on GitHub, so
    /// it restarts the count here too. The level is the owning marker's: a
    /// paragraph of the inner item of `1. 1. a` keeps the INNER list
    /// counting.
    final class ListLayout {
        /// What each line draws as its ordered marker (`orderedMarkers`).
        private(set) var markers: [OrderedMarker?] = []
        private let renderer: MarkdownRenderer
        private let lines: [String]
        private let itemRows: [Int: Int]
        private let levels: [Int?]
        /// The widths these layouts measure, once for the whole pass.
        private let widths = ItemWidths()
        private var ownedItems: [ListNesting.Owner: (row: Int, level: Int)?] = [:]
        /// The text column of each item asked for, once per owner — placed
        /// after the item that owns ITS line, if any (`parentColumns`).
        private var columns: [ListNesting.Owner: ListItemColumn?] = [:]
        /// The column of the item that owns the nested item line at a row of
        /// `lines`: its marker never starts left of that item's text.
        private var parentColumns: [Int: ListItemColumn] = [:]
        /// The layout of an item line some column was read from, by row:
        /// drawn as it is (`render(…layouts:)`), so no line is laid out twice.
        private var layouts: [Int: ItemLineLayout] = [:]

        /// `owners[i]`: the item that owns line `i` (nil for a line no item
        /// owns, an item line included: it draws itself); `itemRows`: the
        /// line of `lines` each item line is, by the line its `Owner` names;
        /// `levels[i]`: item line `i`'s list level — its depth in the nesting,
        /// `listLevel(depth:)` — nil for any other line; `nestedItemRows`:
        /// each nested item line's row and the item that owns it, in order.
        init(_ renderer: MarkdownRenderer, lines: [String], owners: [ListNesting.Owner?], itemRows: [Int: Int],
             levels: [Int?], nestedItemRows: [(row: Int, parent: ListNesting.Owner)]) {
            self.renderer = renderer
            self.lines = lines
            self.itemRows = itemRows
            self.levels = levels
            let ownerLevels: [Int?] = owners.map { owner in owner.flatMap(ownedItem)?.level }
            markers = renderer.orderedMarkers(lines, ownerLevels: ownerLevels, levels: levels, widths: widths)
            // In order, so an item's own parent is placed before it: one walk
            // down the nesting, no recursion however deep it goes, each item
            // line laid out once — a nested one here, with its parent and the
            // pass's widths (it measures its indent as well as its marker).
            for (row, parent) in nestedItemRows {
                parentColumns[row] = column(ofItem: parent)
                if parentColumns[row] != nil { _ = layout(ofRow: row) }
            }
        }

        /// THE one reader of an owner: where its item line is in `lines` and
        /// the list level of its marker — the line's depth plus the marker's
        /// place on it (a nested marker's own; `itemLevel` without a depth).
        /// Worked out once per owner — an item line can own thousands of
        /// paragraphs, and reading its markers is as long as the line
        /// (`- - - … x`).
        func ownedItem(_ owner: ListNesting.Owner) -> (row: Int, level: Int)? {
            if let known = ownedItems[owner] { return known }
            let item = itemRows[owner.line].map { row in
                (row: row, level: levels[row].map { level in MarkdownRenderer.listLevel(depth: level + owner.depth) }
                    ?? MarkdownRenderer.itemLevel(lines[row], depth: owner.depth))
            }
            ownedItems[owner] = item
            return item
        }

        /// The text column of the item `owner`, once per owner.
        func column(ofItem owner: ListNesting.Owner) -> ListItemColumn? {
            if let known = columns[owner] { return known }
            let column = ownedItem(owner).flatMap { item in
                layout(ofRow: item.row).map { layout in renderer.listItemColumn(layout, depth: owner.depth) }
            }
            columns[owner] = column
            return column
        }

        /// Whether any item line is nested under another (`parentColumn`).
        var hasParents: Bool { !parentColumns.isEmpty }
        /// Whether any item line is laid out already (`laidOut`).
        var hasLayouts: Bool { !layouts.isEmpty }
        /// The column of the item the item line at `row` is nested under.
        func parentColumn(atRow row: Int) -> ListItemColumn? { parentColumns[row] }
        /// The item line at `row` as laid out for a column, if it was.
        func laidOut(atRow row: Int) -> ItemLineLayout? { layouts[row] }
        /// The item line at `row` laid out — once, with the pass's widths —
        /// to be drawn as it is (a quote's body draws every item row so).
        func itemLayout(atRow row: Int) -> ItemLineLayout? { layout(ofRow: row) }
        /// The list level of the item line at `row` (its depth).
        func level(atRow row: Int) -> Int? { levels[row] }

        private func layout(ofRow row: Int) -> ItemLineLayout? {
            if let known = layouts[row] { return known }
            let layout = renderer.itemLineLayout(itemLine: lines[row], marker: markers[row],
                                                 parent: parentColumns[row], level: levels[row], widths: widths)
            layouts[row] = layout
            return layout
        }
    }

    /// A display formula's line in a quote, an alert or the footnote list
    /// (v1.17): its source on ONE line whatever the source's line breaks
    /// (`$$` + LaTeX + `$$`: the converter replaces the whole run, and every
    /// other consumer reads lines), in the body font, tagged
    /// `DisplayMathAttribute`, which `BlockTextConverter.makeMathString`
    /// typesets as a display formula.
    func displayMathLine(_ latex: String) -> AttributedString {
        var source = AttributedString("$$" + latex.replacingOccurrences(of: "\n", with: " ") + "$$")
        source.setDualFont(size: scaled(14), fonts: theme.fonts)
        source.setDualForeground(theme.textColor)
        source[DisplayMathAttribute.self] = latex
        return source
    }

    /// `displayMathLine` under a list item in a quote or an alert: the
    /// item's text x as the line's head and first-line indent, no
    /// characters added (the converter replaces the line by the formula and
    /// keeps its style; copy and search read the source as before). Set
    /// through AppKit's dictionary, never the typed `ParagraphStyleAttribute`
    /// key (NSParagraphStyle is not Sendable: a warning per use).
    func displayMathLine(_ latex: String, under column: ListItemColumn) -> AttributedString {
        var source = displayMathLine(latex)
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = column.textIndent
        style.headIndent = column.textIndent
        if let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) {
            source.mergeAttributes(container, mergePolicy: .keepNew)
        }
        return source
    }

    /// A fenced block in a quote's or an alert's body (`QuotedBodyLine.code`,
    /// 1.17): its lines as written, one paragraph each — leading spaces and
    /// every line kept, no inline pass —, in the code font at the code size
    /// (`BlockLayout.Code.codeFontSize`), the theme's text colour. The code
    /// block's token colours are painted by the converter on the converted
    /// string (`BlockTextConverter.paintingQuotedCode`, by the language the
    /// box carries; colours only, so its height and search are a plain
    /// block's), not here: token runs built in an `AttributedString` were
    /// the dearest part of a quote-heavy document. The lines stand
    /// on a box (`QuotedCodeBox`, drawn by the text view's layout manager)
    /// from the body's margin — or `column`'s text x, for a block a list
    /// item of the body owns — to the body's right edge. Its padding is
    /// layout, so the measurer lays it out as the view does: paragraph
    /// indents left and right, the line rule's top and bottom (`TaskBoxLine`),
    /// paragraph spacing for the air to the lines around it; every number in
    /// `BlockLayout.QuotedCode`. The paragraph style is the documented AppKit
    /// exception (set through AppKit's dictionary: NSParagraphStyle is not
    /// Sendable). An empty line stays a line of the block; an empty LAST
    /// line, or a block of none, is one space: a line needs a character to
    /// carry the box and the code font (a blank row of the body is one
    /// space too).
    func quotedCode(_ lines: [String], language: String, under column: ListItemColumn? = nil) -> AttributedString {
        typealias Metrics = BlockLayout.QuotedCode
        let shown = Self.quotedCodeLines(lines)
        var result = AttributedString(shown.joined(separator: "\n"))
        result.setDualForeground(theme.textColor)
        result.setDualFont(size: scaled(BlockLayout.Code.codeFontSize), monospaced: true, fonts: theme.fonts)

        let leading = column?.textIndent ?? 0
        let padding = scaled(Metrics.horizontalPadding)
        let air = scaled(Metrics.air)
        func setStyle(_ range: Range<AttributedString.Index>, before: CGFloat, after: CGFloat) {
            let style = NSMutableParagraphStyle()
            style.firstLineHeadIndent = leading + padding
            style.headIndent = leading + padding
            style.tailIndent = -padding
            style.paragraphSpacingBefore = before
            style.paragraphSpacing = after
            if let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) {
                result[range].mergeAttributes(container, mergePolicy: .keepNew)
            }
        }
        // The lines in between share one style; the first takes the air
        // above, the last the air below (one line: both) — at most three
        // runs, whatever the block's length.
        let characters = result.characters
        let firstEnd = characters.index(result.startIndex, offsetBy: shown[0].count)
        let lastStart = characters.index(result.endIndex, offsetBy: -shown[shown.count - 1].count)
        if shown.count == 1 {
            setStyle(result.startIndex..<result.endIndex, before: air, after: air)
        } else {
            let afterFirst = characters.index(after: firstEnd)
            setStyle(result.startIndex..<afterFirst, before: air, after: 0)
            if afterFirst < lastStart { setStyle(afterFirst..<lastStart, before: 0, after: 0) }
            setStyle(lastStart..<result.endIndex, before: 0, after: air)
        }
        result[QuotedCodeAttribute.self] = QuotedCodeBox(fill: NSColor(theme.codeBackgroundColor), leading: leading,
                                                         verticalPadding: scaled(Metrics.verticalPadding),
                                                         cornerRadius: Metrics.cornerRadius, language: language)
        // The space an empty last line is drawn as is no code: a line of
        // space, copied empty (`EmptyLineAttribute`), where a line of white
        // space the code holds is copied as written.
        if lines.last?.isEmpty != false, let last = result.characters.indices.last {
            result[last..<result.endIndex][EmptyLineAttribute.self] = true
        }
        return result
    }

    /// The lines a quote's fenced block shows (`quotedCode`): its own, an
    /// empty last line — or a block of none — as one space. Joined by "\n",
    /// the characters print colours too (`PrintedCode.ink`).
    static func quotedCodeLines(_ lines: [String]) -> [String] {
        var shown = lines.isEmpty ? [" "] : lines
        if shown[shown.count - 1].isEmpty { shown[shown.count - 1] = " " }
        return shown
    }

    /// A table of a quote's or an alert's body (`QuotedBodyLine.table`,
    /// v1.18, list item 16) as its line: a STAND-IN that the converter
    /// replaces by the table row's own string (`BlockTextConverter
    /// .splicingQuotedTables`, `TableTextBuilder.build`: one table renderer,
    /// the page's), carrying what the table is built from
    /// (`QuotedTableSource`: the cells, where its columns start — `column`'s
    /// text x for a table a list item of the body owns, else the body's
    /// margin — and its air above and below). Its characters are the cells'
    /// inline Markdown in the table's reading order, one cell per line —
    /// the table's own characters, so a body's search counts the same
    /// before and after the converter (a formula's source stays its
    /// characters: a cell with one marks the body as needing the math
    /// engine, `QuotedTableSource.needsMath`, whose conversion search
    /// reads), and its footnote references stay where the body's are read
    /// (`FootnoteLinks`). Its formulas carry no formula mark: the converter
    /// never reads the stand-in's lines as text with formulas.
    ///
    /// `standIn: .carrier` (a body that goes straight into the converter):
    /// one space carries the source instead of the cells — the splice
    /// throws the stand-in's characters away and builds the cells itself,
    /// so rendering them here too was the same work twice, and the larger
    /// part of what a quote's table cost over its page twin (a 10-column,
    /// 2 000-row table opened in 1.9× the page's instructions). Whether
    /// the table needs the math engine is then the page table's own gate
    /// (`TableTextBuilder.needsMath`: only a cell with a `$` or a `&#`
    /// reference can hold a formula, `formulaAtom`), which renders just
    /// those cells.
    func quotedTable(_ headers: [String], _ rows: [[String]], _ alignments: [TextAlignment],
                     style: TableStyle = .grid, under column: ListItemColumn? = nil, airAbove: CGFloat = 0,
                     airBelow: CGFloat = 0, standIn: QuotedTableStandIn = .cells) -> AttributedString {
        if standIn == .carrier {
            var carrier = AttributedString(" ")
            carrier[QuotedTableSourceAttribute.self] = QuotedTableSource(
                headers: headers, rows: rows, alignments: alignments, style: style, leading: column?.textIndent ?? 0,
                airAbove: airAbove, airBelow: airBelow,
                needsMath: TableTextBuilder.needsMath(headers: headers, rows: rows, style: style, renderer: self))
            return carrier
        }
        var result = AttributedString()
        var needsMath = false
        for (index, cell) in TableTextBuilder.shownCells(headers: headers, rows: rows, alignments: alignments)
            .enumerated() {
            if index > 0 { result.append(AttributedString("\n")) }
            #if DEBUG
            Self.standInCellRenders.add()
            #endif
            var shown = renderInline(cell)
            if BlockTextConverter.needsMath(shown) {
                needsMath = true
                shown[InlineFormulaAttribute.self] = nil
            }
            // One line per cell, as the table's (`TableTextBuilder.renderedCell`).
            while let newline = shown.characters.firstIndex(of: "\n") {
                shown.characters.replaceSubrange(newline...newline, with: " ")
            }
            result.append(shown)
        }
        // A table of one empty cell still needs a character to carry it.
        if result.characters.isEmpty { result = AttributedString(" ") }
        result[QuotedTableSourceAttribute.self] = QuotedTableSource(
            headers: headers, rows: rows, alignments: alignments, style: style, leading: column?.textIndent ?? 0,
            airAbove: airAbove, airBelow: airBelow, needsMath: needsMath)
        return result
    }

    /// What a table's stand-in line in a rendered body holds (`quotedTable`,
    /// `renderQuotedBody(_:tables:)`).
    enum QuotedTableStandIn {
        /// The cells' inline Markdown, one cell per line: for whoever reads
        /// the rendered body itself — Find before the converter
        /// (`DocumentSearch`), the footnote links (`FootnoteLinks`), print's
        /// lines, the tests.
        case cells
        /// One carrier character: for a body that goes straight into the
        /// converter (`BlockTextConverter.quotedBody` — the measurer, the
        /// quote and alert views, the selection's strings), whose splice
        /// replaces the stand-in whole (`splicingQuotedTables`): the same
        /// converted string, its cells rendered once.
        case carrier
    }

    #if DEBUG
    /// Unit tests only: the cells rendered into a table's stand-in line
    /// (`quotedTable` with `.cells`) — none while a body is measured or
    /// converted for its view, whose stand-in is a carrier.
    static let standInCellRenders = MarkdownBlockParser.ThreadCounter()
    #endif

    /// One shown line of a quote or alert body.
    enum QuotedBodyLine: Equatable {
        /// A blank source line (a paragraph break).
        case blank
        /// Inline Markdown, soft breaks already joined (`joinSoftBreaks`).
        case text(String)
        /// A paragraph of nothing but `count` `<br>` tags standing alone
        /// between blank lines: `count` empty lines (`emptyLines`), as at
        /// the top level (`MarkdownBlockParser.standingLineBreaks`).
        case emptyLines(Int)
        /// A display formula: its LaTeX, line breaks as written.
        case displayMath(latex: String)
        /// A fenced block of the body (1.17): its lines VERBATIM — the
        /// fence's indent taken off, as a code block's — and its info
        /// string. No join, no inline Markdown, no formula, no list or
        /// heading: nothing in it is read as anything but code.
        case code(lines: [String], language: String)
        /// A thematic break of the body (1.17; until then it showed its
        /// characters, "___" or "***"): drawn as a rule outside a quote is
        /// — in the body's text column, or under an item of the body in the
        /// item's (`renderItemRule`). `source`: its line as written.
        case rule(source: String)
        /// A heading of the body (1.17; until then its characters showed,
        /// "# h" or "a ==="): `level` and `title` as a heading block's
        /// (`MarkdownBlock.Content.heading`: an ATX title without its marks,
        /// a Setext title's lines joined by "\n", `setextTitle`). `source`:
        /// the joined line it stands on — an item line when the heading is
        /// the item's first content (`> - ## h`, `> - a⏎>   ---`: a heading
        /// row, drawn with the item's marker).
        case heading(level: Int, title: String, source: String)
        /// A table of the body (v1.18, list item 16; until then its lines
        /// were joined into one line of text, "| a | b | |---|---| …"): its
        /// cells as the page's table branch reads them
        /// (`MarkdownBlockParser.tableCells`; written in HTML, 1.19:
        /// `htmlDataTable`), drawn as the page draws a table (`quotedTable`,
        /// one string with the body's text).
        case table(BodyTable)
    }

    /// The lines a quote or alert body shows — screen (`renderQuotedBody`)
    /// and print (`PrintableBlockquoteView`, `PrintableAlertView`) alike.
    ///
    /// Display math inside a quote is what the page draws
    /// (`formulaParagraphs`): a `$$x$$` line, or `$$` / LaTeX lines /
    /// `$$`, is a display formula wherever it stands — "Before⏎$$E$$⏎after"
    /// is a paragraph, a formula and a paragraph — and `$$x$$ text` or an
    /// unclosed `$$` is text, where the segmenter reads an inline formula.
    /// From v1.15 until then a formula needed a paragraph of its own (GitHub's
    /// reading of a quote) while the page drew the same lines as a formula.
    /// A footnote's text keeps that paragraph rule. The formula is read from
    /// the RAW lines, before the soft-break join, so a LaTeX `\\` at a line
    /// end stays LaTeX (the join would read it as a hard break).
    ///
    /// The body is ONE soft-break join (`joinSoftBreaks`), its blocks — the
    /// fenced blocks and the formula paragraphs — standing in it
    /// (`joinedAroundBlocks`), so its items go on around them. A footnote's
    /// text (`codeBlocks` false) is one join too, its formula paragraphs
    /// standing in it (until 1.17 it was joined paragraph by paragraph when
    /// it held `$$`, each paragraph without the note's items).
    ///
    /// A fenced block of the body (1.17, `quoteBodyFences`: the one reader of
    /// a body's fences, read over the whole body) is ONE `.code` line with
    /// its lines as written: nothing in it breaks out (`- x`, `# x`, a
    /// `$$` paragraph, a table row), a blank line in it is a line of code,
    /// and an unclosed fence runs to the body's end (CommonMark). Until 1.17
    /// its lines were joined into the quote's text — one code span, or bare
    /// backticks where a line broke the span. `codeBlocks` false: a
    /// footnote's text (`FootnoteDefinitionBody.shownLines`), which reads its
    /// fences its own way.
    ///
    /// `definitions`: what the renderer that draws the body reads as one
    /// unit (`InlineDrawnWalk.Definitions`), which decides where a line ends
    /// inside a code span (`joinReadingCodeSpans`): none for a quote's or an
    /// alert's body, drawn by a definition-less renderer after the parser
    /// inlined its references; the document's for a footnote's text, which
    /// the parser's renderer draws with them.
    static func quotedBodyLines(_ content: String, codeBlocks: Bool = true,
                                definitions: InlineDrawnWalk.Definitions) -> [QuotedBodyLine] {
        quotedBodyLinesIndexed(content, codeBlocks: codeBlocks, definitions: definitions).lines.map(\.line)
    }

    /// `quotedBodyLines` with the body's source lines (`raw`) and, for each
    /// shown line, the source line it starts on (`first`; a paragraph's
    /// formulas all name its first line, a fenced block its opening line):
    /// how the list lines of a body are read (`renderedQuotedBodyLines`).
    ///
    /// `anchors` (v1.18, `HTMLAnchors`): told, by source line, the `id`s of
    /// the tags a quote's or an alert's HTML line no longer shows
    /// (`QuotedHTMLLine`), in the body's order — the link targets
    /// (`HeadingAnchors.targets`) and the drawn text's marks
    /// (`quotedBodyRows`) read them; nil (every other reader) pays nothing.
    static func quotedBodyLinesIndexed(_ content: String, codeBlocks: Bool = true,
                                       definitions: InlineDrawnWalk.Definitions,
                                       anchors: ((_ line: Int, _ names: [String]) -> Void)? = nil)
        -> (raw: [String], lines: [(line: QuotedBodyLine, first: Int)]) {
        let raw = content.components(separatedBy: "\n")
        // Read only if a line asks (`isQuotedRule`).
        var columns = ParagraphColumns(raw)
        let hasDollars = containsRun(of: UInt8(ascii: "$"), count: 2, in: content)
        guard codeBlocks else {
            // A footnote's text: its fences are its text's, read by the join;
            // its formula paragraphs stand in the one join as a quote's do.
            guard hasDollars else {
                return (raw, standingLineBreaks(textLines(raw, headings: false, definitions: definitions,
                                                          columns: &columns), raw: raw))
            }
            return (raw, standingLineBreaks(joinedAroundBlocks(raw, nil, headings: false, definitions: definitions,
                                                               &columns), raw: raw))
        }
        let (fences, htmlTables) = bodyBlocks(raw, content)
        let tables = bodyTables(raw, content, fences: fences, html: htmlTables, hasDollars: hasDollars)
        guard fences != nil || hasDollars || tables != nil else {
            // No block of its own: the body is its soft-break join.
            return (raw, standingLineBreaks(textLines(raw, headings: true, definitions: definitions,
                                                      anchors: anchors, columns: &columns), raw: raw))
        }
        let none = [Bool](repeating: false, count: raw.count)
        // A paragraph of `<br>` tags alone is read over the WHOLE body: a
        // fenced block next to it is no blank line (as at the top level).
        let zeros = [Int](repeating: 0, count: raw.count)
        return (raw, standingLineBreaks(joinedAroundBlocks(raw, fences ?? (none, none, zeros), tables: tables,
                                                           headings: true, definitions: definitions,
                                                           anchors: anchors, &columns),
                                        raw: raw))
    }

    /// A table of a quote's or an alert's body (`bodyTables`): the line
    /// after its last one (`end`), its cells, and its style as the page's
    /// table block has it. `isHTML`: written in HTML
    /// (`MarkdownBlockParser.htmlDataTable`), its lines tags around cells,
    /// not one line per row.
    struct BodyTable: Equatable {
        let end: Int
        let headers: [String]
        let rows: [[String]]
        let alignments: [TextAlignment]
        var style = TableStyle.grid
        var isHTML = false
        /// The `id`s of an HTML table's tags (`HTMLDataTable.ids`).
        var ids: [String] = []
    }

    #if DEBUG
    /// Unit tests only: the lines `bodyTables` looked at — none in a body
    /// without a `|`, at most one per line of a body (its cost is linear).
    static let bodyTableReads = PrintedLayout.Count()
    #endif

    /// The tables of a body (`raw`, its lines; `content`, them joined), by
    /// their header line (v1.18, list item 16) — read by the page's ONE
    /// reader of a table's lines and cells (`MarkdownBlockParser.tableEnd`,
    /// `tableCells`), on the lines that are no code and no formula: the
    /// fenced blocks (`fences`) and the formula paragraphs
    /// (`formulaParagraphs`, `hasDollars`) are read first, as the page reads
    /// code, then `$$`, then tables (constraint 5). As on the page a table
    /// starts on a header row over its separator row, whatever is above it
    /// (it interrupts a paragraph), and its rows run on while they hold a
    /// `|` and start no block. Not read as a table, as in 1.17: a header row
    /// that is an ATX heading (the page takes the heading first), and a list
    /// item whose first content is the header row (`> - | a |⏎>   |---|`,
    /// `MarkdownBlockParser.markerTable`: the page's item-then-table reading,
    /// which the body's line kinds have no place for). Nil — and nothing
    /// but one scan for a `|` (`holdsByte`) — for a body without a pipe.
    ///
    /// `html` (K45): the body's data tables written in HTML, read with its
    /// code (`bodyBlocks`), each a table as a Markdown one is.
    private static func bodyTables(_ raw: [String], _ content: String, fences: MarkdownBlockParser.QuoteBodyFences?,
                                   html: [Int: MarkdownBlockParser.HTMLDataTable],
                                   hasDollars: Bool) -> [Int: BodyTable]? {
        var tables = html.mapValues {
            BodyTable(end: $0.end, headers: $0.headers, rows: $0.rows, alignments: $0.alignments, style: $0.style,
                      isHTML: true, ids: $0.ids)
        }
        guard raw.count > 1, holdsByte(UInt8(ascii: "|"), in: content) else { return tables.isEmpty ? nil : tables }
        var standIns: [Bool]?
        var index = 0
        while index + 1 < raw.count {
            if let table = html[index] {
                index = table.end
                continue
            }
            #if DEBUG
            bodyTableReads.record()
            #endif
            let line = raw[index]
            if fences?.opens[index] == true || fences?.inside[index] == true
                || !line.utf8.contains(UInt8(ascii: "|")) {
                index += 1
                continue
            }
            guard mayBeTableSeparator(raw[index + 1]), let end = MarkdownBlockParser.bodyTableEnd(raw, at: index) else {
                index += 1
                continue
            }
            // Read only once a table is found: the formula paragraphs.
            if hasDollars, standIns == nil {
                let none = [Bool](repeating: false, count: raw.count)
                standIns = formulaParagraphs(raw, fences ?? (none, none, [Int](repeating: 0, count: raw.count)))
                    .standIns
            }
            guard standIns?[index] != true, standIns?[index + 1] != true else {
                index += 1
                continue
            }
            // A formula paragraph or a fenced block below ends the rows.
            var last = index + 2
            while last < end, standIns?[last] != true, fences?.opens[last] != true { last += 1 }
            let cells = MarkdownBlockParser.tableCells(header: line, separator: raw[index + 1],
                                                       rows: raw[(index + 2)..<last])
            tables[index] = BodyTable(end: last, headers: cells.headers, rows: cells.rows,
                                      alignments: cells.alignments)
            index = last
        }
        return tables.isEmpty ? nil : tables
    }

    /// Whether `text` holds `byte`: `memchr` over its UTF-8 when it is
    /// contiguous (a body's content is: joined lines), else a loop. The
    /// gate `bodyTables` asks of EVERY body, so a quote without a `|` pays
    /// a vectorized scan, not a loop over its bytes (measured on a 600 KB
    /// body: 0.015 ms against 0.9 ms).
    private static func holdsByte(_ byte: UInt8, in text: String) -> Bool {
        text.utf8.withContiguousStorageIfAvailable { bytes -> Bool in
            guard let base = bytes.baseAddress else { return false }
            return memchr(base, Int32(byte), bytes.count) != nil
        } ?? text.utf8.contains(byte)
    }

    /// Can `line` be a table's separator row: only `|`, `:`, `-`, spaces
    /// and tabs, at least one `-` — what `MarkdownTheme
    /// .tableSeparatorPattern` allows after `markerLine`, read over bytes.
    /// A necessary condition only (`tableEnd` decides), so a body line with
    /// pipes over a line of text costs no regular expression (and so does
    /// a quote's lazy underline over one, `MarkdownBlockParser
    /// .foldingLazyUnderlines`).
    static func mayBeTableSeparator(_ line: String) -> Bool {
        var dash = false
        for byte in line.utf8 {
            switch byte {
            case UInt8(ascii: "-"): dash = true
            case UInt8(ascii: "|"), UInt8(ascii: ":"), UInt8(ascii: " "), UInt8(ascii: "\t"): continue
            default: return false
            }
        }
        return dash
    }

    /// The blocks of code of a body (`raw`, its lines; `content`, them
    /// joined): fenced, or indented four columns past their container
    /// (1.17) — nil: none — and its data tables written in HTML (K45), read
    /// together (`quoteBodyBlocks`) only when a line asks: a run of three
    /// backticks or tildes, a line that far in, a `<table>` at a line's
    /// start (looked for only in a body that holds a `<`).
    private static func bodyBlocks(_ raw: [String], _ content: String)
        -> (code: MarkdownBlockParser.QuoteBodyFences?, htmlTables: [Int: MarkdownBlockParser.HTMLDataTable]) {
        guard containsRun(of: UInt8(ascii: "`"), count: 3, in: content)
            || containsRun(of: UInt8(ascii: "~"), count: 3, in: content)
            || raw.contains(where: { MarkdownBlockParser.startsFourColumnsIn($0[...]) && !isBlankLine($0) })
            || (holdsByte(UInt8(ascii: "<"), in: content) && raw.contains(where: MarkdownBlockParser.leadsWithTableTag))
        else { return (nil, [:]) }
        let read = MarkdownBlockParser.quoteBodyBlocks(raw)
        return (read.fences.opens.contains(true) ? read.fences : nil, read.htmlTables)
    }

    /// The shown lines of a body with a block of its own — a fenced block
    /// (`fences`) or a display formula (`formulaParagraphs`, read on the RAW
    /// lines as the page reads them): ONE soft-break join over the whole
    /// body, each fence a block that becomes its `.code` line
    /// (`fencesAreBlocks`), each formula paragraph's lines stand-ins that
    /// become its `.displayMath` lines (`standIns`). So the lines after a
    /// block go on with the body's items, as its nesting reads them
    /// (`QuotedBodyLists`): `> - a⏎>   ```⏎>   x⏎>   ```⏎>   b⏎> 2. y` is a
    /// block and a paragraph under the item, then a new list (GitHub), and
    /// so is `> - a⏎>⏎>   b⏎> 2. y` in a body with a formula, where a join
    /// of the lines after the block (or of each paragraph: the release's
    /// reading of a body with `$$`) alone made "b 2. y" one paragraph. A
    /// dashed line right after a block has no text above it
    /// (`isQuotedRule`): a rule.
    ///
    /// `fences` nil: a footnote's text, whose fences are no blocks of its
    /// own — the join reads them as it reads a body without blocks
    /// (`textLines`), and only blank lines end a formula paragraph.
    ///
    /// `tables` (v1.18): the body's tables by header line (`bodyTables`),
    /// each a block of the join as a fenced block is — its header line
    /// stands for it, its other lines are no line of the join — that
    /// becomes its `.table` line.
    private static func joinedAroundBlocks(_ raw: [String], _ blockFences: MarkdownBlockParser.QuoteBodyFences?,
                                           tables: [Int: BodyTable]? = nil,
                                           headings: Bool, definitions: InlineDrawnWalk.Definitions,
                                           anchors: ((Int, [String]) -> Void)? = nil,
                                           _ columns: inout ParagraphColumns) -> [(line: QuotedBodyLine, first: Int)] {
        let none = [Bool](repeating: false, count: raw.count)
        let fences = blockFences ?? (none, none, [Int](repeating: 0, count: raw.count))
        let (standIns, formulas) = formulaParagraphs(raw, blockFences)
        // The join's blocks: the fenced blocks and the tables.
        var blocks = blockFences
        if let tables, var withTables = blocks {
            for (header, table) in tables {
                withTables.opens[header] = true
                for line in (header + 1)..<table.end { withTables.inside[line] = true }
            }
            blocks = withTables
        }
        var headingLines = Set<Int>()
        var htmlLines: [Int: QuotedHTMLLine] = [:]
        let joined = joinSoftBreaksIndexed(raw, quoteBody: true, bodyFences: blocks.map(fenceEdges),
                                           fencesAreBlocks: blockFences != nil,
                                           standIns: formulas.isEmpty ? nil : standIns,
                                           headingLine: headings ? { headingLines.insert($0) } : nil,
                                           htmlLine: headings && raw.contains(where: leadsWithTag)
                                               ? { htmlLines[$0] = $1 } : nil,
                                           definitions: definitions, tookHardBreak: nil)
        var result: [(line: QuotedBodyLine, first: Int)] = []
        result.reserveCapacity(joined.count + formulas.count)
        var previous: (line: String, first: Int)?
        var nextFormulas = 0
        /// The formula paragraphs that start before `line`, in place.
        func placeFormulas(before line: Int) {
            while nextFormulas < formulas.count, formulas[nextFormulas].first < line {
                let paragraph = formulas[nextFormulas]
                result += paragraph.latex.map { (.displayMath(latex: $0), paragraph.first) }
                nextFormulas += 1
                previous = nil
            }
        }
        for entry in joined {
            placeFormulas(before: entry.first)
            if let table = tables?[entry.first] {
                if !table.ids.isEmpty { anchors?(entry.first, table.ids) }
                result.append((.table(table), entry.first))
                previous = nil
                continue
            }
            if fences.opens[entry.first] {
                var end = entry.first + 1
                while end < raw.count, fences.inside[end] { end += 1 }
                result.append((quotedCodeLine(raw, opening: entry.first, end: end,
                                              indented: fences.indented[entry.first]), entry.first))
                previous = nil
                continue
            }
            bodyLine(entry, under: previous, raw: raw, headingLines: headings ? headingLines : nil,
                     htmlLines: htmlLines, anchors: anchors, definitions: definitions, columns: &columns,
                     into: &result)
            previous = entry
        }
        placeFormulas(before: raw.count)
        return result
    }

    /// What a line the body's soft-break join gave is — THE one place a
    /// quote's or an alert's joined line gets its kind (both readings of a
    /// body, `textLines` and `joinedAroundBlocks`, ask here; a fenced block
    /// and a display formula are decided before the join): a blank line, a
    /// heading, a rule, else text — appended to `result`. `entry`: the joined
    /// line and the body line it starts on; `previous`: the join's line
    /// before it, nil at the body's start and right after a fenced block or
    /// a formula paragraph.
    ///
    /// `headingLines` (a quote's or an alert's body, 1.17): the lines the
    /// join read as headings (`joinSoftBreaksIndexed(headingLine:)`) — an
    /// ATX heading (`atxHeading`, closing hashes dropped), an item whose
    /// content is one (a heading row), or a Setext underline, which makes
    /// the paragraph above it a heading (`setextHeading`: no line of its
    /// own). Every other dashed line there is a rule. Nil (a footnote's
    /// text): no heading; a dashed line is a rule unless it underlines a
    /// line of text (`isQuotedRule`), which stays its text.
    ///
    /// `htmlLines` (a quote's or an alert's body, v1.18 K40): what the join
    /// made of its HTML lines (`QuotedHTMLLine`), each the line its Markdown
    /// twin is — `<hr>` the rule `---` is, `<h2>T</h2>` the heading `## T`
    /// is, a hidden wrapper no line, and a paragraph an HTML boundary parted
    /// from a paragraph or a table right above it a blank line's paragraph
    /// break after that one (`breaksAfter`; none after a heading, a rule,
    /// code or a formula, as the twin needs no blank line there).
    ///
    /// `anchors` (`quotedBodyLinesIndexed(anchors:)`): told the `id`s of
    /// the tags an HTML line no longer shows, by the line's index — a hidden
    /// line's, a heading's own, a wrapper's dropped from the paragraph it
    /// leads (one kept in it is the paragraph's, read with its text).
    private static func bodyLine(_ entry: (line: String, first: Int), under previous: (line: String, first: Int)?,
                                 raw: [String], headingLines: Set<Int>?, htmlLines: [Int: QuotedHTMLLine] = [:],
                                 anchors: ((Int, [String]) -> Void)? = nil,
                                 definitions: InlineDrawnWalk.Definitions,
                                 columns: inout ParagraphColumns,
                                 into result: inout [(line: QuotedBodyLine, first: Int)]) {
        let line = entry.line
        if !htmlLines.isEmpty, let html = htmlLines[entry.first] {
            switch html {
            case .hidden(let ids):
                if !ids.isEmpty { anchors?(entry.first, ids) }
                return
            case .rule:
                result.append((.rule(source: line), entry.first))
                return
            case .heading(let level, let title, let id):
                if let id { anchors?(entry.first, [id]) }
                result.append((.heading(level: level, title: title, source: line), entry.first))
                return
            case .breaksBefore:
                if breaksAfter(result.last?.line) { result.append((.blank, entry.first)) }
            case .parted(let leading, let laterIds):
                if breaksAfter(result.last?.line) { result.append((.blank, entry.first)) }
                // Each block before the last, as the page read it at the
                // line's start: its paragraph and the break after it. The
                // last block, and what joins it, reads on as a paragraph.
                var rest = Substring(line)
                var parted = true
                for block in leading {
                    guard rest.hasPrefix(block) else {
                        parted = false
                        break
                    }
                    rest = rest.dropFirst(block.count).drop { $0 == " " || $0 == "\t" }
                }
                if parted {
                    for block in leading {
                        result.append((.text(block), entry.first))
                        result.append((.blank, entry.first))
                    }
                } else {
                    rest = Substring(line)
                }
                // Its lone openers go, their ids standing for them as the
                // page's layout events' do (a later block's `id` is no
                // target there: `HTMLBlockSyntax.layoutEvents`).
                let firstBlock = leading.isEmpty || !parted
                var ids: [String] = []
                // `rest` holds its whole paragraph; below it, the page's
                // reach (`layoutCloserBelow`).
                let shown = Self.withoutLoneOpeners(String(rest), leading: [], closedBelow: {
                    MarkdownBlockParser.layoutCloserBelow($0, from: entry.first + 1, in: raw)
                }) {
                    if firstBlock, let id = HTMLBlockSyntax.layoutTag($0)?.id { ids.append(id) }
                }
                // Without its openers the paragraph must still be text: the
                // page draws `<center>---` as the text "---" and `<p>- a` as
                // "- a", which a body line reads as a rule or an item (a task
                // box). Such a paragraph keeps its openers, as 1.17 drew it.
                if shown.utf8.count != rest.utf8.count, isThematicBreak(shown) || ListMarker.read(shown) != nil {
                    if !laterIds.isEmpty { anchors?(entry.first, laterIds) }
                    bodyLine((String(rest), entry.first), under: previous, raw: raw, headingLines: headingLines,
                             definitions: definitions, columns: &columns, into: &result)
                    return
                }
                ids += laterIds
                if !ids.isEmpty { anchors?(entry.first, ids) }
                bodyLine((shown, entry.first), under: previous, raw: raw, headingLines: headingLines,
                         definitions: definitions, columns: &columns, into: &result)
                return
            case .wrapperLead(let ids):
                if breaksAfter(result.last?.line) { result.append((.blank, entry.first)) }
                // The paragraph's drawn text: without the wrapper unless its
                // tags pair in it (`withoutLoneLead`).
                let text = withoutLoneLead(line, lead: raw[entry.first])
                if text.utf8.count != line.utf8.count {
                    if !ids.isEmpty { anchors?(entry.first, ids) }
                    bodyLine((text, entry.first), under: previous, raw: raw, headingLines: headingLines,
                             definitions: definitions, columns: &columns, into: &result)
                    return
                }
            }
        }
        if isBlankLine(line) {
            result.append((.blank, entry.first))
            return
        }
        guard let headingLines else {
            let isRule = isQuotedRule(line, under: previous, columns: &columns)
            result.append((isRule ? .rule(source: line) : .text(line), entry.first))
            return
        }
        if headingLines.contains(entry.first) {
            if let underline = MarkdownBlockParser.SetextUnderline(line) {
                if let paragraph = result.last, case .text(let source) = paragraph.line {
                    // A wrapper that leads the paragraph is no line of its
                    // title: `<div>⏎text⏎===` is "text", as on the page.
                    var titleFirst = paragraph.first
                    if case .wrapperLead? = htmlLines[titleFirst], titleFirst + 1 < entry.first { titleFirst += 1 }
                    result[result.count - 1] = (setextHeading(level: underline.level, source: source,
                                                              lines: raw[titleFirst..<entry.first],
                                                              definitions: definitions),
                                                paragraph.first)
                    return
                }
            } else if let heading = atxHeading(ofBodyLine: line) {
                result.append((.heading(level: heading.level, title: heading.title, source: line), entry.first))
                return
            }
        }
        result.append((isThematicBreak(line) ? .rule(source: line) : .text(line), entry.first))
    }

    /// Whether a paragraph an HTML boundary starts under `line` stands a
    /// blank line below it, as in its Markdown twin: under text (else one
    /// paragraph) and under a table (else a row of it); never under a
    /// heading, a rule, code or a formula, which a twin's next line follows
    /// directly.
    private static func breaksAfter(_ line: QuotedBodyLine?) -> Bool {
        switch line {
        case .text?, .table?: return true
        default: return false
        }
    }

    /// `line`, a paragraph of a body that the wrapper line `lead` leads
    /// (`QuotedHTMLLine.wrapperLead`), as it is drawn: without the wrapper's
    /// text when none of the layout tags it opens is closed in the rest.
    /// Alone, they would show their characters where the page draws no
    /// wrapper (`<div>⏎===` is "===", `<div>⏎text⏎<h2>T</h2>⏎</div>` the
    /// text "text"). With a closer there (`</div>` on a line of its text, or
    /// the closing wrapper the join gave it) the pair hides both (K12) and
    /// the line is kept as written, as before 1.18 (also when only some of
    /// its tags are closed: dropped, the others' closers would show).
    private static func withoutLoneLead(_ line: String, lead: String) -> String {
        var trimmed = lead
        while trimmed.last == " " || trimmed.last == "\t" { trimmed.removeLast() }
        let prefix = paragraphLine(trimmed, first: true, quoteBody: true)
        guard line.hasPrefix(prefix), case .tags(let tags)? = HTMLImageSyntax.scan(lead[...]) else { return line }
        let rest = line.dropFirst(prefix.count).drop { $0 == " " }
        let lowered = rest.lowercased()
        /// Whether `</name` followed by `>` or white space is in the rest.
        func closes(_ name: String) -> Bool {
            var from = lowered.startIndex
            while let found = lowered.range(of: "</" + name, range: from..<lowered.endIndex) {
                if found.upperBound == lowered.endIndex || [">", " ", "\t"].contains(lowered[found.upperBound]) {
                    return true
                }
                from = found.upperBound
            }
            return false
        }
        // Each NAME is looked for once: the names are only the layout ones
        // (`HTMLBlockSyntax.layoutTags`, a handful), so a lead of a thousand
        // `<div>`s scans the rest a few times, never its tags times its
        // length (`> ` + `<div>` x 4000 over 4000 lines took 8 s
        // to open).
        var asked = Set<String>()
        return tags.layout.contains { asked.insert($0.tag.name).inserted && closes($0.tag.name) } ? line : String(rest)
    }

    /// The ATX heading a body line the join read as one stands for: the
    /// line's own (its indent is the join's to judge), or an item's content
    /// (a heading row).
    private static func atxHeading(ofBodyLine line: String) -> (level: Int, title: String)? {
        if let innermost = itemMarkers(line).last {
            return MarkdownBlockParser.atxHeading(String(line[innermost.contentStart...]))
        }
        return MarkdownBlockParser.atxHeading(MarkdownBlockParser.markerLine(line))
    }

    /// The heading a Setext underline makes of the paragraph above it in a
    /// body: `source`, the paragraph's joined line (an item line for an
    /// item's first paragraph: a heading row), and `lines`, its body lines.
    /// The title is a Setext heading block's (`setextTitle`: the lines
    /// trimmed and joined by "\n", a hard break's backslash dropped, the
    /// last line's kept — `> a\⏎> ---` is "a\"), an item line's marker
    /// left out. Its lines are the paragraph as the page buffers it: a line
    /// of nothing but `<br>` tags is a hard break of the line above
    /// (`MarkdownBlockParser.foldLineBreaks`, the block loop's wrapper-only
    /// branch) and nothing at the paragraph's start — `> a⏎> <br>⏎> b⏎> ===`
    /// is titled "a⏎b" ("a b" in the Contents), as `a⏎<br>⏎b⏎===` is,
    /// never "a <br> b" — unless the line end is inside a
    /// code span, where the tags are the span's text (`` > `a⏎> <br>⏎> b`⏎>
    /// === `` is the code "a <br> b", `unfoldingLineBreaksInCode`), as the
    /// page's title reads them.
    private static func setextHeading(level: Int, source: String, lines: ArraySlice<String>,
                                      definitions: InlineDrawnWalk.Definitions) -> QuotedBodyLine {
        var lines = Array(lines)
        var source = source
        // The first line is an item's text (no tag line, whatever it holds).
        var itemText = false
        if let first = lines.first, let innermost = itemMarkers(first).last {
            // A task's title starts after its box, which the row draws from
            // `source` (`> - [ ] x⏎>   ===` is "☐ x", as the page's `- [ ] x⏎  ===`;
            // never "☐ [ ] x"), only when a
            // title is left: `> - [ ] ⏎>   ===` is the h1 "[ ]" under a bullet, as
            // the page's (`MarkdownBlockParser`'s item Setext branch),
            // its row drawn from the item line without the white space that
            // made the box. The box is the joined line's, as the row draws it
            // (`> - [ ]⏎>   b⏎>   ===` draws one: its line joins "- [ ] b"), and
            // its three characters start the item line's text.
            let box = taskTextStart(source)
            let afterBox = box.map { _ in
                first[innermost.contentStart...].dropFirst(3).drop { $0 == " " || $0 == "\t" }
            }
            if let afterBox, !(isBlankLine(afterBox) && lines.dropFirst().allSatisfy({ isBlankLine($0) })) {
                lines[0] = String(afterBox)
            } else {
                lines[0] = String(first[innermost.contentStart...])
                if box != nil {
                    while source.last == " " || source.last == "\t" { source.removeLast() }
                }
            }
            itemText = true
            if isBlankLine(lines[0]), lines.count > 1 {
                lines.removeFirst()
                itemText = false
            }
        }
        var buffered: [String] = []
        buffered.reserveCapacity(lines.count)
        var folds: [Int: MarkdownBlockParser.LineBreakFold] = [:]
        for (offset, line) in lines.enumerated() {
            if !(itemText && offset == 0), HTMLBlockSyntax.lineBreakCount(line[...]) != nil {
                if let last = buffered.indices.last {
                    MarkdownBlockParser.foldLineBreaks(line, into: &buffered[last], recording: &folds[last])
                }
                continue
            }
            buffered.append(line)
        }
        if !folds.isEmpty { MarkdownBlockParser.unfoldingLineBreaksInCode(&buffered, folds: folds, definitions: definitions) }
        return .heading(level: level, title: MarkdownBlockParser.setextTitle(buffered.isEmpty ? lines : buffered,
                                                                             definitions: definitions),
                        source: source)
    }

    /// Whether `text` holds `count` `byte`s in a row (```` ``` ````, `~~~`,
    /// `$$`) — a byte scan: Foundation's `contains` pays a bridge on every
    /// call, and a quote's body is read for these on every line of every
    /// quote (it cost a quote-heavy document 3 % of its parse). Not generic
    /// to its callers: a generic called from another file is not
    /// specialized in a build that compiles file by file (Debug), and
    /// there the scan cost more than the trimming it saves (measured with
    /// `-O` per file; Release compiles the whole module).
    static func containsRun(of byte: UInt8, count: Int, in text: String) -> Bool {
        containsRun(of: byte, count: count, inUTF8: text.utf8)
    }

    /// `containsRun` on a slice.
    static func containsRun(of byte: UInt8, count: Int, in text: Substring) -> Bool {
        containsRun(of: byte, count: count, inUTF8: text.utf8)
    }

    private static func containsRun<Units: Sequence>(of byte: UInt8, count: Int, inUTF8 units: Units) -> Bool
    where Units.Element == UInt8 {
        var run = 0
        for unit in units {
            guard unit == byte else {
                run = 0
                continue
            }
            run += 1
            if run == count { return true }
        }
        return false
    }

    /// The shown lines of a body with no block of its own and no `$$` (a
    /// quote's, an alert's or a footnote's): its one soft-break join, each
    /// joined line's kind from `bodyLine`. `columns`: the body's, for
    /// `isQuotedRule`. A body with a block or a formula is read by
    /// `joinedAroundBlocks`.
    private static func textLines(_ raw: [String], headings: Bool, definitions: InlineDrawnWalk.Definitions,
                                  anchors: ((Int, [String]) -> Void)? = nil,
                                  columns: inout ParagraphColumns) -> [(line: QuotedBodyLine, first: Int)] {
        var headingLines = Set<Int>()
        // Only a line led by `<` is ever reported (`quotedHTMLShape`): a
        // body without one passes no callback, so it allocates none.
        var htmlLines: [Int: QuotedHTMLLine] = [:]
        let joined = joinSoftBreaksIndexed(raw, quoteBody: true,
                                           headingLine: headings ? { headingLines.insert($0) } : nil,
                                           htmlLine: headings && raw.contains(where: leadsWithTag)
                                               ? { htmlLines[$0] = $1 } : nil,
                                           definitions: definitions, tookHardBreak: nil)
        var result: [(line: QuotedBodyLine, first: Int)] = []
        result.reserveCapacity(joined.count)
        for index in joined.indices {
            bodyLine(joined[index], under: index > 0 ? joined[index - 1] : nil, raw: raw,
                     headingLines: headings ? headingLines : nil, htmlLines: htmlLines, anchors: anchors,
                     definitions: definitions, columns: &columns, into: &result)
        }
        return result
    }

    /// Whether a line the body's soft-break join gave a line of its own is
    /// a rule: a thematic break as the join reads it (`isThematicBreak`, its
    /// own test of a structural line — no second reading), unless it is a
    /// Setext underline right under a line of text (`> a⏎> ---`, GitHub's
    /// heading, which a quote does not draw: it stays the text it was).
    /// The underline counts from the content column of the item the
    /// paragraph is in (`underlines(ownerColumn:)`): at that column or up to
    /// three past it, it is inside the item (`> - a⏎>␣␣␣---`, GitHub's
    /// heading in the item: text); left of it the item ends and the line is
    /// a rule (`> - a⏎> ---`, `> - a⏎>⏎>␣␣␣b⏎> ---`: a list, then a rule —
    /// a Setext underline is never a lazy line). Under an item line that
    /// column is the innermost item's; under any other paragraph line it is
    /// the item the paragraph's first line belongs to (`ParagraphColumns`,
    /// read only here). `previous`: the join's line before it and the body
    /// line it starts on, nil at the start.
    private static func isQuotedRule(_ line: String, under previous: (line: String, first: Int)?,
                                     columns: inout ParagraphColumns) -> Bool {
        guard isThematicBreak(line) else { return false }
        guard let previous, classify(previous.line) != .structural,
              let underline = MarkdownBlockParser.SetextUnderline(line) else { return true }
        let ownerColumn = itemMarkers(previous.line).last?.contentColumn ?? columns.column(atLine: previous.first)
        return !underline.underlines(ownerColumn: ownerColumn)
    }

    /// The content column of the item each line of a quote's or an alert's
    /// body belongs to (0 outside every item), asked before the line is
    /// read (`QuoteBodyItems.contentColumn(owning:)`, the nesting's own
    /// answer; a fence starts a block, its lines are skipped): what a
    /// paragraph starting on that line counts a Setext underline from
    /// (`isQuotedRule`). Read once per body, and only when a dashed line
    /// right under a paragraph line that is no item line asks — and then
    /// only a body with an item line: a quote without such a line never
    /// reads its lines for it.
    private struct ParagraphColumns {
        private let body: [String]
        private var columns: [Int]?

        init(_ body: [String]) {
            self.body = body
        }

        mutating func column(atLine line: Int) -> Int {
            if columns == nil { columns = Self.read(body) }
            return columns?[line] ?? 0
        }

        private static func read(_ body: [String]) -> [Int] {
            var columns = [Int](repeating: 0, count: body.count)
            guard body.contains(where: MarkdownRenderer.isListItem) else { return columns }
            #if DEBUG
            MarkdownRenderer.paragraphColumnBodiesReadForTesting += 1
            #endif
            let fences = MarkdownBlockParser.quoteBodyFences(body, indentedCode: false)
            var items = MarkdownBlockParser.QuoteBodyItems()
            for (index, line) in body.enumerated() where !fences.inside[index] {
                columns[index] = items.contentColumn(owning: line)
                if fences.opens[index] {
                    items.block(startingAt: line)
                } else {
                    items.read(line)
                }
            }
            return columns
        }
    }

    #if DEBUG
    /// Tests: how many bodies `ParagraphColumns` read line by line.
    static var paragraphColumnBodiesReadForTesting = 0
    /// Tests: the work inline HTML tags cost the inline pass — bytes the tag
    /// lexer looked at, open-tag stack operations, the nodes the spaces pass
    /// and the link fill visited (`InlineHTMLTests.testThousandsOfTagsAreLinear`).
    /// Counted PER THREAD, as `MarkdownBlockParser.ScanCounter`: parses run
    /// off-main, several at once, and tests run in parallel; a test reads
    /// the count of its own renders only.
    static var inlineTagWorkForTesting: Int {
        get { Thread.current.threadDictionary[inlineTagWorkKey] as? Int ?? 0 }
        set { Thread.current.threadDictionary[inlineTagWorkKey] = newValue }
    }
    private static let inlineTagWorkKey = "QuickMD.MarkdownRenderer.inlineTagWork"
    #endif

    /// The fenced block of `raw` opened at `opening`, whose lines run up to
    /// `end` (exclusive; its closing line the last of them when it has one):
    /// its info string and its lines with the fence's indent taken off them
    /// (CommonMark, as the block loop's fenced code). `indented`: an
    /// indented code block's (1.17, `quoteBodyFences`): its lines from
    /// `opening`, that many columns off each, no language — plain.
    private static func quotedCodeLine(_ raw: [String], opening: Int, end: Int, indented: Int = 0) -> QuotedBodyLine {
        if indented > 0 {
            return .code(lines: raw[opening..<end].map { MarkdownBlockParser.removingIndentation($0, upTo: indented) },
                         language: "")
        }
        let marker = MarkdownBlockParser.markerLine(raw[opening])
        let fence = MarkdownBlockParser.fenceOpening(marker) ?? ("`", 3)
        let language = String(marker.dropFirst(fence.length)).trimmingCharacters(in: .whitespaces)
        var last = end
        if end - 1 > opening, MarkdownBlockParser.closesFence(MarkdownBlockParser.markerLine(raw[end - 1]), fence) {
            last = end - 1
        }
        let indent = MarkdownBlockParser.indentColumns(raw[opening])
        let lines = raw[(opening + 1)..<last].map { MarkdownBlockParser.removingIndentation($0, upTo: indent) }
        return .code(lines: lines, language: language)
    }

    /// The fenced blocks of a quote's or an alert's body (its lines, the
    /// markers taken off), as `quoteBodyFences` reads them: `opens[i]`, line
    /// `i` opens one; `closes[i]`, one is over after line `i` — its closing
    /// line (or the body's last line, inside an unclosed one).
    static func quoteBodyFenceEdges(_ lines: [String], indentedCode: Bool = true) -> (opens: [Bool], closes: [Bool]) {
        fenceEdges(MarkdownBlockParser.quoteBodyFences(lines, indentedCode: indentedCode))
    }

    /// `fences` as the join reads them (`quoteBodyFenceEdges`): a block is
    /// over after its last line — its opening one when no line of it follows
    /// (indented code of one line, 1.17).
    private static func fenceEdges(_ fences: MarkdownBlockParser.QuoteBodyFences) -> (opens: [Bool], closes: [Bool]) {
        let closes = fences.inside.indices.map { index in
            (fences.inside[index] || fences.opens[index])
                && (index + 1 == fences.inside.count || !fences.inside[index + 1])
        }
        return (fences.opens, closes)
    }

    /// `lines` with every line of nothing but `<br>` tags
    /// (`HTMLBlockSyntax.lineBreakCount`) read by the page's decision on such
    /// a line (the block loop's wrapper-only branch), inside a quote or an
    /// alert: after paragraph text it is that text's line break (the join has
    /// made it part of that line already); standing alone — a blank line or
    /// the body's edge on both sides, in the body's RAW lines — `.emptyLines`,
    /// one empty line per tag (consecutive tag lines are one joined line by
    /// now); anywhere else nothing, as if the line were not there: next to a
    /// heading, a rule, a block, and at a paragraph's start, where no text is
    /// before it and the paragraph goes on after it
    /// (`droppingLeadingLineBreaks`). Without it such a line was
    /// a line of text that drew an empty line: `> # A⏎> <br>⏎> # B` stood a
    /// line apart from `> # A⏎> # B`, `> # A⏎> <br>⏎> text` from `> # A⏎>
    /// text`; the page draws each pair alike.
    ///
    /// "Alone" is the page's own function (`MarkdownBlockParser
    /// .standingLineBreaks`), asked about the raw lines: never the shown lines
    /// around it, which lose what draws nothing — `> <br>⏎> $$$$` stood alone
    /// there and drew an empty line where the page draws nothing.
    /// `raw`: the body's lines (`first` indexes them).
    ///
    /// A blank line is a paragraph break BETWEEN two shown lines: one with
    /// nothing shown before it, right after another, or with nothing shown
    /// after it draws nothing, as blank lines on the page do. Only what
    /// draws nothing puts one there — an empty formula (`$$$$`, `$$ $$`: no
    /// line, `formulaParagraphs`) or a tag line that does not stand alone:
    /// `> $$$$⏎>⏎> end` stood a paragraph break lower than `> end`, `> a⏎>⏎>
    /// $$$$⏎>⏎> b` two breaks apart.
    private static func standingLineBreaks(_ lines: [(line: QuotedBodyLine, first: Int)], raw: [String])
        -> [(line: QuotedBodyLine, first: Int)] {
        var result: [(line: QuotedBodyLine, first: Int)] = []
        result.reserveCapacity(lines.count)
        for entry in lines {
            if entry.line == .blank {
                if let last = result.last, last.line != .blank { result.append(entry) }
                continue
            }
            guard case .text(let text) = entry.line else {
                result.append(entry)
                continue
            }
            guard HTMLBlockSyntax.lineBreakCount(text[...]) != nil else {
                result.append((.text(droppingLeadingLineBreaks(text, raw: raw, from: entry.first)), entry.first))
                continue
            }
            guard let run = MarkdownBlockParser.standingLineBreaks(raw, at: entry.first, sourceLine: { $0 },
                                                                   allLines: raw, firstContentLine: 0) else { continue }
            result.append((.emptyLines(run.breaks), entry.first))
        }
        if result.last?.line == .blank { result.removeLast() }
        return result
    }

    /// `text`, a joined paragraph whose first line is `raw[first]`, without
    /// the lines of nothing but `<br>` tags it starts with: the page's
    /// decision on each (`standingLineBreaks`) — no paragraph text before
    /// it, and the paragraph goes on after it, so it stands not alone — is
    /// nothing. The join wrote each as its tags (`paragraphLine`: no white
    /// space around them) and then a soft break's space or a hard break's
    /// `hardBreakJoin`; anything else is left as it is. A line indented four
    /// columns is the page's code, never such a line.
    private static func droppingLeadingLineBreaks(_ text: String, raw: [String], from first: Int) -> String {
        func isTagLine(_ index: Int) -> Bool {
            raw.indices.contains(index) && MarkdownBlockParser.indentColumns(raw[index]) < 4
                && HTMLBlockSyntax.lineBreakCount(raw[index][...]) != nil
        }
        guard isTagLine(first) else { return text }
        var rest = Substring(text)
        var index = first
        while isTagLine(index) {
            let tags = raw[index].trimmingCharacters(in: markerWhitespace)
            guard rest.hasPrefix(tags) else { return text }
            rest = rest.dropFirst(tags.count)
            guard let separator = rest.first, separator == " " || String(separator) == hardBreakJoin else { return text }
            rest = rest.dropFirst()
            index += 1
        }
        return rest.isEmpty ? text : String(rest)
    }

    /// The indices of `raw` (a quote or alert body's lines) that
    /// `quotedBodyLines` shows as display formulas: every line of a display
    /// formula as the page reads it, read by the one reader
    /// `quotedBodyLinesIndexed` uses (`formulaParagraphs`, with the body's
    /// blocks of code read as it reads them: `bodyBlocks`). Empty
    /// without `$$`.
    static func displayFormulaLines(_ raw: [String]) -> Set<Int> {
        guard raw.contains(where: { containsRun(of: UInt8(ascii: "$"), count: 2, in: $0) }) else { return [] }
        let none = [Bool](repeating: false, count: raw.count)
        let fences = bodyBlocks(raw, raw.joined(separator: "\n")).code
            ?? (none, none, [Int](repeating: 0, count: raw.count))
        let standIns = formulaParagraphs(raw, fences).standIns
        return Set(standIns.indices.filter { standIns[$0] })
    }

    /// The display formulas of `raw` (a body's lines), read on the RAW
    /// lines. `standIns[i]`: line `i` is one of their lines; `formulas`:
    /// each one's first line and its formulas, in order (none for an empty
    /// `$$$$`, which the page draws as nothing).
    ///
    /// A quote's or an alert's body (`blockFences` given):
    /// every `$$` line outside its blocks of code is read as the
    /// block loop reads a page's (`MarkdownBlockParser.BodyFormulaReader`)
    /// — a formula of one line or a block to its closing line, which ends
    /// the paragraph around it; `$$x$$ text` and an unclosed `$$` stay
    /// text. The quote draws what the page draws: `> $$x^2$$⏎> text` is a
    /// formula and a paragraph, `> $$x$$⏎> Title⏎> ===` a formula and the
    /// heading "Title", `> $$⏎>     x^2⏎> $$` a formula. Until then a
    /// formula needed a paragraph of its own (made only of formulas), and
    /// next to text was the text's inline formula.
    ///
    /// A footnote's text (`blockFences` nil) keeps GitHub's paragraphs: a
    /// paragraph (between blank lines) made only of `$$…$$` formulas
    /// (`displayFormulas`) shows them as display formulas.
    private static func formulaParagraphs(_ raw: [String], _ blockFences: MarkdownBlockParser.QuoteBodyFences?)
        -> (standIns: [Bool], formulas: [(first: Int, latex: [String])]) {
        let none = [Bool](repeating: false, count: raw.count)
        var standIns = none
        var formulas: [(first: Int, latex: [String])] = []
        guard raw.contains(where: { containsRun(of: UInt8(ascii: "$"), count: 2, in: $0) }) else {
            return (standIns, formulas)
        }
        if let fences = blockFences {
            var reader = MarkdownBlockParser.BodyFormulaReader(raw)
            var index = 0
            while index < raw.count {
                guard !fences.opens[index], !fences.inside[index], let opening = reader.opening(at: index) else {
                    index += 1
                    continue
                }
                switch opening {
                case .text:
                    index += 1
                case .singleLine(let latex):
                    standIns[index] = true
                    formulas.append((index, latex.isEmpty ? [] : [latex]))
                    index += 1
                case .block(let closingLine, let closingText):
                    let latex = reader.latex(ofBlockAt: index, closingLine: closingLine, closingText: closingText)
                    for line in index...closingLine { standIns[line] = true }
                    formulas.append((index, latex.isEmpty ? [] : [latex]))
                    index = closingLine + 1
                }
            }
            return (standIns, formulas)
        }
        /// `lines` as one paragraph of formulas, when it is one.
        func take(_ lines: Range<Int>) {
            guard let found = displayFormulas(Array(raw[lines])) else { return }
            for index in lines { standIns[index] = true }
            formulas.append((lines.lowerBound, found))
        }
        var start: Int?
        func close(_ end: Int) {
            guard let first = start else { return }
            start = nil
            take(first..<end)
        }
        for index in raw.indices {
            if isBlankLine(raw[index]) {
                close(index)
            } else if start == nil {
                start = index
            }
        }
        close(raw.count)
        return (standIns, formulas)
    }

    /// The formulas of a paragraph made only of `$$…$$` formulas (white space
    /// between them), each trimmed; nil when anything else is in it or a
    /// formula is empty.
    static func displayFormulas(_ paragraph: [String]) -> [String]? {
        var rest = paragraph.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)[...]
        guard rest.hasPrefix("$$") else { return nil }
        var formulas: [String] = []
        while !rest.isEmpty {
            guard rest.hasPrefix("$$") else { return nil }
            let body = rest.dropFirst(2)
            guard let close = body.range(of: "$$") else { return nil }
            let latex = body[..<close.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !latex.isEmpty else { return nil }
            formulas.append(latex)
            rest = body[close.upperBound...].drop(while: { $0.isWhitespace || $0.isNewline })
        }
        return formulas.isEmpty ? nil : formulas
    }

    // MARK: - List Indentation
    //
    // A list item is one paragraph: "<indent spaces><marker> <item text>".
    // Two things have to happen for it to read as a list:
    //
    //  1. Nesting — carried by the leading spaces in the marker prefix. It
    //     lives in the CHARACTERS as well as in the paragraph style: copy and
    //     search read them, and print/PDF draws them (its SwiftUI `Text`
    //     ignores NSParagraphStyle; the prefix is drawn as written).
    //  2. A hanging indent so a wrapped item's continuation lines line up under
    //     the item text instead of falling back to the marker's own margin
    //     (which made bullets/numbers and body text share one left edge).
    //     Only the paragraph style can express that. The NSTextView pipeline
    //     gets it; print reads the same two numbers from it and draws the
    //     prefix (`HangingPrefixLengthAttribute`) in its own column, the text at the
    //     hang (`PrintedText`, 1.17) — before that a printed list wrapped
    //     flush-left.

    /// Points between the text margin and a list marker, at 1.0 zoom. Separates
    /// the list from surrounding paragraphs at every nesting level.
    private static let listGutter: CGFloat = 16

    /// Spaces prepended per nesting level.
    private static let listIndentUnit = "    "

    /// Nesting level from a list line's leading whitespace, counting a tab as
    /// one nesting step — ONLY where nothing knows the line's place in the
    /// nesting (`render(_:)` and other direct callers). The parser gives
    /// every item line its depth instead (`ListNesting.itemDepth` →
    /// `listLevel(depth:)`, 1.17): a line cannot tell two-space from
    /// four-space nesting, so one level per two columns indented a
    /// four-space document a step deeper than authored, and a list under
    /// `10.` (four columns) a step deeper than the lists under `1.`–`9.`.
    static func listLevel(for whitespace: Substring) -> Int {
        min(listLevelColumns(whitespace) / 2, maxListLevel)
    }

    /// An item's list level from its depth in the nesting (0: a list at the
    /// top), capped so a pathological nesting can't push text off the right
    /// edge.
    static func listLevel(depth: Int) -> Int {
        min(depth, maxListLevel)
    }

    private static let maxListLevel = 8

    /// The columns `listLevel` counts in `text`: one per character, two for
    /// a tab.
    private static func listLevelColumns(_ text: Substring) -> Int {
        text.utf8.reduce(0) { $0 + ($1 == UInt8(ascii: "\t") ? 2 : 1) }
    }

    /// Where an item line's markers and its text sit, in points from the
    /// list gutter. ONE rule for every nested marker (1.17): it starts
    /// at its level's indent (`indentSpaces`; the level is the item's depth
    /// in the nesting, not its indentation), but never left of the text of
    /// the item that owns it — `max(level indent, parent's text x)`. A
    /// nested bullet a little right of its parent's text is what shows the
    /// hierarchy and stays; under a wide parent (`1. a⏎   - b` in a list
    /// reaching `10.`, whose text starts past the next level's indent) the
    /// marker no longer sticks out to the left. Markers nested on a line and
    /// the items on the lines below line up, marker under marker and text
    /// under text (`- - a⏎  - b`, `1. - a⏎   - b`, `- 1. a⏎  2. b`; GitHub
    /// nests them one inside the other):
    /// - The line's first marker: by the rule against `parent` (the item
    ///   that owns the line, `ListNesting.itemParent`), after its indent
    ///   spaces without one; an ordered one counted and pushed right under
    ///   its list's widest marker (`orderedMarkers`), so the numbers are
    ///   right-aligned and the texts share one edge.
    /// - A marker nested on the line: by the rule against the marker before
    ///   it (its parent, one level up); an ordered one
    ///   right-aligned under its own list's widest, as its siblings below.
    ///
    /// The characters do not change ("    • b", "• • a"), so search, copy
    /// and print read the same text: `renderItemLine` puts each gap between
    /// markers on a line into a kern on the space before the nested marker,
    /// and a nested line's way past its indent to its parent's text into a
    /// kern on its last indent space (`leadKern`: the characters alone reach
    /// it too) plus the paragraph style's first-line lead (the hangs).
    /// Print reads that style as the window does since 1.17 (`PrintedText`:
    /// the prefix, kerns and all, drawn from the first-line start): the
    /// kerns change no x there either. `listItemColumn` takes the text x of
    /// each marker's item from here — one layout for the view, the measurer
    /// and the blocks an item owns.
    struct ItemLineLayout: Equatable {
        /// Each marker as drawn (`DrawnItem.glyphs`, ordered ones counted).
        let glyphs: [String]
        /// Where each glyph starts (`starts[0]`: the first line's lead).
        let starts: [CGFloat]
        /// Where the text of each marker's item starts: its glyph's end.
        let textXs: [CGFloat]
        /// Each marker's list level (`listLevel`, `nestedLevel`).
        let levels: [Int]
        /// The kern on the last indent space of `glyphs[0]` (0: none; never
        /// negative).
        var leadKern: CGFloat = 0
        /// Where the text of each marker's item starts by the characters
        /// alone (the glyphs and their kerns, no paragraph style: what print
        /// drew until 1.17), from the line's start.
        var characterTextXs: [CGFloat] = []
    }

    /// The layout of item line `line` with its `markers` (`itemMarkers`),
    /// counted by `ordered` (the walk's marker for the line; nil: no list
    /// context, every marker shows its own number), its first marker never
    /// left of the text of `parent` (the item that owns the line; nil: none),
    /// at `level` (the line's depth in the nesting, `listLevel(depth:)`;
    /// nil: read from its indentation) — each marker nested on the line one
    /// level deeper than the one before it.
    /// `drawn`: `drawnItem(line, markers:level:)` when the caller has it already.
    /// Measures each glyph once (a measurement is the costly part: every
    /// item line of a document is laid out here) — once per pass with
    /// `widths`.
    func itemLineLayout(_ line: String, markers: [ListMarker], ordered: OrderedMarker?,
                        drawn: DrawnItem? = nil, parent: ListItemColumn? = nil, level: Int? = nil,
                        widths: ItemWidths? = nil) -> ItemLineLayout {
        func width(of string: String) -> CGFloat {
            guard let widths else { return self.width(of: string) }
            if let known = widths.known[string] { return known }
            let measured = self.width(of: string)
            widths.known[string] = measured
            return measured
        }
        var glyphs = (drawn ?? Self.drawnItem(line, markers: markers, level: level)).glyphs
        var starts: [CGFloat] = [], textXs: [CGFloat] = [], levels: [Int] = []
        var characterTextXs: [CGFloat] = []
        var leadKern: CGFloat = 0
        starts.reserveCapacity(markers.count)
        textXs.reserveCapacity(markers.count)
        levels.reserveCapacity(markers.count)
        characterTextXs.reserveCapacity(markers.count)
        for (k, marker) in markers.enumerated() {
            if k == 0 {
                if let ordered { glyphs[0] = ordered.prefix }
                // Ordered items of one list hang under the WIDEST marker of
                // the list and push their own, narrower marker right by the
                // difference — on the first line and wrapped lines alike.
                let own = width(of: glyphs[0])
                let hangWidth = ordered.map { $0.hang == $0.prefix ? own : width(of: $0.hang) } ?? own
                let spaces = glyphs[0].prefix(while: { $0 == " " })
                if let parent, !spaces.isEmpty {
                    // The marker after its indent, but never left of the
                    // parent's text — on screen, and by the characters (the
                    // parent's text by its characters alone). The characters' way
                    // past the indent is a kern on the last indent space, the
                    // rest (the hangs, screen only) the first-line lead.
                    // Neither goes negative: a text on screen is never left
                    // of the same text by the characters.
                    let spacesWidth = width(of: String(spaces))
                    let screenStart = max(spacesWidth, parent.textIndent - scaled(Self.listGutter))
                    let characterStart = max(spacesWidth, parent.characterTextX)
                    leadKern = characterStart - spacesWidth
                    starts.append(screenStart - characterStart + (hangWidth - own))
                    textXs.append(screenStart + hangWidth - spacesWidth)
                    characterTextXs.append(characterStart + own - spacesWidth)
                } else {
                    starts.append(max(0, hangWidth - own))
                    textXs.append(hangWidth)
                    characterTextXs.append(own)
                }
                levels.append(level ?? Self.listLevel(for: line[..<marker.start]))
                continue
            }
            let level = level.map { Self.listLevel(depth: $0 + k) } ?? Self.nestedLevel(marker, in: line)
            // Its level's indent, never left of the text of the marker
            // before it (the outer list's widest number can reach past the
            // indent: `1. - a` in a list up to `10.`).
            let boxStart = max(width(of: Self.indentSpaces(level)), textXs[k - 1])
            let start: CGFloat
            let textX: CGFloat
            if let counted = k - 1 < (ordered?.nested.count ?? 0) ? ordered?.nested[k - 1] : nil {
                glyphs[k] = String(counted.prefix.drop(while: { $0 == " " }))
                textX = boxStart + width(of: String(counted.hang.drop(while: { $0 == " " })))
                start = textX - width(of: glyphs[k])
            } else {
                start = boxStart
                textX = start + width(of: glyphs[k])
            }
            // The gap before this marker is a kern both ways (`renderItemLine`).
            characterTextXs.append(characterTextXs[k - 1] + textX - textXs[k - 1])
            starts.append(start)
            textXs.append(textX)
            levels.append(level)
        }
        return ItemLineLayout(glyphs: glyphs, starts: starts, textXs: textXs, levels: levels,
                              leadKern: leadKern, characterTextXs: characterTextXs)
    }

    /// An item line: its markers placed by `layout`, then its text, hanging
    /// under the innermost item's text. A task's box takes the checkbox
    /// colour when checked — a lone task's indent spaces with it, as before;
    /// markers before a nested box (`- - [x] t`) keep the text colour.
    private func renderItemLine(_ item: DrawnItem, layout: ItemLineLayout) -> AttributedString {
        let glyphs = layout.glyphs
        let nested = glyphs.count > 1
        var attr = AttributedString(nested ? glyphs.joined() : glyphs[0])
        let prefixLength = attr.characters.count
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(item.task == true && !nested ? theme.checkboxColor : theme.textColor)
        if layout.leadKern > 0.01 {
            // A nested line's way past its indent to its parent's text
            // (`ItemLineLayout.leadKern`), on its last indent space.
            let spaces = glyphs[0].prefix(while: { $0 == " " }).count
            let last = attr.characters.index(attr.startIndex, offsetBy: spaces - 1)
            attr.setDualKern(layout.leadKern, in: last..<attr.characters.index(after: last))
        }
        if nested {
            var end = attr.startIndex
            for k in glyphs.indices {
                let start = end
                end = attr.characters.index(start, offsetBy: glyphs[k].count)
                if k + 1 < glyphs.count {
                    // The gap up to the next marker, after this one's space.
                    let kern = layout.starts[k + 1] - layout.textXs[k]
                    if abs(kern) > 0.01 { attr.setDualKern(kern, in: attr.characters.index(before: end)..<end) }
                } else if item.task == true {
                    attr.setDualForeground(theme.checkboxColor, in: start..<end)
                }
            }
        }
        if let checked = item.task { tagTaskBox(&attr, box: checked ? "☑" : "☐") }
        var content = renderInlineFormatting(item.text)
        if item.task == true {
            content.setDualStrikethrough()
            content.setDualForeground(theme.secondaryTextColor)
        }
        // The innermost item owns the line, and its hard break's line.
        Self.markBreaks(&content, lead: bodyCharacters(Self.indentSpaces(layout.levels[layout.levels.count - 1] + 1)))
        attr.append(content)
        let hangWidth = layout.textXs[layout.textXs.count - 1]
        applyHangingIndent(&attr, indent: scaled(Self.listGutter), firstLineLead: layout.starts[0], hangWidth: hangWidth,
                           prefixLength: prefixLength, line: .listItem)
        return attr
    }

    /// What an item's heading row draws besides its title (1.17): the
    /// item's marker as its list lays it out, every x measured once, by the
    /// parser (`itemHeadingRow`). Kept on the block
    /// (`MarkdownBlock.itemHeading`) as these values, never as the drawn
    /// string: the row is drawn when a view asks (`renderHeading`), as every
    /// heading is — kept drawn, a document of heading rows parsed 17 %
    /// slower and held 90 % more memory; measured at each draw, every
    /// re-measure (a window resize) paid the marker's width again.
    struct ItemHeadingRow: Equatable, Sendable {
        /// The marker glyphs as the list draws them, the spaces placing them
        /// first (`ItemLineLayout.glyphs`, joined).
        let glyphs: String
        /// The first line's lead (`ItemLineLayout.starts[0]`) and the kern
        /// on the last space before the marker (`leadKern`).
        let lead: CGFloat
        let leadKern: CGFloat
        /// Where the title starts: right after the heading-sized marker and
        /// its space, never left of the list's text x
        /// (`ItemLineLayout.textXs`, last) — the kern on the marker's last
        /// character (`markerKern`) moves it there.
        let textX: CGFloat
        let markerKern: CGFloat
        /// The item is a task (its box is the last of `glyphs`): whether it is
        /// checked; nil for any other item. The box is drawn as a task item
        /// line's box and a checked task's title as its text.
        var task: Bool? = nil
        /// Its list is drawn from the right edge (`turnedRightToLeft`).
        var isRightToLeft = false
    }

    /// The row an item whose first content is a heading of `level` draws
    /// (`1. # Title`, `- ## h`, `1. a⏎   ---`; decision O10), laid out with
    /// its list (`MarkdownBlockParser.renderPendingRows`: `marker`,
    /// `parent`, `layout` and `listLevel` as for the item line `line`). Nil
    /// for a line without markers.
    func itemHeadingRow(_ line: String, level: Int, marker: OrderedMarker?, parent: ListItemColumn?,
                        layout: ItemLineLayout?, listLevel: Int?) -> ItemHeadingRow? {
        let markers = Self.itemMarkers(line)
        guard !markers.isEmpty else { return nil }
        let layout = layout ?? itemLineLayout(line, markers: markers, ordered: marker,
                                              drawn: Self.drawnItem(line, markers: markers, level: listLevel),
                                              parent: parent, level: listLevel)
        let joined = layout.glyphs.joined()
        let spaces = String(joined.prefix(while: { $0 == " " }))
        let glyphs = joined.dropFirst(spaces.count)
        let natural = layout.starts[0] + width(of: spaces) + layout.leadKern
            + (String(glyphs) as NSString).size(withAttributes: [.font: headerAppKitFont(level: level)]).width
        let textX = max(layout.textXs[layout.textXs.count - 1], natural)
        let last = markers[markers.count - 1]
        return ItemHeadingRow(glyphs: joined, lead: layout.starts[0], leadKern: layout.leadKern, textX: textX,
                              markerKern: textX - natural > 0.01 ? textX - natural : 0,
                              task: last.kind == .bullet ? Self.taskBox(line, after: last)?.checked : nil)
    }

    /// A heading as drawn: a plain one (`renderHeader`), or an item's
    /// heading row (`row`) — ONE line of its list drawn as the heading. The
    /// item's marker stands where an item line's marker does, in the
    /// heading's size and weight (its indent spaces keep the body size: they
    /// place the marker, as on any item line); then the title as the heading
    /// draws it, right after the marker and its space — never left of the
    /// item's text x (the other items' text; a bold marker at a heading size
    /// reaches past it in the bundled faces, so that is a guard); wrapped
    /// title lines stand under its first. A task's box is a task item line's
    /// box (`renderItemLine`): the checkbox colour when checked, tagged for
    /// `TaskBoxLine`; a checked task's title is struck through in the
    /// secondary colour, as its text would be — still the heading's size,
    /// weight, Contents entry and outline.
    /// Every view of a heading asks this: its row, the measurer, print,
    /// search and copy.
    func renderHeading(_ title: String, level: Int, row: ItemHeadingRow?) -> AttributedString {
        guard let row else {
            var heading = renderHeader(title, level: level)
            // Code in a title that reads right to left (#83).
            if TextDirection.mayHoldRightToLeft(title), heading.runs.contains(where: TextDirection.isCode),
               TextDirection.readsRightToLeft(heading) { TextDirection.embedCode(&heading) }
            return heading
        }
        let spaces = String(row.glyphs.prefix(while: { $0 == " " }))
        let glyphs = String(row.glyphs.dropFirst(spaces.count))
        var attr = AttributedString(spaces)
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        if row.leadKern > 0.01, let last = attr.characters.indices.last {
            attr.setDualKern(row.leadKern, in: last..<attr.endIndex)
        }
        var marks = AttributedString(glyphs)
        marks.setDualFont(size: headerFontSize(level: level), bold: true, fonts: theme.fonts)
        marks.setDualForeground(theme.textColor)
        if row.markerKern > 0, let last = marks.characters.indices.last {
            marks.setDualKern(row.markerKern, in: last..<marks.endIndex)
        }
        if let checked = row.task {
            let box: Character = checked ? "☑" : "☐"
            if checked, let index = marks.characters.lastIndex(of: box) {
                marks.setDualForeground(theme.checkboxColor, in: index..<marks.characters.index(after: index))
            }
            tagTaskBox(&marks, box: box)
        }
        attr.append(marks)
        var heading = renderHeader(title, level: level)
        if row.task == true {
            heading.setDualStrikethrough()
            heading.setDualForeground(theme.secondaryTextColor)
        }
        attr.append(heading)
        // The marker and the spaces placing it are what only the first line
        // carries: counted, so print hangs the row as its list
        // (`PrintedText`: the marker in its column, the title at `textX`).
        applyHangingIndent(&attr, indent: scaled(Self.listGutter), firstLineLead: row.lead, hangWidth: row.textX,
                           prefixLength: row.glyphs.count, line: .heading)
        return row.isRightToLeft ? Self.turnedRightToLeft(attr) : attr
    }

    /// Tags the task box in `markers` (an item line's markers, its box last)
    /// for `TaskBoxLine`: the box keeps TextKit's own glyph and font, and its
    /// line is laid out as tall as a plain item's (the fallback font
    /// that draws "☐" made it 2.17 pt taller). Characters, colours, fonts and
    /// every x stay as they were; print never sees the tag.
    private func tagTaskBox(_ markers: inout AttributedString, box: Character) {
        guard let index = markers.characters.lastIndex(of: box) else { return }
        markers[index..<markers.characters.index(after: index)][TaskBoxAttribute.self] = true
    }

    /// Where a list item's text starts: its nesting level and the x of its
    /// text in points from the text margin (the gutter, the text of the item
    /// that owns its line, plus its hang — its list's widest marker for an
    /// ordered item, its own marker otherwise). What a block the item owns
    /// lines up with and a nested item's marker never starts left of
    /// (`ListNesting`).
    struct ListItemColumn: Equatable, Sendable {
        let level: Int
        let textIndent: CGFloat
        /// The same text's x by the characters alone, from the line's start
        /// (`ItemLineLayout.characterTextXs`): where print, which ignores
        /// the paragraph style, drew it until 1.17 (`PrintedText` draws by
        /// the style since).
        var characterTextX: CGFloat = 0
    }

    /// The text column of the item whose marker is the `depth`-th on
    /// `itemLine` (0: the line's own; `ListNesting.Owner.depth`), as
    /// `renderLine` draws the line with `marker` (the walk's, nil without
    /// list context), `parent` (the column of the item that owns the line)
    /// and `level` (its depth in the nesting): `ItemLineLayout.textXs` — the
    /// outer item of `- - a` has its text after the first bullet, not after
    /// both. Nil for a line that is not an item.
    func listItemColumn(itemLine: String, marker: OrderedMarker?, depth: Int = 0,
                        parent: ListItemColumn? = nil, level: Int? = nil) -> ListItemColumn? {
        itemLineLayout(itemLine: itemLine, marker: marker, parent: parent, level: level)
            .map { listItemColumn($0, depth: depth) }
    }

    /// `listItemColumn` from the line's layout (`itemLineLayout(itemLine:…)`),
    /// for a caller that draws the line with that same layout
    /// (`render(…layouts:)`): one layout per item line.
    func listItemColumn(_ layout: ItemLineLayout, depth: Int) -> ListItemColumn {
        let d = min(depth, layout.textXs.count - 1)
        return ListItemColumn(level: layout.levels[d], textIndent: scaled(Self.listGutter) + layout.textXs[d],
                              characterTextX: layout.characterTextXs[d])
    }

    /// The layout `renderLine` draws item line `itemLine` with, for `marker`,
    /// `parent` and `level` (as `listItemColumn`); nil for a line that is not
    /// an item.
    func itemLineLayout(itemLine: String, marker: OrderedMarker?, parent: ListItemColumn?,
                        level: Int? = nil, widths: ItemWidths? = nil) -> ItemLineLayout? {
        let markers = Self.itemMarkers(itemLine)
        guard !markers.isEmpty else { return nil }
        return itemLineLayout(itemLine, markers: markers, ordered: marker, parent: parent, level: level,
                              widths: widths)
    }

    /// The widths item lines are laid out with, remembered for one pass over
    /// a document's rows (`MarkdownBlockParser.renderPendingRows`): the same
    /// few markers and indents ("    • ", "    ") come back on thousands of
    /// lines, and a measurement is the costly part of a line's layout. Made
    /// and used by one pass on one thread, never kept or shared.
    final class ItemWidths {
        fileprivate var known: [String: CGFloat] = [:]
    }

    /// The list level of the item whose marker is the `depth`-th on
    /// `itemLine` (the ordered-list walk's level for it): `listLevel` for
    /// the line's own marker, `nestedLevel` for one nested on it.
    static func itemLevel(_ itemLine: String, depth: Int) -> Int {
        let markers = itemMarkers(itemLine)
        guard !markers.isEmpty else { return listLevel(for: itemLine.prefix(while: { $0 == " " || $0 == "\t" })) }
        let d = min(depth, markers.count - 1)
        return d == 0 ? listLevel(for: itemLine[..<markers[0].start]) : nestedLevel(markers[d], in: itemLine)
    }

    /// `MarkdownBlock.listIndent` for print/PDF, which parses at 1.0: the
    /// window's inset (`BlockLayout.ListInset.leading`, at most half the
    /// column). Print draws an item's text where the window does, gutter and
    /// hang included (`PrintedText`), so a block the item owns (every kind
    /// with a `listIndent`) lines up with it as on screen. `contentWidth`:
    /// the printed column.
    static func printedListIndent(_ listIndent: CGFloat,
                                  contentWidth: CGFloat = PrintedText.columnWidth) -> CGFloat {
        BlockLayout.ListInset.leading(listIndent: listIndent, contentWidth: contentWidth)
    }

    /// A paragraph of a list item after its first (CommonMark: indented to
    /// the item's content) — on GitHub it starts where the item's text does.
    /// The nesting lives in the CHARACTERS as for an item (one indent unit
    /// deeper than the item's, so print/PDF shows it under the item text);
    /// on screen the paragraph style puts every line at the item's text x,
    /// the first one pulled back by the width of those spaces.
    private func renderItemParagraph(_ line: String, column: ListItemColumn) -> AttributedString {
        var content = renderInlineFormatting(Self.continuationText(line))
        Self.markBreaks(&content, lead: bodyCharacters(Self.indentSpaces(column.level + 1)))
        return underItem(content, column: column, line: .itemParagraph)
    }

    /// A thematic break inside a list item (`- a⏎⏎  ---`): GitHub draws the
    /// `<hr>` inside the `<li>`, from the item's text to the column's end.
    /// Placed as an item paragraph is (`underItem`: the item's indent in the
    /// characters for print, copy and search, its text x in the paragraph
    /// style), still the one clipped line of a rule (`ruleParagraphStyle`).
    private func renderItemRule(column: ListItemColumn) -> AttributedString {
        // Its style (and the line height in it) is `underItem`'s.
        var attr = underItem(renderHorizontalRule(leads: false), column: column, line: .rule)
        if let hanging = attr.runs.first?[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self],
           let style = hanging.mutableCopy() as? NSMutableParagraphStyle {
            style.lineBreakMode = Self.ruleParagraphStyle.lineBreakMode
            attr[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self] = style
        }
        return attr
    }

    /// `content` as a block of the item at `column`: one indent unit deeper
    /// than the item in the characters, every line at the item's text x.
    /// `line`: what the line is (`BodyLeading.Kind`).
    private func underItem(_ content: AttributedString, column: ListItemColumn,
                           line: BodyLeading.Kind) -> AttributedString {
        let spaces = Self.indentSpaces(column.level + 1)
        var attr = bodyCharacters(spaces)
        attr.append(content)
        let lead = width(of: spaces)
        applyHangingIndent(&attr, indent: max(0, column.textIndent - lead), firstLineLead: 0,
                           hangWidth: column.textIndent - max(0, column.textIndent - lead), prefixLength: spaces.count,
                           line: line)
        return attr
    }

    private static func indentSpaces(_ level: Int) -> String {
        String(repeating: listIndentUnit, count: level)
    }

    /// Indents a whole paragraph by `indent` points and hangs its wrapped lines
    /// past `prefix` — the characters only the FIRST line carries (a list
    /// marker, a definition's plain-text indent). Shared by list items and
    /// definition-list bodies so there is ONE hanging-indent mechanism.
    private func applyHangingIndent(_ attr: inout AttributedString, indent: CGFloat, hangingUnder prefix: String,
                                    line: BodyLeading.Kind) {
        applyHangingIndent(&attr, indent: indent, firstLineLead: 0, hangWidth: width(of: prefix),
                           prefixLength: prefix.count, line: line)
    }

    /// First line starts at `indent + firstLineLead`, wrapped lines at
    /// `indent + hangWidth`. `firstLineLead` is what right-aligns a narrow
    /// marker under a wider one; it is 0 whenever the item hangs under itself.
    ///
    /// The first `prefixLength` characters of `attr` are the ones only the
    /// first line carries (the markers and their indent, or the indent of a
    /// later paragraph or a definition): their count is set on the paragraph
    /// (`HangingPrefixLengthAttribute`), so print — whose SwiftUI `Text`
    /// ignores the paragraph style — draws them in their own column and every
    /// line of the rest at `headIndent` (`PrintedText`), reading both numbers
    /// from this style: never a second hang computed or a marker re-detected.
    /// The count lies on the whole of `attr`, exactly where its style does
    /// (`attr` is one paragraph: every caller renders one source line, and a
    /// hard break is U+2028, never a newline), so it adds no run boundary: a
    /// mark on the prefix alone split every item into one more run, which
    /// every conversion and scan of the string pays for (cost bisect
    /// 2026-11-29: 6 % of a list's measure).
    ///
    /// `line` says what the paragraph is (`BodyLeading.Kind`): a body line
    /// takes the spacing's line height in this very style (its runs are
    /// raised where it is converted, `BlockTextConverter.raiseLines`), an
    /// item line also the item gap above it — folded in here, not laid on in
    /// a pass of their own. Compact: nothing.
    ///
    /// Every paragraph that hangs is LEFT TO RIGHT (1.17), whatever script
    /// its text is in: its prefix — a marker, a task box, the indent of a
    /// later paragraph or a definition — is the column at the LEFT that the
    /// hang and print's prefix column assume, as GitHub draws a list item
    /// (`li`, left to right) with a Hebrew or Arabic run after its marker.
    /// With the natural direction a Hebrew or Arabic first letter made the
    /// paragraph right to left: the marker went to the right end of the
    /// text, the indents to the right edge, and the line stayed left-aligned
    /// (natural alignment follows the app's language), so nesting vanished.
    /// One rule for every item, nested, ordered, task, in a quote or an
    /// alert, an item's heading row, its later paragraphs and rules, and a
    /// definition's body; text in a left-to-right script lays out exactly
    /// as before. A LIST that starts right to left is laid out here all the
    /// same and turned once whole (`turnedRightToLeft`, #83).
    ///
    /// The TEXT after the prefix reads in its own direction: when its first
    /// strong letter is right to left it is a right-to-left embedding inside
    /// the left-to-right paragraph (`TextDirectionAttribute`), so a Hebrew
    /// sentence keeps its word order and its full stop at its left end; each
    /// line after a hard break by its own first strong letter
    /// (`TextDirection.embedRightToLeft`).
    private func applyHangingIndent(_ attr: inout AttributedString, indent: CGFloat,
                                    firstLineLead: CGFloat, hangWidth: CGFloat, prefixLength: Int,
                                    line: BodyLeading.Kind) {
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = indent + firstLineLead
        style.headIndent = indent + hangWidth
        style.baseWritingDirection = .leftToRight
        if let leading, BodyLeading.follows(line) {
            if let body = leading.body { style.minimumLineHeight = body.height }
            if line == .listItem, leading.itemGap > 0 { style.paragraphSpacingBefore = leading.itemGap }
        }
        attr[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self] = style
        guard let textStart = attr.characters.index(attr.startIndex, offsetBy: prefixLength,
                                                    limitedBy: attr.endIndex) else { return }
        if prefixLength > 0 {
            attr[HangingPrefixLengthAttribute.self] = prefixLength
            KeyCap.setAir(before: textStart, in: &attr)
        }
        TextDirection.embedRightToLeft(&attr, textStart..<attr.endIndex)
    }

    /// Typeset width of body-font text — the marker prefix, to size the hang.
    /// Measured with the theme's body font (not the system font) so a custom
    /// family with wider markers still hangs wrapped lines under the text.
    private func width(of string: String) -> CGFloat {
        (string as NSString)
            .size(withAttributes: [.font: theme.fonts.appKit(size: scaled(14))])
            .width
    }

    // MARK: - Definition Lists (PHP Markdown Extra / Pandoc)
    //
    // ```
    // Apple
    // Orange
    // : The fruit          ← one definition shared by two terms
    // : A company          ← a second definition of the same terms
    //
    // Pear                 ← a new term group, still ONE block
    // : Another fruit
    //   that wraps         ← lazy continuation of the definition
    // ```
    //
    // A whole list renders into ONE AttributedString (a `.text` block), so
    // search, height measurement, print and PDF need no new block kind. Terms
    // sit at the text margin in semibold; definitions are indented, with the
    // same two-part trick list items use:
    //
    //  1. the indent lives in the CHARACTERS as spaces, because the print/PDF
    //     pipeline renders blocks through SwiftUI `Text`, which ignores
    //     NSParagraphStyle — without the spaces a printed definition would be
    //     indistinguishable from its term's own left edge;
    //  2. NSParagraphStyle adds the point-accurate indent for the on-screen
    //     NSTextView pipeline and hangs wrapped lines under the definition
    //     text, so a long definition stays visually inside its block.

    /// Points a definition body is indented from the text margin at 1.0 zoom.
    /// The visible indent is this plus the width of `definitionPrintIndent`,
    /// which the characters carry (see the note above).
    private static let definitionIndent: CGFloat = 24

    /// The definition indent as characters, for the print/PDF pipeline. Same
    /// unit list nesting uses, so a printed definition lines up with the text
    /// of a nested list item instead of inventing a second indent scale.
    private static let definitionPrintIndent = listIndentUnit

    /// One term group of a definition list: 1…N terms that share 1…N
    /// definitions. Both are still raw Markdown — inline formatting is applied
    /// here, at render time, exactly like table cells and quote bodies.
    struct DefinitionGroup: Sendable, Equatable {
        let terms: [String]
        let definitions: [String]
    }

    /// Renders a whole definition list into one AttributedString: every term on
    /// its own line, then its definitions, groups separated by a blank line.
    func renderDefinitionList(groups: [DefinitionGroup]) -> AttributedString {
        var result = AttributedString()

        for (groupIndex, group) in groups.enumerated() {
            // A blank line between groups rather than `paragraphSpacing`:
            // paragraph spacing is AppKit-only, so print/PDF would disagree
            // with the screen about how far apart the groups sit.
            if groupIndex > 0 {
                var gap = AttributedString("\n")
                gap.setDualFont(size: scaled(14), fonts: theme.fonts)
                result.append(gap)
            }

            for term in group.terms {
                result.append(renderDefinitionTerm(term))
                result.append(AttributedString("\n"))
            }

            for definition in group.definitions {
                // Soft breaks join like a paragraph's (CommonMark), so a
                // definition's lazy continuation lines read as one flow; a hard
                // break is a line break inside it, at the same indent.
                for line in Self.joinSoftBreaks(definition.components(separatedBy: "\n"), definitions: inlineDefinitions) {
                    result.append(renderDefinitionBody(line))
                    result.append(AttributedString("\n"))
                }
            }
        }

        return result
    }

    /// A term: body size, semibold, at the text margin.
    private func renderDefinitionTerm(_ text: String) -> AttributedString {
        // Bold over the whole line (as for headings, `boldLook`) so the term
        // reads as a label; code keeps its face, colours and links stay.
        var term = boldLook(renderInlineFormatting(text), size: scaled(14), recolors: false)
        leadPlainLine(&term, .definitionTerm)
        return term
    }

    /// One paragraph of a definition body: the plain-text indent, the inline
    /// content, and the hanging indent for the NSTextView pipeline.
    private func renderDefinitionBody(_ text: String) -> AttributedString {
        var attr = bodyCharacters(Self.definitionPrintIndent)
        var content = renderInlineFormatting(text)
        Self.markBreaks(&content, lead: bodyCharacters(Self.definitionPrintIndent))
        attr.append(content)
        applyHangingIndent(&attr, indent: scaled(Self.definitionIndent),
                           hangingUnder: Self.definitionPrintIndent, line: .definitionBody)
        return attr
    }

    /// `leads`: the rule is a line of its own and takes the spacing's line
    /// (`BodyLeading.Line.rule`); false when a caller sets its style
    /// (`renderItemRule`).
    private func renderHorizontalRule(leads: Bool) -> AttributedString {
        var attr = AttributedString("────────────────────────────────")
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(theme.secondaryTextColor)
        if leads, let line = leading?.body, BodyLeading.follows(.rule) {
            attr.mergeAttributes(line.rule, mergePolicy: .keepNew)
        } else {
            attr[AttributeScopes.AppKitAttributes.ParagraphStyleAttribute.self] = Self.ruleParagraphStyle
        }
        return attr
    }

    /// The paragraph of a dash rule (a thematic break, the footnote list's
    /// separator): ONE line that is clipped at the column's edge instead of
    /// wrapping. The rule is 32 "─" characters; in a column narrower than
    /// that (the half-width side-by-side preview, a narrow window) it used to
    /// wrap into a second short dash line. Clipped, it keeps its look and
    /// one-line height wherever it fits, shrinks with the column where it
    /// does not, and its characters — what search, selection and copy see —
    /// are unchanged. AppKit scope only, the documented paragraph-style
    /// exception (print: SwiftUI `Text` ignores it; the 500 pt page fits).
    static let ruleParagraphStyle: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byClipping
        return style
    }()

    // MARK: - Inline Formatting (refactored into smaller methods)

    /// Public method for rendering inline formatting (table cells: `TableTextBuilder`, `PrintableTableView`)
    func renderInline(_ text: String) -> AttributedString {
        renderInlineFormatting(text)
    }

    /// `renderInline` with backslash escapes off when `literalBackslashes`
    /// (see `escapesDisabled`) and character references shown as written when
    /// `literalEntities` (see `entitiesLiteral`).
    func renderInline(_ text: String, literalBackslashes: Bool, literalEntities: Bool = false) -> AttributedString {
        guard literalBackslashes || literalEntities else { return renderInlineFormatting(text) }
        var literal = self
        literal.escapesDisabled = literalBackslashes
        literal.entitiesLiteral = literalEntities
        return literal.renderInlineFormatting(text)
    }

    /// One line of inline Markdown, CommonMark's way: ONE left-to-right pass
    /// cuts the line into nodes — text, finished atoms (escape, code span,
    /// formula, footnote number, image placeholder, autolink, line break
    /// `<br>`) and delimiter runs —
    /// while a bracket stack resolves links at their `]` and the delimiter
    /// stack (`InlineDelimiterStack`) resolves emphasis and strikethrough;
    /// then the nodes are drawn with the styles of the spans covering them.
    /// An inline HTML tag (`HTMLInlineTag`: `<b>`, `<code>`, `<a href>`, …)
    /// is markup only as half of a pair in this text: an opener waits as its
    /// own text node until a closer of its name hides both, as the delimiter
    /// stack treats `*` (`InlineParse.openTag` / `closeTag`), and the pair's
    /// span feeds the same drawing as `**`, a code span and a link. Any
    /// other tag is text.
    ///
    /// Why not "find the closing marker": precedence. A code span outranks
    /// emphasis (`*a `*`*`), a link outranks emphasis (`*[foo*](u)`), the
    /// INNER link wins (`[a [b](x) c](y)` links only "b"), and a run's
    /// neighbours decide whether it may open or close (`a * b*`, `5__6__78`).
    /// Linear in the line, no recursion (a link's text is part of the same
    /// pass), so 10 000 `[` or `*` cannot overflow the parse task's stack.
    private func renderInlineFormatting(_ text: String) -> AttributedString {
        draw(parsedInline(text))
    }

    /// The pass of `renderInlineFormatting` up to its drawing: the nodes,
    /// their spans and the anchors (`inlineAnchorNames` reads only those).
    private func parsedInline(_ text: String) -> InlineParse {
        // Native contiguous UTF-8 storage up front (a no-op unless the line is
        // a lazily bridged NSString, e.g. from `components(separatedBy:)`):
        // `InlineSyntaxScanner` reads that storage directly, and would
        // otherwise copy the rest of the line at every `[` / `![`.
        var text = text
        text.makeContiguousUTF8()
        let codeSpans = InlineSyntaxScanner.CodeSpanTable(text)
        // Formulas first, on the source (`InlineMathSegmenter.Cursor`): each
        // is one opaque atom, so no delimiter run, bracket, autolink or
        // character reference inside it is ever seen — by this pass nor by
        // its pair table, which decides pictures. A properties value
        // (`escapesDisabled`) is front matter, which has no math.
        var formulas = escapesDisabled || formulasDisabled ? InlineMathSegmenter.Cursor()
            : InlineMathSegmenter.Cursor(text, codeSpans: codeSpans, entities: !entitiesLiteral)
        var parse = InlineParse(text: text, codeSpans: codeSpans, formulas: formulas.formulas)
        var remaining = text[...]
        let utf8 = text.utf8
        // Every `-->` search of the line (the `<` case): linear.
        var commentClosers = HTMLBlockSyntax.CommentCloserCache()
        // Bytes the tag lexer looked at (`HTMLInlineTag.scan`): linear, no
        // scan reaches past the next `<`.
        var tagReach = 0
        // Whether text stands on a `<sub>` / `<sup>` pair's line, before
        // or after it (a pair that is its whole line is plain text).
        var lineText = HTMLInlineTag.LineText(text)

        while let byte = remaining.utf8.first {
            var plainLimit = remaining.endIndex
            if !formulas.formulas.isEmpty {
                let offset = utf8.distance(from: utf8.startIndex, to: remaining.startIndex)
                if let formula = formulas.formula(at: offset) {
                    parse.append(.atom(formulaAtom(formula, in: text, index: formulas.index), .formula))
                    formulas.pass()
                    remaining = text[utf8.index(utf8.startIndex, offsetBy: formula.end)...]
                    continue
                }
                if let next = formulas.nextStart { plainLimit = utf8.index(utf8.startIndex, offsetBy: next) }
            }
            switch byte {
            case UInt8(ascii: "\\"):
                if !escapesDisabled, let (attr, rest) = tryParseEscape(&remaining) {
                    parse.append(.atom(attr, .body))
                    remaining = rest
                    continue
                }
            case UInt8(ascii: "`"):
                let span = parse.codeSpans.span(at: remaining)
                if let content = span.content {
                    parse.append(.atom(codeSpan(content), .code))
                } else {
                    parse.addPlain(remaining.startIndex..<span.end)  // a run that closes nowhere is text
                }
                remaining = text[span.end...]
                continue
            case UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"):
                let length = remaining.utf8.prefix(while: { $0 == byte }).count
                let end = utf8.index(remaining.startIndex, offsetBy: length)
                parse.pushDelimiter(byte, length: length, from: remaining.startIndex, to: end)
                remaining = text[end...]
                continue
            case UInt8(ascii: "!"):
                if let (attr, rest) = tryParseImage(&remaining, pairs: parse.pairs) {
                    parse.append(.atom(attr, .imagePlaceholder))
                    remaining = rest
                    continue
                }
            case UInt8(ascii: "["):
                if let (attr, rest) = tryParseFootnoteRef(&remaining, closing: parse.closingBrackets) {
                    parse.append(.atom(attr, .footnoteNumber))
                    remaining = rest
                    continue
                }
                let afterOpen = utf8.index(after: remaining.startIndex)
                parse.openBracket(labelStart: afterOpen)
                remaining = text[afterOpen...]
                continue
            case UInt8(ascii: "]"):
                let afterClose = utf8.index(after: remaining.startIndex)
                if let end = parse.closeBracket(at: remaining.startIndex, references: referenceDefinitions) {
                    remaining = text[end...]
                } else {
                    parse.addPlain(remaining.startIndex..<afterClose)
                    remaining = text[afterClose...]
                }
                continue
            case UInt8(ascii: "<"):
                // An HTML comment is drawn as nothing (GitHub). The `-->`
                // searches go through `commentClosers`: once one finds no
                // `-->`, no later `<!--` of the line is searched again (no
                // quadratic run of `<!--`).
                if HTMLBlockSyntax.opensComment(remaining) {
                    if let end = commentClosers.closerEnd(in: text[...],
                                                          from: utf8.index(remaining.startIndex, offsetBy: 2)) {
                        remaining = afterInvisible(text[end...], at: remaining.startIndex, in: text, &parse)
                        continue
                    }
                }
                // An inline HTML tag of the vocabulary (`HTMLInlineTag`).
                if let tag = HTMLInlineTag.scan(remaining, reach: &tagReach) {
                    var rest = text[tag.end...]
                    if tag.meaning == .lineBreak {
                        if commentSpacesKept {
                            // A heading's id: the tag is no text of it and the
                            // spaces around it stay (GitHub: `one <br> two` is
                            // `one--two`, `a<br>b` is `ab`).
                            remaining = rest
                            continue
                        }
                        // A browser draws no space at the end of a line nor at
                        // the start of the next; a break that ends the text
                        // draws nothing (`<p>s<br></p>`).
                        parse.dropTrailingSpaces()
                        rest = rest.drop(while: { $0 == " " || $0 == "\t" })
                        if !rest.isEmpty { parse.appendLineBreak(lineBreakAtom()) }
                        remaining = rest
                        continue
                    }
                    // A table's tags draw nothing, alone or paired (`Meaning
                    // .table`); a run of them between two visible characters
                    // is one space. Read where any tag is read (below).
                    if tag.meaning == .table, !escapesDisabled, tag.end <= plainLimit {
                        remaining = afterTableTags(rest, in: text, limit: plainLimit, reach: &tagReach, &parse)
                        continue
                    }
                    // Every other tag is markup only as half of a PAIR in this
                    // text: an opener waits as its own text node, which a
                    // closer of its name turns into nothing (`openTag`,
                    // `closeTag`). Not read at all where a tag is no markup:
                    // in a front-matter value (GitHub shows front matter as
                    // text), and where it would hold the start of a formula
                    // (an `&#36;` delimiter in a value), the formula being
                    // decided first (constraint 23).
                    // A `<sub>` / `<sup>` pair is a script unless it is its
                    // whole line (`HTMLInlineTag.LineText`): the opener
                    // notes whether text stands before it, the closer looks
                    // after itself only when nothing did.
                    let isScript = tag.meaning == .raised || tag.meaning == .lowered
                    if !escapesDisabled, tag.end <= plainLimit, tag.mayPair {
                        if !tag.isClosing {
                            let textBefore = isScript && lineText.standsBefore(remaining.startIndex, in: text)
                            parse.openTag(tag, at: remaining.startIndex, textBefore: textBefore)
                            remaining = rest
                            continue
                        }
                        if parse.closeTag(tag, url: { anchorURL(text[$0]) },
                                          textAfter: { lineText.standsAfter(rest.startIndex, in: text) }) {
                            remaining = rest
                            continue
                        }
                    }
                    // Half of no pair (a closer no opener waits for, `<b/>`,
                    // `<hr>`): text, read on as any `<` that starts nothing.
                }
                if let (attr, rest) = tryParseAngleAutolink(remaining) {
                    parse.append(.atom(attr, .body))
                    remaining = rest
                    continue
                }
            case UInt8(ascii: "\n") where !commentSpacesKept:
                // A hard break inside the paragraph (`hardBreakJoin`): the
                // `<br>` atom, by the tag's own rule just above. A
                // heading's id text keeps a Setext title's "\n" as text.
                parse.dropTrailingSpaces()
                let rest = text[utf8.index(after: remaining.startIndex)...].drop(while: { $0 == " " || $0 == "\t" })
                if !rest.isEmpty { parse.appendLineBreak(lineBreakAtom()) }
                remaining = rest
                continue
            case UInt8(ascii: "h"), UInt8(ascii: "w"):
                if let (attr, rest) = tryParseAutolink(remaining, in: text, scan: parse.autolinks) {
                    parse.append(.atom(attr, .body))
                    remaining = rest
                    continue
                }
            default:
                break
            }
            // Plain text up to the next byte some parser starts on (all of
            // them ASCII, so the cut is never inside a multi-byte scalar), or
            // the next formula.
            let next = text.utf8[remaining.startIndex..<plainLimit].dropFirst()
                .firstIndex(where: Self.startsInlineSyntax) ?? plainLimit
            parse.addPlain(remaining.startIndex..<next)
            remaining = text[next...]
        }
        let parsed = parse.finished(collapsingSpaces: !commentSpacesKept)
        #if DEBUG
        if tagReach > 0 { Self.inlineTagWorkForTesting += tagReach + parsed.tagOperations + lineText.looked }
        #endif
        return parsed
    }

    /// The names of the HTML anchors in one inline text, in reading order:
    /// the `id` of every tag PAIR the inline pass makes there and the
    /// `name` of an `<a>` pair (`<a id="top"></a>`, `<a name="x">Title</a>`,
    /// `<span id="y">…</span>`), character references decoded — what a
    /// browser registers as the targets of `#top`, `#x`, `#y`. The pass
    /// alone decides (constraint 23): an opener without its closer is text
    /// and no anchor. Asked on demand, never on the drawing path: a heading's
    /// title when a link is followed (`HTMLAnchors`), a row that draws
    /// nothing before the parser leaves it out (its anchors go to the block
    /// after it, `MarkdownBlock.anchorsAbove`).
    func inlineAnchorNames(_ text: String) -> [String] {
        anchorEntries(of: parsedInline(text)).flatMap(\.names)
    }

    /// The anchors of a quote's or an alert's body that draws nothing
    /// (`MarkdownBlockParser.quoteBodyDrawsNothing`), which is then no
    /// block: the `id`s of the HTML lines the body no longer shows (v1.18
    /// K40, `> <div id="x">`: `quotedBodyLinesIndexed(anchors:)`), then the
    /// anchors the inline pass names in its text and they do not
    /// (`> <a id="x"></a>`, `> <div id="x">⏎> </div>` read as a pair). The
    /// parser gives them to the block after the quote (`anchorPositions`), as
    /// the page gives the `id` of a line that draws nothing (`<div id="x">`
    /// alone): a link to `#x` keeps a target while the document has a block.
    /// Asked only of such a body, rare and short.
    func anchorsOfQuotedBodyDrawingNothing(_ content: String) -> [String] {
        guard HTMLAnchors.mayHoldAnchor(content) else { return [] }
        var names: [String] = []
        _ = Self.quotedBodyLinesIndexed(content, definitions: inlineDefinitions, anchors: { names += $1 })
        var read = Set(names)
        for name in inlineAnchorNames(content) where read.insert(name).inserted { names.append(name) }
        return names
    }

    /// The anchors of a finished parse, by the node they stand at, in node
    /// order (a nested pair closes before the one around it), each with its
    /// names (`id`, then an `<a>`'s `name`), decoded; values that are empty
    /// or hold the mark's separators (`InlineAnchorAttribute`) are no names.
    private func anchorEntries(of parse: InlineParse) -> [(node: Int, names: [String])] {
        guard !parse.anchorSpots.isEmpty else { return [] }
        var spots = parse.anchorSpots
        if !zip(spots, spots.dropFirst()).allSatisfy({ $0.node <= $1.node }) {
            spots.sort { $0.node < $1.node }
        }
        return spots.compactMap { spot in
            let names = [spot.id, spot.name].compactMap { range -> String? in
                guard let range else { return nil }
                let value = decodedText(String(parse.text[range]))
                return InlineAnchorAttribute.isName(value) ? value : nil
            }
            return names.isEmpty ? nil : (spot.node, names)
        }
    }

    /// What follows an inline HTML comment, which the pass draws as nothing
    /// (`rest`, the comment started at `start`), without the white space a
    /// browser would not show: none at either end of the text, and one
    /// space where there were two around it (`a <!-- x --> b` reads "a b",
    /// `## Install <!-- old -->` is "Install" in the heading and the
    /// Contents). "Around it" is what is DRAWN around it, so a run of
    /// comments reads as one. The tags of a pair follow the same rule once
    /// the pairs are known (`InlineParse.collapseSpacesAroundHiddenTags`).
    /// A heading's id keeps every space (`commentSpacesKept`), as GitHub's
    /// does.
    private func afterInvisible(_ rest: Substring, at start: String.Index, in text: String,
                                _ parse: inout InlineParse) -> Substring {
        guard !commentSpacesKept else { return rest }
        var rest = rest
        let utf8 = text.utf8
        if start == text.startIndex || utf8[utf8.index(before: start)] == UInt8(ascii: " ")
            || parse.endsWithSpaceOrIsEmpty {
            rest = rest.drop(while: { $0 == " " })
        }
        if rest.allSatisfy({ $0 == " " || $0 == "\t" }) {
            parse.dropTrailingSpaces()
            rest = rest[rest.endIndex...]
        }
        return rest
    }

    /// The text after a table tag (`HTMLInlineTag.Meaning.table`, #68 T9),
    /// and the space it stands for: the run of table tags and white space
    /// starting at `rest` is one cell boundary — nothing at the start or
    /// the end of the text or beside a space, ONE space between two visible
    /// characters (`A</td><td>B` is "A B", `<td>A</td>` is "A"). A heading's
    /// id keeps its spaces and takes no tag as text (as `<br>`). Each tag of
    /// the run is lexed once and consumed: linear.
    private func afterTableTags(_ rest: Substring, in text: String, limit: String.Index, reach: inout Int,
                                _ parse: inout InlineParse) -> Substring {
        guard !commentSpacesKept else { return rest }
        func isSpace(_ c: Character) -> Bool { c == " " || c == "\t" }
        var rest = rest.drop(while: isSpace)
        while rest.first == "<", let tag = HTMLInlineTag.scan(rest, reach: &reach), tag.meaning == .table,
              tag.end <= limit {
            rest = text[tag.end...].drop(while: isSpace)
        }
        guard let next = rest.first, next != "\n", next != "\r" else {
            parse.dropTrailingSpaces()
            return rest
        }
        if !parse.endsWithSpaceOrIsEmpty { parse.append(.atom(bodyCharacters(" "), .body)) }
        return rest
    }

    /// The URL of an `<a href>`: the value as written, character references
    /// decoded (as a Markdown destination's) and the white space a browser
    /// strips off its ends removed, through THE link path
    /// (`linkURL(for:)` → `handleLinkActivation`, constraint 25): no other
    /// scheme, no second link path.
    private func anchorURL(_ value: Substring) -> URL? {
        let decoded = decodedText(String(value))
        return Self.linkURL(for: decoded.trimmingCharacters(in: CharacterSet(charactersIn: " \t")))
    }

    /// A formula as the inline pass draws it: its source as written —
    /// delimiters (a `&#36;` one as `$`) around the LaTeX, escapes and
    /// references untouched — in the body look, tagged so
    /// `InlineMathSegmenter.pieces(of:)` finds it. Emphasis and a link over
    /// it still reach it (`restyle`, `finish`): a formula in link text keeps
    /// the link.
    private func formulaAtom(_ formula: InlineMathSegmenter.Formula, in text: String, index: Int) -> AttributedString {
        let utf8 = text.utf8
        let latex = text[utf8.index(utf8.startIndex, offsetBy: formula.contentStart)
                         ..< utf8.index(utf8.startIndex, offsetBy: formula.contentEnd)]
        let delimiter = String(repeating: "$", count: formula.width)
        var attr = AttributedString(delimiter + latex + delimiter)
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(theme.textColor)
        attr[InlineFormulaAttribute.self] = InlineFormulaAttribute.Value(index: index, width: formula.width)
        return attr
    }

    /// Bytes the loop in `renderInlineFormatting` dispatches on.
    private static func startsInlineSyntax(_ byte: UInt8) -> Bool {
        switch byte {
        case UInt8(ascii: "\\"), UInt8(ascii: "`"), UInt8(ascii: "*"), UInt8(ascii: "_"), UInt8(ascii: "~"),
             UInt8(ascii: "!"), UInt8(ascii: "["), UInt8(ascii: "]"), UInt8(ascii: "<"),
             UInt8(ascii: "h"), UInt8(ascii: "w"), UInt8(ascii: "\n"):
            return true
        default:
            return false
        }
    }

    // MARK: - Inline parse state

    /// One piece of a line between parsing and drawing.
    private enum InlineNode {
        /// Source text, drawn in the body style (character references decoded).
        case text(Substring)
        /// A finished piece: escape, code span, formula, footnote number,
        /// image placeholder, autolink, line break — with the font it was drawn in, so
        /// emphasis can add its traits to that font (`restyle`).
        case atom(AttributedString, AtomFont)
        /// A delimiter run (index into the stack's runs): the characters no
        /// match used are text.
        case delimiter(Int)
        /// An inline HTML tag of a pair (`InlineParse.closeTag`): drawn as
        /// nothing. Until its closer comes, an opener is a `.text` node of
        /// its own characters.
        case hidden
    }

    /// Nodes `start..<end` are one link's text: a Markdown link's or an
    /// `<a href>`'s (`isAnchor`). Either way the node right before `start`
    /// is the link's opener drawn as nothing — the emptied "[", or the
    /// `<a>` hidden by its pair — which `draw` reads (`linkInEmphasis`).
    private struct LinkSpan {
        let start: Int
        let end: Int
        let url: URL?
        var isAnchor = false
    }

    /// Nodes `start..<end` lie between the two tags of a pair with a look
    /// (`HTMLInlineTag.Meaning`: bold, italic, code, kbd).
    private struct TagSpan {
        let start: Int
        let end: Int
        let meaning: HTMLInlineTag.Meaning
    }

    /// The state of one `renderInlineFormatting` pass (parsing only; no
    /// fonts or colours).
    private struct InlineParse {
        let text: String
        /// Bracket/paren matches of this text, computed once (lazily) so every
        /// `![` and `](` is a lookup, not a forward scan — O(n) per call.
        let pairs: InlineSyntaxScanner.PairTable
        let codeSpans: InlineSyntaxScanner.CodeSpanTable
        let closingBrackets: InlineSyntaxScanner.NextClosingBracket
        let autolinks = AutolinkScan()
        private(set) var nodes: [InlineNode] = []
        private(set) var delimiters = InlineDelimiterStack()
        /// Markdown links and `<a href>` links, in the order they CLOSED
        /// (`draw` lets the one that closed first, the inner one, win).
        private(set) var links: [LinkSpan] = []
        /// An `<a href>` pair made a link (`draw` then fills links with
        /// inner `<a>` links in mind).
        private(set) var hasAnchorLinks = false
        /// The spans of the pairs with a look (`closeTag`).
        private(set) var tagSpans: [TagSpan] = []
        /// A `<sub>` / `<sup>` pair is a script (`draw` then places them).
        private(set) var hasScripts = false
        /// A pair was made: some nodes are `.hidden`.
        private var hasHiddenTags = false
        /// An opening tag waiting for its closer: its text node, and the
        /// `href` it was written with (`<a>`), its `id` and an `<a>`'s
        /// `name` (an anchor once the pair is made: `anchorSpots`).
        private struct OpenTag {
            let node: Int
            let href: Range<String.Index>?
            var id: Range<String.Index>? = nil
            var name: Range<String.Index>? = nil
            /// A `<sub>` / `<sup>` with text before it on its line: a
            /// script whatever follows its closer.
            var textBefore = false
        }
        /// A pair whose opener has an `id` (or an `<a>` a `name`): an HTML
        /// anchor at the opener's node, a target of `#id` links
        /// (`MarkdownRenderer.anchorEntries`, `InlineAnchorAttribute`).
        struct AnchorSpot {
            let node: Int
            let id: Range<String.Index>?
            let name: Range<String.Index>?
        }
        /// The anchors of the pairs made, in the order they CLOSED.
        private(set) var anchorSpots: [AnchorSpot] = []
        /// Per tag name (`HTMLInlineTag.Name.stack`), its openers waiting
        /// for a closer, nearest last. Empty until the text's first opener;
        /// what is left at the end is never walked (those openers stay text).
        private var openTags: [[OpenTag]] = []
        /// Tag work beyond the lexer's bytes: stack operations and the
        /// nodes the spaces pass visited (`MarkdownRenderer.inlineTagWorkForTesting`).
        #if DEBUG
        private(set) var tagOperations = 0
        #endif
        /// Source text not yet made a node — always one contiguous stretch,
        /// so a node is a slice of the line, never a copy per character.
        private var plain: Range<String.Index>?
        /// The text so far ends with a `<br>`: white space is not drawn until
        /// something visible comes — across a closing delimiter or a link's
        /// end too (`**a <br>** b`: a browser starts the line at "b").
        private var atLineStart = false

        private struct Opener {
            /// The "[" text node (emptied when the link is made).
            let node: Int
            /// The delimiter stack's size at the "[": emphasis inside the
            /// link text is processed above it, never across it.
            let delimiterBottom: Int
        }
        /// Which `]` closes a link: the shared rule.
        private var brackets = InlineSyntaxScanner.LinkBrackets<Opener>()

        /// `formulas`: the pass's own (`InlineMathSegmenter.Cursor`, built
        /// on `codeSpans`), so the pair table skips exactly what it skips.
        init(text: String, codeSpans: InlineSyntaxScanner.CodeSpanTable, formulas: [InlineMathSegmenter.Formula]) {
            self.text = text
            pairs = InlineSyntaxScanner.PairTable(text, formulas: formulas)
            self.codeSpans = codeSpans
            closingBrackets = InlineSyntaxScanner.NextClosingBracket(text)
        }

        private mutating func flush() {
            guard let range = plain else { return }
            nodes.append(.text(text[range]))
            plain = nil
        }

        /// The pending text loses its trailing spaces: an HTML comment ends
        /// the line (a browser shows no space before it there).
        mutating func dropTrailingSpaces() {
            guard var range = plain else { return }
            let utf8 = text.utf8
            while range.lowerBound < range.upperBound,
                  utf8[utf8.index(before: range.upperBound)] == UInt8(ascii: " ") {
                range = range.lowerBound..<utf8.index(before: range.upperBound)
            }
            plain = range.isEmpty ? nil : range
        }

        /// `range` of the source as text (it continues the pending stretch).
        mutating func addPlain(_ range: Range<String.Index>) {
            var range = range
            if atLineStart {
                let utf8 = text.utf8
                var start = range.lowerBound
                while start < range.upperBound, utf8[start] == UInt8(ascii: " ") || utf8[start] == UInt8(ascii: "\t") {
                    start = utf8.index(after: start)
                }
                guard start < range.upperBound else { return }
                range = start..<range.upperBound
                atLineStart = false
            }
            if let pending = plain, pending.upperBound == range.lowerBound {
                plain = pending.lowerBound..<range.upperBound
            } else {
                flush()
                plain = range
            }
        }

        mutating func append(_ node: InlineNode) {
            flush()
            nodes.append(node)
            atLineStart = false
        }

        /// A `<br>`'s atom: the next line starts at its first visible text.
        mutating func appendLineBreak(_ atom: AttributedString) {
            append(.atom(atom, .lineBreak))
            atLineStart = true
        }

        /// Whether the text drawn so far ends with a space, or nothing is
        /// drawn yet: white space right after a construct drawn as nothing
        /// is then not drawn (`MarkdownRenderer.afterInvisible`).
        var endsWithSpaceOrIsEmpty: Bool {
            if let range = plain, !range.isEmpty {
                return text.utf8[text.utf8.index(before: range.upperBound)] == UInt8(ascii: " ")
            }
            guard let last = nodes.last else { return true }
            if case .text(let piece) = last { return piece.utf8.last == UInt8(ascii: " ") }
            return false
        }

        /// An opening tag that may be half of a pair (`HTMLInlineTag.mayPair`)
        /// over `start..<tag.end`: its own text node — drawn as the
        /// characters it is written with, as any text — and an entry on its
        /// name's stack, until a closer of its name hides it (`closeTag`),
        /// as a `*` waits on the delimiter stack. Nothing more: an opener no
        /// closer takes costs this node and this entry, stays text, and the
        /// stacks are dropped with the parse, never walked.
        mutating func openTag(_ tag: HTMLInlineTag, at start: String.Index, textBefore: Bool = false) {
            guard let stack = tag.name.stack else { return }
            append(.text(text[start..<tag.end]))
            if openTags.isEmpty {
                openTags = Array(repeating: [], count: HTMLInlineTag.Name.stackCount)
            }
            openTags[stack].append(OpenTag(node: nodes.count - 1, href: tag.href, id: tag.id,
                                           name: tag.name == .a ? tag.anchorName : nil, textBefore: textBefore))
            #if DEBUG
            tagOperations += 1
            #endif
        }

        /// A closing tag: when an opener of its name waits (the nearest
        /// one, O(1): no recursion, no forward search), the two are a pair
        /// and both draw nothing (`.hidden`); the nodes between them take
        /// the tag's look (`tagSpans`), or the link of an `<a href>` (`url`
        /// reads the opener's value; without `href` an anchor, which draws
        /// nothing). False when no opener waits: the closer is text.
        /// Emphasis may cross a pair (cmark lets it cross raw HTML), so a
        /// pair needs no delimiter "stack bottom", unlike a Markdown link.
        /// A `<sub>` / `<sup>` pair is a script when text stands on its line
        /// before it (its opener noted that) or after it (`textAfter`, asked
        /// only then), else its content is plain text (`HTMLInlineTag
        /// .Meaning.raised`).
        mutating func closeTag(_ tag: HTMLInlineTag, url: (Range<String.Index>) -> URL?,
                               textAfter: () -> Bool) -> Bool {
            guard let stack = tag.name.stack, !openTags.isEmpty, let opener = openTags[stack].popLast() else {
                return false
            }
            #if DEBUG
            tagOperations += 1
            #endif
            // No `append`: a hidden tag is nothing visible, so after a `<br>`
            // the next line still starts at its first visible text.
            flush()
            nodes[opener.node] = .hidden
            nodes.append(.hidden)
            hasHiddenTags = true
            if opener.id != nil || opener.name != nil {
                anchorSpots.append(AnchorSpot(node: opener.node, id: opener.id, name: opener.name))
            }
            let start = opener.node + 1
            let end = nodes.count - 1
            guard start < end else { return true }
            switch tag.meaning {
            case .bold, .italic, .code, .kbd:
                tagSpans.append(TagSpan(start: start, end: end, meaning: tag.meaning))
            case .raised, .lowered:
                if opener.textBefore || textAfter() {
                    tagSpans.append(TagSpan(start: start, end: end, meaning: tag.meaning))
                    hasScripts = true
                }
            case .link:
                if let href = opener.href {
                    links.append(LinkSpan(start: start, end: end, url: url(href), isAnchor: true))
                    hasAnchorLinks = true
                }
            case .span, .layout, .lineBreak, .table:
                break
            }
            return true
        }

        /// A run of `byte` (`*`, `_`, `~`) over `start..<end`, classified by
        /// the source scalars around it.
        mutating func pushDelimiter(_ byte: UInt8, length: Int, from start: String.Index, to end: String.Index) {
            flush()
            let scalars = text.unicodeScalars
            let beforeIndex = start > text.startIndex ? scalars.index(before: start) : nil
            let before = beforeIndex.map { scalars[$0] }
            let after = end < text.endIndex ? scalars[end] : nil
            // A variation selector's base character decides CJK-ness.
            var cjkBefore = before
            if let selector = beforeIndex, let scalar = before, InlineDelimiterStack.isVariationSelector(scalar),
               selector > text.startIndex {
                cjkBefore = scalars[scalars.index(before: selector)]
            }
            if let run = delimiters.push(character: byte, length: length, node: nodes.count,
                                         before: before, after: after,
                                         beforeIsCJK: cjkBefore.map(InlineDelimiterStack.isCJK) ?? false,
                                         afterIsCJK: after.map(InlineDelimiterStack.isCJK) ?? false) {
                nodes.append(.delimiter(run))
            } else {
                nodes.append(.text(text[start..<end]))
                atLineStart = false
            }
        }

        mutating func openBracket(labelStart: String.Index) {
            flush()
            atLineStart = false
            brackets.open(labelStart: labelStart, Opener(node: nodes.count, delimiterBottom: delimiters.count))
            nodes.append(.text("["))
        }

        /// A `]` at `close`: the end of the link it completes, or nil (the
        /// `]` is text) — `InlineSyntaxScanner.LinkBrackets` decides.
        mutating func closeBracket(at close: String.Index,
                                   references: [String: String]) -> String.Index? {
            guard let (opener, tail) = brackets.close(at: close, in: text, references: references,
                                                      pairs: pairs) else { return nil }
            flush()
            delimiters.process(above: opener.delimiterBottom)
            nodes[opener.node] = .text("")
            let url: String
            let end: String.Index
            switch tail {
            case .inline(let destination, let tailEnd): (url, end) = (destination, tailEnd)
            case .reference(let destination, let tailEnd): (url, end) = (destination, tailEnd)
            }
            links.append(LinkSpan(start: opener.node + 1, end: nodes.count, url: MarkdownRenderer.linkURL(for: url)))
            return end
        }

        /// Flushes the text and resolves the emphasis outside links; then,
        /// where pairs were made (`collapsingSpaces`: not for a heading's
        /// id, which keeps every space), the spaces around their tags. An
        /// opener no closer took is already text: nothing to undo.
        mutating func finished(collapsingSpaces: Bool) -> InlineParse {
            flush()
            delimiters.process(above: 0)
            if hasHiddenTags && collapsingSpaces { collapseSpacesAroundHiddenTags() }
            return self
        }

        /// The white space around the tags of pairs (`.hidden`) as a browser
        /// shows it, the rule of an inline comment (`afterInvisible`): none
        /// at either end of the text or of a line (a `<br>`), and one space
        /// where there were two around them — "around" being what is DRAWN,
        /// so a run of hidden tags reads as one (`a <span></span> b` is "a
        /// b", `x <b>y </b>` is "x " + bold "y", `<b> x</b>` is bold "x").
        /// One walk over the nodes after the delimiters are resolved (a run
        /// all of whose characters made emphasis draws nothing); a node is
        /// trimmed at most once at its start and once at its end.
        private mutating func collapseSpacesAroundHiddenTags() {
            // What is drawn on this line ends with a space, or nothing is yet.
            var afterSpace = true
            // A hidden tag came after such a space: leading spaces are not drawn.
            var dropping = false
            // The first node of the spaces drawn last on the line, and
            // whether a hidden tag lies among or after them: at the line's
            // end those spaces are not drawn.
            var trailing: Int?
            var trailingHidden = false
            func endLine(before end: Int, _ nodes: inout [InlineNode]) {
                defer { (trailing, trailingHidden) = (nil, false) }
                guard trailingHidden, let first = trailing else { return }
                for index in first..<end {
                    guard case .text(let piece) = nodes[index] else { continue }
                    var kept = piece
                    while kept.utf8.last == UInt8(ascii: " ") { kept = kept.dropLast() }
                    nodes[index] = .text(kept)
                }
            }
            for index in nodes.indices {
                #if DEBUG
                tagOperations += 1
                #endif
                switch nodes[index] {
                case .hidden:
                    if afterSpace { dropping = true }
                    trailingHidden = true
                    if trailing == nil { trailing = index }
                case .text(var piece):
                    if dropping {
                        piece = piece.drop { $0 == " " }
                        nodes[index] = .text(piece)
                    }
                    guard let last = piece.utf8.last else { continue }
                    dropping = false
                    afterSpace = last == UInt8(ascii: " ")
                    if piece.utf8.contains(where: { $0 != UInt8(ascii: " ") }) {
                        trailing = afterSpace ? index : nil
                        trailingHidden = false
                    } else if trailing == nil {
                        trailing = index
                    }
                case .delimiter(let run):
                    guard delimiters.runs[run].count > 0 else { continue }
                    (afterSpace, dropping, trailing, trailingHidden) = (false, false, nil, false)
                case .atom(_, let font):
                    if font.breaksLine {
                        endLine(before: index, &nodes)
                        (afterSpace, dropping) = (true, false)
                    } else {
                        (afterSpace, dropping, trailing, trailingHidden) = (false, false, nil, false)
                    }
                }
            }
            endLine(before: nodes.count, &nodes)
        }
    }

    // MARK: - Inline drawing

    /// What covers one node.
    private struct InlineStyle: Equatable {
        var bold = false
        var italic = false
        var strikethrough = false
        /// Index into `InlineParse.links`, -1 outside links.
        var link = -1
        /// Inside `<code>` or `<kbd>` (`HTMLInlineTag`): the code-span look.
        var code = false
        /// Which `<kbd>` pair the text is the key of (`keyNumbers`), 0 outside.
        var key = 0
        /// Inside `<sup>` / `<sub>` pairs drawn as scripts: where they put
        /// the node (`scriptPlaces`).
        var script: ScriptPlace? = nil
    }

    /// The nodes as one AttributedString: consecutive text with one style is
    /// ONE run (decoded once), atoms keep their own look under the rules of
    /// `restyle`.
    private func draw(_ parse: InlineParse) -> AttributedString {
        let nodes = parse.nodes
        var strong = [Int](repeating: 0, count: nodes.count + 1)
        var emphasis = strong
        var strike = strong
        for span in parse.delimiters.spans {
            switch span.style {
            case .strong: strong[span.start] += 1; strong[span.end] -= 1
            case .emphasis: emphasis[span.start] += 1; emphasis[span.end] -= 1
            case .strikethrough: strike[span.start] += 1; strike[span.end] -= 1
            }
        }
        // Inline HTML tags (`HTMLInlineTag`): `<b>` / `<strong>` and `<i>` /
        // `<em>` add to the same arrays `**` and `*` fill; `<code>` and
        // `<kbd>` are the code-span look, a key in an outline instead of on
        // the chip (`KeyCap`). Nothing to do for text without tags.
        var code: [Int] = []
        if !parse.tagSpans.isEmpty {
            code = [Int](repeating: 0, count: nodes.count + 1)
            for span in parse.tagSpans {
                switch span.meaning {
                case .bold: strong[span.start] += 1; strong[span.end] -= 1
                case .italic: emphasis[span.start] += 1; emphasis[span.end] -= 1
                case .code, .kbd: code[span.start] += 1; code[span.end] -= 1
                case .raised, .lowered, .link, .span, .lineBreak, .layout, .table: break
                }
            }
        }
        let keys = parse.tagSpans.contains { $0.meaning == .kbd }
            ? Self.keyNumbers(parse.tagSpans, nodeCount: nodes.count) : []
        // `<sup>` / `<sub>` pairs drawn as scripts: each node's place.
        let scripts = parse.hasScripts ? Self.scriptPlaces(parse.tagSpans, nodeCount: nodes.count) : []
        #if DEBUG
        if parse.hasScripts { Self.inlineTagWorkForTesting += nodes.count }
        #endif
        // Markdown links never nest nor overlap one another; `<a>` links nest
        // only in one another (one stack per tag name: the inner pair closes
        // first). Where links cover the same node, the one that CLOSED first,
        // the inner one, wins — both ways between an `<a>` and a Markdown
        // link (`<a href=y>[t](u)</a>` links t to u, `[<a href=y>t</a>](u)`
        // to y, as a browser reads them); `links` is in close order. Linear:
        // an `<a>` link sets the nodes no inner `<a>` set and jumps over each
        // inner one (`skip`, from an inner link's first node to its end);
        // then a Markdown link visits its own nodes once.
        var linkOf = [Int](repeating: -1, count: nodes.count)
        #if DEBUG
        var linkVisits = 0
        #endif
        if parse.hasAnchorLinks {
            var skip = [Int](repeating: 0, count: nodes.count)
            for (index, link) in parse.links.enumerated() where link.isAnchor {
                var node = link.start
                while node < link.end {
                    #if DEBUG
                    linkVisits += 1
                    #endif
                    if linkOf[node] < 0 {
                        linkOf[node] = index
                        node += 1
                    } else {
                        node = skip[node]
                    }
                }
                skip[link.start] = link.end
            }
        }
        for (index, link) in parse.links.enumerated() where !link.isAnchor {
            #if DEBUG
            linkVisits += link.end - link.start
            #endif
            for node in link.start..<link.end where linkOf[node] < 0 || linkOf[node] > index {
                linkOf[node] = index
            }
        }
        #if DEBUG
        if parse.tagOperations > 0 { Self.inlineTagWorkForTesting += linkVisits }
        #endif

        var styles: [InlineStyle] = []
        styles.reserveCapacity(nodes.count)
        var depth = (strong: 0, emphasis: 0, strike: 0, code: 0)
        for index in nodes.indices {
            depth.strong += strong[index]
            depth.emphasis += emphasis[index]
            depth.strike += strike[index]
            if !code.isEmpty { depth.code += code[index] }
            styles.append(InlineStyle(bold: depth.strong > 0, italic: depth.emphasis > 0,
                                      strikethrough: depth.strike > 0, link: linkOf[index], code: depth.code > 0,
                                      key: keys.isEmpty ? 0 : keys[index],
                                      script: scripts.isEmpty ? nil : scripts[index]))
        }
        // Whether a link sits INSIDE emphasis (only option A draws it in the
        // text colour, see `finish`): emphasis covers the node right before
        // the link's text exactly then — the emptied "[" of a Markdown link,
        // the hidden `<a>` of an `<a href>` pair (`LinkSpan`).
        let linkInEmphasis = parse.links.map { link in
            link.start > 0 && (styles[link.start - 1].bold || styles[link.start - 1].italic)
        }

        var result = AttributedString()
        var pending = ""
        var pendingStyle = InlineStyle()
        // HTML anchors (`InlineAnchorAttribute`): where each stands in the
        // drawn text, in UTF-16 units — the drawn length is kept only when
        // the text has one (`anchorNode` is never reached otherwise). The
        // text still pending counts as it will be drawn: each piece decoded
        // alone when it holds a character reference or an escape (a
        // reference never spans two pieces: a tag or a delimiter stands
        // between them), so the count stays one pass.
        let anchors = anchorEntries(of: parse)
        var nextAnchor = 0
        var anchorNode = anchors.first?.node ?? Int.max
        var drawnLength = 0
        var pendingLength = 0
        var anchorPositions: [(position: Int, names: [String])] = []
        func appendDrawn(_ attr: AttributedString, _ style: InlineStyle) {
            var attr = attr
            if style.key > 0 { KeyCap.mark(&attr, number: style.key) }
            result.append(attr)
            if !anchors.isEmpty { drawnLength += Self.utf16Length(attr) }
        }
        func flushText() {
            guard !pending.isEmpty else { return }
            let decoded = decodedText(pending)
            pending = ""
            pendingLength = 0
            // E-mail addresses in text outside links are links (GFM).
            let emails = pendingStyle.link < 0 && decoded.utf8.contains(UInt8(ascii: "@"))
                ? Self.emailAutolinks(in: decoded) : []
            var start = decoded.startIndex
            for email in emails + [decoded.endIndex..<decoded.endIndex] {
                if start < email.lowerBound {
                    var attr = AttributedString(String(decoded[start..<email.lowerBound]))
                    // Text inside `<code>` / `<kbd>`: the code span's look
                    // (`codeSpan`); inside `<sup>` / `<sub>`, smaller.
                    let size = scaled(pendingStyle.code ? AtomFont.code.size : 14)
                        * (pendingStyle.script?.sizeFactor ?? 1)
                    attr.setDualFont(size: size, bold: pendingStyle.bold, italic: pendingStyle.italic,
                                     monospaced: pendingStyle.code, fonts: theme.fonts)
                    attr.setDualForeground(theme.textColor)
                    if pendingStyle.code { attr.setDualBackground(theme.codeBackgroundColor) }
                    finish(&attr, pendingStyle, parse.links, linkInEmphasis)
                    place(&attr, .body, pendingStyle)
                    appendDrawn(attr, pendingStyle)
                }
                if !email.isEmpty {
                    let address = String(decoded[email])
                    var attr = autolinkText(address, url: URL(string: "mailto:" + address))
                    restyle(&attr, .body, pendingStyle)
                    finish(&attr, pendingStyle, parse.links, linkInEmphasis)
                    place(&attr, .body, pendingStyle)
                    appendDrawn(attr, pendingStyle)
                }
                start = email.upperBound
            }
        }
        for (index, node) in nodes.enumerated() {
            if index == anchorNode {
                // The anchor's own node (its opener, drawn as nothing).
                anchorPositions.append((drawnLength + pendingLength, anchors[nextAnchor].names))
                nextAnchor += 1
                anchorNode = nextAnchor < anchors.count ? anchors[nextAnchor].node : Int.max
            }
            let style = styles[index]
            switch node {
            case .text(let text):
                guard !text.isEmpty else { continue }
                if style != pendingStyle { flushText(); pendingStyle = style }
                pending += text
                if !anchors.isEmpty {
                    let decodes = text.utf8.contains { $0 == UInt8(ascii: "&") || $0 == UInt8(ascii: "\\") }
                    pendingLength += decodes ? decodedText(String(text)).utf16.count : text.utf16.count
                }
            case .delimiter(let run):
                let count = parse.delimiters.runs[run].count
                guard count > 0 else { continue }
                if style != pendingStyle { flushText(); pendingStyle = style }
                pending += String(repeating: Character(Unicode.Scalar(parse.delimiters.runs[run].character)),
                                  count: count)
                pendingLength += count
            case .atom(var attr, let font):
                flushText()
                restyle(&attr, font, style)
                finish(&attr, style, parse.links, linkInEmphasis)
                place(&attr, font, style)
                appendDrawn(attr, style)
            case .hidden:
                continue
            }
        }
        flushText()
        if !keys.isEmpty { KeyCap.setAir(in: &result) }
        if !anchorPositions.isEmpty, drawnLength > 0 {
            Self.markAnchors(anchorPositions, in: &result)
        }
        return result
    }

    /// `text`'s length in UTF-16 units (an `NSString`'s, which the text
    /// views count in).
    private static func utf16Length<Text: AttributedStringProtocol>(_ text: Text) -> Int {
        text.unicodeScalars.reduce(0) { $0 + ($1.value > 0xFFFF ? 2 : 1) }
    }

    /// Puts `InlineAnchorAttribute` on the drawn text: over the WHOLE run
    /// (characters of one look) that holds each anchor's position, so the
    /// mark adds no run boundary — no glyph, kerning, line break or height
    /// can change for it — with the anchor's offset from the run's start.
    /// An anchor after the last character goes to the last run, one past
    /// its end (its line is the last). `positions` ascend (node order).
    /// One walk over the runs: linear.
    private static func markAnchors(_ positions: [(position: Int, names: [String])],
                                    in text: inout AttributedString) {
        var marks: [(range: Range<AttributedString.Index>, value: String)] = []
        var next = 0
        var runStart = 0
        var last: (range: Range<AttributedString.Index>, start: Int, length: Int)?
        var entries: [(offset: Int, names: [String])] = []
        for run in text.runs {
            guard next < positions.count else { break }
            let length = utf16Length(text[run.range])
            while next < positions.count, positions[next].position < runStart + length {
                entries.append((max(positions[next].position - runStart, 0), positions[next].names))
                next += 1
            }
            if !entries.isEmpty {
                marks.append((run.range, InlineAnchorAttribute.value(entries)))
                entries = []
            }
            last = (run.range, runStart, length)
            runStart += length
        }
        if next < positions.count, let last {
            // After the last character: the last run, one past its end.
            var tail = marks.last?.range == last.range ? InlineAnchorAttribute.entries(marks.removeLast().value) : []
            for anchor in positions[next...] { tail.append((last.length, anchor.names)) }
            marks.append((last.range, InlineAnchorAttribute.value(tail)))
        }
        for mark in marks { text[mark.range][InlineAnchorAttribute.self] = mark.value }
    }

    /// The font an atom was drawn in (its own parser's `setDualFont` call),
    /// so emphasis can ADD traits to it instead of replacing it.
    private struct AtomFont {
        let size: CGFloat
        var bold = false
        var italic = false
        var monospaced = false
        /// Whether `<code>` / `<kbd>` around it give it the code look
        /// (`restyle`): text-like atoms do; a formula, a footnote number and
        /// a line break keep their own.
        var takesCodeLook = true
        /// A line break: the spaces pass starts a new line after it
        /// (`InlineParse.collapseSpacesAroundHiddenTags`).
        var breaksLine = false

        /// Whether `<sup>` / `<sub>` around it make it a script (`place`):
        /// the text-like atoms that take the code look do too; a formula
        /// (typeset at its own size, on its own baseline), a footnote
        /// number (already a superscript) and a line break keep their own.
        var takesScriptLook: Bool { takesCodeLook }

        /// Escapes, autolinks, e-mail links: the body font.
        static let body = AtomFont(size: 14)
        /// `formulaAtom` (the body font until it is typeset).
        static let formula = AtomFont(size: 14, takesCodeLook: false)
        /// `lineBreakAtom`.
        static let lineBreak = AtomFont(size: 14, takesCodeLook: false, breaksLine: true)
        /// `codeSpan`.
        static let code = AtomFont(size: 13, monospaced: true)
        /// `tryParseFootnoteRef`'s superscript number.
        static let footnoteNumber = AtomFont(size: 11, bold: true, takesCodeLook: false)
        /// `tryParseImage`'s "[Image: alt]" placeholder.
        static let imagePlaceholder = AtomFont(size: 14, italic: true)
    }

    /// THE switch for what emphasis does to what it covers (decided for
    /// 1.15, option B; set to false to get the pre-1.15 look back, A):
    /// - true: emphasis only ADDS bold / italic to each piece's own font —
    ///   code stays monospaced on its chip, a footnote number keeps its
    ///   size, a link keeps the link colour (`**see [docs](u)**`);
    /// - false: emphasis re-stamps everything inside it with the body font
    ///   and the text colour, as every release before 1.15 did (code lost
    ///   its monospace, a bold link was drawn in the text colour).
    /// Nested emphasis combines its traits either way.
    private static let emphasisKeepsContentLook = true

    /// Emphasis over an atom (code span, footnote number, image placeholder,
    /// autolink, escape) — see `emphasisKeepsContentLook`. Fonts come from
    /// `DocumentFonts` (the Settings / theme family; a family without a
    /// bold-italic cut resolves to its closest face, never NSFontManager),
    /// both scopes; colours stay the atom's own.
    ///
    /// Inside `<code>` / `<kbd>` a text-like atom (`AtomFont.takesCodeLook`)
    /// takes the code span's look: monospaced at the code size, on the chip.
    private func restyle(_ attr: inout AttributedString, _ font: AtomFont, _ style: InlineStyle) {
        let coded = style.code && font.takesCodeLook
        // Inside `<sup>` / `<sub>`: smaller (`place` moves it).
        let factor = font.takesScriptLook ? style.script?.sizeFactor ?? 1 : 1
        guard style.bold || style.italic || coded || factor != 1 else { return }
        guard Self.emphasisKeepsContentLook else {
            attr.setDualFont(size: scaled(coded ? AtomFont.code.size : 14) * factor, bold: style.bold,
                             italic: style.italic, monospaced: coded, fonts: theme.fonts)
            attr.setDualForeground(theme.textColor)
            if coded { attr.setDualBackground(theme.codeBackgroundColor) }
            return
        }
        attr.setDualFont(size: scaled(coded ? AtomFont.code.size : font.size) * factor, bold: font.bold || style.bold,
                         italic: font.italic || style.italic, monospaced: font.monospaced || coded, fonts: theme.fonts)
        if coded { attr.setDualBackground(theme.codeBackgroundColor) }
    }

    /// A piece inside `<sup>` / `<sub>` pairs drawn as scripts, already set
    /// in its smaller font (`draw`, `restyle`): its mark and its baseline
    /// offset (`ScriptRun`), measured in the body size the inline pass
    /// sets; a heading's or a note's look measures it again in its own
    /// size (`boldLook`, `footnoteLook`). An atom that keeps its own look
    /// (`AtomFont.takesScriptLook`) gets neither.
    private func place(_ attr: inout AttributedString, _ font: AtomFont, _ style: InlineStyle) {
        guard let script = style.script, font.takesScriptLook else { return }
        attr.setDualScript(ScriptRun(place: script, base: scaled(14)))
    }

    /// The key each node belongs to, from 1 in the order the `<kbd>` pairs
    /// close; 0: none. A pair around other pairs (`<kbd><kbd>Ctrl</kbd> +
    /// <kbd>C</kbd></kbd>`, HTML's way to write a combination) is no key:
    /// the ones inside it are. Spans come in the order they close, so such a
    /// pair starts no later than the `<kbd>` closed before it, and no node is
    /// visited twice.
    private static func keyNumbers(_ spans: [TagSpan], nodeCount: Int) -> [Int] {
        var keys = [Int](repeating: 0, count: nodeCount)
        var number = 0
        var lastStart = -1
        for span in spans where span.meaning == .kbd {
            if span.start > lastStart {
                number += 1
                for node in span.start..<span.end { keys[node] = number }
            }
            lastStart = max(lastStart, span.start)
        }
        return keys
    }

    /// Where `<sup>` / `<sub>` pairs drawn as scripts put each node
    /// (`ScriptPlace`): the first two of the script spans covering it, in
    /// the order they start — the outer pair first; a third pair inside
    /// two changes nothing (flat). The spans of one name nest or stand
    /// apart (a closer takes its name's nearest opener), so the span of a
    /// name at depth d is the one that started when its depth last rose to
    /// d: one walk, constant work per node.
    private static func scriptPlaces(_ spans: [TagSpan], nodeCount: Int) -> [ScriptPlace?] {
        var change = (up: [Int](repeating: 0, count: nodeCount + 1), down: [Int](repeating: 0, count: nodeCount + 1))
        for span in spans {
            switch span.meaning {
            case .raised: change.up[span.start] += 1; change.up[span.end] -= 1
            case .lowered: change.down[span.start] += 1; change.down[span.end] -= 1
            default: break
            }
        }
        // Per name: its depth, and where its spans at depth 1 and 2 started.
        var up = (depth: 0, first: 0, second: 0), down = (depth: 0, first: 0, second: 0)
        func move(_ name: inout (depth: Int, first: Int, second: Int), by delta: Int, at node: Int) {
            guard delta != 0 else { return }
            name.depth += delta
            if delta > 0, name.depth == 1 { name.first = node }
            if delta > 0, name.depth == 2 { name.second = node }
        }
        var places = [ScriptPlace?](repeating: nil, count: nodeCount)
        for node in 0..<nodeCount {
            move(&up, by: change.up[node], at: node)
            move(&down, by: change.down[node], at: node)
            guard up.depth > 0 || down.depth > 0 else { continue }
            // The two sorted lists of starts (at most two each), merged.
            var ups = up.depth > 0 ? [up.first] : [], downs = down.depth > 0 ? [down.first] : []
            if up.depth > 1 { ups.append(up.second) }
            if down.depth > 1 { downs.append(down.second) }
            var steps: [ScriptPlace.Step] = []
            while steps.count < 2, !ups.isEmpty || !downs.isEmpty {
                if let next = ups.first, downs.first.map({ next < $0 }) ?? true {
                    steps.append(.sup)
                    ups.removeFirst()
                } else {
                    steps.append(.sub)
                    downs.removeFirst()
                }
            }
            places[node] = ScriptPlace(steps[0], steps.count > 1 ? steps[1] : nil)
        }
        return places
    }

    /// Strikethrough and the link over a styled piece: link colour (unless
    /// `emphasisKeepsContentLook` is off and the link sits inside emphasis —
    /// the pre-1.15 text colour), underline and URL; the OUTER link's URL
    /// replaces an inner autolink's or image's.
    private func finish(_ attr: inout AttributedString, _ style: InlineStyle,
                        _ links: [LinkSpan], _ linkInEmphasis: [Bool]) {
        if style.strikethrough { attr.setDualStrikethrough() }
        guard style.link >= 0 else { return }
        let textColored = !Self.emphasisKeepsContentLook && linkInEmphasis[style.link]
        attr.setDualForeground(textColored ? theme.textColor : theme.linkColor)
        attr.setDualUnderline()
        if let url = links[style.link].url { attr.link = url }
    }

    // MARK: - Inline Parsers

    /// A code span's look. The content as CommonMark reads it: a line break
    /// is a space (only a Setext title's anchor text still has one here —
    /// `code⏎span` is `code-span` on GitHub), and ONE space comes off both
    /// ends when it starts and ends with a space and is not all spaces
    /// (`` ` `` `` ` `` shows "``", `` `  ` `` keeps both spaces).
    private func codeSpan(_ content: Substring) -> AttributedString {
        var code = content.replacingOccurrences(of: "\n", with: " ")
        if code.count >= 2, code.hasPrefix(" "), code.hasSuffix(" "), code.contains(where: { $0 != " " }) {
            code = String(code.dropFirst().dropLast())
        }
        var attr = AttributedString(code)
        attr.setDualFont(size: scaled(13), monospaced: true, fonts: theme.fonts)
        attr.setDualForeground(theme.textColor)
        attr.setDualBackground(theme.codeBackgroundColor)
        return attr
    }

    /// The URL of a link destination as written.
    ///
    /// `URL(string:)` first, exactly as before 1.14.4: on macOS 14+ it encodes
    /// what needs encoding itself (spaces, non-ASCII, IDN hosts to punycode),
    /// and every destination it accepts keeps that behaviour. Only when it
    /// returns nil — macOS 13 rejects spaces, non-ASCII, `[` `]` in a path, a
    /// second `#` — do we encode, the part before the FIRST `#` and the
    /// fragment separately, so the `#` stays the fragment delimiter (the old
    /// `.urlPathAllowed` fallback encoded it too: `README.md#Install Guide`
    /// became a file named "README.md#Install Guide" and the jump failed).
    /// `parse` is `URL(string:)`; tests pass the strict (macOS 13) parser.
    static func linkURL(for destination: String,
                        parse: (String) -> URL? = { URL(string: $0) }) -> URL? {
        if let url = parse(destination) { return url }
        let scalars = destination.unicodeScalars[...]
        guard let hash = scalars.firstIndex(of: "#") else {
            return parse(percentEncoded(scalars))
        }
        return parse(percentEncoded(scalars[..<hash]) + "#"
                     + percentEncoded(scalars[scalars.index(after: hash)...]))
    }

    /// RFC 3986 unreserved + reserved characters — what a URL may contain as
    /// written (`%` only as the start of an escape, see `isEscape`).
    private static let urlCharacters = CharacterSet(
        charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~:/?#[]@!$&'()*+,;=")

    private typealias Scalars = Substring.UnicodeScalarView

    /// `%` followed by two hex digits.
    private static func isEscape(_ scalars: Scalars, at index: Scalars.Index) -> Bool {
        guard scalars[index] == "%" else { return false }
        let first = scalars.index(after: index)
        guard first < scalars.endIndex else { return false }
        let second = scalars.index(after: first)
        return second < scalars.endIndex
            && scalars[first].properties.isASCIIHexDigit && scalars[second].properties.isASCIIHexDigit
    }

    /// One part of a destination (no `#` delimiter inside): legal characters
    /// and valid escapes kept, everything else — `#`, `[`, `]` too, which a
    /// URL allows only in specific places — as UTF-8 `%XX`.
    private static func percentEncoded(_ scalars: Scalars) -> String {
        var out = ""
        var index = scalars.startIndex
        while index < scalars.endIndex {
            let scalar = scalars[index]
            let keep = scalar == "%" ? isEscape(scalars, at: index)
                : scalar != "#" && scalar != "[" && scalar != "]" && urlCharacters.contains(scalar)
            if keep {
                out.unicodeScalars.append(scalar)
            } else {
                for byte in String(scalar).utf8 { out += String(format: "%%%02X", byte) }
            }
            index = scalars.index(after: index)
        }
        return out
    }

    /// The words an inline image stands as in the text: "[Image]" without
    /// alt text, "[Image: alt]" with it, in the reader's language (#69, the
    /// owner's O11: a placeholder the app writes into the document is
    /// interface text; the alt is the author's and goes in as written).
    /// Looked up ONCE per process (`shown`), never per image: a document
    /// with thousands of pictures costs no lookup more than one with none
    /// (`InterfaceTextsTests.testLookupsDoNotGrowWithTheDocument`).
    /// Nothing reads these words back: a picture's text is known by its
    /// `ImagePlaceholderAttribute` (direction), its click by its `.link`,
    /// and the footnote rule reads the source (`FootnoteReferenceScan`), so
    /// a translation changes what the reader sees, copies, finds and prints,
    /// and nothing else.
    struct ImagePlaceholderWords: Sendable {
        /// "[Image]".
        let untitled: String
        /// "[Image: <slot>]": the alt fills the slot as written (no isolate
        /// around it, as before 1.18).
        let titled: L10n.Template

        /// The words a heading's id reads (`headingAnchorText`): English in
        /// every language, no lookup.
        static let anchorText = ImagePlaceholderWords(
            untitled: "[Image]", titled: L10n.Template("[Image: \(L10n.Template.slot(0))]"))

        /// The reader's language (English in tests: `L10n`'s seam).
        static let shown = ImagePlaceholderWords(
            untitled: L10n.tr("[Image]"),
            titled: L10n.Template(L10n.tr("[Image: \(L10n.Template.slot(0))]")))
    }

    /// This renderer writing `words` in an inline image's place: a test
    /// renders another language's placeholder with it (the lookups read the
    /// reader's language once per process; nothing process-wide changes).
    func withImagePlaceholderWords(_ words: ImagePlaceholderWords) -> MarkdownRenderer {
        var copy = self
        copy.imagePlaceholderWords = words
        return copy
    }

    /// Inline images stay text — an italic "[Image: alt]" placeholder
    /// (`ImagePlaceholderWords`; real
    /// pictures inside a paragraph would break the `.exact` text rows). Same
    /// grammar as standalone image blocks (`InlineSyntaxScanner`): inline
    /// destinations with titles / `<…>`, and reference images through the
    /// document's definitions.
    /// A `]` inside an inline comment closes nothing (`InlineSyntaxScanner
    /// .PairTable`): `![a <!-- x](y) -->z` is no picture ("![a z"),
    /// `![a <!-- b](x) c -->](y.png)` is one, its alt as written (GitHub).
    private func tryParseImage(_ remaining: inout Substring,
                               pairs: InlineSyntaxScanner.PairTable) -> (AttributedString, Substring)? {
        guard remaining.hasPrefix("!["),
              let image = InlineSyntaxScanner.image(atStartOf: remaining, references: referenceDefinitions,
                                                    pairs: pairs) else { return nil }

        let words = imagePlaceholderWords ?? ImagePlaceholderWords.shown
        var attr = AttributedString(image.alt.isEmpty ? words.untitled : words.titled(decodedText(image.alt)))
        attr.setDualFont(size: scaled(14), italic: true, fonts: theme.fonts)
        attr.setDualForeground(theme.secondaryTextColor)
        // A picture: neutral to the direction of the text around it.
        attr[ImagePlaceholderAttribute.self] = true
        // No link for an embedded `data:` image: clicking it would hand a
        // multi-megabyte URL to the "Open link?" alert.
        if !InlineSyntaxScanner.isDataURI(image.url), let url = Self.linkURL(for: image.url) {
            attr.link = url
        }
        return (attr, remaining[image.end...])
    }

    private func tryParseEscape(_ remaining: inout Substring) -> (AttributedString, Substring)? {
        guard remaining.hasPrefix("\\"), remaining.utf8.count >= 2 else { return nil }  // O(1), not a Character count
        let escaped = remaining[remaining.index(after: remaining.startIndex)]
        guard MarkdownTheme.escapableChars.contains(escaped) else { return nil }

        var attr = AttributedString(String(escaped))
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(theme.textColor)
        return (attr, remaining.dropFirst(2))
    }

    /// What an inline `<br>` draws: U+2028 LINE SEPARATOR, a new line
    /// inside the SAME paragraph — an item's next line keeps the item's text
    /// column, a table cell stays one paragraph (as a front-matter list's
    /// items, `FrontMatter.itemLineSeparator`). A hard break is this same
    /// atom (`hardBreakJoin`). Copy writes it as a new line
    /// (`DocumentCopyBuilder`); the Contents sidebar as a space.
    static let lineBreak = "\u{2028}"

    private func lineBreakAtom() -> AttributedString {
        var attr = AttributedString(Self.lineBreak)
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(theme.textColor)
        return attr
    }

    /// `string` in the body font and text colour: the indent characters an
    /// item's paragraph or a definition body starts with (`underItem`,
    /// `renderDefinitionBody`) and the same characters print writes after a
    /// break in it (`markBreaks`) — ONE recipe, so the two lines print alike.
    private func bodyCharacters(_ string: String) -> AttributedString {
        var attr = AttributedString(string)
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(theme.textColor)
        return attr
    }

    /// A paragraph of `count` empty lines: a run of `<br>` tags standing
    /// alone between blank lines (`MarkdownBlockParser
    /// .standingLineBreaks`), where GitHub draws a line of space per tag.
    /// Each line holds one space in the body font, the lines joined by
    /// breaks: a break ending a text draws nothing in print (SwiftUI `Text`)
    /// while TextKit lays out one more line after it, and a line without a
    /// character is no line in print at all.
    func emptyLines(_ count: Int) -> AttributedString {
        var lines = bodyCharacters(Array(repeating: " ", count: max(1, count)).joined(separator: Self.lineBreak))
        lines[EmptyLineAttribute.self] = true
        // Each a body line: as tall as the text's (the footnote list gives
        // its own lines the notes' line, `leadFootnoteLine`).
        leadPlainLine(&lines, .linesOfSpace)
        return lines
    }

    /// `line` (one paragraph) lined up as `alignment`: the alignment set
    /// on each of its paragraph styles, everything else they say kept
    /// (Comfortable's line height, a hard break's lines, a right-to-left
    /// paragraph's direction), a style made for a run without one. Read
    /// through `NSAttributedString` (reading the AppKit key off an
    /// `AttributedString` run warns: `NSParagraphStyle` is not `Sendable`)
    /// and written back run by run, so the document's own attributes
    /// (links, footnote marks, formulas) stay as they are. TextKit wraps a
    /// line the same at any alignment: the measured height does not change.
    static func aligned(_ line: AttributedString, _ alignment: MarkdownBlock.Alignment) -> AttributedString {
        switch alignment {
        case .natural: return line
        case .center: return restyled(line) { $0.alignment = .center }
        case .right: return restyled(line) { $0.alignment = .right }
        }
    }

    /// `line` (one hanging paragraph: an item, its later paragraph, its
    /// rule, its heading row) drawn from the column's RIGHT edge, a line of
    /// a list that reads right to left (#83): its paragraph right to left,
    /// so TextKit takes the very indents the list was laid out with off the
    /// right side — marker, hang and nesting mirrored, no second geometry —
    /// and its lines end at the text's right x. The text reads in that
    /// direction (`TextDirection.embedLeftToRight`). The text is as wide and
    /// breaks where it broke: the measured height does not change.
    static func turnedRightToLeft(_ line: AttributedString) -> AttributedString {
        let widening = numberWidening(line)
        var result = restyled(line) {
            $0.baseWritingDirection = .rightToLeft
            $0.alignment = .right
            $0.firstLineHeadIndent = max(0, $0.firstLineHeadIndent - widening)
        }
        TextDirection.embedLeftToRight(&result)
        TextDirection.embedCode(&result)
        return result
    }

    /// How much wider `line`'s number is in a right-to-left paragraph than
    /// `width(of:)` measured it: its full stop is on the paragraph's side
    /// there, not the digits', so the pair is not kerned ("7." 1.5 pt,
    /// "1." 0.3 pt at 14 pt), and the item's first line would start that far
    /// from its other lines and from the items around it. A bullet and a
    /// box are as wide both ways: only a prefix with a digit is measured.
    private static func numberWidening(_ line: AttributedString) -> CGFloat {
        let prefix = line[line.startIndex..<TextDirection.textStart(of: line)]
        guard prefix.characters.contains(where: \.isNumber),
              let text = try? NSMutableAttributedString(AttributedString(prefix), including: \.appKit) else { return 0 }
        func width(_ direction: NSWritingDirection) -> CGFloat {
            let style = NSMutableParagraphStyle()
            style.baseWritingDirection = direction
            text.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: text.length))
            return CGFloat(CTLineGetTypographicBounds(CTLineCreateWithAttributedString(text), nil, nil, nil))
        }
        return width(.rightToLeft) - width(.leftToRight)
    }

    /// `line` with `change` made to each of its paragraph styles.
    private static func restyled(_ line: AttributedString,
                                 _ change: (NSMutableParagraphStyle) -> Void) -> AttributedString {
        guard let appKit = try? NSAttributedString(line, including: \.appKit), appKit.length > 0 else { return line }
        var result = line
        appKit.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: appKit.length)) { value, range, _ in
            guard let target = Range(range, in: result) else { return }
            let style = ((value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            change(style)
            if let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) {
                result[target].mergeAttributes(container, mergePolicy: .keepNew)
            }
        }
        return result
    }

    /// Whether a rendered paragraph draws nothing a reader could see: no
    /// character but the white space HTML collapses (space, tab, line
    /// feed), and no run that stands for something drawn — a picture's
    /// placeholder, a formula, a code chip even of a space
    /// (`TextDirection.isNeutral`), a task box, a line of space
    /// (`emptyLines`). THE one test of an empty rendering (#68 F1): a
    /// paragraph made only of tag pairs with nothing inside
    /// (`<span></span>`, `<b> </b> <i></i>`) is no row, as a paragraph that
    /// is only an HTML comment never was one — the block list leaves it
    /// out (`MarkdownBlockParser.renderPendingRows`), so does a quote's or
    /// an alert's body (`quotedBodyRows`). A no-break or an em space
    /// (`&nbsp;`, `&emsp;`) and a hard break (`<br>`, `lineBreak`) are
    /// drawn: GitHub gives such a paragraph a line, and a README's
    /// `&nbsp;` line is the space its writer asked for. Decided on what the
    /// inline pass DREW, never by a second reading of the source: the pair
    /// rule (K12) lives in the inline pass alone. A row of text stops at
    /// its first other character (`drawsNothingCharactersForTesting` counts
    /// the characters looked at): no pass over ordinary text.
    static func drawsNothing(_ text: AttributedString) -> Bool {
        for character in text.characters {
            #if DEBUG
            drawsNothingCharactersForTesting.add()
            #endif
            if character != " " && character != "\t" && character != "\n" { return false }
        }
        return !text.runs.contains { run in
            TextDirection.isNeutral(run) || run[TaskBoxAttribute.self] != nil || run[EmptyLineAttribute.self] != nil
        }
    }

    #if DEBUG
    /// Characters `drawsNothing` has looked at, per thread (parses run off
    /// the main thread, several at once): one per row of ordinary text.
    static let drawsNothingCharactersForTesting = MarkdownBlockParser.ThreadCounter()
    #endif

    /// Marks every break in `content` (an item's or a definition's text)
    /// with `lead`: the indent characters that text's first line starts
    /// with there (`bodyCharacters` of
    /// `indentSpaces(level + 1)` for an item, of `definitionPrintIndent` for
    /// a definition) — never in the run the break sits in (bold, strike
    /// or a link would ride along). On screen the paragraph style puts the
    /// line at the text column and the mark draws nothing; print, whose
    /// `Text` has no hanging indent, writes the characters after the break
    /// (`printedLines`), so the line starts at the text in print too.
    /// Copy writes the same characters after the new line it writes for the
    /// break (`CopiedLineLeadAttribute`, `DocumentCopyBuilder`): the line
    /// after a hard break pastes under the item's text, as it did when a
    /// hard break was a new paragraph that started with them (before 1.17).
    ///
    /// One walk over the text's scalars, the marked text built by appending
    /// (a break is a scalar of its own, always between characters): a
    /// search per break made a String of the rest of the text each time —
    /// 40 000 `<br>` lines under an item or a definition cost seconds
    /// to parse. Not private: its cost is pinned on its own
    /// (`LineBreakTagTests`), as a whole parse in a Debug test spends its time
    /// elsewhere and hides the search's quadratic share.
    static func markBreaks(_ content: inout AttributedString, lead: AttributedString) {
        let scalars = content.unicodeScalars
        let copied = String(lead.characters)
        var marked: AttributedString?
        var start = scalars.startIndex
        var index = start
        while index < scalars.endIndex {
            let next = scalars.index(after: index)
            if scalars[index] == lineBreakScalar {
                var mark = AttributedString(content[index..<next])
                mark[PrintedLineLeadAttribute.self] = lead
                mark[CopiedLineLeadAttribute.self] = copied
                marked = marked ?? AttributedString()
                marked?.append(content[start..<index])
                marked?.append(mark)
                start = next
            }
            index = next
        }
        guard var marked else { return }
        marked.append(content[start...])
        content = marked
    }

    /// `lineBreak` as the one scalar it is.
    private static let lineBreakScalar: Unicode.Scalar = "\u{2028}"

    /// `attributed` as print writes it (`PrintableMath.text`): after every
    /// break `markBreaks` marked, the characters it carries, as they are: a
    /// break's way to the text column in print, where nothing hangs.
    /// Everything else as it is.
    static func printedLines(_ attributed: AttributedString) -> AttributedString {
        let marked = attributed.runs[PrintedLineLeadAttribute.self]
        guard marked.contains(where: { $0.0 != nil }) else { return attributed }
        var result = AttributedString()
        var copied = attributed.startIndex
        for (lead, range) in marked {
            guard let lead else { continue }
            result.append(attributed[copied..<range.upperBound])
            result.append(lead)
            copied = range.upperBound
        }
        result.append(attributed[copied...])
        return result
    }

    /// A CommonMark autolink, `<https://x.example>` or `<a@b.example>`: the
    /// address without its brackets, as a link (e-mail → `mailto:`). It
    /// outranks emphasis and links (`[a<https://x/?q=](u)>` is text + one
    /// autolink, as on GitHub).
    private func tryParseAngleAutolink(_ remaining: Substring) -> (AttributedString, Substring)? {
        guard let autolink = InlineSyntaxScanner.angleAutolink(atStartOf: remaining) else { return nil }
        // Character references are decoded in the text AND the URL, as on
        // GitHub (`<https://a.example/?a=1&amp;b=2>` opens `?a=1&b=2`);
        // bare autolinks keep them as written (GitHub does too).
        let address = decodedText(String(autolink.address))
        let url = autolink.isEmail ? URL(string: "mailto:" + address) : Self.linkURL(for: address)
        return (autolinkText(address, url: url), remaining[autolink.end...])
    }

    /// A bare URL — GFM's extended autolink for `http://`, `https://` and
    /// `www.` (linked as `http://`), with GitHub's edges: not inside a word
    /// (`www.` only after white space, `*`, `_`, `~`, `(`; a scheme not right
    /// after a letter); the domain must be valid (no `_` in its last two
    /// labels); the link runs to white space or `<` — and in QuickMD to `>`,
    /// `[`, `]`, so an autolink inside a link's text never eats its `]` —
    /// then loses trailing `?!.,:*_~'"`, a `)` it has no `(` for, and a
    /// trailing entity-like `&name;`. "See https://x.example." links
    /// without the period; `*https://x.example*` is emphasis around a link.
    private func tryParseAutolink(_ remaining: Substring, in text: String,
                                  scan: AutolinkScan) -> (AttributedString, Substring)? {
        guard let autolink = Self.bareAutolink(remaining, in: text, scan: scan) else { return nil }
        return (autolinkText(autolink.shown, url: Self.linkURL(for: autolink.url)), text[autolink.end...])
    }

    /// State of the bare-autolink attempts on ONE line (the renderer and
    /// `ReferenceLinks` keep one per line). A `www.` attempt whose domain
    /// failed (an `_` in its last two labels) is remembered, and a later
    /// `www.` inside that domain — it runs to the same end — fails without
    /// rescanning when it must: always if the LAST label has the `_`; if only
    /// the second-to-last has it, only a `www.` whose domain still includes
    /// that label (one starting before `lastDot − 3`) — the `www.` right
    /// before the last label has just "www" + the last label and links
    /// (`www._www.example` → `www._` + link `www.example`, GitHub). Without
    /// this `_www.a.` × N + `_x_` was quadratic (112 KB: 44 s). `work`
    /// counts the scalars examined, for the tests.
    final class AutolinkScan {
        fileprivate var failedDomain: Range<String.Index>?
        private(set) var work = 0
        fileprivate func examined(_ count: Int = 1) { work += count }
        init() {}
    }

    /// `tryParseAutolink`'s grammar: for `remaining` (a suffix of `text`)
    /// the link as shown, its URL as written, and its end. Static for
    /// `ReferenceLinks`, which must skip what the renderer links.
    static func bareAutolink(_ remaining: Substring, in text: String,
                             scan: AutolinkScan) -> (shown: String, url: String, end: String.Index)? {
        let utf8 = remaining.utf8
        let www = utf8.starts(with: "www.".utf8)
        let hostStart: String.Index
        if www {
            hostStart = remaining.startIndex
        } else if utf8.starts(with: "http://".utf8) {
            hostStart = utf8.index(remaining.startIndex, offsetBy: 7)
        } else if utf8.starts(with: "https://".utf8) {
            hostStart = utf8.index(remaining.startIndex, offsetBy: 8)
        } else {
            return nil
        }
        let scalars = text.unicodeScalars
        if remaining.startIndex > text.startIndex {
            let previous = scalars[scalars.index(before: remaining.startIndex)]
            if www {
                guard InlineDelimiterStack.isWhitespace(previous) || "*_~(".unicodeScalars.contains(previous) else {
                    return nil
                }
            } else if previous.isASCII, previous.properties.isAlphabetic {
                return nil
            }
        }

        if www, let failed = scan.failedDomain, failed.contains(remaining.startIndex) { return nil }

        // The domain (cmark-gfm `check_domain`).
        var index = www ? utf8.index(hostStart, offsetBy: 4) : hostStart
        let domainStart = index
        var periods = www ? 1 : 0
        var underscores = (last: 0, previous: 0)
        var lastDot: String.Index?
        while index < text.endIndex {
            let scalar = scalars[index]
            if scalar == "." {
                periods += 1
                lastDot = index
                underscores = (0, underscores.last)
            } else if scalar == "_" {
                underscores.last += 1
            } else if scalar != "-",
                      InlineDelimiterStack.isWhitespace(scalar) || InlineDelimiterStack.isPunctuation(scalar)
                        || scalar.properties.generalCategory == .control {
                break
            }
            scan.examined()
            index = scalars.index(after: index)
        }
        guard index > domainStart, underscores.last == 0, underscores.previous == 0, periods > 0 || !www else {
            if www {
                if underscores.last == 0, let lastDot {
                    // Only the second-to-last label is bad: the `www.` that
                    // ends at `lastDot + 1` (domain = the last label) may link.
                    let limit = utf8.index(lastDot, offsetBy: -3, limitedBy: remaining.startIndex) ?? remaining.startIndex
                    scan.failedDomain = remaining.startIndex..<max(limit, remaining.startIndex)
                } else {
                    scan.failedDomain = remaining.startIndex..<index
                }
            }
            return nil
        }

        // The rest of the link, then GitHub's trailing trim (`autolink_delim`).
        while index < text.endIndex {
            let scalar = scalars[index]
            if InlineDelimiterStack.isWhitespace(scalar) || scalar.properties.generalCategory == .control
                || "<>[]".unicodeScalars.contains(scalar) { break }
            scan.examined()
            index = scalars.index(after: index)
        }
        var end = index
        var parens = (open: 0, close: 0)
        for scalar in scalars[remaining.startIndex..<end] {
            scan.examined()
            if scalar == "(" { parens.open += 1 } else if scalar == ")" { parens.close += 1 }
        }
        trim: while end > domainStart {
            scan.examined()
            let lastIndex = scalars.index(before: end)
            switch scalars[lastIndex] {
            case "?", "!", ".", ",", ":", "*", "_", "~", "'", "\"":
                end = lastIndex
            case ";":
                var entityStart = lastIndex
                while entityStart > remaining.startIndex {
                    let before = scalars[scalars.index(before: entityStart)]
                    guard before.isASCII, before.properties.isAlphabetic else { break }
                    entityStart = scalars.index(before: entityStart)
                }
                if entityStart < lastIndex, entityStart > remaining.startIndex,
                   scalars[scalars.index(before: entityStart)] == "&" {
                    end = scalars.index(before: entityStart)
                } else {
                    end = lastIndex
                }
            case ")" where parens.close > parens.open:
                parens.close -= 1
                end = lastIndex
            default:
                break trim
            }
        }
        guard end > domainStart else { return nil }

        let shown = String(text[remaining.startIndex..<end])
        return (shown, www ? "http://" + shown : shown, end)
    }

    /// The e-mail addresses GFM links in plain text (cmark-gfm's autolink
    /// extension): a local part of letters, digits and `.+-_` before an
    /// `@`, a domain of letters, digits, `-`, `_` with at least one `.`
    /// followed by a letter or digit, ending in a letter (a final `.` is
    /// dropped by the trailing trim): `a.b-c_d@a.b.` links `a.b-c_d@a.b`,
    /// `x@y.z_` and `hello@mail+xyz.example` link nothing.
    static func emailAutolinks(in text: String) -> [Range<String.Index>] {
        var work = 0
        return emailAutolinks(in: text, work: &work)
    }

    /// `emailAutolinks`, counting in `work` the bytes looked at around each
    /// `@` (each byte is walked back at most once and forward at most once:
    /// a local part never contains `@`, a domain stops at the next one) —
    /// for the tests.
    static func emailAutolinks(in text: String, work: inout Int) -> [Range<String.Index>] {
        let bytes = Array(text.utf8)
        func isAlnum(_ byte: UInt8) -> Bool {
            (byte >= 0x30 && byte <= 0x39) || ((byte | 0x20) >= 0x61 && (byte | 0x20) <= 0x7A)
        }
        var found: [Range<String.Index>] = []
        var searchFrom = 0  // nothing before here is part of an address any more
        var at = 0
        while at < bytes.count {
            guard bytes[at] == UInt8(ascii: "@") else { at += 1; continue }
            var start = at
            while start > searchFrom,
                  isAlnum(bytes[start - 1]) || ".+-_".utf8.contains(bytes[start - 1]) { start -= 1; work += 1 }
            var end = at + 1
            var periods = 0
            // GitHub refuses the address only in an `ftp://` URL
            // (`ftp://user@host` is text); after any other `/` it links
            // (`sales/support@x.example`, `ssh://git@github.com`).
            var valid = start < at && !(start >= 6 && bytes[(start - 6)..<start].elementsEqual("ftp://".utf8))
            while end < bytes.count {
                work += 1
                let byte = bytes[end]
                if isAlnum(byte) || byte == UInt8(ascii: "-") || byte == UInt8(ascii: "_") {
                    end += 1
                } else if byte == UInt8(ascii: "."), end + 1 < bytes.count, isAlnum(bytes[end + 1]) {
                    periods += 1
                    end += 1
                } else {
                    if byte == UInt8(ascii: "@") { valid = false }
                    break
                }
            }
            let last = bytes[end - 1]
            if valid, end - at > 1, periods > 0, (last | 0x20) >= 0x61, (last | 0x20) <= 0x7A {
                let utf8 = text.utf8
                found.append(utf8.index(text.startIndex, offsetBy: start)..<utf8.index(text.startIndex, offsetBy: end))
                searchFrom = end
            }
            at = end
        }
        return found
    }

    /// An autolink's look: body size, link colour, underlined.
    private func autolinkText(_ shown: String, url: URL?) -> AttributedString {
        var attr = AttributedString(shown)
        attr.setDualFont(size: scaled(14), fonts: theme.fonts)
        attr.setDualForeground(theme.linkColor)
        attr.setDualUnderline()
        if let url { attr.link = url }
        return attr
    }

    // MARK: - Footnote References

    /// Opens the id of a footnote reference whose NUMBER is already known
    /// (`[^\u{E000}2]`, written by `ReferenceLinks` into quote, alert and
    /// table-cell markdown). A private-use code point: no document's own
    /// footnote id starts with it in practice.
    static let numberedFootnoteMarker: Unicode.Scalar = "\u{E000}"

    /// The number of a footnote reference's id written in the number form
    /// (`numberedFootnoteMarker` + digits, above 0), or nil: the ONE reading
    /// of it, for `tryParseFootnoteRef` and the walks that must read a
    /// reference as it does (`InlineDrawnWalk.Definitions`).
    static func numberedFootnote(_ id: Substring) -> Int? {
        guard id.unicodeScalars.first == numberedFootnoteMarker,
              let number = Int(String(id.unicodeScalars.dropFirst())), number > 0 else { return nil }
        return number
    }

    private func tryParseFootnoteRef(_ remaining: inout Substring,
                                     closing: InlineSyntaxScanner.NextClosingBracket) -> (AttributedString, Substring)? {
        guard remaining.hasPrefix("[^") else { return nil }

        let afterBracket = remaining.dropFirst(2)
        // The first `]` — from the line's shared lookup, linear per line.
        guard let closeIndex = closing.at(orAfter: afterBracket.startIndex) else { return nil }

        let fnId = String(afterBracket[..<closeIndex])
        guard !fnId.isEmpty else { return nil }

        // Find the footnote number (1-based index in definitions order), or
        // the number a quote / alert / table cell already carries
        // (`ReferenceLinks`: those are rendered without the definitions).
        let number: Int
        let key = ReferenceLabel.normalized(fnId)  // ids are stored normalised
        if let idx = footnoteDefinitions.firstIndex(where: { $0.id == key }) {
            number = idx + 1
        } else if let numbered = Self.numberedFootnote(fnId[...]) {
            number = numbered
        } else {
            return nil // Unknown footnote reference, don't parse
        }

        // Render as superscript number, a link to its note (v1.17): in
        // the link colour as before, no underline — only the link is new
        // (`FootnoteLinks`; a click goes through `handleLinkActivation`).
        var attr = AttributedString(FootnoteLinks.superscript(number))
        attr[FootnoteNumberAttribute.self] = number
        attr.setDualFont(size: scaled(11), bold: true, fonts: theme.fonts)
        attr.setDualForeground(theme.linkColor)
        attr.link = FootnoteLinks.noteURL(number)
        // VoiceOver: "Footnote 2", not "superscript two".
        FootnoteLinks.tellAccessibility(&attr, FootnoteLinks.referenceWords(number))
        return (attr, afterBracket[afterBracket.index(after: closeIndex)...])
    }

    // MARK: - Body leading (Settings ▸ Fonts ▸ Spacing)

    /// `attr` — one body line of `kind` that has no paragraph style of its
    /// own (a paragraph, a quote's text line, a term, a summary, lines of
    /// space) — as `leading` draws it: the line's shared style with the
    /// line height, ONE pass over its runs (they are raised where the string
    /// is converted, `BlockTextConverter.raiseLines`). Measured against the
    /// alternatives on a 36 000-line prose document: the style on the first
    /// character alone (where TextKit reads it) saved 1.5 % of the parse but
    /// cost 1.8 % more of the measure (the text storage fixes the rest of the
    /// paragraph during layout), and set on whole paragraphs at conversion
    /// 7 % more; stamped on each piece as it is drawn, 0.9 % more of the
    /// parse. Nothing when compact, or when `kind` does not follow
    /// (`BodyLeading.follows`).
    private func leadPlainLine(_ attr: inout AttributedString, _ kind: BodyLeading.Kind) {
        guard let line = leading?.body, BodyLeading.follows(kind) else { return }
        attr.mergeAttributes(line.plain, mergePolicy: .keepNew)
    }

    /// A line of a quote's or an alert's text that is not part of a list in
    /// it: its inline Markdown, a body line.
    fileprivate func quoteTextLine(_ text: String) -> AttributedString {
        renderBodyLine(text, .quoteText)
    }

    /// One line of inline Markdown that is a body line of `kind` with no
    /// paragraph style of its own (a paragraph, a quote's text line), with
    /// the line's shared style (`leadPlainLine`). Compact: exactly
    /// `renderInlineFormatting`.
    private func renderBodyLine(_ text: String, _ kind: BodyLeading.Kind) -> AttributedString {
        var line = renderInlineFormatting(text)
        leadPlainLine(&line, kind)
        return line
    }

    /// One drawn line of the footnote list — a note's line of text or of
    /// space, its "N. ", its back link, the list's dash rule (`isRule`:
    /// clipped, `ruleParagraphStyle`) — at the notes' own line
    /// (`BodyLeading.footnote`, 12 pt × zoom). Built by the parser
    /// (`MarkdownBlockParser`, the footnote block); a display formula's
    /// line never comes here. Nothing when compact.
    func leadFootnoteLine(_ attr: inout AttributedString, isRule: Bool = false) {
        guard let line = leading?.footnote, BodyLeading.follows(.footnote), !attr.characters.isEmpty else { return }
        attr.mergeAttributes(isRule ? line.rule : line.plain, mergePolicy: .keepNew)
    }

}

/// The number a footnote reference draws as superscript digits, for
/// `headingAnchorText` (GitHub's heading id reads it as plain digits), and
/// what tells a reference in a text view's string (v1.17,
/// `AttributeScopes.DocumentTextAttributes`): also one inside an outer
/// link's text, whose link it carries. Draws nothing.
enum FootnoteNumberAttribute: AttributedStringKey {
    typealias Value = Int
    static let name = "qmdFootnoteNumber"
}

/// On the characters of a line of space (`MarkdownRenderer.emptyLines`, a
/// standing `<br>`): they hold the line, they are no text. Copy writes the
/// line EMPTY (`DocumentCopyBuilder`); a text view receives it through
/// `AttributeScopes.DocumentTextAttributes`.
enum EmptyLineAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "qmdEmptyLine"
}

extension NSAttributedString.Key {
    /// `EmptyLineAttribute` in an installed string.
    static let emptyLine = NSAttributedString.Key(EmptyLineAttribute.name)
}

/// On a break inside a list item or a definition: the characters a printed
/// line after it starts with (`MarkdownRenderer.markBreaks`,
/// `printedLines`). Outside the AppKit scope: a text view never sees it.
enum PrintedLineLeadAttribute: AttributedStringKey {
    typealias Value = AttributedString
    static let name = "qmdPrintedLineLead"
}

/// The same break's lead as plain characters, for copy: plain text writes
/// them after the new line it writes for the break
/// (`DocumentCopyBuilder.plainText`), so a copied item's line after a hard
/// break starts under the item's text. A text view receives it through
/// `AttributeScopes.DocumentTextAttributes`; it draws nothing.
enum CopiedLineLeadAttribute: AttributedStringKey {
    typealias Value = String
    static let name = "qmdCopiedLineLead"
}

extension NSAttributedString.Key {
    /// `CopiedLineLeadAttribute` in an installed string.
    static let copiedLineLead = NSAttributedString.Key(CopiedLineLeadAttribute.name)
}

/// How many characters at the start of a hanging paragraph its FIRST line
/// alone carries — an item's markers and their indent, the indent of an
/// item's later paragraph or of a definition, a footnote's "N. " — set where
/// the hang is (`MarkdownRenderer.applyHangingIndent`, `FootnoteHang.apply`)
/// on the whole paragraph, the range its paragraph style covers: print draws
/// those characters in the marker column and the rest of the paragraph at the
/// hang (`PrintedText`). On the paragraph, never on the prefix alone: a mark
/// on the prefix added a run to every item (cost bisect 2026-11-29). Outside
/// the AppKit scope: a text view never sees it.
enum HangingPrefixLengthAttribute: AttributedStringKey {
    typealias Value = Int
    static let name = "qmdHangingPrefixLength"
}
