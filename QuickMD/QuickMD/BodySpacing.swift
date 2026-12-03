import Foundation
import AppKit

// MARK: - Body spacing (Settings ▸ Fonts ▸ Spacing, #67)

/// How far apart the lines of body text are (Settings ▸ Fonts ▸ Spacing,
/// #67; the owner's decision D37). ONE stored value with two named looks —
/// no slider, no third value:
/// - `compact`: the body font's own line (17 pt at 14 pt) and nothing
///   between list items — the look of every release before the setting.
///   Its strings are the release's, byte for byte (`BodyLeading.make`
///   returns nil);
/// - `comfortable`: every line of body text 1.4 × the body size tall, to
///   a whole point (20 pt at 14 pt), and 0.25 × the body size between list items,
///   to a whole point (4 pt) — `BodyLeading`. The DEFAULT (owner, 2026-12-03): everyone
///   who has not chosen reads Comfortable, after an update too — no
///   migration, no marker.
///
/// The SETTING's default only: a theme built directly
/// (`MarkdownTheme.spacing`) starts compact, and print forces compact.
///
/// Part of the theme a window parses with (`MarkdownTheme.spacing`, set by
/// `MarkdownView` from this value), so a change re-parses every open
/// document as a font change does. Print and PDF always draw compact
/// (`ExportOptions`): they are paper, laid out by their own rules.
enum BodySpacing: String, CaseIterable, Sendable {
    case compact
    case comfortable

    static let defaultsKey = "bodySpacing"

    /// What a reader who has not chosen gets.
    static let standard: BodySpacing = .comfortable

    /// The stored value as a choice: anything that is not one (a missing
    /// key, garbage from `defaults write`) is `standard`.
    static func normalized(_ stored: String?) -> BodySpacing {
        stored.flatMap(BodySpacing.init(rawValue:)) ?? standard
    }

    /// The stored choice in `defaults` (tests pass their own suite).
    static func stored(in defaults: UserDefaults) -> BodySpacing {
        normalized(defaults.string(forKey: defaultsKey))
    }

    /// The Settings picker's label.
    var title: String {
        switch self {
        case .compact: return "Compact"
        case .comfortable: return "Comfortable"
        }
    }

    /// A body line's height ÷ the body size; nil: the font's own line.
    var lineHeightMultiple: CGFloat? {
        switch self {
        case .compact: return nil
        case .comfortable: return 1.4
        }
    }

    /// The space between two list items ÷ the body size.
    var itemGapMultiple: CGFloat {
        switch self {
        case .compact: return 0
        case .comfortable: return 0.25
        }
    }
}

/// What `BodySpacing` gives the lines of BODY text one render pass draws
/// (D37: Comfortable — every body line 1.4 × its text size tall, and
/// 0.25 × the body size between list items). `make` returns nil for
/// compact: the renderer then sets nothing, and every string is the one
/// it drew before the setting existed.
///
/// The mechanism (chosen on TextKit 1 measurements for the line-spacing
/// board; `build/line-spacing-board/notes.txt`) is CSS's half-leading:
/// - the paragraph style's `minimumLineHeight` is the line height: TextKit
///   puts the extra ABOVE the glyphs;
/// - every run of the line is raised by half the extra (`baselineOffset`),
///   so the glyphs sit in the middle of the taller line box.
/// Both are WHOLE points (owner, 2026-12-03, variant W), and so is the item
/// gap below (2026-12-03, rev-s2): text and its underline then move by the
/// same whole number of points — wherever a line starts, after any number
/// of items — so AppKit draws
/// a link's underline as far below the glyphs as in Compact on every line,
/// at every zoom, on 1× and 2× screens. Half-point line heights or raises
/// put it a device pixel into the glyphs (AppKit rounds the underline its
/// own way: 125 of 792 measured cases — 12 body fonts × 11 zoom steps ×
/// 1×/2× × wrapped link, list item, formula — even with a measured
/// correction; 12 with whole points, all where Compact itself splits a
/// formula's underline; a half-point item gap put every other item of a
/// tight list of wrapped links on a half point, and at 125 % on a 1× screen
/// its underlines a pixel into the glyphs). Never reintroduce half points
/// in a line height, a raise or the item gap. A
/// formula or a font taller than the line keeps its own height (no maximum
/// is set), and a font whose own line is already as tall gets nothing.
/// Not `lineHeightMultiple` (it multiplies a formula's line too), not
/// `lineSpacing` (TextKit adds it below every line but a text's last, so
/// selections, search hits and code chips would hang below the glyphs).
///
/// The item gap is the item line's `paragraphSpacingBefore`: TextKit skips
/// it on a text's first paragraph and keeps it out of the line's used rect,
/// so it only ever separates two items and selections, chips and search
/// hits keep the line box. Where a long list is cut into rows, the row that
/// starts with an item takes the gap TextKit skipped as its space above
/// (`BlockLayout.Spacing.Row.joinGap`).
///
/// Where each half lives, so that every TextKit stack that lays a string out
/// — the text view, the measurer, selection, search, a task box's line
/// (`TaskBoxLine`) — agrees by construction:
/// - the renderer decides which lines follow (`follows`, the ONE place) and
///   folds the line height into the paragraph style it builds anyway
///   (`applyHangingIndent`, the rule's style), or gives a line with no style
///   of its own ONE shared style (`Line.plain`): the AttributedString
///   carries the line height, AppKit scope only (the documented
///   paragraph-style exception to dual scope);
/// - the raised runs are laid on where the string becomes the one every
///   stack installs, `BlockTextConverter` (`raiseLines`): every paragraph
///   whose style carries one of this leading's line heights — nothing else
///   sets a minimum line height — gets that line's offset, an inline
///   formula's attachment with it. Measured (11 698 rows of prose): carried
///   in the AttributedString, the offset cost a second pass over every line
///   in the parse and a third more conversion work, 4–5 % of parse +
///   measure; laid on the converted string it costs a fraction of that.
/// SwiftUI `Text` (print, PDF) draws neither; print parses compact anyway
/// (`ExportOptions`). A copy carries neither (`DocumentCopyBuilder`).
final class BodyLeading: @unchecked Sendable {

    /// What a line set at one text size gets.
    struct Line: @unchecked Sendable {
        /// The line box: `minimumLineHeight`.
        let height: CGFloat
        /// How far every run of the line is raised: half the extra.
        let baselineOffset: Double
        /// The line height for a line with no paragraph style of its own:
        /// one style shared by every such line of this size.
        let plain: AttributeContainer
        /// The same for a dash rule: its one clipped line
        /// (`MarkdownRenderer.ruleParagraphStyle`) at this height.
        let rule: AttributeContainer
    }

    /// The offset of the line whose height a paragraph style's
    /// `minimumLineHeight` is (`BlockTextConverter.raiseLines`); nil for any
    /// other height (none: 0).
    func baselineOffset(forLineHeight height: CGFloat) -> Double? {
        guard height > 0 else { return nil }
        if let body, body.height == height { return body.baselineOffset }
        if let footnote, footnote.height == height { return footnote.baselineOffset }
        return nil
    }

    /// Body text: 14 pt × zoom. Nil when the body font's own line is as tall.
    let body: Line?
    /// The footnote list's notes: 12 pt × zoom.
    let footnote: Line?
    /// Above every list item line (0: none); whole points.
    let itemGap: CGFloat

    /// The item gap above a line of `style`: its `paragraphSpacingBefore`
    /// when it is a line the spacing leads (a minimum line height — nothing
    /// else sets one; a display formula's or a quote code box's own space
    /// above is theirs, and Compact's), else 0. THE one test of "this line
    /// carries an item gap": selection leaves it out
    /// (`DocumentSelectionLayoutManager`), a row cut before it puts it back
    /// (`BlockHeightMeasurer`'s rhythm row).
    static func itemGap(above style: NSParagraphStyle?) -> CGFloat {
        guard let style, style.minimumLineHeight > 0 else { return 0 }
        return style.paragraphSpacingBefore
    }

    private init(body: Line?, footnote: Line?, itemGap: CGFloat) {
        self.body = body
        self.footnote = footnote
        self.itemGap = itemGap
    }

    /// The leading of `spacing` at `fontScale` in `fonts`' body face; nil for
    /// compact. Made once per (spacing, zoom, body family): every renderer of
    /// a parse, a view and the measurer shares one, so the lines of a
    /// document share one style object.
    static func make(spacing: BodySpacing, fontScale: CGFloat, fonts: DocumentFonts) -> BodyLeading? {
        guard spacing != .compact else { return nil }
        let key = Key(spacing: spacing, fontScale: fontScale, body: fonts.body)
        cacheLock.lock()
        if let known = cache[key] {
            cacheLock.unlock()
            return known
        }
        cacheLock.unlock()
        let made = BodyLeading(body: line(fontSize: 14 * fontScale, spacing: spacing, fonts: fonts),
                               footnote: line(fontSize: 12 * fontScale, spacing: spacing, fonts: fonts),
                               itemGap: (spacing.itemGapMultiple * 14 * fontScale).rounded())
        cacheLock.lock()
        if cache.count >= 64 { cache.removeAll() }
        cache[key] = made
        cacheLock.unlock()
        return made
    }

    private struct Key: Hashable {
        let spacing: BodySpacing
        let fontScale: CGFloat
        let body: String?
    }
    private static let cacheLock = NSLock()
    private static var cache: [Key: BodyLeading] = [:]

    /// A line of `spacing` for text at `fontSize`: nil when the spacing sets
    /// no line height, or the font's own line (TextKit 1's, as a line of that
    /// font alone lays out) is already as tall.
    static func line(fontSize: CGFloat, spacing: BodySpacing, fonts: DocumentFonts) -> Line? {
        guard let multiple = spacing.lineHeightMultiple else { return nil }
        let natural = BlockLayout.ContainerSummary.plainLine(fonts.appKit(size: fontSize)).height
        let height = (multiple * fontSize).rounded()
        guard height > natural else { return nil }
        let offset = Double(((height - natural) / 2).rounded())
        let plain = NSMutableParagraphStyle()
        plain.minimumLineHeight = height
        let rule = NSMutableParagraphStyle()
        rule.lineBreakMode = MarkdownRenderer.ruleParagraphStyle.lineBreakMode
        rule.minimumLineHeight = height
        // Through AppKit's dictionary, never the typed key: NSParagraphStyle
        // is not Sendable (a warning per use). An IMMUTABLE style: every
        // conversion copies a mutable one, run by run (measured: about half
        // the cost of converting a styled line).
        func container(_ style: NSMutableParagraphStyle) -> AttributeContainer {
            let shared = (style.copy() as? NSParagraphStyle) ?? style
            return (try? AttributeContainer([.paragraphStyle: shared], including: \.appKit)) ?? AttributeContainer()
        }
        return Line(height: height, baselineOffset: offset, plain: container(plain), rule: container(rule))
    }

    /// What a drawn line is, as far as the spacing goes.
    enum Kind {
        /// A paragraph's line in a text row (a hard break's line included).
        case paragraph
        /// A list item's line: its markers, box and text (and the item gap
        /// above it) — at the top level and in a quote or an alert.
        case listItem
        /// An item's later paragraph, or a line after a hard break in it.
        case itemParagraph
        /// A dash rule (`---`), at the margin or under an item; a rule in a
        /// quote is one too.
        case rule
        /// A line of a quote's or an alert's own text.
        case quoteText
        /// A paragraph of `<br>` lines of space (`emptyLines`).
        case linesOfSpace
        /// A definition list's term and definition.
        case definitionTerm, definitionBody
        /// A `<details>` summary's caption.
        case summary
        /// A line of the footnote list: a note's text, number and back
        /// link, a line of space in it, the list's rule (12 pt's line).
        case footnote
        /// A blank line between paragraphs (a quote's, between definition
        /// groups): the paragraph break, not a line of text.
        case paragraphBreak
        /// A heading: its own size and air (the rhythm's optical gaps); an
        /// item's heading row and a heading in a quote too.
        case heading
        /// Code: blocks, and code inside a quote.
        case code
        /// A display formula's line (a quote's, an alert's, a note's).
        case displayFormula
        /// A table cell: its own padding (6 / 8 pt) keeps the rows apart.
        case tableCell
    }

    /// THE one decision which lines take the spacing: BODY text does;
    /// headings, code, display formulas, table cells and paragraph breaks
    /// do not. A new kind of line (a quote's code, rule or heading) takes
    /// the kind it is (`code`, `rule`, `heading`) — one line here decides.
    static func follows(_ kind: Kind) -> Bool {
        switch kind {
        case .paragraph, .listItem, .itemParagraph, .rule, .quoteText, .linesOfSpace,
             .definitionTerm, .definitionBody, .summary, .footnote:
            return true
        case .paragraphBreak, .heading, .code, .displayFormula, .tableCell:
            return false
        }
    }
}
