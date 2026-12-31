import SwiftUI
import AppKit
#if DEBUG
import os
#endif

// MARK: - Block Height Measurement
//
// One place that answers "how tall will this block be?" WITHOUT building a
// single SwiftUI view, so a document's whole height table can be produced in the
// same background task that parses it (v1.9 "own virtualized block list", D3).
//
// Why this file owns the layout constants AND the attributed-string conversion
// instead of each view owning its own:
//
//  1. Parity is the acceptance criterion. The measured height has to equal the
//     height the placed view reports, to the point. That only holds if the
//     measurer lays out the IDENTICAL NSAttributedString at the IDENTICAL width
//     and adds the IDENTICAL chrome — i.e. if there is exactly one definition of
//     each. The views therefore consume `BlockLayout` (via a `Metrics`
//     typealias) rather than repeating literals.
//  2. `QuickMDTests` has no TEST_HOST; it compiles a hand-picked subset of app
//     sources directly (see project.pbxproj). The view files are not in that
//     subset — `TextBlockView.swift` transitively needs the vendored SwiftMath
//     sources and its font bundle. So anything the parity tests must share with
//     production has to live in a file that is cheap to compile into the test
//     target: this one. The only thing that stays behind a seam is the math
//     engine itself, injected as `MathRendering`.
//
// Nothing here is actor-isolated, and it only touches value types plus TextKit 1
// objects it creates itself, so it is safe to call from a detached task.
//
// THREAD RULE — THE MATH ENGINE IS MAIN-THREAD ONLY.
//
// SwiftMath is not thread-safe: `MTMathAtomFactory` reads and lazily populates
// unsynchronized statics (`supportedLatexSymbols` and friends, some of them
// dictionaries of reference-type `MTMathAtom`s handed out by reference),
// `MTFontManager` caches fonts check-then-act, and the main thread is already
// inside that code displaying math while a background measure would enter it
// again. So the off-main call passes `math: nil`: every row that needs the
// engine — a paragraph whose plain text contains inline `$…$`, every
// `.mathBlock`, and (v1.15) a quote or alert body, heading or table with a
// formula — is left at a placeholder height and its index is listed in
// `MeasuredBlocks.mathPendingRows`, with no `converted` entry. The caller then
// finishes exactly those rows on the main actor with `measureMathRows` before
// the table is used for layout. Passing a non-nil engine off the main thread is
// a data race; only main-actor callers (and the tests, which inject a pure
// stub) may do it.

#if DEBUG
// Console.app filter: subsystem == "pl.falami.studio.QuickMD" AND category == "BlockHeights"
private let heightLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "BlockHeights")
private let heightSignpost = OSSignposter(subsystem: "pl.falami.studio.QuickMD", category: "BlockHeights")
#endif

// MARK: - Layout Metrics (single source of truth)

/// Every fixed geometry value the block views apply, in one place.
///
/// Each view exposes the namespace it uses as `Metrics` (e.g.
/// `CodeBlockView.Metrics.horizontalPadding`) and reads its paddings from here,
/// so the measurer, the views and the parity tests can never drift apart.
/// Values are the ones that shipped in 1.8.0 — this is a re-homing, not a
/// redesign. Points are at 1.0 zoom unless the member takes a `fontScale`.
enum BlockLayout {

    // MARK: Document chrome (MarkdownView)

    /// Padding `MarkdownView` puts around the document and around blocks.
    /// The per-kind `…OuterVerticalPadding` values are the `.padding(.vertical:)`
    /// modifiers applied in `MarkdownView.blockView(for:)`; they are part of a
    /// row's height because the virtualized list hosts that whole view. The
    /// space BETWEEN blocks is `BlockLayout.Spacing` (VerticalRhythm.swift).
    enum Document {
        static let contentHorizontalPadding: CGFloat = 32
        static let contentVerticalPadding: CGFloat = 24

        // MARK: Reading mode (v1.9)
        //
        // Distraction-free reading changes exactly two numbers of the document
        // column: it stops growing past a comfortable measure and gets more air
        // above and below. Everything else about a block's geometry is the same,
        // so `BlockHeightMeasurer` needs no reading-mode branch at all — it is
        // handed the clamped `contentWidth` like any other width.

        /// Upper bound on the text column in reading mode at 100 %; wider
        /// windows centre the column instead of stretching the lines. 720 pt is
        /// ~90 characters at the 16 pt default body size — past that the eye
        /// loses the line it came from on the way back to the left margin.
        /// The cap at other zooms is `readingColumnCap(fontScale:)`.
        static let readingMaxContentWidth: CGFloat = 720

        /// Reading mode's column cap at `fontScale`: `readingMaxContentWidth`
        /// scaled with the body text (16 pt × the zoom; there is no other body
        /// size setting — Settings' default zoom IS the starting zoom), in
        /// whole points. The line keeps its ~90 characters at every zoom:
        /// until 1.14.4 the cap stayed 720 pt, so 200 % left ~45 characters a
        /// line and 50 % ~180. Still capped by the window (`columnWidth`).
        static func readingColumnCap(fontScale: CGFloat) -> CGFloat {
            (readingMaxContentWidth * max(fontScale, 0)).rounded()
        }

        /// The width a block view gets — the width the heights are measured
        /// at: `inner` (the clip's whole points − 2 × `contentHorizontalPadding`),
        /// no wider than `cap` in reading mode. THE one definition, used by
        /// `VirtualBlockList` (cells and published width), by `MarkdownView`
        /// (the width a zoom in reading mode measures its parse at) and by
        /// `SourceEditorController.columnGeometry`.
        static func columnWidth(inner: CGFloat, cap: CGFloat?) -> CGFloat {
            guard let cap else { return max(0, inner) }
            return max(0, floor(min(inner, cap)))
        }

        /// The width a new parse is measured at: the list's `contentWidth` —
        /// except at a new zoom in reading mode (`readingFontScale` = the
        /// parse's zoom), whose cap follows the zoom: the column the list will have once the
        /// parse is installed (`inner` capped at that zoom), so a zoom in
        /// reading mode measures the document once, not at the old column
        /// and then again. 0 (no layout yet) stays 0.
        static func parseWidth(contentWidth: CGFloat, inner: CGFloat, readingFontScale: CGFloat?) -> CGFloat {
            guard contentWidth > 0, inner > 0, let readingFontScale else { return contentWidth }
            return columnWidth(inner: inner, cap: readingColumnCap(fontScale: readingFontScale))
        }
        /// `contentVerticalPadding`'s reading-mode counterpart: the top and
        /// bottom breathing room, doubled, because in reading mode nothing else
        /// occupies the top of the window.
        static let readingContentVerticalPadding: CGFloat = 48

        static let tableOuterVerticalPadding: CGFloat = 8
        static let codeOuterVerticalPadding: CGFloat = 4
        static let imageOuterVerticalPadding: CGFloat = 8
        /// 1.8.0 applied `.padding(.vertical, 4)` twice to alerts; 8 pt is the
        /// same geometry expressed once.
        static let alertOuterVerticalPadding: CGFloat = 8
        static let mathOuterVerticalPadding: CGFloat = 4
        static let mermaidOuterVerticalPadding: CGFloat = 4
    }

    // MARK: Blocks under a list item (v1.17)

    /// A block a list item OWNS (`MarkdownBlock.listIndent`: a code block, a
    /// quote, an alert, a table, a picture or row of pictures, a display
    /// formula, an svg, a diagram, a `<details>` summary row) starts where
    /// the item's text starts, as GitHub draws it inside the `<li>`: it is
    /// the same block in a column narrower by `leading`, moved right by it.
    /// ONE rule, for every kind, in the measurer (which measures the block at
    /// `columnWidth`) and in the views (which pad by `leading` and are given
    /// `columnWidth`, both from the width the table was measured at): an
    /// `.exact` row laid out at another width than measured wraps
    /// differently and clips, a `.reported` one reports on every frame.
    enum ListInset {
        /// How far the block is moved in: the item's text x, but never more
        /// than half the column — a deep item at high zoom in a narrow window
        /// would otherwise leave the block no width (or a negative one).
        static func leading(listIndent: CGFloat, contentWidth: CGFloat) -> CGFloat {
            max(0, min(listIndent, contentWidth / 2))
        }

        /// The column the block is laid out in: `contentWidth` less `leading`.
        static func columnWidth(contentWidth: CGFloat, listIndent: CGFloat) -> CGFloat {
            contentWidth - leading(listIndent: listIndent, contentWidth: contentWidth)
        }
    }

    // MARK: Code blocks

    enum Code {
        static let horizontalPadding: CGFloat = 12
        /// `.padding(.vertical:)` around the code text — smaller when a language
        /// label already separates the code from the top edge.
        static let verticalPaddingWithoutLanguage: CGFloat = 12
        static let verticalPaddingWithLanguage: CGFloat = 8
        static let languageLabelTopPadding: CGFloat = 8
        static let languageLabelBottomPadding: CGFloat = 4
        static let languageLabelFontSize: CGFloat = 11
        static let codeFontSize: CGFloat = 13
        static let cornerRadius: CGFloat = 6

        // MARK: Hover-to-copy button
        //
        // `CodeBlockView.body` is a `ZStack(alignment: .topTrailing)` whose second
        // child is the copy button, hidden with `.opacity(0)` — it is ALWAYS in
        // the hierarchy, so the ZStack is as tall as the taller of the two
        // children. For a short fence (one line, or an empty one, especially at
        // small zoom) that is the button, not the code. Its icon font is a fixed
        // `.system(size:)` — deliberately not multiplied by `fontScale`, like the
        // heading's copy button — so the floor is one constant for every zoom
        // level.

        static let copyButtonIconFontSize: CGFloat = 11
        static let copyButtonIconPadding: CGFloat = 5
        static let copyButtonOuterPadding: CGFloat = 6
        /// Fitting height of the copy button as `CodeBlockView` places it:
        /// an 11 pt `doc.on.doc` (16 pt tall) + 2 × 5 pt icon padding
        /// + 2 × 6 pt outer padding. Measured with `NSHostingView` and pinned by
        /// `BlockHeightMeasurerTests.testCodeCopyButtonConstantsMatchTheRealButton`.
        static let copyButtonFloorHeight: CGFloat = 38

        /// The language label is a SwiftUI `Text` in the *system monospaced*
        /// face (not the theme's code family — `CodeBlockView` asks for
        /// `.system(design: .monospaced)`). Kept by `SystemMonospacedFonts`:
        /// the bare factory can hand back nil, and a nil font measures 0 pt.
        static func languageLabelFont(fontScale: CGFloat) -> NSFont {
            SystemMonospacedFonts.shared.font(size: languageLabelFontSize * fontScale, weight: .medium)
        }

        /// Height of the language-label row.
        ///
        /// EXACT, not an estimate: `CodeBlockView` pins its label to this value
        /// (`.lineLimit(1)` + `.frame(height:)`) instead of letting SwiftUI pick
        /// a single-line height of its own — see `BlockLayout.singleLineHeight`.
        static func languageLabelHeight(fontScale: CGFloat) -> CGFloat {
            BlockLayout.singleLineHeight(for: languageLabelFont(fontScale: fontScale))
        }

        /// The width the code text wraps at: the block's column under its list
        /// item (`ListInset.columnWidth`), less the horizontal padding on both
        /// sides.
        static func textWidth(contentWidth: CGFloat, listIndent: CGFloat) -> CGFloat {
            BlockLayout.clampedWidth(ListInset.columnWidth(contentWidth: contentWidth, listIndent: listIndent)
                                     - 2 * horizontalPadding)
        }

        /// Fixed vertical chrome around the code text, language label included.
        static func verticalChrome(hasLanguage: Bool, fontScale: CGFloat) -> CGFloat {
            guard hasLanguage else { return 2 * verticalPaddingWithoutLanguage }
            return languageLabelHeight(fontScale: fontScale)
                + languageLabelTopPadding
                + languageLabelBottomPadding
                + 2 * verticalPaddingWithLanguage
        }
    }

    // MARK: Container summaries (`<details>`)

    /// A `<details>` summary row (`MarkdownBlock.opensContainer`): the
    /// disclosure control, then the caption's text view beside it — never
    /// under it, so the control is no part of the text (its cursor, clicks
    /// and tooltip are its own). The view pads the caption by
    /// `controlColumnWidth` and lays the control over that padding; the
    /// measurer wraps the caption at `textWidth` — both from the ONE
    /// function, so the drawn wrap is the measured one.
    enum ContainerSummary {
        /// The control's column at 100 % zoom.
        static let controlWidth: CGFloat = 18
        /// The triangle's point size at 100 % zoom (print: always this).
        static let glyphSize: CGFloat = 9

        /// The control's column at `fontScale`, in WHOLE points: the caption
        /// starts at this x, and SwiftUI would round a fractional one
        /// (110 % made 19.8), so the drawn wrap width could differ from the
        /// measured one. Print uses it at 100 %.
        static func controlWidth(fontScale: CGFloat) -> CGFloat { (controlWidth * fontScale).rounded() }

        /// The control's column in a `contentWidth` column: `controlWidth`,
        /// never more than half the column (a narrow window keeps half for
        /// the caption). A column not laid out yet (0) is not capped.
        static func controlColumnWidth(contentWidth: CGFloat, fontScale: CGFloat) -> CGFloat {
            let width = controlWidth(fontScale: fontScale)
            return contentWidth > 0 ? min(width, floor(contentWidth / 2)) : width
        }

        static func glyphSize(fontScale: CGFloat) -> CGFloat { glyphSize * fontScale }

        /// The width the caption wraps at: the column less the control's.
        static func textWidth(contentWidth: CGFloat, fontScale: CGFloat) -> CGFloat {
            BlockLayout.clampedWidth(contentWidth - controlColumnWidth(contentWidth: contentWidth,
                                                                       fontScale: fontScale))
        }

        /// Where the triangle's centre sits below the row's top: the middle
        /// of the first line's CAPITALS, as a browser's disclosure marker
        /// sits beside the first line's text.
        ///
        /// On a plain first line (the caption's text in `font`) that is
        /// `capitalsMiddle`, where TextKit puts the capitals of a line set
        /// in `font` alone — NOT the middle of its line box: a font with a
        /// large line gap (leading, which TextKit 1 adds below the text) has
        /// its text in the upper part of the box, and the triangle sat
        /// visibly below the caption (a custom body font). At the
        /// system font the capitals sit about half a point below the box's
        /// middle (TextKit puts the baseline on the whole point below the
        /// ascender). A first
        /// line whose text sits lower — a caption that starts with a formula
        /// taller than the text — moves it down by as much (`drop`), so it
        /// stays beside the text. `firstLineInkTop` is where the measured
        /// caption's first-line capitals start (`Spacing.Edges.inkAbove` of
        /// its row, `MeasuredBlocks.rhythm` — the same layout the caption's
        /// text view runs); nil before the row is measured: the plain line.
        /// `font` is the body font at the row's zoom.
        /// The control (`ContainerDisclosureControl`) is placed by it: its
        /// frame — the hit area — is one plain line box tall and starts
        /// `drop` below the row's top, as it always did, and the triangle is
        /// drawn off the frame's middle to this value for the plain line
        /// (nil: no drop), so its centre is this value for the caption. The
        /// row's height and the hit area do not depend on where the capitals
        /// are.
        static func controlCentreY(firstLineInkTop: CGFloat?, font: NSFont) -> CGFloat {
            capitalsMiddle(font) + drop(firstLineInkTop: firstLineInkTop, font: font)
        }

        /// How much lower than a plain first line's the measured caption's
        /// first-line capitals start: never negative (a bold first word,
        /// whose capitals are a fraction taller, moves nothing).
        static func drop(firstLineInkTop: CGFloat?, font: NSFont) -> CGFloat {
            let plain = plainLine(font)
            return firstLineInkTop.map { max(0, $0 - (plain.baselineOffset - font.capHeight)) } ?? 0
        }

        /// The middle of the capitals of a line set in `font` alone, below
        /// the line's top: its baseline less half the cap height.
        static func capitalsMiddle(_ font: NSFont) -> CGFloat {
            plainLine(font).baselineOffset - font.capHeight / 2
        }

        /// Print (`MarkdownPrintableBlockView`): where, in the marker's own
        /// frame `markerHeight` tall, the caption's first baseline lies —
        /// the marker's first-text-baseline guide, so the marker's centre is
        /// half the cap height of `font` (the caption's first font) above
        /// the caption's first baseline: the middle of its capitals, the
        /// screen's rule.
        static func printedMarkerBaseline(markerHeight: CGFloat, font: NSFont) -> CGFloat {
            markerHeight / 2 + font.capHeight / 2
        }

        /// TextKit 1's line box of a line set in `font` alone: its height and
        /// where its baseline is. Computed once per font and size, not per
        /// body evaluation of the control (a layout manager per call).
        static func plainLine(_ font: NSFont) -> (height: CGFloat, baselineOffset: CGFloat) {
            let key = "\(font.fontName)|\(font.pointSize)" as NSString
            if let cached = plainLineCache.object(forKey: key) {
                return (cached.sizeValue.height, cached.sizeValue.width)
            }
            let layoutManager = NSLayoutManager()
            let line = (height: layoutManager.defaultLineHeight(for: font),
                        baselineOffset: layoutManager.defaultBaselineOffset(for: font))
            plainLineCache.setObject(NSValue(size: NSSize(width: line.baselineOffset, height: line.height)),
                                     forKey: key)
            return line
        }

        /// NSCache: thread-safe; a miss only recomputes two font metrics.
        private static let plainLineCache: NSCache<NSString, NSValue> = {
            let cache = NSCache<NSString, NSValue>()
            cache.countLimit = 64
            return cache
        }()

        /// The text width of `block`'s row: the summary's, or `textWidth`
        /// for any other text row.
        static func textWidth(of block: MarkdownBlock, textWidth: CGFloat, contentWidth: CGFloat,
                              fontScale: CGFloat) -> CGFloat {
            block.opensContainer == nil ? textWidth : self.textWidth(contentWidth: contentWidth, fontScale: fontScale)
        }
    }

    // MARK: Blockquotes

    enum Quote {
        static let barWidth: CGFloat = 3
        static let barGap: CGFloat = 8
        /// Indent of the whole quote (bars included) from the text margin.
        static let leadingInset: CGFloat = 16
        static let verticalPadding: CGFloat = 2

        /// The quote's own indent inside its column when the block is moved
        /// in by `listInset` (`ListInset.leading`) under a list item: what is
        /// left of `leadingInset`. Under an item the bar starts at the item's
        /// text x (GitHub draws the border at the `<li>`'s content edge), not
        /// 16 pt past it; at the margin (`listInset` 0) it is `leadingInset`.
        static func leadingInset(listInset: CGFloat) -> CGFloat {
            max(0, leadingInset - listInset)
        }

        /// Width the quote body's text view gets at nesting `level` in a
        /// column `contentWidth` wide — the block's column, `listInset` in
        /// from the margin (`ListInset`; 0 at the margin). Clamped — deep
        /// nesting in a narrow window takes the raw value negative (see
        /// `BlockLayout.clampedWidth`).
        static func bodyWidth(contentWidth: CGFloat, level: Int, listInset: CGFloat = 0) -> CGFloat {
            BlockLayout.clampedWidth(contentWidth - leadingInset(listInset: listInset)
                                     - CGFloat(level) * (barWidth + barGap))
        }
    }

    // MARK: Code inside a quote or an alert (1.17)

    /// A fenced block inside a quote's or an alert's body
    /// (`MarkdownRenderer.QuotedBodyLine.code`): its lines in the quote's
    /// one text view, on a box (`QuotedCodeBox`). Every number of its look
    /// in the WINDOW is here: the
    /// window and the measurer read them, at 1.0 zoom (scaled where used).
    /// On paper it is a printed code block (`PrintedCode`): code in a quote
    /// never prints larger than code outside one.
    enum QuotedCode {
        /// From the box's edges to its text, left and right (paragraph
        /// indents, so it is layout).
        static let horizontalPadding: CGFloat = 12
        /// From the box's top to its first line and from its last line to
        /// its bottom (`TaskBoxLine`'s line rule adds it to those two line
        /// fragments: layout, at the text's start and end too).
        static let verticalPadding: CGFloat = 8
        static let cornerRadius: CGFloat = Code.cornerRadius
        /// Between the box and a line of the body above or below it, in a
        /// quote and an alert alike (paragraph spacing; TextKit drops it at
        /// the text's start and end, where the quote's own padding is).
        static let air: CGFloat = 6
    }

    /// A heading of a quote's or an alert's body on paper (1.17,
    /// `PrintableBlockquoteView`, `PrintableAlertView`): the window's air
    /// around it (its line's paragraph spacing, the pair's,
    /// `MarkdownRenderer.spacingQuotedHeadings`, at print's 1.0 zoom) at
    /// print's text size — 12 pt for the window's 14 — less the gap
    /// print's stack keeps between the body's runs.
    enum QuotedHeading {
        /// Print's body text size over the window's.
        static let printedScale: CGFloat = 12.0 / 14.0
        /// The stack spacing between a printed body's runs: the ONE value
        /// `PrintableBlockquoteView.quoteBody`'s and `PrintableAlertView`'s
        /// stacks use and every printed air here takes off — never a literal
        /// 4 of a stack's own.
        static let printedRunGap: CGFloat = 4

        /// A quote's or an alert's paragraph break on paper (a blank `>`
        /// line, `PrintedQuoteLine.blank`): the window's at print's 1.0 zoom
        /// (`Spacing.quoteParagraphBreak`, one unit) at print's text size,
        /// 12 pt between the two paragraphs' lines — less the stack's gap on
        /// either side of it: 4 pt of its own. Not a line of
        /// print's 12 pt text in the theme's font (15 pt) and the gaps: 23 pt
        /// between the lines, near two of print's units where the window
        /// keeps one.
        static var printedParagraphBreak: CGFloat {
            max(0, Spacing.quoteParagraphBreak(fontScale: 1) * printedScale - 2 * printedRunGap)
        }

        /// A blank line next to a quoted heading takes this height (and
        /// none on paper): the heading's air is the pair's, whatever blank
        /// `>` lines the source has around it
        /// (`MarkdownRenderer.spacingQuotedHeadings` counts it in the air,
        /// so the heading's spacing is that much less). A whole point, so
        /// every line after it still starts on one (0.01 pt per collapsed
        /// line put a long quote's later
        /// lines off by their sum, and a row a point taller). Not 0, which
        /// TextKit reads as "no limit".
        static let collapsedLine: CGFloat = 1

        /// `blank` (a blank line's text) at `collapsedLine`: its line box
        /// that high, its space still in the text.
        static func collapse(_ blank: AttributedString) -> AttributedString {
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = collapsedLine
            style.maximumLineHeight = collapsedLine
            var result = blank
            if let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) {
                result.mergeAttributes(container, mergePolicy: .keepNew)
            }
            return result
        }

        /// Whether a blank line's text was collapsed (`collapse`).
        static func isCollapsed(_ blank: AttributedString) -> Bool {
            paragraphStyle(of: blank)?.maximumLineHeight == collapsedLine
        }

        /// The paragraph style `text` starts with, read through
        /// `NSAttributedString` (its first character only): reading the
        /// AppKit key off an `AttributedString` run warns that
        /// `NSParagraphStyle` is not `Sendable`. A line of a quote's body
        /// with a heading in it (rare; never on the plain path).
        static func paragraphStyle(of text: AttributedString) -> NSParagraphStyle? {
            guard let first = text.characters.indices.first else { return nil }
            let head = AttributedString(text[first..<text.characters.index(after: first)])
            return (try? NSAttributedString(head, including: \.appKit))?
                .attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
        }

        /// `heading` with the lines beside it that print leaves out given
        /// back to its spacing (`above`: the window height they took over
        /// it, `below`: under it): on paper a collapsed blank line is no
        /// line, nor is a line of `<br>`s the heading's air counted, so the
        /// height the window's air counted for them (`collapsedLine` each,
        /// the `<br>` line's own; `spacingQuotedHeadings`) is the heading's
        /// again — print's air is the pair's, as before.
        static func restoringCollapsedLines(_ heading: AttributedString, above: CGFloat, below: CGFloat)
            -> AttributedString {
            guard above > 0 || below > 0 else { return heading }
            let style = (paragraphStyle(of: heading)?.mutableCopy() as? NSMutableParagraphStyle)
                ?? NSMutableParagraphStyle()
            style.paragraphSpacingBefore += above
            style.paragraphSpacing += below
            var result = heading
            if let container = try? AttributeContainer([.paragraphStyle: style], including: \.appKit) {
                result.mergeAttributes(container, mergePolicy: .keepNew)
            }
            return result
        }

        /// The sides of a quoted heading's printed line where the window
        /// keeps it beside lines of `<br>`s drawn as space of their own —
        /// the run of blank and `<br>` lines between the heading and the
        /// body's first or last line (`> <br>⏎>⏎> # B`, `> # A⏎>⏎> <br>`):
        /// the heading has no air on that side there, the collapsed blank
        /// lines between are all the window keeps (1 pt each), less than the
        /// gap print's stack keeps between two runs
        /// (`MarkdownRenderer.printedQuotedBody` tags it; `printedPadding`).
        /// Not part of the AppKit scope.
        enum BesideDrawnBreaks: AttributedStringKey {
            struct Value: Hashable {
                let above: Bool
                let below: Bool
            }
            static let name = "qmdQuotedHeadingBesideDrawnBreaks"
        }

        /// The padding above and below a printed heading whose window line
        /// is `heading` (its paragraph style's spacing). On a side beside
        /// `<br>` lines drawn as space (`BesideDrawnBreaks`) the window's
        /// air there at print's size less the stack's gap, BELOW zero: the
        /// heading stands as close to the printed `<br>` line as in the
        /// window (1 pt per collapsed blank line between); clamped at 0 it
        /// stood the whole gap off — 3 pt more on paper than in the window
        /// for `> <br>⏎>⏎> # B` (+21 for the window's +18).
        static func printedPadding(of heading: AttributedString) -> (top: CGFloat, bottom: CGFloat) {
            let style = paragraphStyle(of: heading)
            let beside = heading.runs.first?[BesideDrawnBreaks.self]
            let top = style?.paragraphSpacingBefore ?? 0, bottom = style?.paragraphSpacing ?? 0
            return (beside?.above == true ? printedAirBesideDrawnBreaks(top) : printedAir(top),
                    beside?.below == true ? printedAirBesideDrawnBreaks(bottom) : printedAir(bottom))
        }

        /// `air` (the collapsed blank lines between a heading and a drawn
        /// `<br>` line, `BesideDrawnBreaks`) on paper: at print's size, less
        /// the stack's gap — negative, so the gap plus it is the window's.
        static func printedAirBesideDrawnBreaks(_ air: CGFloat) -> CGFloat {
            (air * printedScale).rounded() - printedRunGap
        }

        /// The window's `air` around a line of a quote's body (a heading's,
        /// a display formula's: `QuotedFormulaAirAttribute`) as padding on
        /// paper: at print's text size, less the gap print's stack already
        /// keeps between the body's runs; none stays none. A display
        /// formula's paragraph break (14 pt) prints 12 pt from its text, as
        /// a blank line's does (`printedParagraphBreak` and two run gaps).
        static func printedAir(_ air: CGFloat) -> CGFloat {
            air > 0 ? max(0, (air * printedScale - printedRunGap).rounded()) : 0
        }

        /// A display formula's `air` towards a heading on paper, whose own
        /// air on that side is `headingAir` (its line's paragraph spacing,
        /// with the collapsed blank lines between the two that print gives
        /// back to it): the PAIR's window distance at print's size, less the
        /// stack's gap and the heading's printed air (`printedAir`) — so the
        /// pair prints at the window's distance, as every other pair does,
        /// also where the heading's air is less than the gap and its printed
        /// padding stops at 0. Not the formula's
        /// own air at print's size beside it: `> # H⏎> $$x$$` 0 + 4 + 12 = 16
        /// pt for the window's 3 + 14 = 17 (14.6 at print's size), `> ## H⏎>⏎>
        /// $$x$$` 16 for 20 (17.1). None stays none.
        static func printedFormulaAir(_ air: CGFloat, besideHeadingAir headingAir: CGFloat) -> CGFloat {
            guard air > 0 else { return 0 }
            return max(0, ((air + headingAir) * printedScale).rounded() - printedRunGap - printedAir(headingAir))
        }
    }

    // MARK: Code on paper

    /// A code block on paper (`PrintableCodeBlockView`) — and a quote's or
    /// an alert's fenced block, printed as one without its label
    /// (`PrintedQuotedCodeBlock`): the ONE source of print's code numbers,
    /// at print's fixed scale. Print's code is smaller than the window's
    /// (`Code.codeFontSize`), as print's text is.
    enum PrintedCode {
        static let fontSize: CGFloat = 11
        static let horizontalPadding: CGFloat = 10
        /// Above and below the code; less under a language label, which
        /// already parts the code from the box's top.
        static let verticalPadding: CGFloat = 10
        static let verticalPaddingUnderLanguage: CGFloat = 6
        static let cornerRadius: CGFloat = 4
    }

    // MARK: GFM alerts

    enum Alert {
        /// The alert's tint: its accent colour at this opacity over the page
        /// (screen and print; what its formulas are drawn on, `MathGround`).
        static let tintOpacity: CGFloat = 0.06
        static let horizontalPadding: CGFloat = 12
        static let verticalPadding: CGFloat = 10
        /// VStack spacing between the icon/title row and the body.
        static let stackSpacing: CGFloat = 6
        /// HStack spacing between the icon and the title (horizontal — does not
        /// enter the height, but belongs with the rest of the alert geometry).
        static let titleRowSpacing: CGFloat = 6
        static let iconFontSize: CGFloat = 13
        static let titleFontSize: CGFloat = 14
        static let accentBarWidth: CGFloat = 3
        static let cornerRadius: CGFloat = 4

        /// Width the alert body's text view gets in a column `contentWidth`
        /// wide (the block's column, `ListInset.columnWidth`): the box's
        /// horizontal padding comes off both sides.
        static func bodyWidth(contentWidth: CGFloat) -> CGFloat {
            BlockLayout.clampedWidth(contentWidth - 2 * horizontalPadding)
        }

        /// Height of the icon + title row.
        ///
        /// EXACT, not an estimate: both children are SwiftUI leaves whose own
        /// single-line height is not a published function of `NSFont` metrics
        /// (measured deviations of 0…2 pt from `defaultLineHeight`, in both
        /// directions, depending on point size), so `AlertBlockView` pins the
        /// HStack to this value with `.frame(height:)` rather than letting
        /// SwiftUI choose. `singleLineHeight` is the safe upper bound of what
        /// SwiftUI would have chosen — see its documentation.
        static func titleRowHeight(theme: MarkdownTheme, fontScale: CGFloat) -> CGFloat {
            let title = theme.fonts.appKit(size: titleFontSize * fontScale, weight: .semibold)
            let icon = NSFont.systemFont(ofSize: iconFontSize * fontScale, weight: .semibold)
            return max(BlockLayout.singleLineHeight(for: title),
                       BlockLayout.singleLineHeight(for: icon))
        }
    }

    // MARK: Headings

    enum Heading {
        static let copyButtonSpacing: CGFloat = 6
        static let copyButtonIconFontSize: CGFloat = 11
        static let copyButtonIconPadding: CGFloat = 4
        /// Fitting size of the hover-to-copy button, measured with
        /// `NSHostingView` (constant across zoom — the icon font is not scaled).
        static let copyButtonWidth: CGFloat = 21
        static let copyButtonHeight: CGFloat = 24
        /// The button's first text baseline, from its top edge (4 pt padding +
        /// the SF Symbol's ascent at 11 pt), measured with `NSHostingView`.
        /// Constant across zoom for the same reason as the size.
        static let copyButtonBaselineOffset: CGFloat = 16

        /// Trailing room the title gives up for the button. The title's text
        /// view is padded by this much and the button lives in that strip
        /// (an overlay, never an HStack sibling of the NSViewRepresentable —
        /// constraints.md, scroll-freeze rule 4); `headingEstimate` wraps the
        /// title at the same reduced width.
        static let copyButtonReservedWidth: CGFloat = copyButtonSpacing + copyButtonWidth

        /// Reading Mode hides the copy button (no chrome while reading)…
        static func showsCopyButton(isReadingMode: Bool) -> Bool { !isReadingMode }

        /// …but NOT its strip: the title is padded by the same width in both
        /// modes, so its wrap width, this measurer's heights and the row
        /// heights do not change when the mode toggles.
        static func titleTrailingPadding(isReadingMode: Bool) -> CGFloat { copyButtonReservedWidth }

        // MARK: Horizontal placement of the copy button

        /// The width the title wraps at inside a heading row `rowWidth` wide —
        /// the row minus the reserved strip, as the title's padding gives it.
        static func titleWrapWidth(rowWidth: CGFloat) -> CGFloat {
            BlockLayout.clampedWidth(rowWidth - copyButtonReservedWidth)
        }

        /// Leading edge of the copy button, from the row's leading edge.
        ///
        /// v1.10's `HStack { Text(title); button; Spacer }` put the button
        /// `copyButtonSpacing` after the title's widest laid-out line; the
        /// overlay reproduces that. Clamped to the row's trailing edge (and to
        /// zero for a row narrower than the button), so a title that fills its
        /// line lands the button where it sat in v1.11–1.13. The reserved strip
        /// keeps the title off the button in every case.
        static func copyButtonLeading(titleUsedWidth: CGFloat, rowWidth: CGFloat) -> CGFloat {
            max(0, min(titleUsedWidth + copyButtonSpacing, rowWidth - copyButtonWidth))
        }

        // MARK: An aligned heading (v1.18, #68 T5)

        /// The title's insets in its row for a heading lined up as
        /// `alignment` (`MarkdownBlock.drawnAlignment`): natural = the
        /// reserved strip after the title, as always; centred = half of it on
        /// each side, so the title's lines centre on the COLUMN's middle (as
        /// a centred paragraph's do, and GitHub's centred heading) — the
        /// button after its last line takes its room from both halves
        /// (`copyButtonLeading(title:rowWidth:alignment:)`); right = the
        /// whole strip before it, so its lines end at the column's edge.
        /// The title's width — what it wraps at — is the same in all three,
        /// so the measurer's height (`headingRow`, at `titleWrapWidth`) is
        /// the drawn height at every alignment.
        static func titleInsets(alignment: MarkdownBlock.Alignment) -> (leading: CGFloat, trailing: CGFloat) {
            switch alignment {
            case .natural: return (0, copyButtonReservedWidth)
            case .center: return (copyButtonReservedWidth / 2, copyButtonReservedWidth / 2)
            case .right: return (copyButtonReservedWidth, 0)
            }
        }

        /// Leading edge of the copy button (and of a folded section's hint)
        /// in a heading row `rowWidth` wide lined up as `alignment`, `title`
        /// its lines laid out at `titleWrapWidth` (`titleLines`).
        /// Natural: right after the title's widest line (`copyButtonLeading`).
        /// Centred (O17, the owner's call on board B2): right after the
        /// title's LAST drawn character, as on every other heading — its last
        /// line is centred in the title's width, so it ends half the room it
        /// leaves past the middle; never after the widest line, where the
        /// button would cover the next line's words. A last line that fills
        /// the title's width puts the button at most half the reserved strip
        /// past the column, into the gutter (`trailingControlReach`). Right:
        /// in the gutter right after the COLUMN, `copyButtonSpacing` past its
        /// edge — the title ends at that edge and fills the strip the button
        /// lives in. The fold chevron stays in the gutter before the column.
        static func copyButtonLeading(title: TitleLines, rowWidth: CGFloat,
                                      alignment: MarkdownBlock.Alignment) -> CGFloat {
            switch alignment {
            case .natural:
                return copyButtonLeading(titleUsedWidth: title.widest, rowWidth: rowWidth)
            case .center:
                let wrap = titleWrapWidth(rowWidth: rowWidth)
                return titleInsets(alignment: .center).leading + (wrap + min(title.last, wrap)) / 2
                    + copyButtonSpacing
            case .right:
                return rowWidth + copyButtonSpacing
            }
        }

        /// How far a heading's controls can reach past the column's trailing
        /// edge (`copyButtonLeading(title:rowWidth:alignment:)`), inside the
        /// row's horizontal padding (`Document.contentHorizontalPadding`):
        /// nothing for a natural heading; half the reserved strip for a
        /// centred one (after a last line as wide as the title); the button's
        /// slot in the gutter for a right-aligned one. The hover covers it.
        static func trailingControlReach(alignment: MarkdownBlock.Alignment) -> CGFloat {
            switch alignment {
            case .natural: return 0
            case .center: return copyButtonReservedWidth / 2
            case .right: return copyButtonReservedWidth
            }
        }

        /// A title's laid-out lines, as the copy button's place reads them:
        /// the widest line's width (rounded up, `titleUsedWidth`), the last
        /// line's, and how far the last line's baseline lies below the first
        /// one's (0 on one line).
        struct TitleLines: Equatable {
            let widest: CGFloat
            let last: CGFloat
            let lastBaselineDrop: CGFloat
        }

        /// How far below its usual place (on the title's first baseline,
        /// `TitleGeometry.buttonTopInset`; a folded hint on the first line's
        /// capitals) the copy button and the hint sit: on a centred title's
        /// LAST line, which they follow (`copyButtonLeading(title:rowWidth:alignment:)`);
        /// on the first line otherwise.
        static func copyButtonDrop(title: TitleLines, alignment: MarkdownBlock.Alignment) -> CGFloat {
            alignment == .center ? title.lastBaselineDrop : 0
        }

        /// Width of the widest line TextKit 1 lays `title` out in at
        /// `wrapWidth` — the same settings the title's `SelfSizingTextView`
        /// uses (`lineFragmentPadding = 0`, unbounded height).
        static func titleUsedWidth(_ title: NSAttributedString, wrapWidth: CGFloat) -> CGFloat {
            titleLines(title, wrapWidth: wrapWidth).widest
        }

        /// The widest and the last line TextKit 1 lays `title` out in at
        /// `wrapWidth` (`titleUsedWidth`'s settings) and the last baseline's
        /// drop, in one layout. Alignment moves no break and no baseline, so
        /// the natural string answers for every alignment.
        static func titleLines(_ title: NSAttributedString, wrapWidth: CGFloat) -> TitleLines {
            let storage = NSTextStorage(attributedString: title)
            let layoutManager = NSLayoutManager()
            // The title's line rule, as its text view has it: a line holding
            // a sub- or superscript stays the face's (#68 T2), so a centred
            // title's last baseline is where it is drawn.
            layoutManager.delegate = TaskBoxLine.rule(for: title)
            let container = NSTextContainer(size: NSSize(width: max(0, wrapWidth),
                                                        height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            container.widthTracksTextView = false
            container.heightTracksTextView = false
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            var widest: CGFloat = 0
            var last: CGFloat = 0
            var firstBaseline: CGFloat?
            var lastBaseline: CGFloat = 0
            layoutManager.enumerateLineFragments(
                forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
            ) { rect, usedRect, _, glyphs, _ in
                widest = max(widest, usedRect.maxX)
                last = usedRect.maxX
                // A glyph's location is on its line's baseline, from the
                // fragment's top.
                lastBaseline = rect.minY + layoutManager.lineBaseline(atGlyph: glyphs.location)
                if firstBaseline == nil { firstBaseline = lastBaseline }
            }
            return TitleLines(widest: ceil(widest), last: last,
                              lastBaselineDrop: lastBaseline - (firstBaseline ?? lastBaseline))
        }

        /// The cache key for a heading title's layout: exactly the inputs that
        /// decide its laid-out width — the title, the level, the zoom and the
        /// document fonts. Colours (theme, light/dark) and the parse version do
        /// not change a glyph's advance, so they stay out: a reload, a Source
        /// Edit save or a theme switch keeps hitting the same entry.
        static func titleLayoutKey(title: String, level: Int, fontScale: CGFloat,
                                   fonts: DocumentFonts) -> String {
            "\(level)|\(fontScale)|\(fonts.body ?? "")|\(fonts.code ?? "")|\(title)"
        }

        /// `titleUsedWidth` behind two caches, for `HeadingBlockView.body`: a
        /// hover toggle re-evaluates the body and must cost a lookup, and a
        /// live-resize step must cost one TextKit layout — the converted title
        /// is width-independent, so it is cached once per `key`
        /// (`titleLayoutKey`) and only the line widths are cached per wrap
        /// width (`titleLines(cachedAs:…)`).
        /// `makeTitle` runs when the string is not cached. The cached string
        /// may carry another theme's colours; it is only ever measured. NSCache
        /// is thread-safe and evicts under memory pressure.
        static func titleUsedWidth(cachedAs key: String, wrapWidth: CGFloat,
                                   makeTitle: () -> NSAttributedString) -> CGFloat {
            titleLines(cachedAs: key, wrapWidth: wrapWidth, makeTitle: makeTitle).widest
        }

        /// `titleLines` behind `titleUsedWidth(cachedAs:…)`'s two caches:
        /// one layout per wrap width answers the widths and the drop.
        static func titleLines(cachedAs key: String, wrapWidth: CGFloat,
                                    makeTitle: () -> NSAttributedString) -> TitleLines {
            let widthKey = "\(wrapWidth)|\(key)" as NSString
            if let hit = titleLinesCache.object(forKey: widthKey) { return hit.lines }
            let lines = titleLines(cachedTitle(key, makeTitle: makeTitle), wrapWidth: wrapWidth)
            titleLinesCache.setObject(CachedTitleLines(lines), forKey: widthKey)
            return lines
        }

        /// The converted title cached under `key` (`titleLayoutKey`), made by
        /// `makeTitle` on a miss — for `HeadingBlockView.body`, whose hover
        /// toggles must not typeset a title's formulas again.
        static func cachedTitle(_ key: String, makeTitle: () -> NSAttributedString) -> NSAttributedString {
            let titleKey = key as NSString
            if let cached = titleCache.object(forKey: titleKey) { return cached }
            let title = makeTitle()
            titleCache.setObject(title, forKey: titleKey)
            return title
        }

        private static let titleCache: NSCache<NSString, NSAttributedString> = {
            let cache = NSCache<NSString, NSAttributedString>()
            cache.countLimit = 1024
            return cache
        }()

        /// NSCache keeps objects: a title's `TitleLines`, boxed.
        private final class CachedTitleLines {
            let lines: TitleLines
            init(_ lines: TitleLines) { self.lines = lines }
        }

        /// A title's lines per wrap width (`titleLines(cachedAs:…)`).
        private static let titleLinesCache: NSCache<NSString, CachedTitleLines> = {
            let cache = NSCache<NSString, CachedTitleLines>()
            // A few hundred visible headings × a handful of widths per resize.
            cache.countLimit = 2048
            return cache
        }()

        /// Vertical placement of a heading's title and its copy button.
        ///
        /// Until v1.11 the heading was `HStack(alignment: .firstTextBaseline)
        /// { Text(title); button }`, so the row was the UNION of the two views
        /// aligned on their first baselines. The title is now an NSTextView and
        /// the button an overlay (which takes no space), so that union is
        /// reproduced here explicitly:
        /// - the shared baseline sits at `max(titleBaseline, buttonBaseline)`;
        /// - the title is pushed down by `titleTopInset` (non-zero only for
        ///   small headings whose ascent is below the button's baseline, H4–H6);
        /// - the button is pushed down by `buttonTopInset` (large headings);
        /// - the row is at least `minimumHeight` — the button's bottom edge.
        /// With TextKit's first-line baseline this matches the old SwiftUI
        /// heading to the point for every single-line heading H1–H6 at 100 %
        /// and 150 % (pinned by `HeadingLayoutTests`).
        struct TitleGeometry: Equatable {
            let titleTopInset: CGFloat
            let buttonTopInset: CGFloat
            let minimumHeight: CGFloat
        }

        static func titleGeometry(titleFirstBaseline: CGFloat) -> TitleGeometry {
            let baseline = max(titleFirstBaseline, copyButtonBaselineOffset)
            let buttonTop = baseline - copyButtonBaselineOffset
            return TitleGeometry(titleTopInset: baseline - titleFirstBaseline,
                                 buttonTopInset: buttonTop,
                                 minimumHeight: buttonTop + copyButtonHeight)
        }

        /// TextKit 1's baseline offset for a first line set in `font` — where
        /// the title's NSTextView draws its first baseline (zero insets, no
        /// paragraph spacing). nil font (an empty title) aligns the title's
        /// top with the button's baseline, i.e. no insets at all.
        static func titleFirstBaseline(font: NSFont?) -> CGFloat {
            guard let font else { return copyButtonBaselineOffset }
            // A fresh layout manager, same reason as `singleLineHeight`.
            return NSLayoutManager().defaultBaselineOffset(for: font)
        }

        /// The first baseline of `title` as TextKit sets it: the deepest
        /// baseline offset of the fonts in it (a line's baseline is its
        /// tallest font's). Since 1.15 a title is not one font — a code span
        /// is monospaced at 13/14 of the heading size — so `# `make`` has
        /// its baseline higher than the heading font's; a title in one font
        /// gives exactly `titleFirstBaseline(font:)` of it. Read from the
        /// whole title, not only its first line: width-independent, so the
        /// view and the measurer agree before layout; it differs from the
        /// laid-out first line only when a code span at the start alone
        /// fills that line. `headerFont`: for a title with no fonts.
        static func titleFirstBaseline(of title: AttributedString, headerFont: NSFont) -> CGFloat {
            var fonts: [NSFont] = []
            for run in title.runs {
                if let font = run[AttributeScopes.AppKitAttributes.FontAttribute.self], !fonts.contains(font) {
                    fonts.append(font)
                }
            }
            guard !fonts.isEmpty else { return titleFirstBaseline(font: headerFont) }
            return fonts.map { titleFirstBaseline(font: $0) }.max() ?? titleFirstBaseline(font: headerFont)
        }

        /// `titleFirstBaseline(of:headerFont:)` with the title's formulas: a
        /// typeset formula taller than the text pushes the line's baseline
        /// down to its own top (`# $\frac{a}{b}$ Title`), so the copy button
        /// follows it. `shown` is the title as its text view shows it
        /// (`BlockTextConverter.headingTitle`), asked for only when the title
        /// has a formula. Read, like the fonts, from the whole title at its
        /// natural size — width-independent, so the view and the measurer
        /// agree before layout; it differs from the laid-out first line only
        /// when a tall formula sits on a later line or is shrunk to fit.
        /// A sub- or superscript whose ink reaches above the title's top
        /// moves the first line down by as much, in whole points
        /// (`TaskBoxLine.scriptInkAbove`, 1.18), so the baseline read moves
        /// with it (`TaskBoxLine.firstBaselineForScriptInk`), from the whole
        /// title the same way: the button and the fold chevron stay on the
        /// line, and a small heading's title inset takes the room first.
        static func titleFirstBaseline(of title: AttributedString, headerFont: NSFont,
                                       shown: () -> NSAttributedString) -> CGFloat {
            let fonts = titleFirstBaseline(of: title, headerFont: headerFont)
            let (math, scripts) = BlockTextConverter.mathAndScripts(title)
            guard math || scripts else { return fonts }
            let string = shown()
            var baseline = fonts
            if math {
                string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
                    if let attachment = value as? NSTextAttachment { baseline = max(baseline, attachment.bounds.maxY) }
                }
            }
            if scripts {
                baseline = TaskBoxLine.firstBaselineForScriptInk(of: string, baseline: baseline)
            }
            return baseline
        }

        // MARK: Folding (v1.17)

        /// The fold chevron beside a heading and the hint after a folded
        /// title. Both are overlays that take no layout: the chevron sits in
        /// the row's leading gutter (`Document.contentHorizontalPadding`,
        /// outside the column the title wraps in), the hint in the copy
        /// button's slot (the strip the title already gives up). So neither
        /// changes a wrap width or a row height (`HeadingLayoutTests`), and
        /// the measurer knows nothing about them. Neither scales with zoom,
        /// like the copy button: the gutter does not either.
        enum Fold {
            /// The chevron glyph's point size.
            static let glyphSize: CGFloat = 11
            /// The gutter before the title the chevron lives in: the row's
            /// leading padding (the hover covers it too).
            static let gutterWidth: CGFloat = Document.contentHorizontalPadding
            /// The chevron's clickable square around the glyph — small, so a
            /// selection drag can still start in the margin beside a heading.
            static let hitWidth: CGFloat = 18
            static let hitHeight: CGFloat = 18
            /// How far before the title's leading edge the chevron's centre
            /// sits: the middle of the gutter.
            static let centreBeforeTitle: CGFloat = gutterWidth / 2
            /// The hint's capsule: as wide as the copy button's slot it takes
            /// while the button is hidden.
            static let hintWidth: CGFloat = copyButtonWidth
            static let hintHeight: CGFloat = 14
            static let hintGlyphSize: CGFloat = 10

            /// The leading edge of the chevron's frame, from the title's
            /// leading edge (negative: in the gutter).
            static var hitLeading: CGFloat { -centreBeforeTitle - hitWidth / 2 }

            /// Where the chevron's and the hint's centres sit, from the
            /// heading row's top: the middle of the title's first-line
            /// capitals — its first baseline (pushed down by `titleTopInset`
            /// like the title itself, `titleGeometry`) less half the heading
            /// font's cap height. Capitals, not the line box: a heading's box
            /// carries its leading below the text.
            static func centreY(titleTopInset: CGFloat, titleFirstBaseline: CGFloat, capHeight: CGFloat) -> CGFloat {
                titleTopInset + titleFirstBaseline - capHeight / 2
            }
        }
    }

    // MARK: Tables

    /// Since v1.13 a table is one NSTextView over an `NSTextTable` built by
    /// `TableTextBuilder`; the builder (cell paddings, rules, font) and
    /// `TableTextView` (clip, outline) read these, and the row is `.exact`.
    enum Table {
        static let cellHorizontalPadding: CGFloat = 12
        static let headerCellVerticalPadding: CGFloat = 8
        static let cellVerticalPadding: CGFloat = 6
        /// Vertical rule between columns (a cell's trailing border).
        static let dividerWidth: CGFloat = 1
        /// Horizontal rule under the header and between rows (a cell's bottom
        /// border).
        static let separatorHeight: CGFloat = 1
        /// The rounded outline around the whole table, centred on its edge.
        static let borderWidth: CGFloat = 1
        /// Every cell, header included, at this size × zoom, regular weight:
        /// the size `MarkdownRenderer.renderInline` stamps on each run, i.e.
        /// what 1.12 actually drew (its 13 pt / semibold header modifiers lost
        /// to the runs' own font). The builder gives each cell's terminating
        /// "\n" this font too, so an empty cell is one line of it.
        static let cellFontSize: CGFloat = 14
        static let cornerRadius: CGFloat = 4
        /// A `.properties` table's key column (widest key + paddings) never
        /// takes more than this share of the table's width; longer keys wrap.
        /// Screen (`FullWidthTextTable`) and print (`PrintableTableView`).
        static let keyColumnMaxFraction: CGFloat = 0.4
    }

    // MARK: Images

    enum ImageBlock {
        /// Height of the placeholder shown until the image has loaded (and of
        /// the remote `ProgressView`). The real height only exists on main once
        /// the bitmap is decoded, so this is what a measured row starts at.
        static let placeholderHeight: CGFloat = 100
        static let maxDisplayWidth: CGFloat = 600
        /// Between an image and its italic alt-text caption. `ImageBlockView`'s
        /// body is a two-view tuple, flattened into the row's `VStack`, so this
        /// is that stack's spacing (the 8 pt the 1.8.0 document stack had).
        static let captionSpacing: CGFloat = 8
        /// A linked picture (click = its link) shows the enlarge button on
        /// hover only when it is at least this wide AND tall as drawn: the
        /// 21 pt button plus its 6 pt inset would cover a badge, and a badge
        /// is not worth previewing.
        static let enlargeButtonMinimumSide: CGFloat = 64

        /// Scale the fitted 100% width, then keep the result inside the column.
        static func displayWidth(fontScale: CGFloat, contentWidth: CGFloat) -> CGFloat {
            let available = max(1, contentWidth)
            return min(available, min(maxDisplayWidth, available) * fontScale)
        }

        /// The size a picture — a bitmap image (`ImageBlockView`) or an SVG
        /// (`SVGBlockView`) — is drawn at, from its own size (`NSImage.size`:
        /// the ORIGINAL pixel size for a bitmap, see `ImageLoader`, the declared
        /// size for an SVG): `displayWidth`, never wider than its own width ×
        /// zoom (D4, GitHub parity) or an HTML `<img width>` in its place, at
        /// its aspect ratio. The height is rounded to whole points, so it is
        /// pixel-exact at 1× and 2×. The views FRAME the picture with this and
        /// the measurer sizes the row with it: once a picture's size is known,
        /// its row is exact at every width and zoom.
        static func pictureSize(imageSize: CGSize, htmlWidth: ImageWidth?, fontScale: CGFloat,
                                contentWidth: CGFloat) -> CGSize {
            let cap = displayWidth(fontScale: fontScale, contentWidth: contentWidth)
            let width: CGFloat
            if let htmlWidth {
                width = htmlWidth.displayWidth(cap: cap, fontScale: fontScale)
            } else if imageSize.width > 0 {
                width = min(cap, imageSize.width * fontScale)
            } else {
                width = cap
            }
            guard imageSize.width > 0, imageSize.height > 0 else {
                return CGSize(width: width, height: placeholderHeight)
            }
            return CGSize(width: width, height: (width * imageSize.height / imageSize.width).rounded())
        }

        /// The alt-text caption under an image (`ImageCaption`): 12 pt × zoom,
        /// system italic.
        static let captionFontSize: CGFloat = 12

        static func captionFont(fontScale: CGFloat) -> NSFont {
            let size = captionFontSize * fontScale
            let base = NSFont.systemFont(ofSize: size)
            return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(.italic), size: size) ?? base
        }

        /// The caption's height at `contentWidth`: its lines, broken by TextKit
        /// as SwiftUI breaks them, × `singleLineHeight` — an upper bound of
        /// SwiftUI's own line height, which no font metric reproduces.
        /// `ImageCaption` is at least this tall, so the row is exactly this
        /// whenever the two agree on the lines, and grows (and reports) if
        /// they ever don't, rather than clipping. 0 without a caption.
        static func captionHeight(alt: String, fontScale: CGFloat, contentWidth: CGFloat) -> CGFloat {
            guard !alt.isEmpty else { return 0 }
            let font = captionFont(fontScale: fontScale)
            // A fresh stack per call: TextKit is not thread-safe and this runs
            // off-main in the measurer.
            let storage = NSTextStorage(string: alt, attributes: [.font: font])
            let layoutManager = NSLayoutManager()
            storage.addLayoutManager(layoutManager)
            let container = NSTextContainer(size: NSSize(width: BlockLayout.clampedWidth(contentWidth),
                                                         height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            layoutManager.ensureLayout(for: container)
            var lines = 0
            layoutManager.enumerateLineFragments(forGlyphRange: layoutManager.glyphRange(for: container)) { _, _, _, _, _ in
                lines += 1
            }
            return CGFloat(max(1, lines)) * BlockLayout.singleLineHeight(for: font)
        }

        /// An image row: the view's body is a two-view tuple (picture, then the
        /// caption), so the row's vertical padding applies to EACH of them, and
        /// the row's stack puts `captionSpacing` between them (measured in the
        /// GUI: a 1024 px icon at 819 pt reports 8 + 600 + 8 + 8 + 8 + 15 + 8 =
        /// 655). `picture` is `pictureSize(...).height`, or the 100 pt loading
        /// view while the size is unknown.
        static func rowHeight(picture: CGFloat, alt: String, fontScale: CGFloat, contentWidth: CGFloat) -> CGFloat {
            let outer = BlockLayout.Document.imageOuterVerticalPadding
            guard !alt.isEmpty else { return picture + 2 * outer }
            return picture + 2 * outer + captionSpacing
                + captionHeight(alt: alt, fontScale: fontScale, contentWidth: contentWidth) + 2 * outer
        }
    }

    // MARK: Display math

    enum Math {
        static let verticalPadding: CGFloat = 8
        static let fontSize: CGFloat = 20
        /// Height a display-math row starts at when the measurement ran without
        /// the math engine (the off-main `measure(math: nil)` — see the file
        /// header), until `measureMathRows` replaces it on the main actor. The
        /// same 100 pt an unloaded image starts at.
        static let placeholderHeight: CGFloat = 100

        /// The least a `$$` formula is scaled to fit its column on one line,
        /// and the scale a BROKEN formula is drawn at: 0.7 of the `$$` size
        /// (20 pt), i.e. 14 pt, the body text (`VerticalRhythm.bodySize`), at
        /// every zoom. A formula that would need less breaks into lines
        /// (`MathLineBreaking`) and stays at this scale: lines are added, the
        /// type never shrinks further and never grows back while broken; one
        /// that cannot break shrinks below it to the column (nothing is ever
        /// cut). Why "continuous": a broken formula that grew to fill its
        /// column made the type jump DOWN when the window widened (a saw of
        /// up to 9 pt at the half-size floor, 5.5 pt at 0.7); held at the
        /// floor, a wider window never shows a smaller formula. Inline
        /// formulas keep their own floor (`FittingMathAttachment.minimumScale`).
        static let minimumDisplayScale: CGFloat = 0.7

        /// Whether a `$$` formula `formulaWidth` wide at its natural size must
        /// break to fit a column `columnWidth` wide: it does not fit even at
        /// `minimumDisplayScale`. A column of 0 (not laid out yet) breaks nothing.
        static func needsBreaking(formulaWidth: CGFloat, columnWidth: CGFloat) -> Bool {
            columnWidth > 0 && formulaWidth * minimumDisplayScale > columnWidth
        }

        /// The column widths a broken formula is laid out for are rounded down
        /// to a multiple of this: a live resize breaks a formula anew (and
        /// typesets its lines) only when the column crosses a multiple of 32
        /// points. The lines chosen are kept per bucket (`MathFormula.displayGeometry`).
        /// A broken formula's type is the same at every width
        /// (`minimumDisplayScale`), so a bucket edge can change its lines but
        /// never its type; a line is added at most one bucket before the
        /// column alone would need it.
        static let wrapBucket: CGFloat = 32

        /// How wide (at the formula's natural size) the lines of a formula
        /// broken for a column `columnWidth` wide are filled: the column, in
        /// whole `wrapBucket`s (at least one), at `minimumDisplayScale`.
        static func wrapWidth(columnWidth: CGFloat) -> CGFloat {
            max(wrapBucket, (columnWidth / wrapBucket).rounded(.down) * wrapBucket) / minimumDisplayScale
        }

        /// The lines of a broken formula: baselines at least this many ems of
        /// the formula's font apart (TeX's baselineskip, 1.2 × the size) …
        static let brokenLineSpacing: CGFloat = 1.2
        /// … and at least this many ems between the ink of one line and the
        /// next, so the limits of a sum or a tall fraction keep clear of the
        /// line above (the engine's own fitter let them touch).
        static let brokenLineGap: CGFloat = 0.25
        /// The first line starts at the column's left edge; the lines after it
        /// start this many ems (a quad) further right, so a continuation reads
        /// as one.
        static let continuationIndent: CGFloat = 1

        /// How a `$$` formula whose layout (`MathFormula.displayLayout`) is
        /// `formulaWidth` wide is scaled in a column `columnWidth` wide — THE
        /// one place that decides it:
        /// - on one line: 1 when it fits, else down to the column (the layout
        ///   already decided that this is `minimumDisplayScale` or more, or
        ///   less only when it cannot break);
        /// - broken (`isBroken`): `minimumDisplayScale`, whatever room the
        ///   column leaves (its lines are filled for it, `wrapWidth`), less
        ///   only if a line were wider than the column at that scale.
        /// A column of 0 (not laid out yet) scales nothing.
        static func displayScale(formulaWidth: CGFloat, isBroken: Bool, columnWidth: CGFloat) -> CGFloat {
            guard columnWidth > 0 else { return 1 }
            let fit = formulaWidth > columnWidth ? columnWidth / formulaWidth : 1
            return isBroken ? min(minimumDisplayScale, fit) : fit
        }

        /// Where a `$$` formula goes in a column `columnWidth` wide — ONE rule
        /// for the view (`MathFormulaView`), the measurer
        /// (`MathRendering.displayFormulaHeight`) and print
        /// (`PrintableMathBlockView`, against the printed column), all through
        /// `MathFormula.displayBlock`, as the inline formulas have
        /// `FittingMathAttachment` (v1.17). `size` is the size of the
        /// formula's layout in that column (`MathFormula.displayLayout`),
        /// `isBroken` whether that layout is broken into lines; the box is
        /// that size times `displayScale`, centred: never wider than the
        /// column; as wide as the column when a formula on one line is
        /// scaled; a broken formula's box is usually narrower (its lines at
        /// `minimumDisplayScale`). The view is handed the column its row was
        /// measured for (`MathBlockView.columnWidth`), so it draws the
        /// measured lines at the measured scale. Its height, rounded up to a whole point, is the
        /// row's: a formula that fits keeps its image's size exactly.
        ///
        /// Why our own layout and not the engine's line breaking at the
        /// view's width: until 1.17 the view (`MTMathUILabel`) typeset at its
        /// frame's width while the measurer typeset at 0. A frame rounded a
        /// fraction of a point narrower than the formula broke its last atoms
        /// onto a second line below the measured row, under the next block;
        /// and the engine's fitter breaks between juxtaposed factors.
        static func displayFrame(formula size: CGSize, isBroken: Bool, columnWidth: CGFloat) -> CGRect {
            let scale = displayScale(formulaWidth: size.width, isBroken: isBroken, columnWidth: columnWidth)
            // The 0.001 keeps a product like 13.0000001 from adding a point;
            // a box scaled to the column is the column exactly.
            let fills = size.width * scale >= columnWidth - 0.001
            let box = scale < 1
                ? CGSize(width: fills ? columnWidth : size.width * scale, height: ceil(size.height * scale - 0.001))
                : size
            return CGRect(x: (columnWidth - box.width) / 2, y: 0, width: box.width, height: box.height)
        }
    }

    // MARK: Mermaid

    enum Mermaid {
        static let verticalPadding: CGFloat = 8
        /// Space between the diagram's box and its first ink, at 1.0: the
        /// `diagramPadding` Mermaid puts around a flowchart, class or state
        /// graph inside its SVG (8 px), drawn at the diagram's scale — the
        /// zoom, for a diagram narrower than the column. The diagram has no
        /// frame, so this is where the eye sees it start (measured: 8–9 pt).
        static let inkInset: CGFloat = 8
        /// Height a diagram starts at when nothing has measured it yet.
        static let defaultHeight: CGFloat = 200
        static let cornerRadius: CGFloat = 6
        /// The least height of a diagram that did NOT render (Mermaid's error
        /// text, or nothing): a rendered one is as tall as it is.
        static let failedRenderMinimumHeight: CGFloat = 50

        /// What a rendered diagram's height follows from, as the inline web view
        /// posts it (`mermaidGeometry` in mermaid-template.html): the SVG's
        /// natural size (its viewBox) and what the page adds below it.
        struct Geometry: Equatable {
            var naturalWidth: CGFloat
            var naturalHeight: CGFloat
            var overhead: CGFloat
        }

        /// The diagram's height in a web view `contentWidth` wide at
        /// `fontScale` — the template's `resizeDiagram`: the natural size ×
        /// zoom, never wider than the view (`window.innerWidth`, whole CSS
        /// px), plus the page's overhead. No floor: a flat diagram at a small
        /// zoom is that flat (1.14.4 kept it at least 50 pt, blank below it).
        static func diagramHeight(_ geometry: Geometry, fontScale: CGFloat, contentWidth: CGFloat) -> CGFloat {
            let viewport = floor(contentWidth)
            guard geometry.naturalWidth > 0, geometry.naturalHeight > 0, viewport > 0 else { return defaultHeight }
            let fit = viewport / geometry.naturalWidth
            let factor = min(fontScale * min(1, fit), fit)
            return geometry.naturalHeight * factor + geometry.overhead
        }

        /// The height a diagram's web view reported, as its row takes it.
        /// `rendered`: the diagram rendered (its geometry was posted) — the
        /// height is exact, as `diagramHeight` computes it; a report of
        /// nothing is ignored (nil). Otherwise the page shows Mermaid's error
        /// text (or nothing): at least `failedRenderMinimumHeight`.
        static func acceptedHeight(reported: Double, rendered: Bool) -> CGFloat? {
            guard reported.isFinite else { return nil }
            guard rendered else { return max(CGFloat(reported), failedRenderMinimumHeight) }
            return reported > 0 ? CGFloat(reported) : nil
        }

        /// The template's `mermaidHeight` message (mermaid-template.html,
        /// `reportHeight`): the page's height and whether the render
        /// SUCCEEDED — `rendered: false` comes only from the render's catch
        /// branch, where the page shows Mermaid's error text. The one signal
        /// both hosts (the inline view, the offscreen print renderer) read
        /// before a snapshot may become a picture of the diagram.
        struct RenderReport: Equatable {
            let height: Double
            let rendered: Bool

            /// nil for anything but `{height: number, rendered: bool}`.
            init?(messageBody: Any) {
                guard let body = messageBody as? [String: Any],
                      let height = (body["height"] as? NSNumber)?.doubleValue,
                      let rendered = body["rendered"] as? Bool else { return nil }
                self.height = height
                self.rendered = rendered
            }
        }

        /// A diagram row: the diagram, the view's padding and the row's.
        static func rowHeight(diagram: CGFloat) -> CGFloat {
            diagram + 2 * verticalPadding + 2 * BlockLayout.Document.mermaidOuterVerticalPadding
        }
    }

    // MARK: - Derived text widths

    /// Clamps a derived text-container width to a positive value.
    ///
    /// Every width the measurer lays text out at is `contentWidth` minus some
    /// chrome, and `contentWidth` can legitimately be tiny (narrow window with
    /// both sidebars open) or zero (before the first layout). A non-positive
    /// container width does not throw — TextKit just breaks after every word, so
    /// a one-line paragraph "measures" hundreds of points tall, and a negative
    /// one is undefined territory nothing checks. The views can't go there
    /// either: SwiftUI's padding/frame chain floors the width it proposes at 0.
    /// 1 pt is the narrowest column that still behaves like a column.
    ///
    /// Every derived width goes through here: text, code, alert body,
    /// `Quote.bodyWidth`, the heading estimate and the table's cells.
    static func clampedWidth(_ width: CGFloat) -> CGFloat { max(1, width) }

    // MARK: - Single-line height of a SwiftUI `Text`

    /// Upper bound for the height a single-line SwiftUI `Text` takes in `font`.
    ///
    /// SwiftUI does not expose its line-height rule and it does not match any
    /// single `NSFont`/`NSLayoutManager` metric: sampled against
    /// `NSHostingView.fittingSize` for system-semibold 6…22 pt, the zoom ladder
    /// 0.8…2.0 and the monospaced label face, `defaultLineHeight` is 0…1 pt too
    /// small and `ceil(ascender) + ceil(-descender)` is 0…1 pt too small at some
    /// sizes and 1 pt too large at others. Their maximum was never below the
    /// real value in any sample, so that is what we use: a row that is a hairline
    /// too tall shows a hairline gap, a row that is a point too short clips the
    /// view it hosts. Pinned by
    /// `BlockHeightMeasurerTests.testSingleLineHeightNeverUnderestimatesSwiftUIText`.
    ///
    /// The two rows built on it — the alert's title row and the code block's
    /// language label — do not merely get estimated with it: the views PIN
    /// themselves to it (`.frame(height:)`, plus `.lineLimit(1)` for the label),
    /// so those rows are exact by construction and the only residue of the
    /// mismatch is at most a hairline of extra space inside the row.
    static func singleLineHeight(for font: NSFont) -> CGFloat {
        // A fresh layout manager per call: NSLayoutManager is not thread-safe and
        // this runs off-main. Chrome heights are computed once per document in
        // `measure`, so the allocation is not on a hot path.
        let byLayoutManager = NSLayoutManager().defaultLineHeight(for: font)
        let byMetrics = ceil(font.ascender) + ceil(-font.descender)
        return max(byLayoutManager, byMetrics)
    }
}

// MARK: - Aligned drawing (v1.18, #68 T5 / T6)

extension MarkdownBlock {
    /// How this block's VIEW lines it up in its column, the window's and
    /// the page's alike: its layout containers' stamp (`alignment`) for a
    /// picture, a row of pictures and a heading — as GitHub draws a README
    /// header — and `.natural` for everything else. A text row needs no
    /// answer here: the renderer has set its plain paragraphs' style
    /// already (`MarkdownRenderer.aligned`, read as it is by the window's
    /// text view and by print's `PrintedText`). Never aligned: a block a
    /// list item owns (`listIndent`, an item's heading row) — lists are
    /// never drawn aligned, as the renderer keeps an item's lines at their
    /// side — and lists, code, tables, quotes, alerts, formulas, diagrams,
    /// `<details>` captions, definitions, footnotes and rules (by design,
    /// #68 T3). THE one reader of the stamp for views and print: the views
    /// align what they draw, never what the measurer counts, so a row is
    /// as tall at every alignment (pinned per kind).
    /// In a list drawn from the right edge (#83) such a block, and an item's
    /// heading row, ends at that edge like the list's text: `.right`.
    var drawnAlignment: Alignment {
        if isInRightToLeftList || itemHeading?.isRightToLeft == true {
            switch content {
            case .image, .imageRow, .heading: return .right
            default: return .natural
            }
        }
        guard alignment != .natural, listIndent == 0, itemHeading == nil else { return .natural }
        switch content {
        case .image, .imageRow, .heading: return alignment
        default: return .natural
        }
    }
}

extension MarkdownBlock.Alignment {
    /// The SwiftUI frame alignment of a view lined up so in its column.
    var horizontal: HorizontalAlignment {
        switch self {
        case .natural: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    /// The SwiftUI text alignment of its lines (a picture's caption, a
    /// printed paragraph or heading).
    var textAlignment: TextAlignment {
        switch self {
        case .natural: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

// MARK: - Math seam

/// The two things measurement needs from the math engine. Injected rather than
/// called directly so this file stays free of the vendored SwiftMath sources
/// (see the file header): production installs `MathRendering.swiftMath`
/// (`MathFormula.swift`), the parity tests install a deterministic stub.
///
/// `MathRendering.swiftMath` is MAIN-ACTOR-ONLY — see the thread rule in the
/// file header. An off-main `measure` takes `math: nil` and defers those rows.
struct MathRendering {
    /// Renders one inline `$…$` segment for an `NSTextAttachment` at
    /// `fontSize` points (the text around it: 14 × zoom in paragraphs, quotes
    /// and table cells, the heading's size in a heading), in the theme's text
    /// colour, or nil when the LaTeX does not typeset (the caller then falls
    /// back to an italic literal).
    let inlineImage: (_ latex: String, _ theme: MarkdownTheme, _ fontSize: CGFloat) -> NSImage?
    /// Height of the formula a `$$` block draws at its natural size. Rows ask
    /// `displayFormulaHeight`, which takes the box in the column when the
    /// engine also gives `displayBox`; a stub without it is as tall at every
    /// width.
    let displayHeight: (_ latex: String, _ theme: MarkdownTheme, _ fontScale: CGFloat) -> CGFloat
    /// False when the engine cannot typeset this display formula at all (an
    /// unsupported command such as `\not\le`). The `$$` view would draw an
    /// empty row for it, so `substitutingUntypesettableMath` shows the source
    /// instead. Defaults to "always typesets" so stubs keep their old behaviour.
    var typesets: (_ latex: String) -> Bool = { _ in true }
    /// Renders one inline formula as `inlineImage` does, in `color` instead of
    /// the theme's text colour — a formula that is link text (`[$x$](u)`)
    /// takes the link's colour (v1.16) — drawn on `ground` instead of the
    /// page (v1.17: a table's header band, an alert's tint, `MathGround`; the
    /// colours an author wrote are judged against it, `MathColorRule`). Both
    /// are INPUTS of the image, so the engine is not touched. nil =
    /// `inlineImage` stands in (stubs, the search placeholder: only the
    /// attachment character matters there).
    var inlineImageInColor: ((_ latex: String, _ theme: MarkdownTheme, _ fontSize: CGFloat,
                              _ color: NSColor, _ ground: NSColor) -> NSImage?)?
    /// The box a `$$` block's formula takes in a column `columnWidth` wide
    /// (v1.17, `MathFormula.displayBlock`: its layout there, one line or
    /// broken, scaled by `BlockLayout.Math.displayFrame`), the box
    /// `MathFormulaView` draws in. nil (stubs) = `displayHeight` at every width.
    var displayBox: ((_ latex: String, _ theme: MarkdownTheme, _ fontScale: CGFloat,
                      _ columnWidth: CGFloat) -> CGSize)?
    /// A display formula on its own line inside text — a quote's, an
    /// alert's (`DisplayMathAttribute`, v1.15) or a footnote's (v1.17)
    /// — typeset at `fontSize` points, display style, in `ink` (nil: the
    /// theme's text colour; a note's: the note's, `FormulaTextInkAttribute`)
    /// on `ground` (`MathGround`: the page, an alert's tint), laid out
    /// by the `$$` block's rule at the width of its line
    /// (`DisplayMathAttachment`); nil when nothing would be drawn (the text
    /// then shows the LaTeX). nil (stubs, the search placeholder: only the
    /// attachment character matters there) = `inlineImage` stands in, fitted
    /// to the line (`FittingMathAttachment`).
    var displayInText: ((_ latex: String, _ theme: MarkdownTheme, _ fontSize: CGFloat, _ ink: NSColor?,
                         _ ground: NSColor) -> DisplayInText?)?

    /// What `displayInText` gives a `DisplayMathAttachment`: questions about
    /// one typeset formula, answered from the formula caches at any width.
    struct DisplayInText {
        /// The formula on one line, at its natural size.
        let naturalSize: CGSize
        /// The box it is drawn in on a line `width` wide (`MathFormula.displayBox`).
        let box: (_ width: CGFloat) -> CGSize
        /// Draws it as laid out on a line `width` wide, centred in `rect` of
        /// a context that is not flipped (`MathFormula.displayBlock`).
        let draw: (_ width: CGFloat, _ rect: CGRect, _ context: CGContext) -> Void
    }

    /// The height of a `$$` block's formula in a column `columnWidth` wide
    /// (`displayBox`).
    func displayFormulaHeight(_ latex: String, theme: MarkdownTheme, fontScale: CGFloat,
                              columnWidth: CGFloat) -> CGFloat {
        guard let displayBox else { return displayHeight(latex, theme, fontScale) }
        return displayBox(latex, theme, fontScale, columnWidth).height
    }

    /// The image an inline formula is drawn with: in `color` when it is link
    /// text, on `ground` when it is not on the page (`inlineImageInColor`),
    /// else in the theme's text colour on its page (`inlineImage`).
    func formulaImage(_ latex: String, theme: MarkdownTheme, fontSize: CGFloat, color: NSColor?,
                      ground: NSColor? = nil) -> NSImage? {
        if color != nil || ground != nil, let inColor = inlineImageInColor {
            return inColor(latex, theme, fontSize, color ?? NSColor(theme.textColor), ground ?? MathGround.page(theme))
        }
        return inlineImage(latex, theme, fontSize)
    }

    /// No math engine: inline math degrades to the italic-literal fallback and
    /// display math to zero intrinsic height. Only for tests and previews.
    static let none = MathRendering(inlineImage: { _, _, _ in nil },
                                    displayHeight: { _, _, _ in 0 })

    /// `blocks` with every `.mathBlock` this engine cannot typeset turned into a
    /// ```` ```latex ```` code block of the same LaTeX — same `id` (ids are
    /// positional) and same `sourceLine`.
    ///
    /// Why a block substitution and not a fallback inside `MathBlockView`: the
    /// row would then have to be a code block for the view, the measurer
    /// (`.exact` height), search, selection/copy, Source Edit landing and
    /// print/PDF alike — six places that would each need their own "failed
    /// math" branch. Swapping the block once per parse, before anything is laid
    /// out, gives all of them the existing code-block path.
    ///
    /// Same thread rule as `measure(math:)`: the engine behind `.swiftMath` is
    /// main-thread only, so call this on the main thread with it (the parse
    /// task's main-actor step, `PDFExportManager.generateMultiPagePDF` for
    /// print and PDF). Documents without display math return without consulting
    /// the engine.
    func substitutingUntypesettableMath(in blocks: [MarkdownBlock]) -> [MarkdownBlock] {
        guard blocks.contains(where: { if case .mathBlock = $0.content { return true } else { return false } })
        else { return blocks }
        return blocks.map { block in
            guard case .mathBlock(let latex) = block.content, !typesets(latex) else { return block }
            return block.replacingContent(.codeBlock(code: latex, language: "latex"), substitutesFormula: true)
        }
    }
}

// MARK: - Formula attachments

// MARK: - What a formula is drawn on (v1.17)

/// The colour a formula of each text kind is drawn on: what `MathColorRule`
/// judges the colours an author wrote against. The page is not always it —
/// Auto light's header band and alert tints are darker than its page, so a
/// grey that reads on the page at 4.5 : 1 is below it there and is drawn
/// darker. The ONE place that knows each kind's background:
/// the converters take it as `ground` (nil = the page), and the view, the
/// measurer, selection and print of that kind all pass it.
enum MathGround {
    /// The page: paragraphs, headings, quotes, table body cells, `$$` blocks.
    static func page(_ theme: MarkdownTheme) -> NSColor { NSColor(theme.backgroundColor) }

    /// A table's header band (`headerBackgroundColor`, `TableTextBuilder` and
    /// the printed table) over `page` (nil = the theme's; print: white).
    static func tableHeader(_ theme: MarkdownTheme, page: NSColor? = nil) -> NSColor {
        composite(NSColor(theme.headerBackgroundColor), over: page ?? self.page(theme))
    }

    /// An alert's body: its accent at `BlockLayout.Alert.tintOpacity` over
    /// `page` (`AlertBlockView`; print: white).
    static func alert(_ kind: AlertKind, theme: MarkdownTheme, page: NSColor? = nil) -> NSColor {
        let accent = NSColor(kind.accentColor(isDark: theme.isDark))
        return composite(accent.withAlphaComponent(accent.alphaComponent * BlockLayout.Alert.tintOpacity),
                         over: page ?? self.page(theme))
    }

    /// `color` (translucent or not) painted over `ground`, in sRGB.
    static func composite(_ color: NSColor, over ground: NSColor) -> NSColor {
        guard let front = color.usingColorSpace(.sRGB), let back = ground.usingColorSpace(.sRGB) else { return ground }
        let alpha = front.alphaComponent
        func blend(_ f: CGFloat, _ b: CGFloat) -> CGFloat { f * alpha + b * (1 - alpha) }
        return NSColor(srgbRed: blend(front.redComponent, back.redComponent),
                       green: blend(front.greenComponent, back.greenComponent),
                       blue: blend(front.blueComponent, back.blueComponent), alpha: 1)
    }
}

/// The attachment a typeset formula is embedded as (inline formulas, every
/// kind; a display formula in text is a `DisplayMathAttachment`, the `$$`
/// block's rule, v1.17 — this one only where the engine lays none out:
/// stubs, the search placeholder). An attachment cannot wrap, so the width it may take
/// is the line it sits on — the line fragment TextKit offers (the text's or
/// the table cell's width) minus the paragraph's head and tail indents (list
/// items, definitions: TextKit 1 proposes the whole container and places the
/// attachment at the indent). Then:
/// - it fits: drawn at its natural size;
/// - it is wider: scaled down, aspect kept — but never below `minimumScale`
///   (50 %; subscripts of a matrix scaled further are unreadable);
/// - even 50 % does not fit: it shows its SOURCE (`source`: what an
///   untypesettable formula of its kind shows — the italic LaTeX, or the
///   code-font LaTeX of a display formula), wrapped to that width, as one
///   box. Never past the line, never into a neighbouring cell.
/// Decided in layout from the same string, so the measurer and the view agree
/// at every width; centred on `capHeight` like any formula — by the image's
/// `alignmentRect` (v1.17): a typeset formula's is the engine's own box
/// (`MathFormula.Typeset.alignment`), so ink drawn outside that box (a
/// root's degree) hangs above or below without moving the baseline; any
/// other image's is the whole image. Copy and search still see the formula
/// (its attachment character and source tag).
final class FittingMathAttachment: NSTextAttachment {
    static let minimumScale: CGFloat = 0.5

    private let capHeight: CGFloat
    /// The image's `alignmentRect` when it was attached (image points).
    private let alignment: CGRect
    private let source: NSAttributedString

    /// The underline of the link text a formula is part of (`[$x$](u)`):
    /// the link's colour and underline style, and the font of the text
    /// around it, which decides where AppKit puts that text's underline.
    struct LinkUnderline {
        let font: NSFont
        let color: NSColor
        let style: Int
        /// The formula's source: its ink is read once per formula
        /// (`EmInk`), for every attachment of it ("": once per attachment).
        var formula = ""
        /// The font the words beside it are drawn in where that is heavier
        /// than `font` (a table's header, `TableTextBuilder
        /// .raiseToHeaderWeight`): only the line's THICKNESS comes from it,
        /// grown downward where the clip leaves room; the look and the
        /// line's top come from `font`, the regular link font, as in a body
        /// cell (taken from the header weight, the thicker line would grow UP
        /// into the formula and choose a tight line on a Σ's lower limit).
        /// nil: `font`'s.
        var lineFont: NSFont?

        /// The same underline in `font` (no heavier face).
        func with(font: NSFont) -> LinkUnderline {
            LinkUnderline(font: font, color: color, style: style, formula: formula)
        }
    }

    /// nil = not link text. An unlinked formula draws exactly as before 1.16.
    let linkUnderline: LinkUnderline?

    /// What a formula's underline look is chosen from (`EmFormula`): its
    /// source, the size it is set at, and the measurer's engine to typeset
    /// it at another size. nil: the picture laid out decides.
    struct Reference {
        let latex: String
        let fontSize: CGFloat
        let image: (_ fontSize: CGFloat) -> NSImage?
    }

    private let reference: Reference?

    /// `linkUnderline`: the formula is underlined link text (v1.16) — see
    /// `drawLinkUnderline`. Its image already comes in the link's colour.
    init(image: NSImage, capHeight: CGFloat, source: NSAttributedString, linkUnderline: LinkUnderline? = nil,
         reference: Reference? = nil) {
        self.capHeight = capHeight
        self.alignment = image.alignmentRect.isEmpty ? CGRect(origin: .zero, size: image.size) : image.alignmentRect
        self.source = source
        self.linkUnderline = linkUnderline
        self.reference = reference
        super.init(data: nil, ofType: nil)
        self.image = image
        bounds = Self.bounds(for: image.size, capHeight: capHeight, availableWidth: .greatestFiniteMagnitude,
                             alignment: alignment)
    }

    required init?(coder: NSCoder) {
        capHeight = 0
        alignment = .zero
        source = NSAttributedString()
        linkUnderline = nil
        reference = nil
        super.init(coder: coder)
    }

    /// This formula with its link's words drawn in `font` (a table's header
    /// raises its cell's runs to semibold once the cell is converted,
    /// `TableTextBuilder.raiseToHeaderWeight`): the same picture, fit,
    /// layout and look; the line as thick as `font`'s
    /// (`LinkUnderline.lineFont`). Itself when it is no link text.
    func withLineFont(_ font: NSFont) -> FittingMathAttachment {
        guard let linkUnderline, let image else { return self }
        var underline = linkUnderline
        underline.lineFont = font
        return FittingMathAttachment(image: image, capHeight: capHeight, source: source,
                                     linkUnderline: underline, reference: reference)
    }

    /// `size` scaled to fit `availableWidth` (never up), its `alignment` box
    /// (image points; nil = the whole image) centred on `capHeight`. The
    /// result's `minY` is how far above the baseline the image's bottom lies.
    static func bounds(for size: NSSize, capHeight: CGFloat, availableWidth: CGFloat,
                       alignment: CGRect? = nil) -> CGRect {
        let scale = size.width > availableWidth && availableWidth > 0 ? availableWidth / size.width : 1
        let width = size.width * scale, height = size.height * scale
        let box = alignment ?? CGRect(origin: .zero, size: size)
        return CGRect(x: 0, y: (capHeight - box.height * scale) / 2 - box.minY * scale, width: width, height: height)
    }

    /// How far above the baseline this formula's bottom lies when it is laid
    /// out `size` big (natural or scaled): `bounds(for:)`'s rule, for the
    /// underline that has to find the line's baseline from the laid-out box.
    func bottomAboveBaseline(laidOut size: CGSize) -> CGFloat {
        guard let image, image.size.width > 0 else { return (capHeight - size.height) / 2 }
        return Self.bottomAboveBaseline(imageSize: image.size, alignment: alignment, capHeight: capHeight,
                                        laidOut: size)
    }

    /// The same for an image `imageSize` big with `alignment` (its
    /// `alignmentRect`) centred on `capHeight`: the window's placement, which
    /// the page asks to decide a linked formula's underline as the window
    /// does (`PrintedFormula.LinkUnderline`, v1.17).
    static func bottomAboveBaseline(imageSize: CGSize, alignment: CGRect, capHeight: CGFloat,
                                    laidOut size: CGSize) -> CGFloat {
        let scale = size.width / imageSize.width
        return (capHeight - alignment.height * scale) / 2 - alignment.minY * scale
    }

    /// Whether a formula `width` wide shows its source in `availableWidth`.
    static func showsSource(width: CGFloat, availableWidth: CGFloat) -> Bool {
        availableWidth > 0 && width * minimumScale > availableWidth
    }

    /// At most this many lines of source: a long matrix in a narrow cell
    /// would otherwise make a row of dozens of lines. The last one shown ends
    /// with "…"; a copy still writes the whole source.
    static let maximumSourceLines = 8

    /// The source box `available` wide at most: its wrapped text (capped at
    /// `maximumSourceLines`), the box's bottom on the last line's descent.
    private func sourceBounds(availableWidth: CGFloat) -> CGRect {
        let text = source.boundingRect(with: NSSize(width: availableWidth, height: .greatestFiniteMagnitude),
                                       options: [.usesLineFragmentOrigin, .usesFontLeading])
        let font = source.length > 0 ? source.attribute(.font, at: 0, effectiveRange: nil) as? NSFont : nil
        let line = NSAttributedString(string: "X", attributes: font.map { [.font: $0] } ?? [:])
            .boundingRect(with: NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude),
                          options: [.usesLineFragmentOrigin, .usesFontLeading]).height
        let height = min(ceil(text.height), ceil(line * CGFloat(Self.maximumSourceLines)))
        return CGRect(x: 0, y: font?.descender ?? 0, width: min(availableWidth, ceil(text.width)), height: height)
    }

    /// The width this attachment may take on the line at `charIndex`.
    static func availableWidth(lineFragment: CGRect, textContainer: NSTextContainer?, characterIndex: Int) -> CGFloat {
        var width = lineFragment.width
        if let storage = textContainer?.layoutManager?.textStorage, characterIndex < storage.length,
           let style = storage.attribute(.paragraphStyle, at: characterIndex, effectiveRange: nil) as? NSParagraphStyle {
            width -= max(style.headIndent, style.firstLineHeadIndent)
            width -= style.tailIndent <= 0 ? -style.tailIndent : max(0, lineFragment.width - style.tailIndent)
        }
        return floor(max(0, width))
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        guard let size = image?.size else { return bounds }
        let available = Self.availableWidth(lineFragment: lineFrag, textContainer: textContainer,
                                            characterIndex: charIndex)
        if Self.showsSource(width: size.width, availableWidth: available) {
            return sourceBounds(availableWidth: available)
        }
        return Self.bounds(for: size, capHeight: capHeight, availableWidth: available, alignment: alignment)
    }

    /// The formula's image — or, for a box laid out as its source (its
    /// aspect is not the image's), the source text drawn into it.
    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?,
                        characterIndex charIndex: Int) -> NSImage? {
        guard let image, image.size.width > 0, image.size.height > 0 else { return image }
        guard showsSource(laidOutAs: imageBounds.size) else { return image }
        let source = self.source
        return NSImage(size: imageBounds.size, flipped: true) { rect in
            // Cut at the box (`maximumSourceLines`), the last line with "…".
            source.draw(with: rect, options: [.usesLineFragmentOrigin, .usesFontLeading, .truncatesLastVisibleLine])
            return true
        }
    }

    /// Whether a box laid out `size` big is the source box: its aspect is
    /// not the image's (a scaled formula keeps it).
    private func showsSource(laidOutAs size: CGSize) -> Bool {
        guard let image, image.size.width > 0, image.size.height > 0 else { return false }
        return abs(size.width * image.size.height - size.height * image.size.width)
            > max(size.width, size.height) * 0.01
    }

    // MARK: Link underline (v1.16)

    /// Draws the underline of a formula that is link text, as the link text
    /// beside it is underlined. TextKit 1 underlines the text runs of a link
    /// but skips an attachment's run (`underlineGlyphRange` is never called
    /// for it), so the formula carried `.underlineStyle` and showed none.
    /// Called after the glyphs by the layout manager of every view that shows
    /// these strings (`DocumentSelectionLayoutManager.drawGlyphs`): TextKit
    /// draws an image attachment only inside its own box (`image(forBounds:)`;
    /// an `attachmentCell` is never asked to draw while the attachment has an
    /// image), and the text's underline lies below that box.
    ///
    /// Drawing only, inside the line the formula sits on: the attachment's
    /// bounds, the fit rule and every measured height stay as they were.
    /// - The words' line is AppKit's own: a layout manager underlines one long
    ///   no-break space in the link's font, clipped to the formula's width
    ///   (`drawTextUnderline`, laid out once per font). AppKit's position is not the font's
    ///   `underlinePosition` (measured: Menlo 13 says 0.8 pt, AppKit draws
    ///   1.1–1.75 pt), so only AppKit's own drawing meets the text's
    ///   underline on either side exactly, at every scale.
    /// - Which line it takes is its look (`underlineChoice`), chosen in ems
    ///   from the formula's ink (`EmInk`, read once per formula) and its
    ///   line's metrics: one look per formula, weight, context and spacing,
    ///   at every zoom and scale, and always a line over at least half the
    ///   formula's width.
    /// - The device grid only places it (`makePlan`), once per placement:
    ///   the grid's rounding and the ink of the next line cut pieces out of
    ///   the chosen line, never choose another — and where they would leave
    ///   less than half of it, it is drawn whole.
    /// - The source box (a formula too wide even at half size) draws none
    ///   here: its text is link text with its own underline
    ///   (`inlineFallback(link:)`).
    ///
    /// - Parameters:
    ///   - frame: the formula's laid-out box in the drawing coordinates
    ///     (flipped, as a text view draws).
    ///   - baseline: the line's baseline, same coordinates.
    ///   - lineBottom: the bottom of the line's used rect, same coordinates.
    ///   - raise: how far Settings ▸ Spacing raised the line
    ///     (`enumerateLinkedFormulas`; 0 in Compact), in points.
    ///   - raiseInEms: the same raise as the spacing makes it, in ems,
    ///     before the whole-point rounding (`raiseInEms`): what the look is
    ///     chosen from.
    ///   - layoutKey: what else makes a placement (the line, the next line).
    ///   - around: the ink around the formula (`inkAround(formulaAt:…)`),
    ///     read only for a new placement.
    func drawLinkUnderline(frame: CGRect, baseline: CGFloat, lineBottom: CGFloat, raise: CGFloat,
                           raiseInEms: CGFloat = 0, layoutKey: [CGFloat] = [],
                           around: () -> InkAround = { InkAround() }) {
        guard let linkUnderline, frame.width > 0, !showsSource(laidOutAs: frame.size) else { return }
        #if DEBUG
        guard !Self.drawsNoLinkUnderlineForTesting else { return }
        if Self.drawsAsReleaseForTesting {
            drawAsRelease(linkUnderline, frame: frame, baseline: baseline, lineBottom: lineBottom, raise: raise)
            return
        }
        #endif
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rows = DeviceRows(context, x: frame.minX)
        // Where the formula falls on the device grid: the plan is made once
        // per placement (this layout, this grid), never per draw.
        let deviceX = context.convertToDeviceSpace(CGPoint(x: frame.minX, y: frame.minY)).x
        let grid = (x: deviceX.rounded(.down), down: rows.down(frame.minY).rounded(.down))
        let transform = context.userSpaceToDeviceSpaceTransform
        let key = [frame.minX, frame.minY, frame.width, frame.height, baseline, lineBottom, raise, raiseInEms,
                   transform.a, transform.b, transform.c, transform.d, deviceX - grid.x,
                   rows.down(frame.minY) - grid.down, rows.sign] + layoutKey
        let plan: UnderlinePlan
        #if DEBUG
        var madeNow = false
        #endif
        if let kept = underlinePlans.first(where: { $0.key == key }) {
            plan = kept.plan
        } else {
            #if DEBUG
            madeNow = true
            Self.lastPlanStepForTesting = 0
            Self.lastPlanGuardedForTesting = false
            #endif
            plan = makePlan(linkUnderline, frame: frame, baseline: baseline, lineBottom: lineBottom, raise: raise,
                            raiseInEms: raiseInEms, near: around(), rows: rows, grid: grid, context: context)
            underlinePlans.insert((key, plan), at: 0)
            if underlinePlans.count > Self.plansKept { underlinePlans.removeLast() }
            #if DEBUG
            Self.underlinePlansMadeForTesting += 1
            #endif
        }
        let band = (plan.band.lowerBound + grid.down)..<(plan.band.upperBound + grid.down)
        #if DEBUG
        if Self.plansRecordedForTesting != nil {
            let left = context.convertToDeviceSpace(CGPoint(x: frame.minX, y: baseline)).x.rounded()
            let right = max(left + 1, context.convertToDeviceSpace(CGPoint(x: frame.maxX, y: baseline)).x.rounded())
            let kept = plan.pieces.map { $0.reduce(0) { $0 + $1.upperBound - $1.lowerBound } } ?? right - left
            let choice = underlineChoice(frame: frame, raiseInEms: raiseInEms, near: around())
            Self.plansRecordedForTesting?.append(PlanRecord(
                look: choice.look, deep: choice.deep,
                step: madeNow ? Self.lastPlanStepForTesting : nil,
                kept: kept, whole: right - left, band: band,
                baselineRow: rows.down(baseline), bottomRow: rows.down(lineBottom),
                guarded: madeNow && Self.lastPlanGuardedForTesting))
        }
        #endif
        // A header's words' line in the words' heavier face, where its rows
        // are the plan's (`makePlan`).
        var underline = linkUnderline
        if case .words(_, _, true) = plan, let heavy = underline.lineFont { underline = underline.with(font: heavy) }
        func userRects(_ pieces: [Range<CGFloat>], rows band: (top: CGFloat, bottom: CGFloat)) -> [CGRect] {
            pieces.map { rows.userRect(x: ($0.lowerBound + grid.x)..<($0.upperBound + grid.x), rows: band) }
        }
        switch plan {
        case .words(nil, _, _):
            Self.drawTextUnderline(underline, x: frame.minX, width: frame.width, baseline: baseline)
        case .words(let pieces?, _, _):
            // AppKit's line, only in the pieces (a row of slack above and
            // below: its own rows decide where it is). None: nothing (an
            // empty clip would clip nothing away).
            guard !pieces.isEmpty else { break }
            context.saveGState()
            context.clip(to: userRects(pieces, rows: (band.lowerBound - 1, band.upperBound + 1)))
            Self.drawTextUnderline(underline, x: frame.minX, width: frame.width, baseline: baseline)
            context.restoreGState()
        case .fill(let pieces, _):
            context.saveGState()
            context.setFillColor(underline.color.cgColor)
            context.fill(userRects(pieces, rows: (band.lowerBound, band.upperBound)))
            context.restoreGState()
        }
        #if DEBUG
        if case .words = plan {
            Self.drawnLinesRecordedForTesting?.append((words: true, rows: band))
        } else {
            Self.drawnLinesRecordedForTesting?.append((words: false, rows: band))
        }
        #endif
    }

    #if DEBUG
    /// Tests and boards only: draw as the release drew — its
    /// branch, decided on Compact's line (the line's bottom less the raise),
    /// and the deep formula's underline at the line's real bottom, whole.
    static var drawsAsReleaseForTesting = false
    /// Tests only: no formula's link underline at all (what else is drawn,
    /// to tell the underline's pixels from the rest).
    static var drawsNoLinkUnderlineForTesting = false
    /// Tests: underline plans made so far (`drawLinkUnderline`): once per
    /// placement, never per draw.
    static var underlinePlansMadeForTesting = 0
    /// Tests: lines read for the ink around a formula (`inkAround`): once
    /// per line per drawing pass, never once per formula on it.
    static var inkLinesReadForTesting = 0
    /// Tests: pictures of formulas read for their ink (`EmInk`): once per
    /// formula (its source, the link's font, its scale), never per placement.
    static var emInksMadeForTesting = 0
    /// Tests: formulas drawn on a device grid for the guard's dark pixels
    /// (`makePlan`'s `drawnPicture`): once per plan, never per draw.
    static var picturesDrawnForTesting = 0
    /// Tests: readings of AppKit's underline rows on a device grid
    /// (`textUnderlineRows`): once per font and grid phase, never per formula.
    static var textUnderlineReadingsForTesting = 0
    /// Tests: when set, `drawLinkUnderline` records each formula's plan
    /// here as it draws it (the ladder checks every zoom and scale on a
    /// context of a few pixels; a drawing test reads each look and step).
    static var plansRecordedForTesting: [PlanRecord]?
    /// Tests: when set, every linked formula's line as drawn, in order —
    /// AppKit's words' line or a filled one, its device rows (as
    /// `PlanRecord.band`).
    static var drawnLinesRecordedForTesting: [(words: Bool, rows: Range<CGFloat>)]?
    /// The step of the last plan made (`PlanRecord.step`).
    static var lastPlanStepForTesting = 0
    /// Tests only (negative controls): the raise floored to whole units
    /// (`underlineChoice`) instead of rounded, and no guard against the
    /// release's line (`makePlan`).
    static var floorsRaiseForTesting = false
    static var skipsReleaseGuardForTesting = false
    /// Tests only (negative control): the islands kept (the window's
    /// `withoutIslands` and the page's skipped).
    static var keepsIslandsForTesting = false
    /// Tests only (negative control): no clip known (`InkAround.clipBottom`
    /// nil): a line past the view's bottom is not moved up into it.
    static var ignoresClipForTesting = false
    /// Tests only (negative control): `EmInk.key` without the em's size
    /// (one zoom's reading handed to the next).
    static var keysInkWithoutSizeForTesting = false
    /// The guard replaced the last plan made (`PlanRecord.guarded`).
    static var lastPlanGuardedForTesting = false

    /// One formula's underline as planned on a device grid: its look, the
    /// device columns it keeps of the formula's, its device rows (down,
    /// absolute) and its line's baseline and bottom rows.
    struct PlanRecord {
        let look: UnderlineLook
        /// Its ink is deep (`UnderlineChoice.deep`).
        let deep: Bool
        /// How the line was cut (nil: a plan made before): 0 at the look's
        /// cuts and the ink in its own rows, 1 at the look's cuts alone, 2
        /// whole (`makePlan`).
        let step: Int?
        let kept: CGFloat
        let whole: CGFloat
        let band: Range<CGFloat>
        let baselineRow: CGFloat
        let bottomRow: CGFloat
        /// The release's line was drawn instead (`makePlan`'s guard).
        var guarded = false
    }

    /// The release's drawing (`drawsAsReleaseForTesting`).
    private func drawAsRelease(_ underline: LinkUnderline, frame: CGRect, baseline: CGFloat, lineBottom: CGFloat,
                               raise: CGFloat) {
        let descender = -underline.font.descender
        if frame.maxY <= baseline + descender && lineBottom - raise - baseline >= floor(descender) {
            Self.drawTextUnderline(underline, x: frame.minX, width: frame.width, baseline: baseline)
            return
        }
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let rows = DeviceRows(context, x: frame.minX)
        let line = Self.releaseLine(underline, frame: frame, lineBottom: lineBottom, rows: rows, context: context)
        context.saveGState()
        context.setFillColor(underline.color.cgColor)
        context.fill(rows.userRect(x: line.columns, rows: (line.rows.lowerBound, line.rows.upperBound)))
        context.restoreGState()
    }
    #endif

    /// The release's line under a formula that left the words'
    /// rows: as thick as the text's underline in whole device rows (rounded
    /// up), its bottom on the line's bottom, across the formula's columns —
    /// device columns and rows (down), absolute. The last resort of the
    /// underline's looks (`UnderlineLook.release`) draws where the release drew.
    private static func releaseLine(_ underline: LinkUnderline, frame: CGRect, lineBottom: CGFloat, rows: DeviceRows,
                                    context: CGContext) -> (columns: Range<CGFloat>, rows: Range<CGFloat>) {
        let bottom = rows.down(lineBottom).rounded()
        let pixels = max(1, ceil(abs(rows.down(lineBottom) - rows.down(lineBottom - underline.font.underlineThickness))
                                 - 0.001))
        let left = context.convertToDeviceSpace(CGPoint(x: frame.minX, y: lineBottom)).x.rounded()
        let right = max(left + 1, context.convertToDeviceSpace(CGPoint(x: frame.maxX, y: lineBottom)).x.rounded())
        return (left..<right, (bottom - pixels)..<bottom)
    }

    /// What a linked formula's underline is drawn as, on the device grid:
    /// device columns and rows relative to the formula's grid corner
    /// (`drawLinkUnderline`'s `grid`), so a scroll draws the same plan.
    /// Never empty: a look keeps at least half the formula's width, or is
    /// drawn whole.
    private enum UnderlinePlan: Equatable {
        /// AppKit's line of the words: whole (nil), or only in `pieces`;
        /// `band`: its rows; `heavy`: drawn in the words' heavier face
        /// (`LinkUnderline.lineFont`), whose line has the same top here.
        case words(pieces: [Range<CGFloat>]?, band: Range<CGFloat>, heavy: Bool)
        /// A line filled on rows `band` in `pieces`.
        case fill(pieces: [Range<CGFloat>], band: Range<CGFloat>)

        var band: Range<CGFloat> {
            switch self {
            case .words(_, let band, _), .fill(_, let band): return band
            }
        }

        /// Its columns (nil: the formula's whole width).
        var pieces: [Range<CGFloat>]? {
            switch self {
            case .words(let pieces, _, _): return pieces
            case .fill(let pieces, _): return pieces
            }
        }
    }

    /// The last plans (a few: one string may be drawn by more than one view).
    private var underlinePlans: [(key: [CGFloat], plan: UnderlinePlan)] = []
    private static let plansKept = 4

    /// Which line a linked formula's underline is: the first of these that
    /// keeps a line over at least half the formula's width, chosen in ems
    /// (`underlineChoice`):
    enum UnderlineLook: Equatable {
        /// The words' line, whole: the formula's ink does not reach it.
        case words
        /// The words' line cut around the formula's ink: what is kept is at
        /// least half its width, no piece under a quarter em (for deep ink
        /// also none beside the ink's body, `UnderlineChoice.deep`).
        case wordsCut
        /// The formula's own line, under its ink, whole: its line (and the
        /// next line's top, when that is its paragraph) holds it.
        case own
        /// Deep ink only: the formula's own line without air, on its room's
        /// last device row, which the ink ends at or above (it may touch
        /// the ink's foot): the release's line under a fraction in a table
        /// cell.
        case ownTight
        /// The last resort, the release's line (its rows): the words'
        /// (`words`: its line holds text and the formula's ink is inside the
        /// text's descent) or the line's bottom; cut around the ink where
        /// half is kept (`cut`, decided in ems as the rest), else whole — a
        /// line that crosses ink beats none.
        case release(words: Bool, cut: Bool)
    }

    /// The context a look is chosen in, in ems of the link's font: the same
    /// at every zoom (font metrics scale with the font; Settings ▸ Spacing's
    /// raise is taken before its whole-point rounding), so one formula keeps
    /// one look in one context. The window reads it off its layout
    /// (`inkAround`), the page off its own (`PrintedFormula.LinkUnderline`).
    struct UnderlineContext: Equatable {
        /// The formula's line holds text (its descent is then in the line):
        /// a word, a space, a list marker — never the line's newline, a hard
        /// break or a table cell's end.
        var holdsText = false
        /// The deepest descent of that text below the baseline.
        var descender: CGFloat = 0
        /// The deepest other formula on the line (its engine box).
        var otherDepth: CGFloat = 0
        /// Settings ▸ Spacing's raise of the line (0: Compact, paper).
        var raise: CGFloat = 0
        /// The next line is the formula's paragraph: the room goes on into
        /// its top, down to its letters.
        var nextIsParagraph = false
        /// Underlined words join the formula on its left / its right on its
        /// line, as it stands (right-to-left text: the words before it in
        /// the text are on its right) — the edges of its line's columns.
        var joinsLeft = false
        var joinsRight = false
    }

    /// A look and where it is cut, in units of the ink (`cuts`: the ink's
    /// columns in the chosen line's rows, two units of air each way; empty
    /// where the look is whole). The device cuts there, and also where ink
    /// lies in the line's own rows (their rounding puts the line a pixel off
    /// its rows in ems), unless that keeps less than half. The page cuts
    /// only where its own ink meets its line: it sets a formula on its
    /// baseline, not centred (`PrintedFormula.LinkUnderline.plan`).
    struct UnderlineChoice: Equatable {
        let look: UnderlineLook
        /// The rows of the line cut (empty: none is), in units an em.
        let rows: Range<Int>
        let cuts: [Range<CGFloat>]
        /// The formula's ink is deep (`EmFont.descenderSized`): its order is
        /// own, own tight on a flat foot, words cut through no glyph's body,
        /// the release's line.
        var deep = false
        /// `.ownTight`'s rows in units an em: the room's last ones (the page
        /// places it there; the window on its row's last device rows).
        var line: Range<Int> = 0..<0
    }

    /// The look of a formula with ink `ink`, whose engine box reaches
    /// `engineDepth` ems below the baseline, in a link set in a font with
    /// metrics `font`, in `context`, with its cuts — in whole units of
    /// `ink.perEm` an em:
    /// 1. `.words`: no ink in the words' rows, which the line's room holds;
    /// 2. `.wordsCut`: their line cut around the ink in those rows (two
    ///    units of air each way, no piece under a quarter em unless it joins
    ///    the words at an edge), when what is kept is at least half of the
    ///    ink's width;
    /// 3. `.own`: under its ink — at least a fifth of the line's thickness
    ///    of air, as thick as the words' line — inside the room;
    /// 4. `.release`: the release's line, cut where that keeps half.
    /// Ink deeper than a descender (`EmFont.descenderSized`) takes
    /// `.own` first, then `.ownTight` (no air, on the room's last rows: the
    /// ink ends at or above them and its foot there is flat, `hasFlatFoot`),
    /// then the words' line — whole or cut, but never through a glyph's body
    /// (`cutsGlyphBody`) — then 4.
    /// The room: the line's depth (its text's descent, its formulas'), the
    /// raise, and where the next line is the paragraph's, that line's
    /// raise and the air above its letters (its ascent less its tallest
    /// letter): the next line's ink only cuts pieces out of a line there
    /// (`makePlan`), it never chooses one.
    static func underlineChoice(ink: EmInk, engineDepth: CGFloat, font: EmFont,
                                context: UnderlineContext) -> UnderlineChoice {
        let unit = CGFloat(ink.perEm)
        func units(_ ems: CGFloat) -> Int { Int((ems * unit - 1e-6).rounded(.up)) }
        let depth = max(context.holdsText ? units(context.descender) : 0, units(context.otherDepth),
                        units(engineDepth), ink.bottom)
        // The raise to the NEAREST unit: Times New Roman's
        // 7.81 units floored to 7 took the unit its bold line needed for
        // `.own` on a last line, and the look fell to AppKit's line
        // through the subscript (`p_n^2`, 300 % 2x: 276 pixels touching).
        #if DEBUG
        let raise = Self.floorsRaiseForTesting ? Int((context.raise * unit + 1e-6).rounded(.down))
            : Int((context.raise * unit).rounded())
        #else
        let raise = Int((context.raise * unit).rounded())
        #endif
        let room = depth + raise + (context.nextIsParagraph ? raise + max(0, font.ascender - font.letterTop) : 0)
        let words = font.words
        let whole = CGFloat(ink.extent.lowerBound)..<CGFloat(ink.extent.upperBound)
        /// The ink's columns in `rows`, two units of air each way.
        func gaps(_ rows: Range<Int>) -> [Range<CGFloat>] {
            ink.spans(in: rows).map { CGFloat($0.lowerBound - 2)..<CGFloat($0.upperBound + 2) }
        }
        /// Whether the line cut at `gaps` keeps half.
        func keepsHalf(_ gaps: [Range<CGFloat>], joins: Bool) -> Bool {
            Self.keepsHalf(pieces(of: whole, cutAt: gaps, shortest: unit / 4, joinsLeft: joins && context.joinsLeft,
                                  joinsRight: joins && context.joinsRight), of: whole)
        }
        let crossing = gaps(words)
        let thickness = max(1, words.count)
        let deep = CGFloat(ink.bottom) > font.descenderSized * unit / CGFloat(EmInk.unitsPerEm)
        func choice(_ look: UnderlineLook, rows: Range<Int> = 0..<0, cuts: [Range<CGFloat>] = [],
                    line: Range<Int> = 0..<0) -> UnderlineChoice {
            UnderlineChoice(look: look, rows: rows, cuts: cuts, deep: deep, line: line)
        }
        if deep {
            // A deep formula's line is its own, lower than the
            // words' (the stepped look); a tight line through scattered feet
            // or the words' line cut beside the body of a digit is no
            // underline.
            if ink.bottom + max(1, thickness / 5) + thickness <= room { return choice(.own) }
            let tight = (room - thickness)..<room
            if ink.bottom <= room, Self.hasFlatFoot(ink, in: tight) { return choice(.ownTight, line: tight) }
            if words.upperBound <= room, keepsHalf(crossing, joins: true), !Self.cutsGlyphBody(rows: words, ink: ink) {
                return crossing.isEmpty ? choice(.words) : choice(.wordsCut, rows: words, cuts: crossing)
            }
        } else {
            if words.upperBound <= room {
                if crossing.isEmpty { return choice(.words) }
                if keepsHalf(crossing, joins: true) { return choice(.wordsCut, rows: words, cuts: crossing) }
            }
            if ink.bottom + max(1, thickness / 5) + thickness <= room { return choice(.own) }
        }
        if context.holdsText && ink.bottom <= units(context.descender) {
            let cut = !crossing.isEmpty && keepsHalf(crossing, joins: true)
            return choice(.release(words: true, cut: cut), rows: cut ? words : 0..<0, cuts: cut ? crossing : [])
        }
        // The line's bottom: Compact's depth, lowered by the raise.
        let bottom = depth + raise
        let rows = (bottom - thickness)..<bottom
        let line = gaps(rows)
        let cut = !line.isEmpty && keepsHalf(line, joins: false)
        return choice(.release(words: false, cut: cut), rows: cut ? rows : 0..<0, cuts: cut ? line : [])
    }

    /// Whether deep ink may take its own line tight on `band`, the room's
    /// last rows: the band
    /// holds no ink, or the ink there covers at least half of its width —
    /// a flat foot (a fraction's denominator ends on the 2's base stroke,
    /// 0.78-0.81 of the width in the pinned fonts; a bare Σ on its foot,
    /// 0.93), which a line merged into reads as that foot underlined: the
    /// release's look of ½ in a table cell. Feet that only dot the band (Σ's
    /// limits, ∫'s tail, lim's n: at most 0.24) would be run through by a
    /// line there, one glyph after another: those formulas go on to the
    /// words' line (`cutsGlyphBody`) or the release's.
    static func hasFlatFoot(_ ink: EmInk, in band: Range<Int>) -> Bool {
        var columns = IndexSet()
        for span in ink.spans(in: band) { columns.insert(integersIn: span) }
        return columns.isEmpty || columns.count * 2 >= max(1, ink.extent.count)
    }

    /// Whether the words' underline rows `words` run through the body of a
    /// glyph of deep ink: a
    /// glyph (ink connected across neighbouring rows, corners included)
    /// that has ink in those rows and reaches below them by more than a
    /// quarter of its own height. The words' line cut around such a glyph
    /// leaves its pieces beside the glyph's body, between its top and its
    /// foot (the stub at the middle of ½'s 2): a line through the formula,
    /// not under it (½ 0.43, lim_n 0.43, ∫ 0.27 at least). A glyph whose
    /// foot only dips through them (Σ's lower bar 0.17, Σ with limits 0.12
    /// at most) is underlined as text is at a descender: the line passes
    /// under its body and is cut only at its foot. Glyphs wholly below
    /// the rows cut the line only where they lie under at least half the
    /// formula's width: the line then runs between two parts of the
    /// formula (a tall fraction's bar and its denominator), not under it.
    static func cutsGlyphBody(rows words: Range<Int>, ink: EmInk) -> Bool {
        // One node per inked span, row by row; spans in neighbouring rows
        // that touch (corners included) are one glyph, joined by union-find.
        var nodes: [(row: Int, span: Range<Int>)] = []
        var nodesOfRow: [Int: Range<Int>] = [:]
        for row in ink.rows.keys.sorted() {
            let first = nodes.count
            for span in ink.rows[row] ?? [] { nodes.append((row, span)) }
            nodesOfRow[row] = first..<nodes.count
        }
        var parent = Array(nodes.indices)
        func glyph(_ node: Int) -> Int {
            var node = node
            while parent[node] != node {
                parent[node] = parent[parent[node]]
                node = parent[node]
            }
            return node
        }
        for (index, node) in nodes.enumerated() {
            for next in nodesOfRow[node.row + 1] ?? 0..<0
            where nodes[next].span.lowerBound <= node.span.upperBound && node.span.lowerBound <= nodes[next].span.upperBound {
                let a = glyph(index), b = glyph(next)
                if a != b { parent[a] = b }
            }
        }
        var top: [Int: Int] = [:], bottom: [Int: Int] = [:], inWords = Set<Int>()
        for (index, node) in nodes.enumerated() {
            let root = glyph(index)
            top[root] = min(top[root] ?? node.row, node.row)
            bottom[root] = max(bottom[root] ?? node.row + 1, node.row + 1)
            if words.contains(node.row) { inWords.insert(root) }
        }
        var below = IndexSet()
        for (index, node) in nodes.enumerated() where (top[glyph(index)] ?? Int.min) >= words.upperBound {
            below.insert(integersIn: node.span)
        }
        if below.count * 2 >= max(1, ink.extent.count) { return true }
        return inWords.contains { root in
            guard let top = top[root], let bottom = bottom[root] else { return false }
            return (bottom - words.upperBound) * 4 > bottom - top
        }
    }

    /// `whole` without `gaps`: a piece shorter than `shortest` left out,
    /// unless it is at an edge where it joins the words' line
    /// (`joinsLeft`: the lower end, `joinsRight`: the upper).
    static func pieces(of whole: Range<CGFloat>, cutAt gaps: [Range<CGFloat>], shortest: CGFloat,
                       joinsLeft: Bool, joinsRight: Bool) -> [Range<CGFloat>] {
        var pieces = [whole]
        for gap in gaps where gap.overlaps(whole) {
            pieces = pieces.flatMap { piece -> [Range<CGFloat>] in
                guard piece.overlaps(gap) else { return [piece] }
                return [piece.lowerBound..<max(piece.lowerBound, gap.lowerBound),
                        min(piece.upperBound, gap.upperBound)..<piece.upperBound].filter { !$0.isEmpty }
            }
        }
        return pieces.filter { piece in
            piece.upperBound - piece.lowerBound >= shortest
                || (piece.lowerBound == whole.lowerBound && joinsLeft)
                || (piece.upperBound == whole.upperBound && joinsRight)
        }
    }

    /// Whether `pieces` cover at least half of `whole` (rule A), counting
    /// only their columns inside `counted` (default: `whole`).
    static func keepsHalf(_ pieces: [Range<CGFloat>], of whole: Range<CGFloat>,
                          counting counted: Range<CGFloat>? = nil) -> Bool {
        #if DEBUG
        if allowsLessThanHalfForTesting { return true }
        #endif
        let counted = counted ?? whole
        let kept = pieces.reduce(0) {
            $0 + max(0, min($1.upperBound, counted.upperBound) - max($1.lowerBound, counted.lowerBound))
        }
        return kept * 2 >= whole.upperBound - whole.lowerBound
    }

    #if DEBUG
    /// The control of rule A (tests only): any piece kept counts as half.
    static var allowsLessThanHalfForTesting = false
    #endif

    /// The look of this formula laid out at `frame`, among `near`, on a
    /// line Settings ▸ Spacing raised by `raiseInEms`, with its cuts (no
    /// ink, or no metrics: the words' line, whole).
    func underlineChoice(frame: CGRect, raiseInEms: CGFloat, near: InkAround) -> UnderlineChoice {
        guard let linkUnderline, let formula = emFormula(laidOut: frame.size),
              let font = Self.emFont(of: linkUnderline) else { return UnderlineChoice(look: .words, rows: 0..<0, cuts: []) }
        return Self.underlineChoice(ink: formula.ink, engineDepth: formula.depth, font: font,
                                    context: context(near, raiseInEms: raiseInEms))
    }

    #if DEBUG
    /// `underlineChoice`'s look alone, for the tests (`linkUnderlineLooks`);
    /// the drawing and the page read the choice with its cuts.
    func underlineLook(frame: CGRect, baseline: CGFloat, raiseInEms: CGFloat, near: InkAround) -> UnderlineLook {
        underlineChoice(frame: frame, raiseInEms: raiseInEms, near: near).look
    }
    #endif

    /// `near` in ems of the link's font, with the raise.
    private func context(_ near: InkAround, raiseInEms: CGFloat) -> UnderlineContext {
        let em = max(linkUnderline?.font.pointSize ?? 1, 1)
        return UnderlineContext(holdsText: near.lineHoldsText, descender: near.textDescender / em,
                                otherDepth: near.otherDepth / em, raise: raiseInEms,
                                nextIsParagraph: near.nextTakesUnderline, joinsLeft: near.underlinedLeft,
                                joinsRight: near.underlinedRight)
    }

    /// How far below the baseline the engine's box of this formula reaches
    /// when laid out `size` big, in points: `bounds(for:)` centres that box
    /// on the cap height, so this scales with the font (the image around it
    /// is whole points, which does not).
    func engineDepth(laidOut size: CGSize) -> CGFloat {
        guard let image, image.size.width > 0 else { return 0 }
        return (alignment.height * size.width / image.size.width - capHeight) / 2
    }

    /// The look on the device grid of `context` (`rows`; `grid`: the
    /// formula's grid corner): the chosen line, placed — the ink in its
    /// device rows and the next line's only cut pieces out of it (a column
    /// of air each way, no piece under a quarter em but at an edge that
    /// joins the words); whether it is cut at all, the look decided in ems.
    /// Also:
    /// - a piece of a line cut at the formula's ink with its own ink on both
    ///   sides and below it (an island inside a Σ) is left out; where less
    ///   than half is then left, the formula's own line under its ink, where
    ///   its line's room holds it, else the release's line;
    /// - a header's heavier line (`LinkUnderline.lineFont`) grows down from
    ///   the regular line's top where the view's clip leaves the rows;
    /// - the ink is read as drawn: its smoothed edge half a device row and
    ///   column past the reading, never past the picture's box (`smoothing`,
    ///   `boxRows`);
    /// - a guard: where the line lies on more of the formula's ink than the
    ///   release's line would here (`inkMet`, either reading, a
    ///   device pixel of slack), runs along more of its strokes' edges
    ///   (`inkAlong`), or, uncut, touches more of it (`inkTouched`), the
    ///   release's line — or, where the view's clip takes that line, the
    ///   same line moved up inside the clip — is drawn instead.
    private func makePlan(_ underline: LinkUnderline, frame: CGRect, baseline: CGFloat, lineBottom: CGFloat,
                          raise: CGFloat, raiseInEms: CGFloat, near: InkAround, rows: DeviceRows,
                          grid: (x: CGFloat, down: CGFloat), context: CGContext) -> UnderlinePlan {
        let point = abs(rows.down(baseline + 1) - rows.down(baseline))
        func column(_ x: CGFloat) -> CGFloat { context.convertToDeviceSpace(CGPoint(x: x, y: baseline)).x }
        let left = column(frame.minX).rounded(), right = max(left + 1, column(frame.maxX).rounded())
        let whole = left..<right
        /// The formula's box on the device, every column it touches: what a
        /// kept half is counted against, counting only the columns the
        /// formula covers whole (`inner`) — a reader's count: the nearest
        /// columns kept exactly half of `whole`, a column less than half of
        /// the box, and a line's column the formula covers in part is faint.
        let box = column(frame.minX).rounded(.down)..<max(column(frame.minX).rounded(.down) + 1,
                                                           column(frame.maxX).rounded(.up))
        let inner = column(frame.minX).rounded(.up)..<max(column(frame.minX).rounded(.up),
                                                           column(frame.maxX).rounded(.down))
        let shortest = (underline.font.pointSize * point / 4).rounded()
        func relative(_ pieces: [Range<CGFloat>]) -> [Range<CGFloat>] {
            pieces.map { ($0.lowerBound - grid.x)..<($0.upperBound - grid.x) }
        }
        func relative(_ band: Range<CGFloat>) -> Range<CGFloat> {
            (band.lowerBound - grid.down)..<(band.upperBound - grid.down)
        }
        let ink = emInk(laidOut: frame.size)
        let choice = underlineChoice(frame: frame, raiseInEms: raiseInEms, near: near)
        /// The look's cuts: the ink this picture holds in the rows the look
        /// cuts in ems (the reference's rows; at a small size the engine
        /// sets a nested script larger), two units of air each way, on the
        /// device's nearest columns.
        let cuts: [Range<CGFloat>] = ink.map { ink in
            let unit = underline.font.pointSize / CGFloat(ink.perEm)
            let factor = CGFloat(ink.perEm) / CGFloat(EmInk.unitsPerEm)
            let rows = Int((CGFloat(choice.rows.lowerBound) * factor).rounded(.down))
                ..< Int((CGFloat(choice.rows.upperBound) * factor).rounded(.up))
            return ink.spans(in: rows).map { span in
                let ends = [column(frame.minX + (CGFloat(span.lowerBound) - 2 * factor) * unit),
                            column(frame.minX + (CGFloat(span.upperBound) + 2 * factor) * unit)]
                return ends.min()!.rounded()..<ends.max()!.rounded()
            }
        } ?? []
        /// The line's columns: `whole` cut at the look's cuts and at `gaps`
        /// (ink in its own device rows, which the grid's rounding can put a
        /// row off the look's); where that keeps less than half, at the
        /// look's cuts alone; nil where even that does (a line cut at the
        /// ink keeps less than half: its own row or the release's line, never
        /// the whole line across the ink).
        func kept(cutAt gaps: [Range<CGFloat>], joins: Bool, lookCuts: Bool = true,
                  accepts: ([Range<CGFloat>]) -> Bool = { _ in true }) -> [Range<CGFloat>]? {
            func cut(_ gaps: [Range<CGFloat>]) -> [Range<CGFloat>] {
                Self.pieces(of: whole, cutAt: gaps, shortest: shortest, joinsLeft: joins && near.underlinedLeft,
                            joinsRight: joins && near.underlinedRight)
            }
            let candidates = lookCuts ? [cut(cuts + gaps), cut(cuts)] : [cut(gaps)]
            let step = candidates.indices.first { index in
                Self.keepsHalf(candidates[index], of: box, counting: inner) && (index == 0 || accepts(candidates[index]))
            }
            #if DEBUG
            Self.lastPlanStepForTesting = step ?? candidates.count
            #endif
            return step.map { candidates[$0] }
        }
        /// Device rows the drawn picture's edge spreads over (its smoothing):
        /// the window draws a formula's ink about half a row past where the
        /// reading puts it (measured: Optima ½ at 80 % 2x ended 0.8 into a
        /// row, its smoothed foot reached the next, and an own row placed
        /// by the bare reading touched it; a cut by the rows' middles left a
        /// pixel of j's tail on the line) — never past the picture's box,
        /// which nothing of it is drawn beyond.
        let smoothing: CGFloat = 0.5
        /// The picture's box in device rows (down): the reading counts whole
        /// units, which round its edges out — ½'s foot on its box's bottom
        /// read a unit lower, in the next device row, where the release's
        /// line lay clear of it (measured: Palatino 100 % 1x).
        let boxRows = [rows.down(frame.minY), rows.down(frame.maxY)].sorted()
        /// The formula's ink in device rows (down) from `top` to `bottom`
        /// (inside its box), and as drawn `spread` rows past them (inside
        /// its box too): its unit rows whose middle lies there (`slivers`:
        /// every unit row that reaches there), on the device columns they
        /// cover — spread as wide — `air` columns more each way (a column
        /// of air the smoothing does not fill: j's tail reached the line's
        /// next column at 150 % 2x in Helvetica Neue).
        func inkColumns(from top: CGFloat, to bottom: CGFloat, air: CGFloat, slivers: Bool = false,
                        spread: CGFloat = 0) -> [Range<CGFloat>] {
            let inside = max(top, boxRows[0])..<max(max(top, boxRows[0]), min(bottom, boxRows[1]))
            guard let ink, !inside.isEmpty else { return [] }
            let unit = underline.font.pointSize / CGFloat(ink.perEm)
            let depths = [max(inside.lowerBound - spread, boxRows[0]), min(inside.upperBound + spread, boxRows[1])]
                .map { rows.y(down: $0) - baseline }
            let units = slivers
                ? Int((depths.min()! / unit).rounded(.down))..<Int((depths.max()! / unit).rounded(.up))
                : EmInk.rows(from: depths.min()! / unit, to: depths.max()! / unit)
            return ink.spans(in: units).map { span in
                let ends = [column(frame.minX + CGFloat(span.lowerBound) * unit),
                            column(frame.minX + CGFloat(span.upperBound) * unit)]
                return ((ends.min()! - spread).rounded(.down) - air)..<((ends.max()! + spread).rounded(.up) + air)
            }
        }
        /// The formula's ink in device rows `band`, as drawn (`smoothing`,
        /// every sliver), a column of air each way: where a line in `band`
        /// is cut.
        func inkGaps(in band: Range<CGFloat>) -> [Range<CGFloat>] {
            inkColumns(from: band.lowerBound, to: band.upperBound, air: 1, slivers: true, spread: smoothing)
        }
        /// Where the view clips what is drawn, on the device: its first row
        /// past it (`InkAround.clipBottom`, rows down; none: no clip known).
        let clipRow = near.clipBottom.map { rows.down($0).rounded(.down) } ?? .infinity
        /// The room's end on the device: the last device row the line may
        /// take, exclusive — the line's bottom, or the next line's where that
        /// line is the paragraph's; never past the clip.
        let lastRow = min(clipRow,
                          rows.down(near.nextTakesUnderline ? near.nextBottom ?? lineBottom : lineBottom).rounded(.down))
        /// Device rows a line in `font` is thick (whole rows, rounded up).
        func pixels(_ font: NSFont) -> CGFloat { max(1, ceil(font.underlineThickness * point - 0.001)) }
        /// Whether `band` may grow `extra` rows down: the clip leaves them,
        /// and the formula's ink neither lies in them nor touches them (the
        /// release drew the regular line; a thicker one grown along a
        /// formula's foot touched more of it).
        func grows(_ band: Range<CGFloat>, by extra: CGFloat) -> Bool {
            extra > 0 && band.upperBound + extra <= clipRow
                && inkColumns(from: band.upperBound - 1, to: band.upperBound + extra + 1, air: 1, slivers: true,
                              spread: smoothing).isEmpty
        }
        /// `band` as thick as a header's heavier line (`lineFont`), grown
        /// down where it may (`grows`); else as it is.
        func heavier(_ band: Range<CGFloat>) -> Range<CGFloat> {
            guard let heavy = underline.lineFont else { return band }
            let extra = pixels(heavy) - pixels(underline.font)
            return grows(band, by: extra) ? band.lowerBound..<(band.upperBound + extra) : band
        }
        /// `pieces` without the islands: a piece between two cuts
        /// at the formula's own ink (none at an edge of its columns) with its
        /// own ink below `band` under at least a quarter of it is left out.
        /// nil: less than half the formula's width is left.
        func withoutIslands(_ pieces: [Range<CGFloat>], under band: Range<CGFloat>) -> [Range<CGFloat>]? {
            func inside(_ piece: Range<CGFloat>) -> Bool {
                piece.lowerBound > whole.lowerBound && piece.upperBound < whole.upperBound
            }
            guard let ink, pieces.contains(where: inside) else { return pieces }
            #if DEBUG
            if Self.keepsIslandsForTesting { return pieces }
            #endif
            let unit = underline.font.pointSize / CGFloat(ink.perEm)
            let below = inkColumns(from: band.upperBound, to: rows.down(baseline + CGFloat(ink.bottom) * unit), air: 0)
            let left = pieces.filter { piece in
                !inside(piece) || Self.covered(piece, by: below) < max(1, (piece.upperBound - piece.lowerBound) / 4)
            }
            guard left.count != pieces.count else { return pieces }
            return Self.keepsHalf(left, of: box, counting: inner) ? left : nil
        }
        /// The device pixels of `pieces` in device rows `band` on the
        /// formula's ink (`margin` 0), or on it or beside it (`margin` 1: a
        /// row and a column each way) — a sliver of ink in a row counted (a
        /// reader sees the faint edge of a foot under a line); `smoothed`:
        /// the ink half a device row taller each way (the picture is drawn
        /// smoothed: the edge of a "2" lies a row under its reading).
        func inkCount(_ pieces: [Range<CGFloat>], in band: Range<CGFloat>, margin: CGFloat,
                      smoothed: Bool = false) -> CGFloat {
            var met: CGFloat = 0, row = band.lowerBound
            let spread: CGFloat = smoothed ? smoothing : 0
            while row < band.upperBound {
                let here = inkColumns(from: row - margin, to: row + 1 + margin, air: margin, slivers: true,
                                      spread: spread)
                met += pieces.reduce(0) { $0 + Self.covered($1, by: here) }
                row += 1
            }
            return met
        }
        func absolute(_ plan: UnderlinePlan) -> (pieces: [Range<CGFloat>], band: Range<CGFloat>) {
            ((plan.pieces ?? relative([whole])).map { ($0.lowerBound + grid.x)..<($0.upperBound + grid.x) },
             (plan.band.lowerBound + grid.down)..<(plan.band.upperBound + grid.down))
        }
        /// The readings of whole lines taken in this plan, each line read
        /// once: the cut, the own line and the guard compare the same lines
        /// (the release's above all).
        enum Reading { case met, metSmoothed, touched, along, drawn }
        var readings: [(plan: UnderlinePlan, reading: Reading, value: CGFloat)] = []
        /// The release's line here (`asRelease`), made once.
        var releasePlan: UnderlinePlan?
        func read(_ reading: Reading, of plan: UnderlinePlan, _ measure: () -> CGFloat) -> CGFloat {
            if let kept = readings.first(where: { $0.reading == reading && $0.plan == plan }) { return kept.value }
            let value = measure()
            readings.append((plan, reading, value))
            return value
        }
        /// The device pixels of `plan` on the formula's ink (`smoothed`:
        /// `inkCount`).
        func inkMet(by plan: UnderlinePlan, smoothed: Bool = false) -> CGFloat {
            read(smoothed ? .metSmoothed : .met, of: plan) {
                let placed = absolute(plan)
                return inkCount(placed.pieces, in: placed.band, margin: 0, smoothed: smoothed)
            }
        }
        /// The formula as this device draws it (for the guard): the
        /// alpha of every device pixel of its box, the picture drawn once
        /// per plan through the context's own transform (its grid phase, its
        /// smoothing) into a bitmap of just those pixels.
        var drawnInk: (x0: Int, y0: Int, width: Int, height: Int, alpha: [UInt8])?
        var drawnInkRead = false
        func drawnPicture() -> (x0: Int, y0: Int, width: Int, height: Int, alpha: [UInt8])? {
            if drawnInkRead { return drawnInk }
            drawnInkRead = true
            let box = context.convertToDeviceSpace(frame).standardized
            let x0 = Int(box.minX.rounded(.down)), y0 = Int(box.minY.rounded(.down))
            let width = Int(box.maxX.rounded(.up)) - x0, height = Int(box.maxY.rounded(.up)) - y0
            guard let image, width > 0, height > 0, width * height <= 4_000_000,
                  let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            bitmap.interpolationQuality = context.interpolationQuality
            bitmap.translateBy(x: CGFloat(-x0), y: CGFloat(-y0))
            bitmap.concatenate(context.userSpaceToDeviceSpaceTransform)
            // As flipped as the view's own context: the picture lands on the
            // device pixels it is drawn on there (indexed by device row).
            let flipped = NSGraphicsContext.current?.isFlipped ?? true
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: flipped)
            image.draw(in: frame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            #if DEBUG
            Self.picturesDrawnForTesting += 1
            #endif
            drawnInk = (x0, y0, width, height, (0..<(width * height)).map { pixels[$0 * 4 + 3] })
            return drawnInk
        }
        /// The device pixels of `plan` the formula's drawn ink covers at
        /// least three eighths of (alpha 96 of 255): the pixels under the
        /// line that read as ink, dark (the readings above take
        /// every sliver and every partly covered column, so a line over the
        /// thin serif under p's stem, split between two device rows and dark
        /// in neither, counted as much as one through the stem — p_n² in a
        /// bold system link at 80 % 2x kept AppKit's line through the
        /// subscript, on two more dark pixels than the release's line).
        func inkDrawn(by plan: UnderlinePlan) -> CGFloat {
            read(.drawn, of: plan) { darkPixels(of: plan) }
        }
        func darkPixels(of plan: UnderlinePlan) -> CGFloat {
            guard let drawn = drawnPicture() else { return 0 }
            let placed = absolute(plan)
            var dark: CGFloat = 0, row = placed.band.lowerBound
            while row < placed.band.upperBound {
                // Device row `row` (down) is the pixel row at device y
                // `row` (y down) or `-row - 1` (y up); memory rows run down.
                let line = drawn.y0 + drawn.height - 1 - (rows.sign > 0 ? Int(row) : -Int(row) - 1)
                if line >= 0, line < drawn.height {
                    for piece in placed.pieces {
                        for x in Int(piece.lowerBound)..<max(Int(piece.lowerBound), Int(piece.upperBound)) {
                            let at = x - drawn.x0
                            if at >= 0, at < drawn.width, drawn.alpha[line * drawn.width + at] >= 96 { dark += 1 }
                        }
                    }
                }
                row += 1
            }
            return dark
        }
        /// The device pixels of `pieces` in `band` on the formula's ink or
        /// beside it.
        func inkTouched(_ pieces: [Range<CGFloat>], in band: Range<CGFloat>) -> CGFloat {
            inkCount(pieces, in: band, margin: 1)
        }
        func inkTouched(by plan: UnderlinePlan) -> CGFloat {
            read(.touched, of: plan) {
                let placed = absolute(plan)
                return inkTouched(placed.pieces, in: placed.band)
            }
        }
        /// The device pixels of `plan` with the formula's ink right above or
        /// below them, as drawn (a sliver counted, `smoothing`): a line along
        /// a stroke's edge (measured: Palatino's Σ_i at 90 % 2x took the
        /// words' line in the one clear row between Σ's bar and the i, the
        /// bar's smoothed edge right above it).
        func inkAlong(by plan: UnderlinePlan) -> CGFloat {
            read(.along, of: plan) {
                let placed = absolute(plan)
                var along: CGFloat = 0, row = placed.band.lowerBound
                while row < placed.band.upperBound {
                    let near = inkColumns(from: row - 1, to: row, air: 0, slivers: true, spread: smoothing)
                        + inkColumns(from: row + 1, to: row + 2, air: 0, slivers: true, spread: smoothing)
                    along += placed.pieces.reduce(0) { $0 + Self.covered($1, by: near) }
                    row += 1
                }
                return along
            }
        }
        /// The formula's own line under its ink — at least a fifth of the
        /// line's thickness of air, placed among the ink beside and below —,
        /// and the device row its lowest ink ends in.
        func ownRow() -> (band: Range<CGFloat>, gaps: [Range<CGFloat>], lowest: CGFloat)? {
            guard let ink, let font = Self.emFont(of: underline) else { return nil }
            var near = near
            near.readPendingInk()
            let unit = underline.font.pointSize / CGFloat(ink.perEm)
            let thickness = max(1, font.words.count)
            let air = max(1, thickness / 2)
            // Under its lowest ink as drawn (the device row its smoothed
            // foot ends in), with air.
            let lowest = (min(rows.down(baseline + CGFloat(ink.bottom) * unit) + smoothing, boxRows[1]) - 0.08)
                .rounded(.up) - 1
            let below = near.topOfInk(below: baseline + CGFloat(ink.bottom) * unit, across: frame.minX..<frame.maxX)
                .map { rows.down($0).rounded(.down) }
            let band = heavier(Self.ownBand(top: rows.down(baseline + CGFloat(ink.bottom + air) * unit).rounded(),
                                            lowestInk: lowest, lastRow: lastRow, pixels: pixels(underline.font),
                                            inkBelow: below))
            // Other ink in its rows (the next line's glyphs, a formula
            // beside it): a gap there, a column of air each way.
            let top = rows.y(down: band.lowerBound - 1), bottom = rows.y(down: band.upperBound + 1)
            let gaps = near.boxes(meeting: min(top, bottom)..<max(top, bottom), across: frame.minX..<frame.maxX).map { box in
                let ends = [column(box.minX), column(box.maxX)]
                return (ends.min()!.rounded(.down) - 1)..<(ends.max()!.rounded(.up) + 1)
            }
            return (band, gaps, lowest)
        }
        /// A filled line on `band`, cut at `gaps` — and at the look's cuts,
        /// where it is the look's line (`lookCuts`; a line the look did not
        /// choose has no cut in ems) —, whole where the cuts keep less than
        /// half (other ink in its rows, the rounding of its columns).
        func fill(_ band: Range<CGFloat>, cutAt gaps: [Range<CGFloat>], lookCuts: Bool = true) -> UnderlinePlan {
            .fill(pieces: relative(kept(cutAt: gaps, joins: false, lookCuts: lookCuts) ?? [whole]), band: relative(band))
        }
        /// A line cut at the formula's own ink, without islands; where that
        /// leaves less than half, its own line under the ink where the room
        /// holds it clear of the ink, else `otherwise`. The look's cuts alone
        /// (ink a device row off the look's rows) only where they touch no
        /// more of the ink than the release's line (measured: a column more
        /// beside a foot the release's line kept clear of); the own line only
        /// where it touches less (a row right under a descender, counted
        /// without its faint edge, where the release's line kept clear).
        func cutAtInk(_ band: Range<CGFloat>, joins: Bool, otherwise: () -> UnderlinePlan,
                      make: ([Range<CGFloat>]) -> UnderlinePlan) -> UnderlinePlan {
            // The release's line here, read once: the ink it touches and
            // lies on (both readings).
            var releaseInk: (touched: CGFloat, met: CGFloat, smoothed: CGFloat)?
            func byRelease() -> (touched: CGFloat, met: CGFloat, smoothed: CGFloat) {
                if let releaseInk { return releaseInk }
                let release = asRelease()
                let read = (inkTouched(by: release), inkMet(by: release), inkMet(by: release, smoothed: true))
                releaseInk = read
                return read
            }
            // The look's cuts alone only where that line touches and lies on
            // no more of the ink than the release's (measured: Helvetica
            // Neue's j at 150 % kept a pixel of its tail on the line).
            if let pieces = kept(cutAt: inkGaps(in: band), joins: joins, accepts: { pieces in
                let release = byRelease()
                return inkTouched(pieces, in: band) <= release.touched
                    && inkCount(pieces, in: band, margin: 0) <= release.met
                    && inkCount(pieces, in: band, margin: 0, smoothed: true) <= release.smoothed
            }), let left = withoutIslands(pieces, under: band) { return make(left) }
            if let own = ownRow(), own.band.lowerBound > own.lowest {
                let line = fill(own.band, cutAt: own.gaps, lookCuts: false)
                if inkTouched(by: line) < byRelease().touched { return line }
            }
            return otherwise()
        }
        /// `band` as it is where it ends inside the view's clip; its rows
        /// inside the clip where the clip takes only a part of it (what the
        /// view shows of the release's line); where the clip takes all of
        /// it, the same line, as thick, moved up inside it. A line with room
        /// below it never moves.
        func clipped(_ band: Range<CGFloat>) -> Range<CGFloat> {
            band.upperBound <= clipRow ? band
                : band.lowerBound < clipRow ? band.lowerBound..<clipRow
                : Self.ownBand(top: band.lowerBound, lowestInk: nil, lastRow: clipRow,
                               pixels: band.upperBound - band.lowerBound)
        }
        /// The release's line, filled at its line's bottom (`cut`: at the ink).
        func release(cut: Bool) -> UnderlinePlan {
            let band = heavier(clipped(Self.releaseLine(underline, frame: frame, lineBottom: lineBottom, rows: rows,
                                                        context: context).rows))
            let uncut = UnderlinePlan.fill(pieces: relative([whole]), band: relative(band))
            guard cut else { return uncut }
            return cutAtInk(band, joins: false, otherwise: asRelease) {
                .fill(pieces: relative($0), band: relative(band))
            }
        }
        /// What the release drew here: AppKit's line where the
        /// formula reached no deeper than the descender and its line held the
        /// text's descent (its rule, on Compact's line), else its line at the
        /// line's bottom, whole — inside the clip, as thick as a header's line
        /// where it may grow. Every fallback and the guard's reference (a
        /// fallback is never worse than the release at its placement).
        /// Made once per plan (`releasePlan`): the cut, the own line and the
        /// guard all compare against it.
        func asRelease() -> UnderlinePlan {
            if let releasePlan { return releasePlan }
            let descender = -underline.font.descender
            let plan = frame.maxY <= baseline + descender && lineBottom - raise - baseline >= floor(descender)
                && Self.textUnderlineRows(underline, x: frame.minX, baseline: baseline, rows: rows,
                                          context: context) != nil ? words(cut: false) : release(cut: false)
            releasePlan = plan
            return plan
        }
        /// The words' line in its own rows, cut where the ink lies in them
        /// (`cut`). Where those rows end past the view's clip (a formula
        /// alone on the last line of its view: its line ends above AppKit's
        /// underline), the line keeps the rows the clip leaves of it; only
        /// where the clip takes all of it, the same line, as thick, moves up
        /// inside the clip as `.own` is kept inside its room (`ownBand`),
        /// filled, cut where the ink lies in its new rows. A line with room
        /// below it inside the view keeps AppKit's rows (the line's bottom
        /// would move the line of a cell, an item, a note). A header's
        /// heavier line
        /// (`lineFont`): AppKit's own where its top is the regular line's,
        /// else filled from that top down; where the clip has no room for
        /// it, the regular line.
        func words(cut: Bool = true) -> UnderlinePlan {
            guard let band = Self.textUnderlineRows(underline, x: frame.minX, baseline: baseline, rows: rows,
                                                    context: context) else {
                return .words(pieces: nil, band: 0..<0, heavy: false)
            }
            guard band.upperBound <= clipRow else {
                let moved = band.lowerBound < clipRow ? band.lowerBound..<clipRow
                    : heavier(Self.ownBand(top: band.lowerBound, lowestInk: nil, lastRow: clipRow,
                                           pixels: band.upperBound - band.lowerBound))
                guard cut else { return .fill(pieces: relative([whole]), band: relative(moved)) }
                return cutAtInk(moved, joins: true, otherwise: asRelease) {
                    .fill(pieces: relative($0), band: relative(moved))
                }
            }
            var drawn = band, heavy = false, filled = false
            if let lineFont = underline.lineFont,
               let rowsOfHeavy = Self.textUnderlineRows(underline.with(font: lineFont), x: frame.minX, baseline: baseline,
                                                        rows: rows, context: context),
               grows(band, by: (rowsOfHeavy.upperBound - rowsOfHeavy.lowerBound) - (band.upperBound - band.lowerBound)) {
                if rowsOfHeavy.lowerBound == band.lowerBound {
                    (drawn, heavy) = (rowsOfHeavy, true)
                } else {
                    let thickness = rowsOfHeavy.upperBound - rowsOfHeavy.lowerBound
                    (drawn, filled) = (band.lowerBound..<(band.lowerBound + thickness), true)
                }
            }
            func make(_ pieces: [Range<CGFloat>]) -> UnderlinePlan {
                if filled { return .fill(pieces: relative(pieces), band: relative(drawn)) }
                return .words(pieces: pieces == [whole] ? nil : relative(pieces), band: relative(drawn), heavy: heavy)
            }
            guard cut else { return make([whole]) }
            return cutAtInk(drawn, joins: true, otherwise: asRelease, make: make)
        }
        let chosen: UnderlinePlan
        switch choice.look {
        case .words, .wordsCut, .release(words: true, cut: true):
            chosen = words()
        case .release(words: true, cut: false):
            chosen = words(cut: false)
        case .release(words: false, let cut):
            chosen = release(cut: cut)
        case .own:
            guard let own = ownRow() else { chosen = words(); break }
            chosen = fill(own.band, cutAt: own.gaps)
        case .ownTight:
            guard let ink else { chosen = words(); break }
            var near = near
            near.readPendingInk()
            let unit = underline.font.pointSize / CGFloat(ink.perEm)
            let pixels = pixels(underline.font)
            // The row's last device rows, as the release drew it there (its
            // line's bottom rounded as the release's line, inside the clip;
            // the room's floored end would put it a row higher, on the
            // descender); where the room goes on into the next line (its
            // paragraph), where the look put it in ems, never past the room.
            let releaseBottom = min(clipRow, Self.releaseLine(underline, frame: frame, lineBottom: lineBottom, rows: rows,
                                                              context: context).rows.upperBound)
            // Never on its ink: at least the row under the device row its
            // foot ends in, inside its box (the look's ems alone put ½'s
            // line on its foot in Palatino at 100 % 1x).
            let foot = (min(rows.down(baseline + CGFloat(ink.bottom) * unit), boxRows[1]) - 0.08).rounded(.up)
            let top = near.nextTakesUnderline
                ? min(max(rows.down(baseline + CGFloat(choice.line.lowerBound) * unit).rounded(), foot), lastRow - pixels)
                : min(max(releaseBottom - pixels, foot), max(lastRow, releaseBottom) - pixels)
            let band = heavier(top..<(top + pixels))
            // Other ink in its rows (the next line's glyphs, a formula
            // beside it): a gap there; its own ink's foot it may touch.
            let user = [rows.y(down: band.lowerBound - 1), rows.y(down: band.upperBound + 1)]
            let gaps = near.boxes(meeting: user.min()!..<user.max()!, across: frame.minX..<frame.maxX).map { box in
                let ends = [column(box.minX), column(box.maxX)]
                return (ends.min()!.rounded(.down) - 1)..<(ends.max()!.rounded(.up) + 1)
            }
            chosen = fill(band, cutAt: gaps)
        }
        // The guard: never on more of the
        // formula's ink than the release's line here, nor along more of its
        // edges, nor (a whole line) touching more of it. The release: AppKit's
        // line where the formula reached no deeper than the descender and
        // its line held the text's descent (its rule, on Compact's line),
        // else its line at the line's bottom; where the clip takes that
        // line, the same line moved up inside it.
        #if DEBUG
        if Self.skipsReleaseGuardForTesting { return chosen }
        #endif
        // (A header's heavier line grows only where no ink lies near it, so
        // the release's line as drawn meets the ink as the release's did.)
        // Counted as read and as drawn smoothed: either reading worse by
        // more than a device pixel is worse (one rounds a foot's edge into
        // the row above the line, the other into the line's row).
        // A line runs along the formula's strokes no more than the release's
        // line (measured: AppKit's line along the foot of a Σ, a cut line
        // along an underbrace, that the release's line kept clear of); a
        // line not cut at the ink (whole: the words', the own line) touches
        // no more of it at all; a cut line's ends lie beside the ink by
        // design. And on no more DARK pixels of it as this device draws it
        // (`inkDrawn`: the picture drawn once, only for a line the readings
        // put near any ink at all).
        //
        // Every count is a sum over the line's device pixels, so a line that
        // lies only on pixels the release's line covers is never worse, nor
        // is one on none of the formula's ink, beside it or along it: those
        // are kept without (more) readings, and every line is read once per
        // plan (`read`) — a table of linked formulas drew a fifth slower
        // with every reading taken anew.
        let reference = asRelease()
        guard chosen != reference else { return chosen }
        let placed = absolute(chosen), theirs = absolute(reference)
        if placed.band.lowerBound >= theirs.band.lowerBound, placed.band.upperBound <= theirs.band.upperBound,
           placed.pieces.allSatisfy({ Self.covered($0, by: theirs.pieces) == $0.upperBound - $0.lowerBound }) {
            return chosen
        }
        let uncut = placed.pieces == [whole]
        let met = inkMet(by: chosen), smoothedMet = inkMet(by: chosen, smoothed: true)
        let along = inkAlong(by: chosen)
        let touched = uncut ? inkTouched(by: chosen) : 0
        guard met > 1 || smoothedMet > 0 || along > 0 || touched > 0 else { return chosen }
        guard met > inkMet(by: reference) + 1 || smoothedMet > inkMet(by: reference, smoothed: true) + 1
                || along > inkAlong(by: reference)
                || (uncut && touched > inkTouched(by: reference))
                || (smoothedMet > 0 && inkDrawn(by: chosen) > inkDrawn(by: reference) + 1)
        else { return chosen }
        #if DEBUG
        Self.lastPlanGuardedForTesting = true
        #endif
        return reference
    }

    /// How many of `piece`'s columns `spans` cover (overlapping spans once).
    static func covered(_ piece: Range<CGFloat>, by spans: [Range<CGFloat>]) -> CGFloat {
        let parts = spans.compactMap { span -> Range<CGFloat>? in
            let lower = max(span.lowerBound, piece.lowerBound), upper = min(span.upperBound, piece.upperBound)
            return upper > lower ? lower..<upper : nil
        }.sorted { $0.lowerBound < $1.lowerBound }
        var total: CGFloat = 0, end = -CGFloat.infinity
        for part in parts where part.upperBound > end {
            total += part.upperBound - max(part.lowerBound, end)
            end = part.upperBound
        }
        return total
    }

    /// The device rows (down) of an underline under a formula's own ink
    /// (`UnderlineLook.own`, decided in ems): `top` is its top snapped
    /// to the grid, `lowestInk` the formula's lowest row of ink (nil: none),
    /// `lastRow` the room's end (exclusive), `pixels`
    /// its thickness, `inkBelow` the row where other ink under it starts
    /// (the next line's glyphs, a formula; nil: none). Where it would touch
    /// the formula's ink (no row of air between), a row down while the room
    /// holds it and it keeps a row of air above the ink below; never past
    /// the room (up into the air if it must, thinner if it must), so the
    /// row's clip never takes it — and at least one row: the look was
    /// decided in ems, the grid only places it, so no zoom loses it. Off a
    /// row of ink, unless the grid's rounding leaves no row of the room
    /// below the ink: then on the room's last row.
    static func ownBand(top: CGFloat, lowestInk: CGFloat?, lastRow: CGFloat, pixels: CGFloat,
                        inkBelow: CGFloat? = nil) -> Range<CGFloat> {
        let clear = lowestInk.map { $0 + 1 } ?? -.infinity
        var row = max(top, clear)
        if row == clear, row + 1 + pixels <= min(lastRow, (inkBelow ?? .infinity) - 1) { row += 1 }
        if row + pixels > lastRow { row = min(max(clear, lastRow - pixels), lastRow - 1) }
        return row..<(row + max(1, min(pixels, lastRow - row)))
    }

    /// A linked formula's ink, in whole units of `perEm` an em of its link's
    /// font: its picture drawn as TextKit draws it, at that
    /// resolution, its line's baseline — where the window centres it on the
    /// cap height (`bottomAboveBaseline`) — on a unit row's edge and its
    /// left edge on a unit column's. The engine places the formula against
    /// that baseline in proportion to the font size (only the whole-point
    /// image around it does not scale), so this is the same reading at every
    /// zoom: what the look is chosen from, and what the device and the page
    /// cut the chosen line at. Read once per formula (`emInk(laidOut:)`).
    struct EmInk: Equatable {
        /// The units an em: 64, fewer for a huge formula (at most four
        /// million pixels).
        static let unitsPerEm = 64
        let perEm: Int
        /// Per unit row (down from the baseline; negative above it): the
        /// inked column spans, from the formula's left edge.
        let rows: [Int: [Range<Int>]]
        /// The columns its ink spans: its width.
        let extent: Range<Int>
        /// One past its lowest inked row: how deep its ink reaches.
        let bottom: Int

        /// Its column spans in unit rows `rows` (down from the baseline).
        /// The rows whose middle lies between depths `top` and `bottom`
        /// (in units, down from the baseline).
        static func rows(from top: CGFloat, to bottom: CGFloat) -> Range<Int> {
            let first = Int((top - 0.5).rounded(.up))
            return first..<max(first, Int((bottom - 0.5).rounded(.up)))
        }

        func spans(in rows: Range<Int>) -> [Range<Int>] {
            guard rows.count < 100_000 else { return [] }
            return rows.flatMap { self.rows[$0] ?? [] }
        }

        /// `image` laid out `size` big, its bottom `bottomAboveBaseline`
        /// points above its line's baseline, read at `perEm` units an em of
        /// `em` points; nil: no ink.
        static func reading(_ image: NSImage, laidOut size: CGSize, bottomAboveBaseline: CGFloat,
                            em: CGFloat, perEm units: Int = unitsPerEm) -> EmInk? {
            guard size.width > 0, size.height > 0, em > 0 else { return nil }
            var perEm = units
            while perEm > 4, size.width * size.height * CGFloat(perEm * perEm) > 4_000_000 * em * em { perEm /= 2 }
            let scale = CGFloat(perEm) / em
            let below = Int((max(0, -bottomAboveBaseline) * scale).rounded(.up)) + 1
            let above = Int((max(0, size.height + bottomAboveBaseline) * scale).rounded(.up)) + 1
            let width = Int((size.width * scale).rounded(.up)) + 1, height = below + above
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                         bytesPerRow: width * 4, space: space,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
                  let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
            // The baseline on the edge between the bitmap's rows `below`
            // (from its bottom) and the one above.
            bitmap.translateBy(x: 0, y: CGFloat(below) + bottomAboveBaseline * scale)
            bitmap.scaleBy(x: scale, y: scale)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: false)
            image.draw(in: CGRect(origin: .zero, size: size), from: .zero, operation: .sourceOver, fraction: 1)
            NSGraphicsContext.restoreGraphicsState()
            #if DEBUG
            FittingMathAttachment.emInksMadeForTesting += 1
            #endif
            var rows: [Int: [Range<Int>]] = [:]
            var left = Int.max, right = Int.min, lowest = Int.min
            // Memory rows run from the top: `above` of them over the baseline.
            for line in 0..<height {
                var start: Int?
                for column in 0...width {
                    let inked = column < width && pixels[line * width * 4 + column * 4 + 3] > 20
                    if inked, start == nil { start = column }
                    if !inked, let first = start {
                        rows[line - above, default: []].append(first..<column)
                        left = min(left, first)
                        right = max(right, column)
                        lowest = max(lowest, line - above)
                        start = nil
                    }
                }
            }
            guard lowest > Int.min else { return nil }
            return EmInk(perEm: perEm, rows: rows, extent: left..<right, bottom: lowest + 1)
        }

        #if DEBUG
        /// This reading in `units` an em, each unit row and column widened
        /// outward (the control of the reading in ems).
        func counted(in units: Int) -> EmInk {
            let factor = CGFloat(units) / CGFloat(perEm)
            func down(_ value: Int) -> Int { Int((CGFloat(value) * factor).rounded(.down)) }
            func up(_ value: Int) -> Int { Int((CGFloat(value) * factor).rounded(.up)) }
            var counted: [Int: [Range<Int>]] = [:]
            for (row, spans) in rows {
                for unitRow in down(row)..<max(down(row) + 1, up(row + 1)) {
                    counted[unitRow, default: []] += spans.map { down($0.lowerBound)..<up($0.upperBound) }
                }
            }
            return EmInk(perEm: units, rows: counted, extent: down(extent.lowerBound)..<up(extent.upperBound),
                         bottom: up(bottom))
        }
        #endif

        /// The reading kept for `key` (a formula's source, the link's font
        /// and size, the cap height it is centred on, its box, its scale),
        /// else `make`'s. Main thread only, as every cache of the link
        /// underline (`emFonts`, `textUnderlineRowsKept`, `UnderlineScratch`):
        /// the window draws there, and so does the page, whose formulas are
        /// placed inside `PrintedFormula.render` (main actor; a print job
        /// asserts it, `PrintedFormula.job`).
        static func kept(_ key: String, make: () -> EmInk?) -> EmInk? {
            if let hit = cache[key] { return hit }
            let made = make()
            if cache.count >= limit { cache.removeAll() }
            cache[key] = .some(made)
            return made
        }

        /// The key of a formula's reading: nil without its source (then it
        /// is read once per attachment). The link's font AND its size: the
        /// picture laid out at a size sits in a box of whole points, so its
        /// ink falls on other units of an em at another zoom — a key without
        /// the size handed one zoom's reading to the next, and a line's cuts
        /// depended on which zoom drew first (measured: f_g in a list item at
        /// 100 % 2x cut a column apart after 70 %). The look
        /// is chosen from the reference in ems (`EmFormula`), the same at
        /// every zoom; this reading only places the line on the device.
        /// The cap height the formula is centred on, the height of the
        /// engine's box it is centred by (`alignmentHeight`, unscaled image
        /// points), its scale.
        static func key(formula: String, font: NSFont, capHeight: CGFloat, alignmentHeight: CGFloat,
                        scale: CGFloat) -> String? {
            guard !formula.isEmpty else { return nil }
            let em = max(font.pointSize, 1)
            #if DEBUG
            let size = FittingMathAttachment.keysInkWithoutSizeForTesting ? "" : "\(Int((em * 1_000).rounded()))"
            #else
            let size = "\(Int((em * 1_000).rounded()))"
            #endif
            return "\(formula)\u{0}\(font.fontName)\u{0}\(size)"
                + "\u{0}\(Int((capHeight / em * 1_000).rounded()))"
                + "\u{0}\(Int((alignmentHeight / em * 1_000).rounded()))\u{0}\(Int((scale * 10_000).rounded()))"
        }

        #if DEBUG
        /// Tests: forget every reading (a test that draws made-up pictures
        /// under a formula's source).
        static func forgetAllForTesting() {
            cache.removeAll()
            EmFormula.forgetAllForTesting()
        }
        #endif

        private static var cache: [String: EmInk?] = [:]
        private static let limit = 512
    }

    /// This formula's reading laid out `size` big (`EmInk`): kept per
    /// formula and size for every attachment of it (`EmInk.key`); one
    /// without its source keeps its own.
    func emInk(laidOut size: CGSize) -> EmInk? {
        guard let linkUnderline, let image, image.size.width > 0 else { return nil }
        #if DEBUG
        if Self.readsInkPerSizeForTesting {
            // The per-size reading: 8 pixels a point at this size, from the
            // laid-out box's whole points, counted back in ems.
            let em = linkUnderline.font.pointSize
            return EmInk.reading(image, laidOut: size, bottomAboveBaseline: bottomAboveBaseline(laidOut: size).rounded(),
                                 em: em, perEm: max(4, Int((8 * em).rounded())))?.counted(in: EmInk.unitsPerEm)
        }
        #endif
        if let own = ownEmInk, own.size == size { return own.ink }
        let scale = size.width / image.size.width
        let read = {
            EmInk.reading(image, laidOut: size, bottomAboveBaseline: self.bottomAboveBaseline(laidOut: size),
                          em: linkUnderline.font.pointSize)
        }
        let ink = EmInk.key(formula: linkUnderline.formula, font: linkUnderline.font, capHeight: capHeight,
                            alignmentHeight: alignment.height, scale: scale).map { EmInk.kept($0, make: read) } ?? read()
        ownEmInk = (size, ink)
        return ink
    }

    /// The last reading (one size: a formula is laid out at one size per
    /// string; a zoom makes new strings).
    private var ownEmInk: (size: CGSize, ink: EmInk?)?


    /// A formula's geometry in ems of its text, read ONCE per formula: its
    /// picture typeset at `size` ems' worth of points
    /// (`Reference`), centred on the cap height as the window centres it,
    /// read at `EmInk.unitsPerEm` units an em; and how far the engine's box
    /// reaches below the baseline. The engine sets the scripts of a nested
    /// formula relatively larger at a small size (`x_{i_{j_k}}`: 1.43 em
    /// wide at 9.8 pt, 1.07 em at 42), so the picture a zoom lays out is no
    /// ground for a look that is the same at every zoom; this one is. The
    /// device and the page still cut at the ink they draw (`makePlan`).
    struct EmFormula: Equatable {
        /// The points an em of the reference: past the sizes where the
        /// engine enlarges scripts.
        static let size: CGFloat = 64
        let ink: EmInk
        /// Ems below the baseline.
        let depth: CGFloat

        /// `image` (typeset at `size` points an em) read with its baseline
        /// where the window centres it on `capHeightPerEm`.
        static func reading(_ image: NSImage, capHeightPerEm: CGFloat) -> EmFormula? {
            let alignment = image.alignmentRect.isEmpty ? CGRect(origin: .zero, size: image.size) : image.alignmentRect
            let capHeight = capHeightPerEm * size
            let lifted = FittingMathAttachment.bottomAboveBaseline(imageSize: image.size, alignment: alignment,
                                                                   capHeight: capHeight, laidOut: image.size)
            guard let ink = EmInk.reading(image, laidOut: image.size, bottomAboveBaseline: lifted, em: size)
            else { return nil }
            return EmFormula(ink: ink, depth: (alignment.height - capHeight) / 2 / size)
        }

        /// `latex`'s reference read for the page, which has no
        /// `MathRendering` (`PrintedFormula.LinkUnderline`): typeset as
        /// `MathRendering.swiftMath` types the window's (`.text`, left), so
        /// the cache shared by both holds one reading whichever side reads
        /// first. Only the picture's coverage is read; it is never drawn, so
        /// its colours are no colour of the page's.
        static func typeset(_ latex: String, sizePerEm: CGFloat, capHeightPerEm: CGFloat) -> EmFormula? {
            MathFormula.render(latex, fontSize: size * sizePerEm, textColor: .black, background: .white,
                               labelMode: .text, textAlignment: .left)
                .flatMap { reading($0.image, capHeightPerEm: capHeightPerEm) }
        }

        /// The key of a formula's reference: its source, the cap height it
        /// is centred on and its size, both in ems of its text (nil: no
        /// source).
        static func key(latex: String, capHeightPerEm: CGFloat, sizePerEm: CGFloat) -> String? {
            guard !latex.isEmpty else { return nil }
            return "\(latex)\u{0}\(Int((capHeightPerEm * 1_000).rounded()))\u{0}\(Int((sizePerEm * 1_000).rounded()))"
        }

        /// The reference kept for `key`, else `make`'s (main thread only, as
        /// `EmInk.kept`).
        static func kept(_ key: String, make: () -> EmFormula?) -> EmFormula? {
            if let hit = cache[key] { return hit }
            let made = make()
            if cache.count >= limit { cache.removeAll() }
            cache[key] = .some(made)
            return made
        }

        #if DEBUG
        static func forgetAllForTesting() {
            cache.removeAll()
        }
        #endif

        private static var cache: [String: EmFormula?] = [:]
        private static let limit = 512
    }

    /// This formula's geometry in ems (`EmFormula`): its reference's, the
    /// same at every zoom; without one, the picture laid out `size` big.
    func emFormula(laidOut size: CGSize) -> EmFormula? {
        let em = max(linkUnderline?.font.pointSize ?? reference?.fontSize ?? 1, 1)
        let picture = { self.emInk(laidOut: size).map { EmFormula(ink: $0, depth: self.engineDepth(laidOut: size) / em) } }
        #if DEBUG
        if Self.readsInkPerSizeForTesting { return picture() }
        #endif
        if let ownEmFormula { return ownEmFormula ?? picture() }
        guard let reference, let key = EmFormula.key(latex: reference.latex, capHeightPerEm: capHeight / em,
                                                     sizePerEm: reference.fontSize / em) else { return picture() }
        let made = EmFormula.kept(key) {
            reference.image(EmFormula.size * reference.fontSize / em)
                .flatMap { EmFormula.reading($0, capHeightPerEm: capHeight / em) }
        }
        ownEmFormula = .some(made)
        return made ?? picture()
    }

    /// The reference reading of this attachment (`.none`: not read yet).
    private var ownEmFormula: EmFormula??

    /// How far the engine's box of this formula reaches below the baseline,
    /// in points, laid out `size` big: its reference's, in ems of its text
    /// (the same at every zoom), else its box laid out.
    func referenceDepth(laidOut size: CGSize) -> CGFloat {
        guard reference != nil, let formula = emFormula(laidOut: size) else { return engineDepth(laidOut: size) }
        return formula.depth * max(linkUnderline?.font.pointSize ?? reference?.fontSize ?? 1, 1)
    }

    #if DEBUG
    /// The control of the reading in ems (tests only): the ink read per
    /// size at 8 pixels a point instead of once per formula in ems.
    static var readsInkPerSizeForTesting = false
    #endif

    /// AppKit's underline of the words, read back on the device grid of
    /// `context` (`rows`) for a line with `baseline`: its device rows (down),
    /// read from a few device columns drawn there — AppKit places it by its
    /// own rounding, per font and scale (no sum of the font's metrics gives
    /// the same rows). Kept per font, style, grid and where the baseline
    /// falls in its device row: a handful per document, never one per formula.
    static func textUnderlineRows(_ underline: LinkUnderline, x: CGFloat, baseline: CGFloat, rows: DeviceRows,
                                  context: CGContext) -> Range<CGFloat>? {
        let point = abs(rows.down(baseline + 1) - rows.down(baseline))
        let start = rows.down(baseline).rounded(.down)
        let x0 = context.convertToDeviceSpace(CGPoint(x: x, y: baseline)).x.rounded(.down)
        let transform = context.userSpaceToDeviceSpaceTransform
        let key = TextUnderlineKey(font: underline.font, style: underline.style,
                                   grid: [rows.down(baseline) - start, transform.a, transform.b, transform.c,
                                          transform.d, rows.sign])
        func placed(_ found: Range<CGFloat>) -> Range<CGFloat> {
            (found.lowerBound + start)..<(found.upperBound + start)
        }
        if let kept = textUnderlineRowsKept[key] { return kept.map(placed) }
        if textUnderlineRowsKept.count >= 256 { textUnderlineRowsKept.removeAll() }
        var found: Range<CGFloat>?
        defer { textUnderlineRowsKept[key] = .some(found) }
        let width = 8, height = Int((underline.font.pointSize * point).rounded(.up)) + 2
        guard point > 0, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        #if DEBUG
        textUnderlineReadingsForTesting += 1
        #endif
        // Device → bitmap: rows down from `start` are the bitmap's rows from
        // its top (its y grows up), columns from `x0`.
        bitmap.concatenate(CGAffineTransform(a: 1, b: 0, c: 0, d: -rows.sign, tx: -x0, ty: CGFloat(height) + start))
        bitmap.concatenate(transform)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        drawTextUnderline(underline, x: x, width: CGFloat(width) / point, baseline: baseline)
        NSGraphicsContext.restoreGraphicsState()
        let inked = (0..<height).filter { pixels[$0 * width * 4 + width / 2 * 4 + 3] > 20 }
        guard let first = inked.first, let last = inked.last else { return nil }
        found = CGFloat(first)..<CGFloat(last + 1)
        return found.map(placed)
    }

    private struct TextUnderlineKey: Hashable {
        let font: NSFont
        let style: Int
        let grid: [CGFloat]
    }
    private static var textUnderlineRowsKept: [TextUnderlineKey: Range<CGFloat>?] = [:]

    /// Device pixel rows of a drawing, counted DOWN the page whatever the
    /// context's orientation: `down(y)` for a y of the flipped text drawing.
    struct DeviceRows {
        let context: CGContext
        /// +1 when the device's y grows down the page, -1 when up.
        let sign: CGFloat

        init(_ context: CGContext, x: CGFloat) {
            self.context = context
            let lower = context.convertToDeviceSpace(CGPoint(x: x, y: 1)).y
            let upper = context.convertToDeviceSpace(CGPoint(x: x, y: 0)).y
            sign = upper < lower ? 1 : -1
        }

        func down(_ y: CGFloat) -> CGFloat { sign * context.convertToDeviceSpace(CGPoint(x: 0, y: y)).y }

        /// The y of the flipped drawing on device row edge `down`.
        func y(down: CGFloat) -> CGFloat {
            let origin = self.down(0), slope = self.down(1) - origin
            return slope == 0 ? 0 : (down - origin) / slope
        }

        /// The user-space rect of device columns `x` and rows `rows` (down).
        func userRect(x: Range<CGFloat>, rows: (top: CGFloat, bottom: CGFloat)) -> CGRect {
            let ys = [sign * rows.top, sign * rows.bottom]
            let device = CGRect(x: x.lowerBound, y: ys.min()!, width: x.upperBound - x.lowerBound,
                                height: abs(rows.bottom - rows.top))
            return context.convertToUserSpace(device).standardized
        }
    }

    /// A text font's metrics in units of `EmInk.unitsPerEm` an em, read once
    /// per font at that many points: AppKit's underline rows of its words
    /// (below the baseline), its ascent and its tallest letter's top (above
    /// it) — the room a line has under a formula is chosen from these.
    struct EmFont: Equatable {
        let words: Range<Int>
        let ascender: Int
        let letterTop: Int
        /// Its descender (AppKit's descent of its lines), whole units deep.
        var descender = 16

        /// How deep a formula's ink may reach, in units an em, and still be
        /// descender-sized — its words' line cut around it as text is at a
        /// "p": the font's
        /// descender, but at least `descenderSizedFloor` of an em. The
        /// descender alone does not tell the formulas apart: they are set in
        /// one math font, the text in many (reference ink bottoms in the
        /// pinned families, regular and bold: p_n^2 13-14, f_g 13-15,
        /// sqrt{x} 11-13, x_{i_{j_k}} 8-10 — lim_n 20-21, sum 23-24, frac12
        /// 30-31, int f 49-51; descenders: system 13.5, Helvetica Neue
        /// 13.6-13.9, Times New Roman 13.8, Georgia 14.0, Optima 17.2), so
        /// the descender alone puts f_g in Times (15) on the deep side.
        var descenderSized: CGFloat {
            max(CGFloat(descender), Self.descenderSizedFloor * CGFloat(EmInk.unitsPerEm))
        }

        /// Between the deepest descender-sized formula of the five pinned
        /// families (15 units) and the shallowest deep one (20).
        static let descenderSizedFloor: CGFloat = 0.27
    }

    private static var emFonts: [String: EmFont?] = [:]

    /// The metrics of `underline`'s font and style (`EmFont`).
    static func emFont(of underline: LinkUnderline) -> EmFont? {
        let key = "\(underline.font.fontName)\u{0}\(underline.style)"
        if let hit = emFonts[key] { return hit }
        if emFonts.count >= 64 { emFonts.removeAll() }
        let perEm = EmInk.unitsPerEm
        var made: EmFont?
        defer { emFonts[key] = .some(made) }
        guard let font = NSFont(descriptor: underline.font.fontDescriptor, size: CGFloat(perEm)),
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let bitmap = CGContext(data: nil, width: 8, height: perEm * 2, bitsPerComponent: 8, bytesPerRow: 8 * 4,
                                     space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let pixels = bitmap.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        // Rows down from the top, the baseline `perEm` of them down.
        bitmap.translateBy(x: 0, y: CGFloat(perEm * 2))
        bitmap.scaleBy(x: 1, y: -1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: bitmap, flipped: true)
        drawTextUnderline(LinkUnderline(font: font, color: .black, style: underline.style), x: 0, width: 8,
                          baseline: CGFloat(perEm))
        NSGraphicsContext.restoreGraphicsState()
        let inked = (0..<(perEm * 2)).filter { pixels[$0 * 8 * 4 + 4 * 4 + 3] > 20 }
        guard let first = inked.first, let last = inked.last else { return nil }
        let letters = Array("bdfhklABDEFHKLT0123456789".utf16)
        var glyphs = [CGGlyph](repeating: 0, count: letters.count)
        CTFontGetGlyphsForCharacters(font, letters, &glyphs, letters.count)
        var boxes = [CGRect](repeating: .zero, count: glyphs.count)
        CTFontGetBoundingRectsForGlyphs(font, .horizontal, glyphs, &boxes, glyphs.count)
        let tallest = boxes.map(\.maxY).max() ?? font.capHeight
        made = EmFont(words: (first - perEm)..<(last + 1 - perEm), ascender: Int(font.ascender.rounded(.down)),
                      letterTop: Int(tallest.rounded(.up)), descender: Int((-font.descender - 1e-6).rounded(.up)))
        return made
    }

    /// AppKit's underline of `width` points of text in `underline.font`,
    /// starting at `x` on `baseline` (flipped drawing coordinates), drawn by
    /// the same layout manager code as the link text's: a scratch stack
    /// (`UnderlineScratch`) laid out once per font, style and colour, its
    /// long underline clipped to the formula's width. Per draw this is one
    /// clip and one glyph's underline — no layout, no allocation.
    private static func drawTextUnderline(_ underline: LinkUnderline, x: CGFloat, width: CGFloat,
                                          baseline: CGFloat) {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        let scratch = UnderlineScratch.scratch(for: underline)
        context.saveGState()
        context.clip(to: CGRect(x: x, y: baseline - 10_000, width: width, height: 20_000))
        scratch.layoutManager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: 1),
                                         at: NSPoint(x: x, y: baseline - scratch.baseline))
        context.restoreGState()
    }

    /// One no-break space in `LinkUnderline`'s font, colour and underline
    /// style, kerned to `width` points, laid out once in its own TextKit 1
    /// stack: the space draws nothing, its underline is AppKit's. Kept per
    /// (font, style, colour) — a handful in a session (body and heading
    /// sizes × zoom × theme) — and dropped wholesale past `limit`. Drawing
    /// runs on the main thread only, so is this cache.
    private final class UnderlineScratch {
        let layoutManager: NSLayoutManager
        /// The space's baseline in its own container.
        let baseline: CGFloat
        private let storage: NSTextStorage

        /// Wider than any line a formula can sit on.
        static let width: CGFloat = 100_000
        static let limit = 64
        private static var cache: [Key: UnderlineScratch] = [:]

        #if DEBUG
        /// Stacks built so far (tests: one per distinct key, never one per
        /// formula or per draw).
        static var builtForTesting = 0
        #endif

        private struct Key: Hashable {
            let font: NSFont
            let style: Int
            let color: NSColor
        }

        static func scratch(for underline: LinkUnderline) -> UnderlineScratch {
            let key = Key(font: underline.font, style: underline.style, color: underline.color)
            if let hit = cache[key] { return hit }
            if cache.count >= limit { cache.removeAll() }
            let made = UnderlineScratch(underline)
            cache[key] = made
            return made
        }

        private init(_ underline: LinkUnderline) {
            let space = "\u{00A0}"
            let advance = (space as NSString).size(withAttributes: [.font: underline.font]).width
            storage = NSTextStorage(string: space, attributes: [
                .font: underline.font, .foregroundColor: underline.color, .underlineStyle: underline.style,
                .kern: Self.width - advance,
            ])
            layoutManager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: CGFloat.greatestFiniteMagnitude,
                                                         height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            baseline = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).minY
                + layoutManager.location(forGlyphAt: 0).y
            #if DEBUG
            Self.builtForTesting += 1
            #endif
        }
    }

    #if DEBUG
    /// Tests: how many underline scratch stacks were built (`UnderlineScratch`).
    static var underlineScratchesBuiltForTesting: Int { UnderlineScratch.builtForTesting }
    #endif

    /// Every linked formula's underline among `glyphRange`, drawn by a
    /// layout manager after its glyphs (`DocumentSelectionLayoutManager`):
    /// `origin` is the text container's origin, as `drawGlyphs` gets it.
    /// An underline that lies under its formula's ink in the top of the
    /// next line is drawn again when only that line is redrawn: AppKit draws
    /// the line before a redrawn rect too (measured: a rect of the next line
    /// alone draws from the formula's line; pinned by
    /// `testAnUnderlineUnderTheInkSurvivesARedrawOfTheNextLine`). Per draw:
    /// the formula's line and the next one's range and rect (the plan's key,
    /// no layout); what its line holds is read only for a new placement,
    /// the glyphs beside and below it only for a new placement of the one
    /// look set among them (`.own`).
    static func drawLinkUnderlines(of layoutManager: NSLayoutManager, forGlyphRange glyphRange: NSRange,
                                   at origin: NSPoint) {
        let lines = LineInk()
        enumerateLinkedFormulaGlyphs(of: layoutManager, forGlyphRange: glyphRange,
                                     at: origin) { formula, frame, baseline, lineBottom, raise, glyph in
            var line = NSRange()
            layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line, withoutAdditionalLayout: true)
            let next = NSMaxRange(line)
            var nextLine = NSRange()
            let nextRect = next < layoutManager.numberOfGlyphs
                ? layoutManager.lineFragmentRect(forGlyphAt: next, effectiveRange: &nextLine, withoutAdditionalLayout: true)
                : .zero
            let key = [CGFloat(glyph), CGFloat(line.location), CGFloat(line.length), CGFloat(nextLine.length),
                       nextRect.minY, nextRect.maxY, CGFloat(layoutManager.numberOfGlyphs), origin.x, origin.y,
                       CGFloat(ObjectIdentifier(layoutManager).hashValue),
                       // The clip (`InkAround.clipBottom`): a view resized
                       // without a new layout moves a clamped line.
                       layoutManager.firstTextView?.bounds.maxY ?? -1]
            formula.drawLinkUnderline(frame: frame, baseline: baseline, lineBottom: lineBottom, raise: raise,
                                      raiseInEms: formula.raiseInEms(of: layoutManager, glyph: glyph),
                                      layoutKey: key, around: {
                inkAround(formulaAt: glyph, frame: frame, baseline: baseline, of: layoutManager, at: origin,
                          lines: lines, deferringInk: true)
            })
        }
    }

    #if DEBUG
    /// Every linked formula of `layoutManager` (laid out at `origin`) with
    /// its box, its underline's look (`underlineLook`) and the context it
    /// was chosen in: what tests check the drawing and the page against,
    /// without a device grid.
    static func linkUnderlineLooks(of layoutManager: NSLayoutManager, at origin: NSPoint)
        -> [(formula: FittingMathAttachment, frame: CGRect, look: UnderlineLook)] {
        linkUnderlineContexts(of: layoutManager, at: origin).map { ($0.formula, $0.frame, $0.look) }
    }

    /// `linkUnderlineLooks`, with each look's context (`UnderlineContext`).
    static func linkUnderlineContexts(of layoutManager: NSLayoutManager, at origin: NSPoint)
        -> [(formula: FittingMathAttachment, frame: CGRect, look: UnderlineLook, context: UnderlineContext)] {
        var found: [(formula: FittingMathAttachment, frame: CGRect, look: UnderlineLook, context: UnderlineContext)] = []
        enumerateLinkedFormulaGlyphs(of: layoutManager, forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs),
                                     at: origin) { formula, frame, baseline, _, _, glyph in
            let near = inkAround(formulaAt: glyph, frame: frame, baseline: baseline, of: layoutManager, at: origin)
            let raise = formula.raiseInEms(of: layoutManager, glyph: glyph)
            found.append((formula, frame, formula.underlineLook(frame: frame, baseline: baseline, raiseInEms: raise, near: near),
                          formula.context(near, raiseInEms: raise)))
        }
        return found
    }
    #endif

    /// How far Settings ▸ Spacing raises this formula's line, in ems of its
    /// link's font, as the spacing makes it before TextKit's whole points:
    /// half of what its line height adds to the line TextKit lays out for
    /// the font (`raiseInEms(multiple:font:)`). 0 in Compact.
    func raiseInEms(of layoutManager: NSLayoutManager, glyph: Int) -> CGFloat {
        guard let font = linkUnderline?.font, let storage = layoutManager.textStorage else { return 0 }
        let index = layoutManager.characterIndexForGlyph(at: glyph)
        guard index < storage.length,
              let style = storage.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
              style.minimumLineHeight > 0,
              let multiple = BodySpacing.comfortable.lineHeightMultiple else { return 0 }
        if let ownRaiseInEms { return ownRaiseInEms }
        let raise = Self.raiseInEms(multiple: multiple, font: font)
        ownRaiseInEms = raise
        return raise
    }

    /// `raiseInEms(of:glyph:)` once read (its font is this attachment's, the
    /// multiple a constant): a draw asks it for every formula, and reading
    /// it makes a font.
    private var ownRaiseInEms: CGFloat?

    /// The raise of a line `multiple` × the size tall, in ems of `font`: half
    /// of what it adds to the line TextKit lays out for the font alone
    /// (`BlockLayout.ContainerSummary.plainLine`, the line `BodyLeading.line`
    /// raises from — one source), read at the size the look's other metrics
    /// are read at (`EmInk.unitsPerEm` points, as `emFont(of:)`). Not the
    /// font's ascender − descender + leading: TextKit's line is taller in
    /// some faces (Palatino 1.30 em against 1.10), and that phantom raise
    /// of 0.15 em gave a formula alone on its line the words' line, below
    /// the line's bottom, where the row's clip took it.
    /// Not at the font's own size: TextKit's line is whole points, so there
    /// its share of an em moves with the zoom (the system face's 1.11 to
    /// 1.26 em between 70 and 300 %), and one formula would take two looks
    /// at two zooms. A raise under a sixteenth of an em counts as none.
    static func raiseInEms(multiple: CGFloat, font: NSFont) -> CGFloat {
        // Read at the reference size: the font's own size is no part of it.
        let key = "\(font.fontName)|\(multiple)" as NSString
        if let cached = raiseCache.object(forKey: key) { return CGFloat(cached.doubleValue) }
        let perEm = CGFloat(EmInk.unitsPerEm)
        let reference = NSFont(descriptor: font.fontDescriptor, size: perEm) ?? font
        let line = BlockLayout.ContainerSummary.plainLine(reference).height / max(reference.pointSize, 1)
        let half = (multiple - line) / 2
        let raise = half >= 1.0 / 16 ? half : 0
        raiseCache.setObject(NSNumber(value: Double(raise)), forKey: key)
        return raise
    }

    /// `raiseInEms(multiple:font:)` per face and multiple: a first
    /// draw reads it once for every linked formula it places, all in a
    /// handful of fonts, and reading it makes a font at the reference size
    /// (that alone cost a document of 2 000 linked formulas 8 % more on its
    /// first draw). NSCache: thread-safe, as `plainLine`'s.
    private static let raiseCache: NSCache<NSString, NSNumber> = {
        let cache = NSCache<NSString, NSNumber>()
        cache.countLimit = 64
        return cache
    }()

    /// The ink around a linked formula (drawing coordinates, flipped): on its
    /// own line beside it (`beside`) and on the next line (`below`) — the
    /// glyphs and the formulas (their boxes) within the font size of its
    /// columns; a code span's chip is background, not ink —, what its line
    /// holds besides it (`lineHoldsText`, `textDescender`, `otherDepth`:
    /// what the look's room is made of, in points), the next line's bottom
    /// (`nextBottom`, nil: none) and whether an underline may lie in its top
    /// (`nextTakesUnderline`: it belongs to the formula's paragraph — a
    /// wrapped line or one after a hard break —, never another paragraph, a
    /// cell, an item).
    struct InkAround {
        struct Ink {
            enum Kind {
                case glyph(CTFont, CGGlyph, CGPoint)
                case formula(CGRect)
            }
            let kind: Kind

            /// Its box (a glyph's outline box; a formula's laid-out box).
            var box: CGRect {
                switch kind {
                case .formula(let frame):
                    return frame
                case .glyph(let font, var glyph, let origin):
                    var bounds = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(font, .horizontal, &glyph, &bounds, 1)
                    return CGRect(x: origin.x + bounds.minX, y: origin.y - bounds.maxY, width: bounds.width,
                                  height: bounds.height)
                }
            }
        }
        var beside: [Ink] = []
        var below: [Ink] = []
        /// `beside` and `below`, when `inkAround` left them for later
        /// (`deferringInk`): read by `readPendingInk()`, nil once read.
        var pendingInk: (() -> (beside: [Ink], below: [Ink]))?
        /// The formula's line holds text (a word, a space, a list marker;
        /// never its newline, a hard break or a cell's end): the text's
        /// descent is in the line.
        var lineHoldsText = false
        /// That text's deepest descent below the baseline, in points.
        var textDescender: CGFloat = 0
        /// How far the other formulas on the line reach below the baseline
        /// (their engine boxes, `engineDepth`), in points.
        var otherDepth: CGFloat = 0
        var nextBottom: CGFloat?
        var nextTakesUnderline = false
        /// Where what the formula's view draws is clipped (flipped y): its
        /// text view's bottom — the bound that holds in every hierarchy (a
        /// text view does not clip to its bounds, and a parent's
        /// `cacheDisplay` draws a subview past its own: measured),
        /// so a line ending past it is lost in the window's rows — or, in a
        /// table cell, the cell's bottom inside its border, where the row's
        /// rule is painted (`paintTableRules`). nil: none known.
        var clipBottom: CGFloat?
        /// The character next to the formula on its line, on its left / its
        /// right as it stands (in right-to-left text the one before it in
        /// the text is on its right), is underlined: the link's words' line
        /// runs on there. Sides, not text order: they are the edges of the
        /// line's columns (`pieces`), as the page's are.
        var underlinedLeft = false
        var underlinedRight = false

        /// Reads `beside` and `below` if `inkAround` left them for later:
        /// only the formula's own line (`.own`) is placed among them, so a
        /// draw reads them for that look alone (with the
        /// line's holds read once per line, `LineInk.holds`, this took the
        /// first draw of 2 000 linked fractions at 2x from 37 % over the
        /// release's to 19 %; a work count pins it,
        /// `testOnlyTheOwnLineReadsTheGlyphsAroundIt`).
        mutating func readPendingInk() {
            guard let pendingInk else { return }
            self.pendingInk = nil
            (beside, below) = pendingInk()
        }

        /// Where the highest ink under `y` starts (flipped: the smallest y
        /// at or below it) among the glyphs' boxes and formulas whose
        /// columns meet `columns`; nil: none. Conservative (a glyph's box,
        /// not its outline): it only bounds a move down of the underline.
        func topOfInk(below y: CGFloat, across columns: Range<CGFloat>) -> CGFloat? {
            (beside + below).map(\.box)
                .filter { !$0.isEmpty && $0.minY >= y && ($0.minX..<$0.maxX).overlaps(columns) }
                .map(\.minY).min()
        }

        /// The boxes of the ink beside and below that meet rows `rows`
        /// (flipped y) in `columns`: where a line in those rows is cut.
        func boxes(meeting rows: Range<CGFloat>, across columns: Range<CGFloat>) -> [CGRect] {
            (beside + below).map(\.box).filter {
                !$0.isEmpty && ($0.minY..<$0.maxY).overlaps(rows) && ($0.minX..<$0.maxX).overlaps(columns)
            }
        }
    }

    /// Every line's ink read in one pass over one layout manager
    /// (`drawLinkUnderlines`), by the line's first glyph: each glyph and
    /// formula of a line with its columns. A line is read once per pass, not
    /// once per formula on it and once more per formula on the line above:
    /// a paragraph of 200 linked fractions at 2x spent 41 ms of a first draw
    /// (77 ms, the release 26) reading the same lines again.
    final class LineInk {
        var lines: [Int: [(glyph: Int, ink: InkAround.Ink, columns: Range<CGFloat>)]] = [:]
        /// What each line holds (`LineHolds`), by its first glyph: read
        /// once per line too, not once per formula on it (every other
        /// formula of the line was looked at again for each one).
        var holds: [Int: LineHolds] = [:]
    }

    /// What a line holds besides ink (`inkAround`): whether it holds text,
    /// that text's deepest descent (points), and every attachment on it by
    /// its character with how far it reaches down — a formula's depth below
    /// the baseline (`referenceDepth`), another attachment's bottom (flipped
    /// y; less the formula's baseline, its depth).
    struct LineHolds {
        enum Reach {
            case depth(CGFloat)
            case bottom(CGFloat)
        }
        var holdsText = false
        var textDescender: CGFloat = 0
        var attachments: [(character: Int, reach: Reach)] = []
    }

    /// Characters that end a line or a paragraph (a newline, a hard break,
    /// a table cell's end): not text of the line (the page does not count
    /// them either).
    static let lineEnds = CharacterSet(charactersIn: "\n\r\u{2028}\u{2029}\u{85}")

    /// What ends a paragraph, as `NSString.paragraphRange` takes it (a hard
    /// break, U+2028, does not).
    static let paragraphEnds = CharacterSet(charactersIn: "\n\r\u{2029}\u{85}")

    /// The ink around glyph `glyph` (a formula laid out at `frame`, on
    /// `baseline`): read from the laid-out lines, no layout, no text stack;
    /// `lines`: the lines already read in this pass (nil: none kept);
    /// `deferringInk`: the glyphs and formulas beside and below are left
    /// for `InkAround.readPendingInk()` (a draw reads them only for the
    /// look that is placed among them).
    static func inkAround(formulaAt glyph: Int, frame: CGRect, baseline: CGFloat, of layoutManager: NSLayoutManager,
                          at origin: NSPoint, lines: LineInk? = nil, deferringInk: Bool = false) -> InkAround {
        var around = InkAround()
        guard let storage = layoutManager.textStorage else { return around }
        let text = storage.string as NSString
        let reach = (frame.minX - frame.height)..<(frame.maxX + frame.height)
        /// What the line holds (`LineHolds`), from its attribute runs:
        /// every character counts, so it is read run by run, not glyph by
        /// glyph.
        func holds(of lineGlyphs: NSRange) -> LineHolds {
            if let kept = lines?.holds[lineGlyphs.location] { return kept }
            var holds = LineHolds()
            let characters = NSIntersectionRange(layoutManager.characterRange(forGlyphRange: lineGlyphs,
                                                                               actualGlyphRange: nil),
                                                 NSRange(location: 0, length: storage.length))
            storage.enumerateAttribute(.attachment, in: characters) { value, run, _ in
                guard value == nil else {
                    for character in run.location..<NSMaxRange(run) {
                        let index = layoutManager.glyphIndexForCharacter(at: character)
                        let size = layoutManager.attachmentSize(forGlyphAt: index)
                        guard size.width > 0 else { continue }
                        if let formula = storage.attribute(.attachment, at: character, effectiveRange: nil)
                            as? FittingMathAttachment {
                            holds.attachments.append((character, .depth(formula.referenceDepth(laidOut: size))))
                        } else {
                            // Another attachment: its box's bottom-left corner.
                            let fragment = layoutManager.lineFragmentRect(forGlyphAt: index, effectiveRange: nil,
                                                                          withoutAdditionalLayout: true)
                            holds.attachments.append((character, .bottom(origin.y + fragment.minY
                                                                         + layoutManager.location(forGlyphAt: index).y)))
                        }
                    }
                    return
                }
                storage.enumerateAttribute(.font, in: run) { font, fontRun, _ in
                    guard let font = font as? NSFont,
                          text.substring(with: fontRun).unicodeScalars.contains(where: { !lineEnds.contains($0) })
                    else { return }
                    holds.textDescender = max(holds.textDescender, -font.descender)
                    holds.holdsText = true
                }
            }
            lines?.holds[lineGlyphs.location] = holds
            return holds
        }
        /// Every glyph (its outline's box) and formula (its box) of a line,
        /// with its columns.
        func read(_ lineGlyphs: NSRange, fragment: CGRect) -> [(glyph: Int, ink: InkAround.Ink, columns: Range<CGFloat>)] {
            #if DEBUG
            FittingMathAttachment.inkLinesReadForTesting += 1
            #endif
            var found: [(glyph: Int, ink: InkAround.Ink, columns: Range<CGFloat>)] = []
            for index in lineGlyphs.location..<NSMaxRange(lineGlyphs) {
                let character = layoutManager.characterIndexForGlyph(at: index)
                guard character < storage.length else { continue }
                let location = layoutManager.location(forGlyphAt: index)
                let x = origin.x + fragment.minX + location.x
                if storage.attribute(.attachment, at: character, effectiveRange: nil) != nil {
                    // An attachment's location is its box's bottom-left corner.
                    let size = layoutManager.attachmentSize(forGlyphAt: index)
                    let bottom = origin.y + fragment.minY + location.y
                    if size.width > 0 {
                        found.append((index, .init(kind: .formula(CGRect(x: x, y: bottom - size.height,
                                                                         width: size.width, height: size.height))),
                                      x..<(x + size.width)))
                    }
                    continue
                }
                guard let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont else { continue }
                var cgGlyph = layoutManager.cgGlyph(at: index)
                var box = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(font, .horizontal, &cgGlyph, &box, 1)
                guard !box.isEmpty else { continue }
                found.append((index, .init(kind: .glyph(font, cgGlyph, CGPoint(x: x, y: origin.y + fragment.minY + location.y))),
                              (x + box.minX)..<(x + box.maxX)))
            }
            return found
        }
        /// The line's ink within the formula's reach (its own glyph left out).
        func ink(of lineGlyphs: NSRange, fragment: CGRect, skipping skipped: Int?) -> [InkAround.Ink] {
            let all = lines?.lines[lineGlyphs.location] ?? read(lineGlyphs, fragment: fragment)
            lines?.lines[lineGlyphs.location] = all
            return all.filter { $0.glyph != skipped && $0.columns.overlaps(reach) }.map(\.ink)
        }
        var line = NSRange()
        let own = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line, withoutAdditionalLayout: true)
        let ownCharacter = layoutManager.characterIndexForGlyph(at: glyph)
        let held = holds(of: line)
        around.lineHoldsText = held.holdsText
        around.textDescender = held.textDescender
        for attachment in held.attachments where attachment.character != ownCharacter {
            switch attachment.reach {
            case .depth(let depth): around.otherDepth = max(around.otherDepth, depth)
            case .bottom(let bottom): around.otherDepth = max(around.otherDepth, bottom - baseline)
            }
        }
        func underlined(_ index: Int) -> Bool {
            guard NSLocationInRange(index, line) else { return false }
            let character = layoutManager.characterIndexForGlyph(at: index)
            return character < storage.length
                && storage.attribute(.underlineStyle, at: character, effectiveRange: nil) != nil
        }
        // Its neighbours in the text, on the side where they stand: in
        // right-to-left text the one before it is on its right.
        for index in [glyph - 1, glyph + 1] where underlined(index) {
            if origin.x + own.minX + layoutManager.location(forGlyphAt: index).x < frame.midX {
                around.underlinedLeft = true
            } else {
                around.underlinedRight = true
            }
        }
        let next = NSMaxRange(line)
        var nextLine = NSRange()
        var nextFragment: CGRect?
        if next < layoutManager.numberOfGlyphs {
            let fragment = layoutManager.lineFragmentRect(forGlyphAt: next, effectiveRange: &nextLine,
                                                          withoutAdditionalLayout: true)
            around.nextBottom = origin.y + fragment.maxY
            // The next line is the formula's paragraph unless a paragraph
            // ends between them: only the rest of the formula's line is
            // looked at (`paragraphRange` read the whole paragraph again
            // for every formula on it: quadratic in a long paragraph).
            let nextCharacter = layoutManager.characterIndexForGlyph(at: next)
            around.nextTakesUnderline = nextCharacter > ownCharacter && nextCharacter <= text.length
                && text.rangeOfCharacter(from: paragraphEnds, options: [],
                                         range: NSRange(location: ownCharacter,
                                                        length: nextCharacter - ownCharacter)).location == NSNotFound
            nextFragment = fragment
        }
        // The clip: the text view's bounds (laid out without one, the used
        // rect's bottom, rounded up as the view's height is), and a table
        // cell's bottom inside its border (our rules paint over the border,
        // constraint 20) — a cell's only: another text block (a definition's,
        // a quote's) ends above its last line's spacing and clips nothing.
        if let container = layoutManager.textContainer(forGlyphAt: glyph, effectiveRange: nil,
                                                        withoutAdditionalLayout: true) {
            around.clipBottom = container.textView?.bounds.maxY
                ?? origin.y + ceil(layoutManager.usedRect(for: container).maxY)
        }
        if let style = storage.attribute(.paragraphStyle, at: ownCharacter, effectiveRange: nil) as? NSParagraphStyle,
           let block = style.textBlocks.last as? NSTextTableBlock {
            let cell = layoutManager.boundsRect(for: block, at: glyph, effectiveRange: nil)
            if !cell.isEmpty {
                let bottom = origin.y + cell.maxY - block.width(for: .margin, edge: .maxY)
                    - block.width(for: .border, edge: .maxY)
                around.clipBottom = min(around.clipBottom ?? .infinity, bottom)
            }
        }
        #if DEBUG
        if ignoresClipForTesting { around.clipBottom = nil }
        #endif
        let readInk = { [line, nextLine, nextFragment] in
            (beside: ink(of: line, fragment: own, skipping: glyph),
             below: nextFragment.map { ink(of: nextLine, fragment: $0, skipping: nil) } ?? [])
        }
        if deferringInk {
            around.pendingInk = readInk
        } else {
            (around.beside, around.below) = readInk()
        }
        return around
    }

    /// Every linked formula among `glyphRange` as it is laid out: its box, its
    /// line's baseline, the bottom of its line's used rect (drawing
    /// coordinates, flipped; `origin`: the text container's) and how far
    /// Settings ▸ Spacing raised that line (`lineRaise`) — what
    /// `drawLinkUnderline` decides and draws from (tests ask
    /// `linkUnderlineLooks` with the same numbers). The source box is
    /// left out.
    /// Comfortable raises every run of its line (`BodyLeading`,
    /// `raiseLines`), the formula with them, but TextKit keeps the line's
    /// bottom where the unraised descent ended: the bottom less the raise is
    /// Compact's, which the rule decides on.
    static func enumerateLinkedFormulas(of layoutManager: NSLayoutManager, forGlyphRange glyphRange: NSRange,
                                        at origin: NSPoint,
                                        _ body: (FittingMathAttachment, CGRect, CGFloat, CGFloat, CGFloat) -> Void) {
        enumerateLinkedFormulaGlyphs(of: layoutManager, forGlyphRange: glyphRange, at: origin) {
            formula, frame, baseline, lineBottom, raise, _ in
            body(formula, frame, baseline, lineBottom, raise)
        }
    }

    /// `enumerateLinkedFormulas`, with each formula's glyph.
    private static func enumerateLinkedFormulaGlyphs(
        of layoutManager: NSLayoutManager, forGlyphRange glyphRange: NSRange, at origin: NSPoint,
        _ body: (FittingMathAttachment, CGRect, CGFloat, CGFloat, CGFloat, Int) -> Void
    ) {
        guard let storage = layoutManager.textStorage, glyphRange.length > 0 else { return }
        let characters = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        storage.enumerateAttribute(.attachment, in: characters) { value, range, _ in
            guard let formula = value as? FittingMathAttachment, formula.linkUnderline != nil else { return }
            for index in range.location..<NSMaxRange(range) {
                let glyph = layoutManager.glyphIndexForCharacter(at: index)
                guard glyph < layoutManager.numberOfGlyphs else { continue }
                // The size layout gave it. The source box underlines its own
                // text: skip it before any geometry.
                let size = layoutManager.attachmentSize(forGlyphAt: glyph)
                guard size.width > 0, !formula.showsSource(laidOutAs: size) else { continue }
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let used = layoutManager.lineFragmentUsedRect(forGlyphAt: glyph, effectiveRange: nil)
                // An attachment glyph's location is its box's bottom-left
                // corner (not the baseline, as for a character); a typeset
                // box is centred on the cap height (`bounds(for:)`).
                let location = layoutManager.location(forGlyphAt: glyph)
                let bottom = origin.y + fragment.minY + location.y
                let frame = CGRect(x: origin.x + fragment.minX + location.x, y: bottom - size.height,
                                   width: size.width, height: size.height)
                body(formula, frame, bottom + formula.bottomAboveBaseline(laidOut: size), origin.y + used.maxY,
                     lineRaise(of: storage, at: index), glyph)
            }
        }
    }

    /// How far Settings ▸ Spacing raised the line of the character at
    /// `index` (`BodyLeading.raiseLines`): its `baselineOffset` on a line
    /// the spacing leads — one with a minimum line height, which nothing
    /// else sets — else 0 (Compact: a raise there is the text's own).
    static func lineRaise(of string: NSAttributedString, at index: Int) -> CGFloat {
        guard let style = string.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle,
              style.minimumLineHeight > 0,
              let raise = string.attribute(.baselineOffset, at: index, effectiveRange: nil) as? NSNumber
        else { return 0 }
        return CGFloat(raise.doubleValue)
    }
}

/// A display formula on its own line inside text (v1.17: a `$$`
/// paragraph of a footnote): the `$$` block's rule, at the width of the line
/// it sits on instead of a column (`MathRendering.DisplayInText`, through
/// `MathFormula.displayBlock`) — on one line when it fits at
/// `BlockLayout.Math.minimumDisplayScale` or more, else broken into lines at
/// that width, else the one line shrunk to it. Never wider than the line,
/// never its source (an inline formula's fallback, `FittingMathAttachment`).
///
/// The width is the line fragment TextKit offers less the paragraph's head
/// and tail indents (`FittingMathAttachment.availableWidth`), so an indent
/// narrows it, and less what follows the formula on its line (`reserved`:
/// a note's ↩, which stays on the formula's line; v1.17), on both
/// sides of the formula, on every formula of the footnote list, the ↩ there
/// or not (`BlockTextConverter.roomReserve`). What follows it also decides
/// where the formula sits (`placement`): as much room left of it is part of
/// its box (`lead`), so the formula, not the formula with its ↩, is what the
/// centred line centres.
/// Decided in layout from the same string, so the measurer and the view
/// agree at every width: both lay the string out at the row's
/// width through `attachmentBounds`, and the drawing (`image(forBounds:)`)
/// takes the layout of the line its glyph was laid out on. A new width lays
/// out again from the formula caches (`MathFormula.displayGeometry`, no
/// picture) and never converts the string again ("Width changes re-wrap").
/// Main thread only, like every layout of a string with formulas (the
/// measurer leaves such rows to `measureMathRows`).
final class DisplayMathAttachment: NSTextAttachment {
    private let formula: MathRendering.DisplayInText
    /// The text's cap height: the box is centred on it, as every formula.
    private let capHeight: CGFloat
    /// What the formula's fit takes off its line (0: nothing): the room for
    /// the text after it on its line, on both sides of the formula
    /// (`BlockTextConverter.roomReserve`), so that text stays on the
    /// formula's line. Fitted to the whole line, a formula that fills it
    /// left a note's ↩ on a line of its own (measured: the word joiner that
    /// starts the ↩, `FootnoteLinks.backLinkText`, does not keep it with an
    /// attachment).
    let reserved: CGFloat
    /// The room left of the formula that centres it (`placement`): what
    /// follows the formula on its line, as wide as it is laid out, in WHOLE
    /// points, rounded down (0: nothing). Whole, so the rule does not hang on
    /// a fraction of a point and the formula's strokes keep the pixel phase
    /// they have without the room; rounded down, so the formula's centre sits
    /// less than half a point left of the column's. The
    /// fit leaves the follower's exact width on both sides (`reserved`), so
    /// the room, the formula and the follower always fit the line.
    let lead: CGFloat

    init(_ formula: MathRendering.DisplayInText, capHeight: CGFloat, reserved: CGFloat = 0, lead: CGFloat = 0) {
        self.formula = formula
        self.capHeight = capHeight
        self.reserved = reserved
        self.lead = lead
        super.init(data: nil, ofType: nil)
        // An image, so TextKit 1 draws through `image(forBounds:)`: an
        // attachment without one is drawn by its cell, at its image's size.
        image = NSImage(size: formula.naturalSize)
        bounds = box(onLine: 0)
    }

    required init?(coder: NSCoder) {
        formula = MathRendering.DisplayInText(naturalSize: .zero, box: { _ in .zero }, draw: { _, _, _ in })
        capHeight = 0
        reserved = 0
        lead = 0
        super.init(coder: coder)
    }

    /// The width the formula is laid out at on a line `line` wide (the
    /// line less `reserved`, at least a point; 0: not laid out yet).
    func formulaWidth(onLine line: CGFloat) -> CGFloat {
        line > 0 ? max(1, line - reserved) : 0
    }

    /// Where the formula goes on a line `line` wide: the width it is laid out
    /// at (`formulaWidth`: the line less `reserved`), its box there, and the
    /// room left of it inside its box (`pad`).
    ///
    /// Every display formula of the footnote list is fitted to its line less
    /// twice the ↩'s width, and a note's last one carries the ↩'s width as
    /// room left of it, so every formula of the list sits on the hanging
    /// column's centre and the same formula is laid out the same anywhere in
    /// the list (`BlockTextConverter.roomReserve`).
    ///
    /// The fit never depends on the room or on whether the ↩ follows
    /// (the binomial expansion twice at 300 pt was scaled
    /// once and broken once). The room — `lead`, what follows the formula on
    /// its line — is always given: the fit left it on both sides, so the
    /// formula, the room and the ↩ fit the line, and the formula and its ↩,
    /// centred together, put the formula's centre on the line's.
    /// One layout: the line is the one `attachmentBounds` is
    /// offered, the box the one it returns.
    func placement(onLine line: CGFloat) -> (width: CGFloat, box: CGRect, pad: CGFloat) {
        let width = formulaWidth(onLine: line)
        return (width, box(onLine: width), line > 0 ? lead : 0)
    }

    /// The formula's box on a line `width` wide (0: not laid out yet, its
    /// natural size), centred on the cap height: its `minY` is how far above
    /// the baseline its bottom lies.
    func box(onLine width: CGFloat) -> CGRect {
        let size = width > 0 ? formula.box(width) : formula.naturalSize
        return CGRect(x: 0, y: (capHeight - size.height) / 2, width: size.width, height: size.height)
    }

    override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                   glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
        let place = placement(onLine: FittingMathAttachment.availableWidth(
            lineFragment: lineFrag, textContainer: textContainer, characterIndex: charIndex))
        var bounds = place.box
        bounds.size.width += place.pad
        return bounds
    }

    /// The width of the line the formula at `charIndex` was laid out on —
    /// what `attachmentBounds` was offered (the line fragment, less the
    /// paragraph's indents) — or nil outside a layout.
    static func lineWidth(textContainer: NSTextContainer?, characterIndex: Int) -> CGFloat? {
        guard let manager = textContainer?.layoutManager, characterIndex < (manager.textStorage?.length ?? 0) else {
            return nil
        }
        let glyph = manager.glyphIndexForCharacter(at: characterIndex)
        guard glyph < manager.numberOfGlyphs else { return nil }
        let fragment = manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
        guard fragment.width > 0 else { return nil }
        return FittingMathAttachment.availableWidth(lineFragment: fragment, textContainer: textContainer,
                                                    characterIndex: characterIndex)
    }

    /// The formula laid out for its line, drawn into the laid-out box (right
    /// of its room, `placement`). Outside a layout (no line to read) the
    /// bounds are taken as `attachmentBounds` gives them, the room included,
    /// as the main path draws: the formula right of `lead`, laid out at the
    /// width left (not the whole width: the formula was drawn over the room).
    override func image(forBounds imageBounds: CGRect, textContainer: NSTextContainer?,
                        characterIndex charIndex: Int) -> NSImage? {
        guard imageBounds.width > 0, imageBounds.height > 0 else { return nil }
        let room = imageBounds.width > lead ? lead : 0
        let place = Self.lineWidth(textContainer: textContainer, characterIndex: charIndex)
            .map { placement(onLine: $0) } ?? (width: imageBounds.width - room, box: imageBounds, pad: room)
        let draw = formula.draw
        return NSImage(size: imageBounds.size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            draw(place.width, CGRect(x: rect.minX + place.pad, y: rect.minY,
                                     width: rect.width - place.pad, height: rect.height), context)
            return true
        }
    }
}

// MARK: - AttributedString → NSAttributedString

/// The conversions that decide a block's laid-out text. Shared by the views that
/// display the text and the measurer that predicts its height — the two MUST
/// operate on byte-identical strings.
enum BlockTextConverter {

    /// Does this paragraph contain inline `$…$` math?
    ///
    /// Same test the parse task applies when it fills `TextBlockMeta`, so a
    /// measurement taken without meta classifies the paragraph identically.
    /// `$` alone is cheap to reject, which most paragraphs are.
    ///
    /// The segmenter's own answer (`InlineMathSegmenter.hasMath`: a formula
    /// atom the renderer drew): true exactly when the converter will embed a
    /// formula. Until v1.15 this was a looser regex, so "$5 and $10" sent a
    /// row to the main actor to typeset nothing.
    ///
    /// A display formula counts too (`needsMath`): the footnote list draws
    /// one per `$$` paragraph of a note (v1.17), so the list's row
    /// needs the engine like a paragraph with an inline formula.
    static func containsInlineMath(_ attributed: AttributedString) -> Bool {
        needsMath(attributed)
    }

    /// `containsInlineMath` and whether `attributed` holds a sub- or
    /// superscript (`ScriptAttribute`, #68 T2) in ONE walk over its runs:
    /// print sends a paragraph holding either line by line
    /// (`PrintableMath.text`), and asks this of every printed text.
    static func mathAndScripts(_ attributed: AttributedString) -> (math: Bool, scripts: Bool) {
        var math = false
        var scripts = false
        for run in attributed.runs {
            if !math, run[InlineFormulaAttribute.self] != nil || run[DisplayMathAttribute.self] != nil
                || run[QuotedTableSourceAttribute.self]?.needsMath == true {
                math = true
            }
            if !scripts, run[ScriptAttribute.self] != nil { scripts = true }
            if math, scripts { break }
        }
        return (math, scripts)
    }

    /// The size an inline formula is typeset at when its caller names none
    /// (a heading names its own): the body's 14 × zoom, exactly, unless the
    /// formula stands in smaller text that says so (`textSize`,
    /// `FormulaTextSizeAttribute`: the footnote list's 12 × zoom; v1.17
    /// — until then 14 pt formulas stood in 12 pt notes).
    static func inlineFormulaSize(textSize: CGFloat?, fontScale: CGFloat) -> CGFloat {
        let body = 14 * fontScale
        guard let textSize, abs(textSize - body) >= 0.001 else { return body }
        return textSize
    }

    /// Whether `attributed` has a display formula line (`DisplayMathAttribute`:
    /// a quote's, an alert's or the footnote list's).
    static func containsDisplayMath(_ attributed: AttributedString) -> Bool {
        attributed.runs.contains { $0[DisplayMathAttribute.self] != nil }
    }

    /// The same rule on plain source text — for callers that only have
    /// characters (tests).
    static func containsInlineMath(_ plain: String) -> Bool {
        !InlineMathSegmenter.formulas(in: plain).isEmpty
    }

    /// Converts the renderer's dual-scope AttributedString into the
    /// NSAttributedString an `NSTextView`-backed block installs. For paragraphs
    /// containing inline `$...$` math the math segments are rendered to images
    /// and embedded as `NSTextAttachment` — which NSTextView renders natively
    /// (the old SwiftUI `Text` pipeline dropped attachments; that constraint no
    /// longer applies).
    ///
    /// `mathFontSize`: the size formulas are typeset at and centred against —
    /// nil is the body text's, 14 × `fontScale` (paragraphs, quotes, table
    /// cells); a heading passes its own (`makeMathString`). `ground`: what
    /// the formulas are drawn on when it is not the page (`MathGround`).
    ///
    /// A string with display formula lines (the footnote list, v1.17)
    /// is converted line by line as a quote's is (`makeMathString`); every
    /// other string is converted here exactly as before.
    ///
    /// Converted with `\.documentText` (`DocumentTextAttributes.swift`):
    /// AppKit's attributes, the task box's tag (`TaskBoxLine`) and the
    /// footnote marks (where a reference or a note sits in what the view laid
    /// out, `FootnoteLinks`), which `\.appKit` alone would drop.
    static func makeNSAttributedString(from attributed: AttributedString,
                                       hasInlineMath: Bool,
                                       theme: MarkdownTheme,
                                       fontScale: CGFloat,
                                       mathFontSize: CGFloat? = nil,
                                       ground: NSColor? = nil,
                                       math: MathRendering) -> NSAttributedString {
        // Settings ▸ Spacing (nil when compact: the string is converted
        // exactly as before the setting).
        let leading = BodyLeading.make(spacing: theme.spacing, fontScale: fontScale, fonts: theme.fonts)
        guard hasInlineMath else {
            guard let leading else {
                guard let converted = try? NSAttributedString(attributed, including: \.documentText) else {
                    return NSAttributedString(string: String(attributed.characters))
                }
                return paintingQuotedCode(converted, theme: theme)
            }
            let converted = (try? NSMutableAttributedString(attributed, including: \.documentText))
                ?? NSMutableAttributedString(string: String(attributed.characters))
            raiseLines(converted, leading: leading)
            return paintingQuotedCode(converted, theme: theme)
        }
        if containsDisplayMath(attributed) {
            return makeMathString(from: attributed, mathFontSize: mathFontSize, theme: theme, fontScale: fontScale,
                                  ground: ground, math: math)
        }
        let givenSize = mathFontSize

        let result = NSMutableAttributedString()
        var attrIndex = attributed.startIndex
        // Whether the text holds right-to-left script, read once and only
        // for a formula that does not typeset (`asSource`).
        var holdsRightToLeft: Bool?
        func textHoldsRightToLeft() -> Bool {
            if let known = holdsRightToLeft { return known }
            let found = String(attributed.characters).unicodeScalars.contains(where: PrintedText.isStrongRightToLeft)
            holdsRightToLeft = found
            return found
        }
        // Where those sources are in `result` (`leadingSourcesAreNeutral`).
        var sources: [NSRange] = []

        for piece in InlineMathSegmenter.pieces(of: attributed) {
            switch piece.segment {
            case .text(let str):
                if let end = attributed.characters.index(attrIndex, offsetBy: piece.length,
                                                         limitedBy: attributed.endIndex) {
                    let slice = AttributedString(attributed[attrIndex..<end])
                    if let ns = try? NSAttributedString(slice, including: \.documentText) {
                        result.append(ns)
                    } else {
                        result.append(NSAttributedString(string: str))
                    }
                    attrIndex = end
                }

            case .math(let latex):
                // Skip past the $latex$ in the source AttributedString
                var link: LinkLook?
                var textSize: CGFloat?
                var ink: NSColor?
                var line: LineLead?
                var heading: HeadingLine?
                var direction: [Int]?
                if let end = attributed.characters.index(attrIndex, offsetBy: piece.length,
                                                         limitedBy: attributed.endIndex) {
                    let source = attributed[attrIndex..<end]
                    link = LinkLook(of: source)
                    // In compact only a formula that STARTS a paragraph of
                    // right-to-left script is asked: its style is the
                    // paragraph's, the side it is lined up at (#83).
                    if leading != nil {
                        line = LineLead(of: source)
                    } else if result.length == 0 || result.mutableString.character(at: result.length - 1) == 0x0A,
                              textHoldsRightToLeft() {
                        line = LineLead(of: source, orItsSide: true)
                    }
                    if let run = source.runs.first {
                        textSize = run[FormulaTextSizeAttribute.self]
                        ink = textInk(of: run)
                        direction = run[TextDirectionAttribute.self]
                    }
                    // A heading's formula: a page heading's (its size given)
                    // or a quoted heading's (its mark) — never told by a size,
                    // an h6 is as large as the body's text (`> a⏎>⏎>
                    // ###### $x$` lost its mark, its air and its line).
                    if givenSize != nil || source.runs.first?[QuotedHeadingAttribute.self] != nil {
                        heading = HeadingLine(of: source)
                    }
                    attrIndex = end
                }
                // The formula stands in its text's direction: inside a
                // right-to-left embedding (`TextDirectionAttribute`) it is
                // read where it is written. Left out, a formula at the
                // text's start or end stood on the paragraph's left-to-right
                // level, outside the embedding — the first one at the left.
                func inDirection(_ string: NSMutableAttributedString) {
                    guard let direction else { return }
                    string.addAttribute(.writingDirection, value: direction,
                                        range: NSRange(location: 0, length: string.length))
                }
                // The source of a formula that does not typeset is LaTeX:
                // it reads left to right wherever it stands, one embedding
                // inside its text's (in Hebrew text "\foo{a}" read
                // "foo{a}\": the backslash is neutral and took the text's
                // side). Placed in the text's order as a whole. Only where
                // the text holds right-to-left script: elsewhere nothing
                // could turn it, and the string stays as it was.
                // TextKit opens only the first of two embeddings that start
                // on one character: a source that OPENS its text's
                // right-to-left embedding (it leads an item's text, a line
                // after a hard break) got the outer one alone on its first
                // character — "foo{a}\" again. A left-to-right mark goes
                // first there, in the outer embedding alone (a strong
                // left-to-right character takes the inner level by itself);
                // copy leaves it out (`layoutOnlyMark`).
                func asSource(_ string: NSMutableAttributedString) {
                    guard textHoldsRightToLeft(), string.length > 0 else { return }
                    if let direction, !direction.isEmpty,
                       result.length == 0
                        || result.attribute(.writingDirection, at: result.length - 1, effectiveRange: nil) as? [Int]
                        != direction {
                        let mark = NSMutableAttributedString(string: "\u{200E}",
                                                             attributes: string.attributes(at: 0, effectiveRange: nil))
                        mark.addAttribute(.layoutOnlyMark, value: true, range: NSRange(location: 0, length: 1))
                        string.insert(mark, at: 0)
                    }
                    string.addAttribute(.writingDirection,
                                        value: (direction ?? []) + [TextDirectionAttribute.leftToRightEmbedding],
                                        range: NSRange(location: 0, length: string.length))
                }
                let mathFontSize = givenSize ?? inlineFormulaSize(textSize: textSize, fontScale: fontScale)

                // A link's colour first (v1.16), then its text's ink (a note's).
                if let image = math.formulaImage(latex, theme: theme, fontSize: mathFontSize,
                                                 color: link?.color ?? ink, ground: ground) {
                    // Centred against the cap height of the text around it
                    // (14 pt body × zoom, or the heading's); scaled down when
                    // wider than the line, its source when even half its size
                    // does not fit (`FittingMathAttachment`).
                    let attachment = FittingMathAttachment(
                        image: image, capHeight: theme.fonts.appKit(size: mathFontSize).capHeight,
                        source: inlineFallback(latex, theme: theme, fontSize: mathFontSize, link: link, ink: ink),
                        linkUnderline: link?.underline(fontSize: mathFontSize, theme: theme, formula: latex),
                        reference: .init(latex: latex, fontSize: mathFontSize) { [math] size in
                            math.formulaImage(latex, theme: theme, fontSize: size, color: .black)
                        })
                    // Tagged with its source so a copy can write `$latex$`
                    // instead of U+FFFC (DocumentCopyBuilder). Draws nothing,
                    // lays out nothing — the measured height is unchanged.
                    let embedded = NSMutableAttributedString(attachment: attachment)
                    embedded.addAttribute(.qmdInlineMathSource, value: latex,
                                          range: NSRange(location: 0, length: embedded.length))
                    if piece.delimiter != "$" {
                        // An in-text `$$…$$` copies back with its own delimiter.
                        embedded.addAttribute(.qmdInlineMathDelimiter, value: piece.delimiter,
                                              range: NSRange(location: 0, length: embedded.length))
                    }
                    // A formula in link text is part of the link: clickable,
                    // in the link's colour (its image) and underlined like
                    // the text around it — TextKit draws no underline under
                    // an attachment, so the attachment draws it
                    // (`drawLinkUnderline`, from the view's layout manager).
                    link?.apply(to: embedded, colors: false)
                    line?.apply(to: embedded)
                    heading?.apply(to: embedded)
                    inDirection(embedded)
                    result.append(embedded)
                } else {
                    // Fallback: italic literal, same as the legacy pipeline
                    let fallback = NSMutableAttributedString(attributedString: inlineFallback(
                        latex, theme: theme, fontSize: mathFontSize, link: link, ink: ink))
                    line?.apply(to: fallback)
                    // A heading's line and mark, the literal keeping its own
                    // italic face (`> a⏎>⏎> ## $\badcmd$` lost both).
                    heading?.apply(to: fallback, keepingFont: true)
                    asSource(fallback)
                    if holdsRightToLeft == true, direction == nil {
                        sources.append(NSRange(location: result.length, length: fallback.length))
                    }
                    result.append(fallback)
                }
            }
        }

        leadingSourcesAreNeutral(result, sources: sources)
        if let leading { raiseLines(result, leading: leading) }
        return result
    }

    /// A formula's source is NEUTRAL for the direction of a paragraph of
    /// the natural direction, as a typeset formula (a picture) is: in
    /// "$\foo{a}$ שלום עולם." the words decide, and the line reads right to
    /// left like "$y^2$ שלום עולם." (else TextKit's first strong letter is
    /// the source's "f" and the
    /// line read left to right). TextKit takes the first strong letter of
    /// each line between hard breaks (an embedding's letters count; only an
    /// isolate's would not, and an attribute makes no isolate), so where a
    /// source comes before the first strong letter of its line and the line's
    /// first strong letter outside its sources is right to left, a
    /// right-to-left mark goes in front of the line's first source: outside
    /// its left-to-right embedding, a layout-only character
    /// (`layoutOnlyMark`: copy and Find leave it out). A line whose words
    /// read left to right, or have no strong letter, is left as it is (its
    /// source's letter already says left to right). Paragraphs that set their
    /// own direction — an item's, a note's, a definition's
    /// (`MarkdownRenderer.applyHangingIndent`, `FootnoteHang`: left to right,
    /// their text embedded by `TextDirection`) — are not touched: their
    /// direction is read where TextKit reads it, the paragraph style of the
    /// paragraph's FIRST character (a source's own run carries none in
    /// compact, `inlineFallback`: read there, the guard never fired and an
    /// item's "١٢٣ $\foo{a}$ `שלום` hello" got the mark, its digits moved
    /// right of the source). `sources`: the ranges of
    /// the sources in `string`, in order. Linear: each break is looked for
    /// once, between one source and the next.
    static func leadingSourcesAreNeutral(_ string: NSMutableAttributedString, sources: [NSRange]) {
        guard !sources.isEmpty else { return }
        let text = string.string as NSString
        let breaks = CharacterSet(charactersIn: "\n\u{2028}\u{2029}")
        let paragraphBreaks = CharacterSet(charactersIn: "\n\u{2029}")
        var marks: [Int] = []
        var decidedLine = -1
        var lineStart = 0, paragraphStart = 0
        var searched = 0   // the breaks before here are behind `lineStart` / `paragraphStart`
        for (index, source) in sources.enumerated() {
            let gap = NSRange(location: searched, length: source.location - searched)
            let lineBreak = text.rangeOfCharacter(from: breaks, options: .backwards, range: gap)
            if lineBreak.location != NSNotFound { lineStart = NSMaxRange(lineBreak) }
            let paragraphBreak = text.rangeOfCharacter(from: paragraphBreaks, options: .backwards, range: gap)
            if paragraphBreak.location != NSNotFound { paragraphStart = NSMaxRange(paragraphBreak) }
            searched = source.location
            let style = string.attribute(.paragraphStyle, at: paragraphStart, effectiveRange: nil) as? NSParagraphStyle
            guard (style?.baseWritingDirection ?? .natural) == .natural else { continue }
            guard lineStart != decidedLine else { continue }   // its line's first source decided
            decidedLine = lineStart
            let after = text.rangeOfCharacter(from: breaks, options: [],
                                              range: NSRange(location: source.location,
                                                             length: text.length - source.location))
            let lineEnd = after.location == NSNotFound ? text.length : after.location
            var scan = PrintedText.FirstStrongScan()
            var sourceFirst = false
            var offset = lineStart
            var next = index   // the first source not yet behind `offset` (the ones before: earlier lines)
            for scalar in text.substring(with: NSRange(location: lineStart, length: lineEnd - lineStart)).unicodeScalars {
                while next < sources.count, NSMaxRange(sources[next]) <= offset { next += 1 }
                let inSource = next < sources.count && NSLocationInRange(offset, sources[next])
                offset += scalar.utf16.count
                if inSource {
                    if PrintedText.isLeftToRightLetter(scalar) { sourceFirst = true }
                    continue
                }
                guard let rightToLeft = scan.feed(scalar) else { continue }
                if rightToLeft && sourceFirst { marks.append(source.location) }
                break
            }
        }
        for location in marks.reversed() {
            var attributes = string.attributes(at: location, effectiveRange: nil)
            attributes[.writingDirection] = nil
            attributes[.layoutOnlyMark] = true
            string.insert(NSAttributedString(string: "\u{200F}", attributes: attributes), at: location)
        }
    }

    /// The raised half of the spacing's line (`BodyLeading`): every
    /// paragraph whose style carries one of `leading`'s line heights (the
    /// renderer set it on all the line's runs, deciding which lines follow)
    /// gets that line's baseline offset on the same runs, so its glyphs sit
    /// in the middle of the taller line box. Laid on the converted string,
    /// where it is a handful of range calls per row, instead of on every run
    /// of the AttributedString (see `BodyLeading`). Only with a leading:
    /// compact never comes here.
    static func raiseLines(_ string: NSMutableAttributedString, leading: BodyLeading) {
        var raised: [(range: NSRange, offset: Double)] = []
        string.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            // A quoted heading's line is no body line, whatever minimum it
            // holds (`HeadingLine`).
            guard let style = value as? NSParagraphStyle,
                  string.attribute(.quotedHeading, at: range.location, effectiveRange: nil) == nil,
                  let offset = leading.baselineOffset(forLineHeight: style.minimumLineHeight) else { return }
            if let last = raised.last, NSMaxRange(last.range) == range.location, last.offset == offset {
                raised[raised.count - 1].range.length += range.length
            } else {
                raised.append((range, offset))
            }
        }
        for line in raised { string.addAttribute(.baselineOffset, value: line.offset, range: line.range) }
        guard !raised.isEmpty else { return }
        // A sub- or superscript on a raised line moves from the raised
        // baseline: its own offset (`ScriptRun`) on top of the line's, never
        // replaced by it. Script runs and raised lines both come in order:
        // one walk over each.
        var line = 0
        string.enumerateAttribute(.script, in: NSRange(location: 0, length: string.length)) { value, range, _ in
            guard let script = value as? ScriptRun else { return }
            while line < raised.count, NSMaxRange(raised[line].range) <= range.location { line += 1 }
            guard line < raised.count else { return }
            // The run's part on each raised line it crosses (a run never
            // crosses a paragraph's end, so this is one part).
            var start = range.location
            var index = line
            while index < raised.count, raised[index].range.location < NSMaxRange(range) {
                let part = NSIntersectionRange(raised[index].range, NSRange(location: start, length: NSMaxRange(range) - start))
                if part.length > 0 {
                    string.addAttribute(.baselineOffset, value: raised[index].offset + Double(script.offset), range: part)
                    start = NSMaxRange(part)
                }
                index += 1
            }
        }
    }

    /// The heading a formula stands in: its font, paragraph style and
    /// quoted-heading mark, laid on the formula's attachment character.
    /// TextKit sizes a line of attachments by their images alone, so the
    /// style gets the heading font's line height as its minimum: the line's
    /// box is the heading's whatever it holds (`## $x$` as tall as `## a`;
    /// not 26 pt where `## a` is 30). The style also keeps the heading's
    /// air, and the mark its place, when the formula opens the line (TextKit
    /// reads a paragraph's style at its first character: `> text⏎>⏎> ## $x$`
    /// lost the pair's gap above it, and a jump found no heading).
    struct HeadingLine {
        let attributes: [NSAttributedString.Key: Any]

        init?(of source: AttributedSubstring) {
            guard let run = source.runs.first,
                  let appKit = try? NSAttributedString(AttributedString(source[run.range]), including: \.documentText),
                  appKit.length > 0, let font = appKit.attribute(.font, at: 0, effectiveRange: nil) as? NSFont
            else { return nil }
            var found = appKit.attributes(at: 0, effectiveRange: nil)
                .filter { $0.key == .font || $0.key == .quotedHeading }
            let style = ((appKit.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            style.minimumLineHeight = max(style.minimumLineHeight, NSLayoutManager().defaultLineHeight(for: font))
            found[.font] = font
            found[.paragraphStyle] = style
            attributes = found
        }

        /// With `keepingFont`, all but the heading's font: a formula's
        /// source drawn as an italic literal (it could not be typeset) keeps
        /// its face and takes the heading's line and mark.
        func apply(to string: NSMutableAttributedString, keepingFont: Bool = false) {
            var laid = attributes
            if keepingFont { laid[.font] = nil }
            string.addAttributes(laid, range: NSRange(location: 0, length: string.length))
        }
    }

    /// The line a formula's text stands on (Settings ▸ Spacing,
    /// `BodyLeading`): its run's paragraph style, carried onto the
    /// attachment (or its source fallback) that replaces the formula's run,
    /// so `raiseLines` raises the formula with its text, and a paragraph that
    /// STARTS with a formula (TextKit reads a paragraph's style at its first
    /// character) keeps its line height. Asked only with a leading: in
    /// compact the converted string is the one it was before the setting.
    struct LineLead {
        let style: NSParagraphStyle

        /// `orItsSide`: also a line no spacing leads, when it is lined up
        /// centred or at the right edge.
        init?(of source: AttributedSubstring, orItsSide: Bool = false) {
            guard let run = source.runs.first,
                  // Through AppKit's dictionary: the typed key warns
                  // (NSParagraphStyle is not Sendable).
                  let appKit = try? NSAttributedString(AttributedString(source[run.range]), including: \.appKit),
                  appKit.length > 0,
                  let style = appKit.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle,
                  // A line the spacing leads (a heading's never is).
                  style.minimumLineHeight > 0
                    || (orItsSide && (style.alignment == .right || style.alignment == .center))
            else { return nil }
            self.style = style
        }

        func apply(to string: NSMutableAttributedString) {
            string.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: string.length))
        }
    }

    /// How an inline formula that does not typeset shows: its LaTeX as an
    /// italic literal in the text's size and colour. Also what a typeset one
    /// shows when even half its size does not fit its line
    /// (`FittingMathAttachment`).
    static func inlineFallback(_ latex: String, theme: MarkdownTheme, fontSize: CGFloat,
                               link: LinkLook? = nil, ink: NSColor? = nil) -> NSAttributedString {
        var attr = AttributedString(latex)
        attr.setDualFont(size: fontSize, italic: true, fonts: theme.fonts)
        attr.setDualForeground(theme.textColor)
        var fallback = (try? NSAttributedString(attr, including: \.appKit)) ?? NSAttributedString(string: latex)
        if let ink {
            // A note's formula: its source in the note's ink, as its picture.
            let inked = NSMutableAttributedString(attributedString: fallback)
            inked.addAttribute(.foregroundColor, value: ink, range: NSRange(location: 0, length: inked.length))
            fallback = inked
        }
        guard let link else { return fallback }
        let linked = NSMutableAttributedString(attributedString: fallback)
        link.apply(to: linked, colors: true)
        return linked
    }

    /// The link a formula's run sits in (the renderer's `finish` gave the
    /// formula atom the link's URL, colour and underline), carried onto the
    /// attachment that replaces it and onto its source fallback — so a
    /// formula in link text (`[$x$](u)`) is clickable like the text.
    struct LinkLook {
        let url: URL
        let color: NSColor?
        let underline: Int?
        /// The font of the formula's run: the link text's, whose underline
        /// metrics the formula's underline takes.
        let font: NSFont?

        /// Nil when the formula is not in a link.
        init?(of source: AttributedSubstring) {
            guard let run = source.runs.first, let url = run.link else { return nil }
            self.url = url
            color = run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]
            underline = run[AttributeScopes.AppKitAttributes.UnderlineStyleAttribute.self]?.rawValue
            font = run[AttributeScopes.AppKitAttributes.FontAttribute.self]
        }

        /// The underline a typeset formula in this link draws (v1.16), or nil
        /// when the link is not underlined. `fontSize`/`theme` stand in for a
        /// run without a font (text set by hand).
        func underline(fontSize: CGFloat, theme: MarkdownTheme, formula: String) -> FittingMathAttachment.LinkUnderline? {
            guard let underline, underline != 0 else { return nil }
            return FittingMathAttachment.LinkUnderline(font: font ?? theme.fonts.appKit(size: fontSize),
                                                       color: color ?? NSColor(theme.linkColor), style: underline,
                                                       formula: formula)
        }

        /// `colors`: also the link's colour (text, the fallback) — an
        /// attachment draws its own image, so it takes the URL and underline.
        func apply(to string: NSMutableAttributedString, colors: Bool) {
            let range = NSRange(location: 0, length: string.length)
            string.addAttribute(.link, value: url, range: range)
            if let underline { string.addAttribute(.underlineStyle, value: underline, range: range) }
            if colors, let color { string.addAttribute(.foregroundColor, value: color, range: range) }
        }
    }

    /// How a quote's display formula that does not typeset shows: its LaTeX
    /// in the code font (as a `$$` block becomes a ```latex block).
    static func displayFallback(_ latex: String, theme: MarkdownTheme, fontScale: CGFloat,
                                ink: NSColor? = nil) -> NSAttributedString {
        NSAttributedString(string: latex, attributes: [
            .font: theme.fonts.appKit(size: BlockLayout.Code.codeFontSize * fontScale, monospaced: true),
            .foregroundColor: ink ?? NSColor(theme.textColor),
        ])
    }

    /// The ink a formula takes from the text it stands in: its run's AppKit
    /// colour when the run says so (`FormulaTextInkAttribute`: a note's
    /// formulas, the note's secondary colour); nil = the theme's text
    /// colour, as every other formula (and a link's colour still wins).
    static func textInk(of run: AttributedString.Runs.Run) -> NSColor? {
        guard run[FormulaTextInkAttribute.self] == true else { return nil }
        return run[AttributeScopes.AppKitAttributes.ForegroundColorAttribute.self]
    }

    /// The same ink for print: the run's SwiftUI colour, which print resolves
    /// on the palette's side (`PrintPalette.nsColor`) as a link's.
    static func printedInk(of run: AttributedString.Runs.Run) -> Color? {
        guard run[FormulaTextInkAttribute.self] == true else { return nil }
        return run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
    }

    // MARK: Math in quotes, alerts, headings and table cells (v1.15)

    /// Does this quote or alert body, heading title or table cell need the
    /// math engine: an inline `$…$` formula (`containsInlineMath`, the
    /// paragraphs' test) or a display formula `renderQuotedBody` marked.
    /// Runs are walked, not characters.
    ///
    /// A quote's table with a formula in a cell (v1.18, its stand-in line's
    /// `QuotedTableSource.needsMath`) needs it too: the table is built with
    /// the engine the body is converted with (`splicingQuotedTables`).
    static func needsMath(_ attributed: AttributedString) -> Bool {
        attributed.runs.contains {
            $0[InlineFormulaAttribute.self] != nil || $0[DisplayMathAttribute.self] != nil
                || $0[QuotedTableSourceAttribute.self]?.needsMath == true
        }
    }

    /// `needsMath` and "does it hold a quote's table" in the ONE walk over
    /// the runs `needsMath` already took (v1.18): a heading title, a table
    /// cell or a quote without a table — every string but a quote's body
    /// holding one — pays no second walk for the splice
    /// (`splicingQuotedTables`).
    private static func mathAndTables(_ attributed: AttributedString) -> (math: Bool, tables: Bool) {
        var math = false
        var tables = false
        for run in attributed.runs {
            if let source = run[QuotedTableSourceAttribute.self] {
                tables = true
                if source.needsMath { math = true }
            } else if run[InlineFormulaAttribute.self] != nil || run[DisplayMathAttribute.self] != nil {
                math = true
            }
        }
        return (math, tables)
    }

    /// The string a quote or alert body, a heading title or a table cell
    /// shows — view, measurer, selection, copy and search alike: the plain
    /// conversion when `needsMath` says no (byte-identical to 1.14), else
    /// every formula typeset.
    ///
    /// Inline math is found LINE BY LINE with the paragraphs' segmenter
    /// (`makeNSAttributedString`, `InlineMathSegmenter` — one `$` rule
    /// everywhere): a quote's lines are its paragraphs (a hard break is a
    /// line break inside one, which no formula spans either), and a
    /// formula never spans two of them (a `$` at the end of one paragraph
    /// must not pair with one in the next). A line carrying
    /// `DisplayMathAttribute` is one display formula: centred, typeset at
    /// `BlockLayout.Math.fontSize` × zoom like a `$$` block, its source on the
    /// attachment for copy (`.qmdDisplayMathSource`); one that does not
    /// typeset shows its LaTeX in the code font, as a `$$` block that does
    /// not typeset becomes a ```latex block. What follows the formula on its
    /// line (a note's ↩, v1.17) stays after it, on its line and in its
    /// paragraph style, the formula fitted to leave it room
    /// (`DisplayMathAttachment.reserved`). Lines without `$` are converted in
    /// runs, as one string.
    ///
    /// `mathFontSize`: inline formulas' size (nil = body text; a heading
    /// passes its own). `ground`: what the formulas are drawn on when it is
    /// not the page (`MathGround`: an alert's tint, a table's header band).
    /// Same thread rule as every converter call: pass the real engine only
    /// on the main thread.
    static func makeMathString(from attributed: AttributedString,
                               mathFontSize: CGFloat? = nil,
                               theme: MarkdownTheme,
                               fontScale: CGFloat,
                               ground: NSColor? = nil,
                               math: MathRendering) -> NSAttributedString {
        let found = mathAndTables(attributed)
        guard found.math else {
            let plain = makeNSAttributedString(from: attributed, hasInlineMath: false, theme: theme,
                                               fontScale: fontScale, math: math)
            return found.tables ? splicingQuotedTables(plain, theme: theme, fontScale: fontScale, math: math) : plain
        }
        let result = NSMutableAttributedString()
        let characters = attributed.characters
        func appendPlain(_ range: Range<AttributedString.Index>) {
            guard !range.isEmpty else { return }
            result.append(makeNSAttributedString(from: AttributedString(attributed[range]), hasInlineMath: false,
                                                 theme: theme, fontScale: fontScale, math: math))
        }
        var plainStart = attributed.startIndex
        var lineStart = attributed.startIndex
        var previousWasDisplay = false
        while lineStart < attributed.endIndex {
            let lineEnd = characters[lineStart...].firstIndex(of: "\n") ?? attributed.endIndex
            let line = AttributedString(attributed[lineStart..<lineEnd])
            let linePlain = String(line.characters)
            var isDisplay = false
            if linePlain.contains("$") {
                let displayRun = line.runs.first(where: { $0[DisplayMathAttribute.self] != nil })
                let display = displayRun?[DisplayMathAttribute.self]
                if display != nil || containsInlineMath(line) {
                    appendPlain(plainStart..<lineStart)
                    if let display {
                        isDisplay = true
                        let textSize = displayRun?[FormulaTextSizeAttribute.self]
                        let ink = displayRun.flatMap(textInk(of:))
                        let room = displayRun?[FormulaRoomAttribute.self]
                        let air = displayRun?[QuotedFormulaAirAttribute.self]
                        // The line's own style: a note's hang (`FootnoteHang`), a
                        // list item's indent in a quote — kept; the converter
                        // sets only the alignment and the formula's air. Read
                        // from the run's AppKit string, never the typed
                        // `ParagraphStyleAttribute` key (NSParagraphStyle is not
                        // Sendable: a warning per use, as `FootnoteHang` reads it).
                        let lineStyle = displayRun.flatMap { run -> NSParagraphStyle? in
                            guard let appKit = try? NSAttributedString(AttributedString(line[run.range]),
                                                                       including: \.appKit),
                                  appKit.length > 0 else { return nil }
                            return appKit.attribute(.paragraphStyle, at: 0, effectiveRange: nil) as? NSParagraphStyle
                        }
                        // After the formula's own runs: a note's ↩, the end of its last line.
                        let formulaEnd = line.runs.filter { $0[DisplayMathAttribute.self] != nil }
                            .last?.range.upperBound ?? line.endIndex
                        let after = AttributedString(line[formulaEnd...])
                        let trailing = after.characters.isEmpty ? nil
                            : NSMutableAttributedString(attributedString: makeNSAttributedString(
                                from: after, hasInlineMath: false, theme: theme, fontScale: fontScale, math: math))
                        let shown = displayFormula(display, theme: theme, fontScale: fontScale,
                                                   textSize: textSize ?? 14 * fontScale,
                                                   followsDisplay: previousWasDisplay, air: air, trailing: trailing,
                                                   room: room, ink: ink, lineStyle: lineStyle, ground: ground,
                                                   math: math)
                        result.append(shown)
                        if let trailing {
                            if shown.length > 0,
                               let style = shown.attribute(.paragraphStyle, at: 0, effectiveRange: nil) {
                                trailing.addAttribute(.paragraphStyle, value: style,
                                                      range: NSRange(location: 0, length: trailing.length))
                            }
                            result.append(trailing)
                        }
                    } else {
                        result.append(makeNSAttributedString(from: line, hasInlineMath: true, theme: theme,
                                                             fontScale: fontScale, mathFontSize: mathFontSize,
                                                             ground: ground, math: math))
                    }
                    plainStart = lineEnd
                }
            }
            previousWasDisplay = isDisplay
            guard lineEnd < attributed.endIndex else { break }
            lineStart = characters.index(after: lineEnd)
        }
        appendPlain(plainStart..<attributed.endIndex)
        return found.tables ? splicingQuotedTables(result, theme: theme, fontScale: fontScale, math: math) : result
    }

    /// `ns` with each table of a quote's or an alert's body (v1.18, list
    /// item 16) in its stand-in line's place (`QuotedTableSourceAttribute`,
    /// `MarkdownRenderer.quotedTable`): the table row's own string, built by
    /// `TableTextBuilder.build` from the same cells at the same zoom with
    /// the engine the body is converted with — one table renderer — and
    /// ending in its last cell's "\n", which takes the place of the line
    /// break after the stand-in (at the body's end the string is one
    /// character longer: the height reads `TableTextBuilder.textHeight`).
    /// The last step of every conversion of a body (`makeMathString`), so
    /// the view, the measurer, search and copy hold one string. The table's
    /// layout is the string's (`TableTextBuilder`: the columns from
    /// `QuotedTableSource.leading`, the air above as its top margin); the
    /// air below it is the next line's paragraph spacing before it (a
    /// table's bottom margin is not laid out: measured), or the next
    /// table's margin. Each table's characters carry its `QuotedTableBox`
    /// (what the text view draws around and between the cells), a cell's
    /// "\n" with another cell after it in its band `.quotedTableCellEnd`
    /// (copied as a tab), the string's first character `.holdsQuotedTables`.
    /// `makeMathString` calls it only for a string its run walk found a
    /// stand-in in (`mathAndTables`); one without comes back as it is.
    /// Linear in the body: built by appending, never replaced in place.
    static func splicingQuotedTables(_ ns: NSAttributedString, theme: MarkdownTheme, fontScale: CGFloat,
                                     math: MathRendering) -> NSAttributedString {
        guard ns.length > 0 else { return ns }
        var stands: [(range: NSRange, source: QuotedTableSource)] = []
        ns.enumerateAttribute(.quotedTableSource, in: NSRange(location: 0, length: ns.length)) { value, range, _ in
            guard let source = value as? QuotedTableSource else { return }
            if let last = stands.last, last.source === source, NSMaxRange(last.range) == range.location {
                stands[stands.count - 1].range.length += range.length
            } else {
                stands.append((range, source))
            }
        }
        guard !stands.isEmpty else { return ns }
        // Built front to back by appending (each piece copied once): a
        // replacement in place would move the rest of the string once per
        // table — quadratic in a long body holding many.
        let text = ns.string as NSString
        let result = NSMutableAttributedString()
        let background = NSColor(theme.backgroundColor)
        var cursor = 0
        var carried: CGFloat = 0
        var airBelow: CGFloat = 0
        func appendText(upTo end: Int) {
            guard end > cursor else { return }
            let piece = NSMutableAttributedString(attributedString:
                ns.attributedSubstring(from: NSRange(location: cursor, length: end - cursor)))
            if airBelow > 0 {
                // The air below the table above: the first line's spacing
                // before it (a table's bottom margin is not laid out).
                let paragraph = piece.mutableString.paragraphRange(for: NSRange(location: 0, length: 0))
                var styles: [(NSRange, NSParagraphStyle?)] = []
                piece.enumerateAttribute(.paragraphStyle, in: paragraph) { value, range, _ in
                    styles.append((range, value as? NSParagraphStyle))
                }
                for (range, style) in styles {
                    let spaced = (style?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                    spaced.paragraphSpacingBefore += airBelow
                    piece.addAttribute(.paragraphStyle, value: spaced, range: range)
                }
                airBelow = 0
            }
            result.append(piece)
            cursor = end
        }
        for (index, stand) in stands.enumerated() {
            var target = stand.range
            if NSMaxRange(target) < text.length, text.character(at: NSMaxRange(target)) == 0x0A {
                target.length += 1
            }
            appendText(upTo: target.location)
            let source = stand.source
            // The air above is decided here, from what is drawn above the
            // table: nothing before it in the string — the body's top —
            // takes none (the quote's padding is there), whatever row the
            // table was in the body's lines.
            let table = TableTextBuilder.build(headers: source.headers, rows: source.rows,
                                               alignments: source.alignments, style: source.style, theme: theme,
                                               fontScale: fontScale, math: math, inset: source.leading,
                                               airAbove: result.length > 0 ? source.airAbove + carried : 0)
            carried = 0
            let string = NSMutableAttributedString(attributedString: table.string)
            let whole = NSRange(location: 0, length: string.length)
            for band in table.layout.cellRanges {
                for cell in band.dropLast() {
                    string.addAttribute(.quotedTableCellEnd, value: true,
                                        range: NSRange(location: NSMaxRange(cell), length: 1))
                }
            }
            string.addAttribute(.quotedTable, value: QuotedTableBox(layout: table.layout.shifted(by: result.length),
                                                                    ruleColor: table.ruleColor,
                                                                    background: background),
                                range: whole)
            result.append(string)
            cursor = NSMaxRange(target)
            guard source.airBelow > 0, cursor < text.length else { continue }
            if index + 1 < stands.count, stands[index + 1].range.location == cursor {
                // Another table right below: its top margin takes the air.
                carried = source.airBelow
            } else {
                airBelow = source.airBelow
            }
        }
        appendText(upTo: text.length)
        // A string with no character holds no table to draw.
        if result.length > 0 {
            result.addAttribute(.holdsQuotedTables, value: true, range: NSRange(location: 0, length: 1))
        }
        return result
    }

    /// One printed piece of a text block with display formula lines (the
    /// footnote list, v1.17): a run of text lines, or one display
    /// formula with the size the screen typesets it at and the ink of the
    /// text it stands in (`printedInk`: a note's; nil = the formula ink).
    enum PrintedPiece: Equatable {
        case text(AttributedString)
        case formula(latex: String, fontSize: CGFloat, followsDisplay: Bool, ink: Color? = nil)
    }

    /// `attributed`'s lines in order for print (`PrintableTextWithFormulas`):
    /// text lines gathered into runs, each display formula alone
    /// (`DisplayMathAttribute`, the line `makeMathString` replaces) at
    /// `displayFormulaSize` of its line's text — print is at 1.0 zoom. An
    /// empty run at the end (the list's last line break) is dropped.
    static func printedPieces(of attributed: AttributedString) -> [PrintedPiece] {
        var pieces: [PrintedPiece] = []
        var text: AttributedString?
        var previousWasDisplay = false
        let characters = attributed.characters
        var lineStart = attributed.startIndex
        while true {
            let lineEnd = characters[lineStart...].firstIndex(of: "\n") ?? attributed.endIndex
            let line = attributed[lineStart..<lineEnd]
            if let run = line.runs.first(where: { $0[DisplayMathAttribute.self] != nil }),
               let latex = run[DisplayMathAttribute.self] {
                if let gathered = text { pieces.append(.text(gathered)) }
                text = nil
                let textSize = run[FormulaTextSizeAttribute.self] ?? 14
                pieces.append(.formula(latex: latex, fontSize: displayFormulaSize(textSize: textSize, fontScale: 1),
                                       followsDisplay: previousWasDisplay, ink: printedInk(of: run)))
                previousWasDisplay = true
            } else {
                if text == nil { text = AttributedString() } else { text?.append(AttributedString("\n")) }
                text?.append(AttributedString(line))
                previousWasDisplay = false
            }
            guard lineEnd < attributed.endIndex else { break }
            lineStart = characters.index(after: lineEnd)
        }
        if let gathered = text, !gathered.characters.isEmpty { pieces.append(.text(gathered)) }
        return pieces
    }

    /// A quote or alert body as its text view shows it: `renderQuotedBody`'s
    /// output (`attributed`) through `makeMathString` at the body size; an
    /// alert's formulas on its tint (`ground`, `MathGround.alert`).
    static func quotedBody(_ attributed: AttributedString, renderer: MarkdownRenderer,
                           ground: NSColor? = nil, math: MathRendering) -> NSAttributedString {
        makeMathString(from: attributed, theme: renderer.theme, fontScale: renderer.fontScale, ground: ground,
                       math: math)
    }

    /// A heading title as its text view shows it: `renderHeader`'s output
    /// (`attributed`) through `makeMathString`, formulas at the heading's size.
    static func headingTitle(_ attributed: AttributedString, level: Int, renderer: MarkdownRenderer,
                             math: MathRendering) -> NSAttributedString {
        makeMathString(from: scriptRoomTitle(attributed), mathFontSize: renderer.headerFontSize(level: level),
                       theme: renderer.theme, fontScale: renderer.fontScale, math: math)
    }

    /// A heading row's title as its text view and the measurer lay it out:
    /// marked whole (`TitleScriptRoomAttribute`) when it holds a sub- or
    /// superscript, so its first line takes the whole title's script room.
    static func scriptRoomTitle(_ attributed: AttributedString) -> AttributedString {
        guard attributed.runs[ScriptAttribute.self].contains(where: { $0.0 != nil }) else { return attributed }
        var marked = attributed
        marked[TitleScriptRoomAttribute.self] = true
        return marked
    }

    /// The size a display formula in text is typeset at: the `$$` block's
    /// (`BlockLayout.Math.fontSize` × zoom) in text at the body size (quotes,
    /// alerts), and as much smaller as its text is (`textSize`,
    /// `FormulaTextSizeAttribute`) — the footnote list's 12 pt notes take
    /// 20 × 12/14 (v1.17). Exactly the `$$` size at the body size.
    static func displayFormulaSize(textSize: CGFloat, fontScale: CGFloat) -> CGFloat {
        let ratio = textSize / (14 * fontScale)
        return abs(ratio - 1) < 0.001 ? BlockLayout.Math.fontSize * fontScale : BlockLayout.Math.fontSize * fontScale * ratio
    }

    /// What a display formula's fit takes off its line for `room` points of
    /// follower (a note's ↩; `FormulaRoomAttribute` on every formula of the
    /// footnote list, whether the ↩ follows it or not): the room on BOTH
    /// sides of the formula, in whole points — the ↩ on its right, as much
    /// left of it (`DisplayMathAttachment.placement`). One rule:
    /// every display formula of the footnote list is fitted to
    /// its line less twice the ↩'s width, and a note's last one carries the
    /// ↩'s width as room left of it, so every formula of the list sits on
    /// the hanging column's centre and the same formula is laid out the same
    /// anywhere in the list. 0 without a follower (quotes, alerts, items).
    static func roomReserve(_ room: CGFloat) -> CGFloat {
        ceil(2 * room)
    }

    /// One display formula of a quote or alert body, or of a footnote
    /// (`textSize`: its text's size; see `makeMathString`; `trailing`: what
    /// follows it on its line, appended by the caller; `lineStyle`: the
    /// line's own paragraph style — its indents, a note's hang — which the
    /// formula's line starts from, centred, with its air — a quote's or an
    /// alert's (`air`, `QuotedFormulaAirAttribute`), else the `$$` block's;
    /// a fallback keeps it as it is).
    ///
    /// The FORMULA is what is centred, never the formula with what follows
    /// it (a note's ↩): with `trailing`'s width as room left of it in its
    /// box (`DisplayMathAttachment.placement`), the formula and its ↩,
    /// centred together, put the formula's centre on the column's (else a
    /// note's last formula sat half a ↩ left of the
    /// others). `room`: a formula of the footnote list
    /// (`FormulaRoomAttribute`), fitted to its line less twice the ↩'s width
    /// whether the ↩ follows it or not (`roomReserve`). With an engine
    /// that lays out display formulas in text (`MathRendering.displayInText`)
    /// it is a `DisplayMathAttachment`: the `$$` block's rule at its line's
    /// width less its room (`roomReserve`); without one (stubs, the search placeholder),
    /// its image fitted to the line (`FittingMathAttachment`).
    private static func displayFormula(_ latex: String, theme: MarkdownTheme, fontScale: CGFloat,
                                       textSize: CGFloat, followsDisplay: Bool,
                                       air: QuotedFormulaAirAttribute.Value? = nil,
                                       trailing: NSAttributedString? = nil, room: CGFloat? = nil,
                                       ink: NSColor? = nil, lineStyle: NSParagraphStyle? = nil, ground: NSColor?,
                                       math: MathRendering) -> NSAttributedString {
        let ground = ground ?? MathGround.page(theme)
        let formulaSize = displayFormulaSize(textSize: textSize, fontScale: fontScale)
        // The text's font (the body's, exactly, at the body size).
        let textFont = theme.fonts.appKit(size: abs(textSize - 14 * fontScale) < 0.001 ? 14 * fontScale : textSize)
        func embedded(_ attachment: NSTextAttachment) -> NSAttributedString {
            // Its line's indents kept (centred between them), a copy: the
            // line's style is shared with its runs.
            let paragraph = (lineStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
            paragraph.alignment = .center
            // The air a `$$` block keeps around its formula (`MathBlockView`'s
            // `.padding(.vertical, Math.verticalPadding)`, unscaled there too),
            // as paragraph spacing of the formula's own line: it is part of the
            // string, so the measurer lays it out exactly as the view does.
            // Print gives the printed formula the same padding
            // (`PrintableQuotedFormula`).
            // Right after another display formula the gap is ONE padding, not
            // two (its spacing after already gives it).
            // In a quote or an alert the air is the quote's paragraph break
            // (`QuotedFormulaAirAttribute`: decided by the renderer,
            // which sees the formula's neighbours and the blank lines beside
            // it); the `$$` block's 8 pt stays the footnote list's.
            if let air {
                paragraph.paragraphSpacingBefore = air.above
                paragraph.paragraphSpacing = air.below
            } else {
                paragraph.paragraphSpacingBefore = followsDisplay ? 0 : BlockLayout.Math.verticalPadding
                paragraph.paragraphSpacing = BlockLayout.Math.verticalPadding
            }
            let embedded = NSMutableAttributedString(attachment: attachment)
            let range = NSRange(location: 0, length: embedded.length)
            embedded.addAttributes([.qmdDisplayMathSource: latex, .paragraphStyle: paragraph,
                                    .font: textFont], range: range)
            return embedded
        }
        /// A fallback (the LaTeX in the code font) on the line's own style —
        /// in a quote or an alert with the formula's air: the blank
        /// lines beside it take no height, so without it the source would
        /// touch the text around it.
        func styled(_ fallback: NSAttributedString) -> NSAttributedString {
            guard lineStyle != nil || air != nil else { return fallback }
            let kept = NSMutableAttributedString(attributedString: fallback)
            let whole = NSRange(location: 0, length: kept.length)
            kept.addAttribute(.paragraphStyle, value: lineStyle ?? NSParagraphStyle.default, range: whole)
            guard let air, kept.length > 0 else { return kept }
            // The air above its first line and below its last (the source
            // keeps its own line breaks), none between them.
            let text = kept.string as NSString
            let first = text.paragraphRange(for: NSRange(location: 0, length: 0))
            let last = text.paragraphRange(for: NSRange(location: kept.length - 1, length: 0))
            func spaced(above: CGFloat, below: CGFloat) -> NSParagraphStyle {
                let style = (lineStyle?.mutableCopy() as? NSMutableParagraphStyle) ?? NSMutableParagraphStyle()
                style.paragraphSpacingBefore = above
                style.paragraphSpacing = below
                return style
            }
            if first == last {
                kept.addAttribute(.paragraphStyle, value: spaced(above: air.above, below: air.below), range: first)
            } else {
                kept.addAttribute(.paragraphStyle, value: spaced(above: air.above, below: 0), range: first)
                kept.addAttribute(.paragraphStyle, value: spaced(above: 0, below: air.below), range: last)
            }
            return kept
        }
        if let inText = math.displayInText {
            // Centred on the text's cap height, as an inline formula: the
            // line is as tall as the formula, whatever its depth.
            guard let formula = inText(latex, theme, formulaSize, ink, ground) else {
                return styled(displayFallback(latex, theme: theme, fontScale: fontScale, ink: ink))
            }
            // What follows it, as wide as it is laid out: the fit leaves that
            // on both sides (`roomReserve`) — on every formula of the footnote
            // list the list's room for a note's ↩ (`room`), the ↩ there or
            // not — and the room left of it that centres it is that width in
            // whole points, rounded down (`DisplayMathAttachment.lead`).
            let follower = trailing.map { $0.size().width } ?? 0
            let reserved = roomReserve(room ?? follower)
            return embedded(DisplayMathAttachment(formula, capHeight: textFont.capHeight, reserved: reserved,
                                                  lead: floor(follower)))
        }
        // Fallback limits (accepted, as for a `$$` block that becomes a
        // ```latex block): the LaTeX keeps its own line breaks, so one body
        // line can show as several; the search fallback before the first
        // layout (`DocumentSearch.searchMathPlaceholder`) counts it as ONE
        // attachment character instead of its text; a copy writes the bare
        // LaTeX (no `$$`), as the paragraphs' italic fallback copies its
        // LaTeX without `$`.
        guard let image = math.formulaImage(latex, theme: theme, fontSize: formulaSize, color: ink) else {
            return styled(displayFallback(latex, theme: theme, fontScale: fontScale, ink: ink))
        }
        return embedded(FittingMathAttachment(image: image, capHeight: textFont.capHeight,
                                              source: displayFallback(latex, theme: theme, fontScale: fontScale,
                                                                      ink: ink)))
    }

    /// Base font + text color only. This is what `CodeBlockView` installs while
    /// the syntax highlight is still being computed in the background — and the
    /// string the measurer uses, because the highlight only changes colours, so
    /// the laid-out height is independent of it.
    static func plainCode(_ code: String, theme: MarkdownTheme, fontScale: CGFloat) -> NSAttributedString {
        let result = NSMutableAttributedString(string: code)
        let fullRange = NSRange(location: 0, length: (code as NSString).length)
        result.addAttribute(.font,
                            value: theme.fonts.appKit(size: BlockLayout.Code.codeFontSize * fontScale,
                                                      monospaced: true),
                            range: fullRange)
        result.addAttribute(.foregroundColor, value: NSColor(theme.textColor), range: fullRange)
        return result
    }

    /// Info strings that mean "plain text": the block shows no token colours.
    /// - `text` is GitHub Linguist's "Text" language (`tm_scope: none`), and
    ///   `fundamental` / `parindent` its one-word aliases; `plaintext` is the
    ///   plain-text id of highlight.js, Prism and VS Code (1.15).
    /// - The words writers use for "do not highlight this":
    ///   `plain`, `none`, `nohighlight` / `no-highlight` (highlight.js's own
    ///   opt-out), `output` and `log` (a program's output, a log file).
    ///   GitHub draws every one uncoloured (`gh api markdown`, no `pl-*`
    ///   span, 2026-11-27).
    /// - `txt`: GitHub colours it as Linguist's "Adblock Filter List", but a
    ///   writer who names a block `txt` means a text file; plain here.
    /// Deliberately NOT here: `console` (GitHub colours a shell session) and
    /// any other unknown word, which keeps the generic colouring.
    static let plainTextLanguages: Set<String> = ["text", "plaintext", "fundamental", "parindent",
                                                   "plain", "none", "nohighlight", "no-highlight",
                                                   "output", "log", "txt"]

    /// Whether a fenced block with info string `language` gets token colours.
    /// The language is the info string's first word, case-insensitive
    /// (Linguist matches names and aliases that way; ```` ```text title=x ````
    /// is still text). No info string — a bare fence, and code indented
    /// under a list item — is plain: GitHub draws it without
    /// colours, and the generic highlighter's guess painted log output,
    /// directory trees, ASCII tables and prose in code colours.
    static func colorsCodeTokens(language: String) -> Bool {
        guard let word = language.split(whereSeparator: { $0 == " " || $0 == "\t" }).first else { return false }
        return !plainTextLanguages.contains(word.lowercased())
    }

    /// The tokens the generic highlighter colours in `code` (strings,
    /// comments, numbers, keywords, type names), by ROLE, without
    /// overlaps, in the order they were found; none for a plain-text
    /// language (`colorsCodeTokens`). The window's colours
    /// (`highlightedCode`, and a fenced block's in a quote or an alert:
    /// `paintingQuotedCode`) and print's (`PrintedCode`, v1.17) are all
    /// made from this list, so they cannot disagree on a token.
    static func codeTokens(_ code: String, language: String) -> [CodeToken] {
        guard colorsCodeTokens(language: language) else { return [] }
        let fullRange = NSRange(location: 0, length: (code as NSString).length)
        var tokens: [CodeToken] = []

        // IndexSet keeps overlap checks O(log n) per match; the previous
        // array-of-ranges scan was quadratic on match-heavy blocks.
        var colored = IndexSet()

        func find(_ regex: NSRegularExpression, _ role: CodeTokenRole) {
            for match in regex.matches(in: code, range: fullRange) {
                guard let range = Range(match.range), !range.isEmpty else { continue }
                guard !colored.intersects(integersIn: range) else { continue }
                tokens.append(CodeToken(range: match.range, role: role))
                colored.insert(integersIn: range)
            }
        }

        // Strings and comments first, decided together
        // (`CodeStringsAndComments`: whichever starts first wins; they never
        // overlap), then the other tokens where neither is.
        let spans = CodeStringsAndComments.scan(code, language: language)
        for (ranges, role) in [(spans.strings, CodeTokenRole.string), (spans.comments, .comment)] {
            for range in ranges {
                tokens.append(CodeToken(range: range, role: role))
                colored.insert(integersIn: Range(range)!)
            }
        }
        find(CodeHighlightRegex.number, .number)
        find(CodeHighlightRegex.keyword, .keyword)
        find(CodeHighlightRegex.type, .type)
        return tokens
    }

    /// `plainCode` with the generic token colours (strings, comments, numbers,
    /// keywords, type names) — what `CodeBlockView` installs once its
    /// background task has built it. Colours only: the characters and fonts
    /// are `plainCode`'s, so the measured height and search are unchanged.
    /// A plain-text language (`colorsCodeTokens`) gets `plainCode` as is.
    static func highlightedCode(_ code: String, language: String,
                                theme: MarkdownTheme, fontScale: CGFloat) -> NSAttributedString {
        let plain = plainCode(code, theme: theme, fontScale: fontScale)
        let result = NSMutableAttributedString(attributedString: plain)
        guard paintCodeTokens(of: code, at: 0, language: language, in: result, theme: theme) else { return plain }
        return result
    }

    /// Paints `code`'s token colours on `string`, the code standing at
    /// `location`. Each role's colour is converted to AppKit once per call,
    /// never once per token (SwiftUI's `Color` → `NSColor` is not cheap).
    /// Whether anything was painted.
    @discardableResult
    static func paintCodeTokens(of code: String, at location: Int, language: String,
                                in string: NSMutableAttributedString, theme: MarkdownTheme) -> Bool {
        let tokens = codeTokens(code, language: language)
        guard !tokens.isEmpty else { return false }
        var colors: [CodeTokenRole: NSColor] = [:]
        for token in tokens {
            let color = colors[token.role] ?? NSColor(token.role.color(in: theme))
            colors[token.role] = color
            string.addAttribute(.foregroundColor, value: color,
                                range: NSRange(location: location + token.range.location, length: token.range.length))
        }
        return true
    }

    /// `ns` with the token colours of every fenced block of a quote's or an
    /// alert's body (`QuotedCodeBox`, 1.17) painted on it — the code block's
    /// highlighter on the box's own lines, the language the box carries.
    /// Painted HERE, on the converted string, and not by the renderer: token
    /// runs built in an `AttributedString` (both scopes) more than doubled a
    /// quote-heavy document's parse. Colours only, so the measured height,
    /// search and copy are the renderer's string's. Called by
    /// `makeNSAttributedString`'s conversion without formulas, the one a
    /// box's lines always take: a body is converted line by line
    /// (`makeMathString`) and a code line holds no formula, so the view's
    /// string and the measurer's are painted alike.
    static func paintingQuotedCode(_ ns: NSAttributedString, theme: MarkdownTheme) -> NSAttributedString {
        guard ns.length > 0 else { return ns }
        var boxes: [(range: NSRange, box: QuotedCodeBox)] = []
        ns.enumerateAttribute(.quotedCode, in: NSRange(location: 0, length: ns.length)) { value, range, _ in
            if let box = value as? QuotedCodeBox { boxes.append((range, box)) }
        }
        guard !boxes.isEmpty else { return ns }
        let result = NSMutableAttributedString(attributedString: ns)
        let characters = ns.string as NSString
        for (range, box) in boxes {
            // The box's lines as the renderer joined them: a line break the
            // body put after its last line is not one of them.
            var lines = range
            if lines.length > 0, characters.character(at: NSMaxRange(lines) - 1) == 0x0A { lines.length -= 1 }
            paintCodeTokens(of: characters.substring(with: lines), at: lines.location, language: box.language,
                            in: result, theme: theme)
        }
        return result
    }
}

/// What a code token is, for its colour: the theme slot it takes
/// (`MarkdownTheme.stringColor` …), on screen and on paper.
enum CodeTokenRole: CaseIterable, Sendable {
    case string, comment, number, keyword, type

    func color(in theme: MarkdownTheme) -> Color {
        switch self {
        case .string: return theme.stringColor
        case .comment: return theme.commentColor
        case .number: return theme.numberColor
        case .keyword: return theme.keywordColor
        case .type: return theme.typeColor
        }
    }
}

/// One coloured token of a code block (`BlockTextConverter.codeTokens`):
/// where it is in the code (UTF-16, as NSString counts) and its role.
struct CodeToken: Equatable, Sendable {
    let range: NSRange
    let role: CodeTokenRole
}

// MARK: - Static Regex Patterns (compiled once, reused)
// File-scope (not members of a View) so they are not swept into a View's
// implicit @MainActor isolation — the highlight runs on a background task.
private enum CodeHighlightRegex {
    /// The generic line comment: from the line's first `//`, `#` or `--` to
    /// its end, for a language not in `CodeCommentStyle`'s table
    /// (`CodeStringsAndComments`).
    static let comment = try! NSRegularExpression(pattern: #"(//.*|#.*|--.*)"#)
    static let number = try! NSRegularExpression(pattern: #"\b\d+\.?\d*\b"#)
    static let keyword = try! NSRegularExpression(pattern: #"\b(func|function|def|class|struct|enum|let|var|const|if|else|for|while|return|import|from|pub|fn|async|await|try|catch|throw|new|self|this|nil|null|true|false|None|True|False)\b"#)
    static let type = try! NSRegularExpression(pattern: #"\b[A-Z][a-zA-Z0-9]*\b"#)
}

// MARK: - Strings and comments

/// The comment and string forms a code block's language has (v1.17), for
/// `CodeStringsAndComments`: which openers are REAL comments in it, and
/// where (`#` right after `$` in a shell is not one), and which strings it
/// has beyond the generic `"…"` and `'…'`. A language not in the table has
/// none of them: its strings and comments are the highlighter's old ones,
/// unchanged. The language is the info string's first word,
/// case-insensitive (`colorsCodeTokens`); the names are Linguist's
/// languages and aliases as writers put them on fences.
struct CodeCommentStyle: OptionSet, Sendable {
    let rawValue: Int

    // The comment forms.
    /// `//` to the end of the line.
    static let slashes = CodeCommentStyle(rawValue: 1 << 0)
    /// `#` to the end of the line.
    static let hash = CodeCommentStyle(rawValue: 1 << 1)
    /// `--` to the end of the line.
    static let dashes = CodeCommentStyle(rawValue: 1 << 2)
    /// `/*` to the next `*/`, over lines.
    static let block = CodeCommentStyle(rawValue: 1 << 3)
    /// PowerShell's `<#` to the next `#>`, over lines.
    static let angleBlock = CodeCommentStyle(rawValue: 1 << 4)

    // Where `#` and `--` open one (none of these: anywhere outside a string).
    /// `#` only at a line's start or after white space (YAML, Make,
    /// Dockerfile, INI: `url: http://x#top` holds none).
    static let hashAfterSpace = CodeCommentStyle(rawValue: 1 << 5)
    /// A shell's `#`: at a line's start, after white space or after `;`,
    /// `|`, `&` or `(` — never right after `$` or `{` or inside a word
    /// (`$#`, `${#a}`, `${a#b}`, `${p##*/}`, `x.io/#/a`, `$((2#101))`); one
    /// that could open a comment inside `$( … )` on its line gets the old
    /// handling (a string after it wins).
    static let hashShell = CodeCommentStyle(rawValue: 1 << 6)
    /// A shell session: a `#` that begins a line is the root prompt, so it
    /// gets the old handling.
    static let prompt = CodeCommentStyle(rawValue: 1 << 7)
    /// Perl's `#`: at a line's start, after white space or after `;`, `{`,
    /// `}`, `(`, `)` or `,` — never after `$` (`$#list`) or as a delimiter
    /// (`s#a#b#g`).
    static let hashPerl = CodeCommentStyle(rawValue: 1 << 8)
    /// PHP: `#[` begins an attribute, not a comment.
    static let hashAttribute = CodeCommentStyle(rawValue: 1 << 9)
    /// Haskell's family: `--` inside a longer operator (`-->`, `|--`) opens
    /// nothing.
    static let dashOperators = CodeCommentStyle(rawValue: 1 << 10)
    /// A generic ```sql block's `#`: MySQL's comment where it begins the
    /// line or stands alone after white space (`select 1 # note`). Touching
    /// a word it is code in the other dialects: a T-SQL temporary table
    /// (`from #t`), PostgreSQL's `#>` / `#>>`, `a#b`.
    static let hashSQL = CodeCommentStyle(rawValue: 1 << 14)
    /// Make's `#`: a comment anywhere (`CFLAGS = -O2#c`) unless written
    /// `\#`. A recipe line (a tab first) is the shell's, so there only at
    /// the line's start or after white space, as before.
    static let hashMake = CodeCommentStyle(rawValue: 1 << 15)

    // Strings beyond `"…"` and `'…'`.
    /// A pair of backticks (JavaScript's templates, Go's raw strings).
    static let backticks = CodeCommentStyle(rawValue: 1 << 11)
    /// `"""…"""` and `'''…'''` are one string.
    static let tripleQuotes = CodeCommentStyle(rawValue: 1 << 12)
    /// `${…}` inside `"…"` belongs to the string, quotes inside it included
    /// (`"${a + "//"}"`), when it closes on its line.
    static let interpolation = CodeCommentStyle(rawValue: 1 << 13)

    // Text that holds openers and quotes as plain characters.
    /// JavaScript's regex literal (`/[/*]/g`, `/"/`): a `/` where an
    /// expression begins, to its closing `/` on the line. Nothing inside it
    /// opens a string or a comment — its `/*` used to run to the next `*/`
    /// in the block, lines further. It takes no colour of its own.
    static let regexLiterals = CodeCommentStyle(rawValue: 1 << 16)
    /// A shell's here-document (`<<EOF`, `<<-EOF`, `<<'EOF'`, `<<"EOF"`):
    /// its body, from the next line to the terminator line, opens no
    /// comment (`# Title` there is text the command reads), and a string in
    /// it ends inside it. One whose terminator line never comes opens
    /// nothing.
    static let heredocs = CodeCommentStyle(rawValue: 1 << 17)

    static func of(language: String) -> CodeCommentStyle {
        guard let word = language.split(whereSeparator: { $0 == " " || $0 == "\t" }).first else { return [] }
        return byLanguage[word.lowercased()] ?? []
    }

    private static let byLanguage: [String: CodeCommentStyle] = {
        var table: [String: CodeCommentStyle] = [:]
        func add(_ names: [String], _ style: CodeCommentStyle) {
            for name in names { table[name] = style }
        }
        // The C family: `//` and `/* */`.
        add(["c", "h", "cpp", "c++", "cc", "cxx", "hpp", "hxx", "objc", "objective-c", "objectivec", "obj-c",
             "objective-c++", "objc++", "m", "mm", "java", "rust", "rs", "csharp", "cs", "c#", "jsonc", "json5",
             "d", "solidity", "sol", "proto", "protobuf", "glsl", "hlsl", "wgsl", "verilog", "systemverilog", "sv",
             "cuda", "cu", "metal", "qml", "vala", "haxe", "hx", "apex", "arduino", "ino", "scss", "less", "sass"],
            [.slashes, .block])
        add(["javascript", "js", "jsx", "mjs", "cjs", "typescript", "ts", "tsx", "mts", "cts"],
            [.slashes, .block, .backticks, .regexLiterals])
        add(["go", "golang"], [.slashes, .block, .backticks])
        add(["swift"], [.slashes, .block, .tripleQuotes])
        add(["kotlin", "kt", "kts", "scala", "dart", "groovy", "gradle"],
            [.slashes, .block, .tripleQuotes, .interpolation])
        add(["zig"], [.slashes])
        add(["css"], [.block])
        add(["php"], [.slashes, .hash, .block, .hashAttribute])
        add(["hcl", "terraform", "tf"], [.slashes, .hash, .block])
        // `#` to the end of the line.
        add(["ruby", "rb", "r", "nim", "coffeescript", "coffee", "crystal", "cr", "tcl", "awk", "gdscript",
             "graphql", "gql", "nix", "starlark", "bzl", "bazel", "raku", "cmake"], [.hash])
        add(["python", "py", "python3", "py3", "julia", "jl", "elixir", "ex", "exs", "toml"], [.hash, .tripleQuotes])
        add(["bash", "sh", "shell", "shellscript", "zsh", "fish", "ksh"], [.hash, .hashShell, .interpolation, .heredocs])
        add(["console", "shell-session", "sh-session", "shellsession"],
            [.hash, .hashShell, .prompt, .interpolation])
        add(["perl", "pl"], [.hash, .hashPerl])
        add(["yaml", "yml", "dockerfile", "docker", "containerfile", "ini", "conf",
             "properties", "gitignore", "dotenv", "env", "editorconfig"], [.hash, .hashAfterSpace])
        add(["make", "makefile", "mk"], [.hash, .hashMake])
        add(["powershell", "ps1", "pwsh"], [.hash, .angleBlock])
        // `--` to the end of the line (SQL with `/* */` too, MySQL with `#`,
        // and a generic ```sql block with MySQL's `#` where no dialect reads
        // it as code; AppleScript with `#` too).
        add(["sql"], [.dashes, .block, .hash, .hashSQL])
        add(["postgresql", "postgres", "psql", "pgsql", "plsql", "plpgsql", "tsql", "sqlite", "mssql"],
            [.dashes, .block])
        add(["mysql"], [.dashes, .block, .hash])
        add(["lua", "ada", "vhdl", "eiffel"], [.dashes])
        add(["applescript"], [.dashes, .hash])
        add(["haskell", "hs", "elm", "purescript", "idris", "agda"], [.dashes, .dashOperators])
        return table
    }()
}

/// A code block's strings and comments for the generic highlighter (v1.17):
/// whichever starts first wins and runs to its own end. A string holding
/// `//`, `#`, `/*` or `--` stays a string (`"http://x"`); a comment holding
/// a quote stays a comment, and an apostrophe in it (`// don't`) opens no
/// string. Before, every string was taken first, and a comment overlapping
/// one was dropped whole: a comment quoting a name lost its colour, and an
/// apostrophe in a comment opened a string that ran to the next apostrophe,
/// lines further.
///
/// A language in `CodeCommentStyle`'s table: one walk, left to right. A
/// quote with its match after it opens a string to that match (no escapes,
/// over lines: the old string; triple quotes, backticks and `${…}` where
/// the language has them). One of the language's own comment openers, in
/// a place where it opens one, opens a comment to the line's end (`/*` to
/// the next `*/`, `<#` to `#>`); nothing inside either opens anything. An
/// opener in a doubtful place (a shell's `#` inside `$( … )`, a session's
/// root prompt) gets the old handling: a comment to the line's end unless
/// a string or a comment of the walk overlaps it. An opener in a place
/// where it is no comment (`$#`, `\/\/`, `http://x`, `#[`, `-->`) and an
/// opener the language does not have open nothing (`#if DEBUG` in Swift is
/// code, as on GitHub). Text that holds openers as characters is known by
/// where it stands: a JavaScript regex literal is stepped over (its `/*`
/// and quotes open nothing), and a shell here-document's body opens no
/// comment (its strings are strings, ending inside it).
///
/// An opener whose closing is nowhere after it in the block — a `/*` or
/// `<#` alone, a here-document whose terminator line never comes — opens
/// nothing, so a stray one costs at most its own line. One that does find
/// a closing is taken as real and runs to it: the walk cannot tell a false
/// `/*` by its closing, only by where it stands (the regex literal above).
///
/// Any other language: the walk takes the strings alone and the generic
/// line comment (`//`, `#` or `--` to the line's end) follows as before,
/// dropped where it overlaps a string — exactly the old highlighter.
///
/// Linear: every search starts where the walk is and the walk resumes after
/// what it found; a quote, triple quote, `*/` or `#>` not found after one
/// place is not searched for again; a regex literal that does not close
/// fails once per line; here-document terminators are looked up in an
/// index of the block's lines made once; the line's end and start are
/// cached per line.
enum CodeStringsAndComments {
    static func scan(_ code: String, language: String) -> (strings: [NSRange], comments: [NSRange]) {
        let style = CodeCommentStyle.of(language: language)
        var walk = Walk(units: Array(code.utf16), style: style)
        walk.run()
        if style.isEmpty {
            var generic = IndexSet()
            for match in CodeHighlightRegex.comment.matches(in: code, range: NSRange(location: 0, length: walk.units.count)) {
                guard let range = Range(match.range), !range.isEmpty,
                      !walk.stringSet.intersects(integersIn: range) else { continue }
                generic.insert(integersIn: range)
            }
            walk.comments.formUnion(generic)
        } else {
            walk.keepDoubtfulComments()
        }
        return (walk.strings, walk.comments.rangeView.map { NSRange($0) })
    }

    /// Where an opener stands, for whether it opens a comment.
    private enum Opening { case comment, doubtful, nothing }

    private struct Walk {
        let units: [UInt16]
        let style: CodeCommentStyle
        var strings: [NSRange] = []
        var stringSet = IndexSet()
        var comments = IndexSet()
        /// Openers in a doubtful place, at most one per line (a later one
        /// on the line is inside the first one's comment).
        private var doubtful: [Int] = []
        private var doubtfulLineEnd = -1
        private var unmatched: Set<UInt16> = []
        private var unmatchedTriple: Set<UInt16> = []
        private var noBlockClose = false
        private var noAngleClose = false
        private var interpolationOffBefore = 0
        /// A shell's open `$(` on the line that ends at `shellLineEnd`.
        private var shellDepth = 0
        private var shellLineEnd = -1
        /// A shell's open `((` (arithmetic) on the line that ends at
        /// `arithmeticLineEnd`: a `<<` there is a shift.
        private var arithmeticDepth = 0
        private var arithmeticLineEnd = -1
        /// The line (by its end) on which a `[` right after a `/` is still
        /// open (`slashClass`), and the unit a `\` in it escapes.
        private var slashClassLineEnd = -1
        private var slashClassEscaped = -1
        /// The line (by its end) on which a regex literal did not close:
        /// no later one on that line is tried.
        private var regexFailedLineEnd = -1
        /// Here-document bodies found so far, in order, and the first one
        /// that does not end before the walk.
        private var heredocBodies: [Range<Int>] = []
        private var heredocCursor = 0
        /// The opener line (by its end) of the last body found, and where
        /// the next body of that line starts (`cat <<A <<B`: B's after A's).
        private var heredocLineEnd = -1
        private var heredocNextStart = 0
        private var terminators: HeredocTerminators?
        private var cachedFrom = -1
        private var cachedEnd = -1
        private var cachedStartLineEnd = -1
        private var cachedStart = 0

        private static let doubleQuote: UInt16 = 0x22, singleQuote: UInt16 = 0x27, backtick: UInt16 = 0x60
        private static let slash: UInt16 = 0x2F, star: UInt16 = 0x2A, hash: UInt16 = 0x23, dash: UInt16 = 0x2D
        private static let backslash: UInt16 = 0x5C, colon: UInt16 = 0x3A, dollar: UInt16 = 0x24
        private static let openParen: UInt16 = 0x28, closeParen: UInt16 = 0x29
        private static let openBrace: UInt16 = 0x7B, closeBrace: UInt16 = 0x7D, openBracket: UInt16 = 0x5B
        private static let closeBracket: UInt16 = 0x5D
        private static let less: UInt16 = 0x3C, greater: UInt16 = 0x3E, tab: UInt16 = 0x09

        init(units: [UInt16], style: CodeCommentStyle) {
            self.units = units
            self.style = style
        }

        mutating func run() {
            var index = 0
            while index < units.count {
                if let end = string(at: index) {
                    strings.append(NSRange(location: index, length: end - index))
                    stringSet.insert(integersIn: index..<end)
                    index = end
                    continue
                }
                if !style.isEmpty, let end = comment(at: index) {
                    comments.insert(integersIn: index..<end)
                    index = end
                    continue
                }
                if style.contains(.regexLiterals), let end = regexLiteral(at: index) {
                    index = end
                    continue
                }
                if style.contains(.heredocs), units[index] == Self.less, !inHeredocBody(index) {
                    noteHeredoc(at: index)
                }
                if style.contains(.block) { trackSlashClass(at: index) }
                if style.contains(.hashShell) { trackShellParens(at: index) }
                index += 1
            }
        }

        /// The old handling for the doubtful openers: a comment to the
        /// line's end where no string and no comment of the walk overlaps it.
        mutating func keepDoubtfulComments() {
            var kept = IndexSet()
            for start in doubtful {
                let range = start..<lineEnd(from: start)
                guard !range.isEmpty, !stringSet.intersects(integersIn: range),
                      !comments.intersects(integersIn: range) else { continue }
                kept.insert(integersIn: range)
            }
            comments.formUnion(kept)
        }

        // MARK: Strings

        /// The end (past its closing quote) of the string opening at `index`.
        private mutating func string(at index: Int) -> Int? {
            let unit = units[index]
            guard unit == Self.doubleQuote || unit == Self.singleQuote
                    || (unit == Self.backtick && style.contains(.backticks)) else { return nil }
            if style.contains(.tripleQuotes), unit != Self.backtick, index + 2 < units.count,
               units[index + 1] == unit, units[index + 2] == unit, !unmatchedTriple.contains(unit) {
                if let close = findTriple(unit, from: index + 3) { return close + 3 }
                unmatchedTriple.insert(unit)
            }
            if unit == Self.doubleQuote, style.contains(.interpolation), index >= interpolationOffBefore,
               let end = interpolatedString(from: index) {
                return end
            }
            if let body = heredocBody(containing: index) {
                // Ends inside the body or is none. Not remembered as
                // unmatched: a match after the body still closes a quote
                // there; and none in the rest of the body means no later
                // quote of this kind in it searches again.
                var at = index + 1
                while at < body.upperBound, units[at] != unit { at += 1 }
                return at < body.upperBound ? at + 1 : nil
            }
            guard !unmatched.contains(unit) else { return nil }
            if let close = find(unit, from: index + 1) { return close + 1 }
            unmatched.insert(unit)
            return nil
        }

        /// A `"…"` holding `${…}` that closes on its line, quotes inside it
        /// included; nil without `${` (the plain string decides) or when it
        /// does not close on the line (then nothing more on that line tries).
        private mutating func interpolatedString(from start: Int) -> Int? {
            let end = lineEnd(from: start)
            var at = start + 1
            var interpolated = false
            while at < end {
                let unit = units[at]
                if unit == Self.doubleQuote { return interpolated ? at + 1 : nil }
                if unit == Self.dollar, at + 1 < end, units[at + 1] == Self.openBrace {
                    interpolated = true
                    var depth = 1
                    at += 2
                    while at < end, depth > 0 {
                        let inner = units[at]
                        if inner == Self.openBrace {
                            depth += 1
                        } else if inner == Self.closeBrace {
                            depth -= 1
                        } else if inner == Self.doubleQuote || inner == Self.singleQuote {
                            var close = at + 1
                            while close < end, units[close] != inner { close += 1 }
                            guard close < end else { break }
                            at = close
                        }
                        at += 1
                    }
                    if depth > 0 { break }
                    continue
                }
                at += 1
            }
            interpolationOffBefore = end
            return nil
        }

        // MARK: Comments

        /// The end of the comment opening at `index`, if one does.
        private mutating func comment(at index: Int) -> Int? {
            let unit = units[index]
            let next: UInt16 = index + 1 < units.count ? units[index + 1] : 0
            if style.contains(.heredocs), inHeredocBody(index) { return nil }
            switch unit {
            case Self.slash where next == Self.slash && style.contains(.slashes):
                return escapedOrURL(index) ? nil : lineEnd(from: index)
            case Self.slash where next == Self.star && style.contains(.block):
                guard !escapedOrURL(index), !noBlockClose, !insideSlashClass(index) else { return nil }
                if let close = findPair(Self.star, Self.slash, from: index + 2) { return close + 2 }
                noBlockClose = true
                return nil
            case Self.less where next == Self.hash && style.contains(.angleBlock) && !noAngleClose:
                if let close = findPair(Self.hash, Self.greater, from: index + 2) { return close + 2 }
                noAngleClose = true
                return nil
            case Self.hash where style.contains(.hash):
                switch hashOpening(at: index, next: next) {
                case .comment: return lineEnd(from: index)
                case .doubtful: noteDoubtful(index)
                case .nothing: break
                }
                return nil
            case Self.dash where next == Self.dash && style.contains(.dashes):
                if style.contains(.dashOperators), insideOperator(index) { return nil }
                return lineEnd(from: index)
            default:
                return nil
            }
        }

        private mutating func hashOpening(at index: Int, next: UInt16) -> Opening {
            let previous: UInt16? = index > 0 ? units[index - 1] : nil
            let lineStart = previous.map(Self.isTerminator) ?? true
            let afterBlank = previous.map(Self.isBlank) ?? false
            if style.contains(.hashAttribute), next == Self.openBracket { return .nothing }
            if style.contains(.prompt), firstOnLine(index) { return .doubtful }
            if style.contains(.hashShell) {
                // Inside a word first: `$((2#101))` and `$(echo a#b)` hold no
                // comment however deep in `$( … )` they stand.
                let separator = previous.map { [0x3B, 0x7C, 0x26, 0x28].contains($0) } ?? false   // ; | & (
                guard lineStart || afterBlank || separator else { return .nothing }
                if shellDepth > 0, lineEnd(from: index) == shellLineEnd { return .doubtful }
                return .comment
            }
            if style.contains(.hashSQL) {
                let alone = next == 0 || Self.isBlank(next) || Self.isTerminator(next)
                return firstOnLine(index) || (afterBlank && alone) ? .comment : .nothing
            }
            if style.contains(.hashMake) {
                if previous == Self.backslash { return .nothing }
                guard units[startOfLine(index)] == Self.tab else { return .comment }
                return lineStart || afterBlank ? .comment : .nothing
            }
            if style.contains(.hashPerl) {
                let separator = previous.map { [0x3B, 0x7B, 0x7D, 0x28, 0x29, 0x2C].contains($0) } ?? false
                return lineStart || afterBlank || separator ? .comment : .nothing
            }
            if style.contains(.hashAfterSpace) { return lineStart || afterBlank ? .comment : .nothing }
            return .comment
        }

        private mutating func noteDoubtful(_ index: Int) {
            guard index >= doubtfulLineEnd else { return }
            doubtful.append(index)
            doubtfulLineEnd = lineEnd(from: index)
        }

        /// `/` right after `\` (an escaped slash in a regex), or the `//` of
        /// a URL outside a string: right after a scheme's `:` and followed by
        /// the URL's next character (`https://x`). A URL never has a blank or
        /// the line's end right after `://`, so `default:// fall` is a label
        /// and a comment; and `/*` after a `:` (`case X:/* c */`) is no URL.
        private func escapedOrURL(_ index: Int) -> Bool {
            if index > 0, units[index - 1] == Self.backslash { return true }
            guard index >= 2, units[index - 1] == Self.colon,
                  index + 2 < units.count, units[index + 1] == Self.slash,
                  !Self.isBlank(units[index + 2]), !Self.isTerminator(units[index + 2]) else { return false }
            var at = index - 2
            while at >= 0, Self.isSchemeCharacter(units[at]) { at -= 1 }
            let first = at + 1
            guard first < index - 1, Self.isLetter(units[first]) else { return false }
            return at < 0 || !(Self.isLetter(units[at]) || Self.isDigit(units[at]) || units[at] == 0x5F)
        }

        /// Haskell's lexing: dashes touching another symbol make an operator.
        private func insideOperator(_ index: Int) -> Bool {
            if index > 0, Self.isOperatorSymbol(units[index - 1]) || units[index - 1] == Self.dash { return true }
            var at = index
            while at < units.count, units[at] == Self.dash { at += 1 }
            return at < units.count && Self.isOperatorSymbol(units[at])
        }

        private mutating func trackShellParens(at index: Int) {
            let unit = units[index]
            let next: UInt16 = index + 1 < units.count ? units[index + 1] : 0
            if unit == Self.dollar, next == Self.openParen {
                let end = lineEnd(from: index)
                if end != shellLineEnd { shellDepth = 0; shellLineEnd = end }
                shellDepth += 1
            } else if unit == Self.closeParen, shellDepth > 0, lineEnd(from: index) == shellLineEnd {
                shellDepth -= 1
            }
            // Arithmetic, `$(( … ))` or `(( … ))`, on its line.
            if unit == Self.openParen, next == Self.openParen, index == 0 || units[index - 1] != Self.openParen {
                let end = lineEnd(from: index)
                if end != arithmeticLineEnd { arithmeticDepth = 0; arithmeticLineEnd = end }
                arithmeticDepth += 1
            } else if unit == Self.closeParen, next == Self.closeParen, arithmeticDepth > 0,
                      lineEnd(from: index) == arithmeticLineEnd {
                arithmeticDepth -= 1
            }
        }

        // MARK: Regex literals

        /// The end (past its flags) of the JavaScript regex literal at
        /// `index`: a `/` where an expression begins (`regexMayStart`), to
        /// the next `/` on its line that is neither escaped nor inside a
        /// `[…]` class (`/[/*]/g`). Nil when it does not close on its line;
        /// then no later `/` on that line is tried, so a line is scanned for
        /// a closing at most once (`= /[/[/[…` would scan its rest again from
        /// every `/`).
        private mutating func regexLiteral(at index: Int) -> Int? {
            guard units[index] == Self.slash, index + 1 < units.count,
                  units[index + 1] != Self.slash, units[index + 1] != Self.star,
                  regexMayStart(before: index) else { return nil }
            let end = lineEnd(from: index)
            guard end != regexFailedLineEnd else { return nil }
            var at = index + 1
            var inClass = false
            while at < end {
                let unit = units[at]
                if unit == Self.backslash {
                    at += 2
                    continue
                }
                if inClass {
                    if unit == Self.closeBracket { inClass = false }
                } else if unit == Self.openBracket {
                    inClass = true
                } else if unit == Self.slash {
                    at += 1
                    while at < end, Self.isLetter(units[at]) { at += 1 }
                    return at
                }
                at += 1
            }
            regexFailedLineEnd = end
            return nil
        }

        /// Whether a `/` at `index` begins an expression (a regex) rather
        /// than divides, by the token before it: at the block's start, after
        /// an operator or an opening `(` `[` `{` `,` `;` `:`, or after a
        /// keyword that takes an expression (`return /a/`). Never after a
        /// name, a number, a quote, `)` `]` `}` or `++` / `--` (`a++ / 2 // c`
        /// divides, and its comment stays one), and never after `<`: JSX's
        /// `</a>` and `<A b={c} />` are tags, and reading their `/` as a regex
        /// would hide a string or a `{/* comment */}` later on the line.
        /// The token may stand on an earlier line, past blank lines and
        /// comments: JavaScript inserts no semicolon before a `/`, so a line
        /// that starts with one continues the line before it (`price` then
        /// `/ count // per item` divides; `x = 1;` then `/re/.test(s)` is a
        /// regex).
        private func regexMayStart(before index: Int) -> Bool {
            var at = index - 1
            while at >= 0, Self.isBlank(units[at]) || Self.isTerminator(units[at]) || comments.contains(at) {
                at -= 1
            }
            guard at >= 0 else { return true }
            let previous = units[at]
            // `a++ / 2`, `i-- / 2`: a postfix operator ends an operand.
            if previous == 0x2B || previous == Self.dash { return !(at > 0 && units[at - 1] == previous) }
            // ( , = : [ ! & | ? { ; * % ~ ^ >
            if [0x28, 0x2C, 0x3D, 0x3A, 0x5B, 0x21, 0x26, 0x7C, 0x3F, 0x7B, 0x3B, 0x2A, 0x25, 0x7E, 0x5E,
                0x3E].contains(previous) {
                return true
            }
            guard Self.isWordCharacter(previous) else { return false }
            var start = at
            while start > 0, at - start + 1 < Self.longestRegexKeyword, Self.isWordCharacter(units[start - 1]) {
                start -= 1
            }
            if start > 0, Self.isWordCharacter(units[start - 1]) { return false }
            guard at > start else { return false }   // no keyword has one letter
            return Self.regexKeywords.contains(Array(units[start...at]))
        }

        /// A `[` right after a `/` (or `/^`) opens a regex's class
        /// (`/[/*]/`): code of these languages hardly ever has `/[` (an
        /// Objective-C `y/[obj count]` is the one exception, and loses only a
        /// `/*` inside its brackets). It stays open to its `]` on the line,
        /// and a `/*` inside it opens
        /// nothing — a regex the walk does not step over (after `)`:
        /// `if (ok) /[/*]/.test(s)`; Swift's `/[/*]/`) cannot reach a later
        /// `*/` from its class.
        private mutating func trackSlashClass(at index: Int) {
            // The unit after a `\` in the class is escaped (`\]` stays in
            // it, `\\]` closes it), as in `regexLiteral`.
            guard index != slashClassEscaped else { return }
            let unit = units[index]
            if unit == Self.openBracket, index > 0,
               units[index - 1] == Self.slash || (index > 1 && units[index - 1] == 0x5E && units[index - 2] == Self.slash) {
                slashClassLineEnd = lineEnd(from: index)
            } else if unit == Self.backslash, insideSlashClass(index) {
                slashClassEscaped = index + 1
            } else if unit == Self.closeBracket {
                slashClassLineEnd = -1
            }
        }

        private mutating func insideSlashClass(_ index: Int) -> Bool {
            slashClassLineEnd >= 0 && lineEnd(from: index) == slashClassLineEnd
        }

        private static let regexKeywords: Set<[UInt16]> = Set(
            ["return", "typeof", "instanceof", "in", "of", "new", "delete", "void", "throw", "case", "do", "else",
             "yield", "await"].map { Array($0.utf16) })
        private static let longestRegexKeyword = 10   // "instanceof"

        // MARK: Here-documents

        /// Records the body of a here-document whose `<<` (not `<<<`) is at
        /// `index`: from the line after the opener's — after the previous
        /// body of that line for a second one (`cat <<A <<B`) — to its
        /// terminator line, the delimiter alone on a line (after tabs for
        /// `<<-`). Nothing inside arithmetic on its line (`$(( a << b ))`,
        /// `(( x <<= 1 ))` shift, even when a later line is `b`), and
        /// nothing when the delimiter is no word or its terminator line
        /// never comes: any other stray `<<` costs nothing.
        private mutating func noteHeredoc(at index: Int) {
            guard index + 2 < units.count, units[index + 1] == Self.less, units[index + 2] != Self.less,
                  index == 0 || units[index - 1] != Self.less else { return }
            let end = lineEnd(from: index)
            guard arithmeticDepth == 0 || end != arithmeticLineEnd else { return }
            var at = index + 2
            let stripsTabs = at < end && units[at] == Self.dash
            if stripsTabs { at += 1 }
            while at < end, Self.isBlank(units[at]) { at += 1 }
            guard let delimiter = heredocDelimiter(from: at, to: end) else { return }
            let bodyStart = end == heredocLineEnd ? heredocNextStart : end + 1
            guard bodyStart < units.count else { return }
            if terminators == nil { terminators = HeredocTerminators(units) }
            guard let bodyEnd = terminators?.terminatorEnd(delimiter, stripsTabs: stripsTabs, from: bodyStart)
            else { return }
            heredocBodies.append(bodyStart..<bodyEnd)
            heredocLineEnd = end
            heredocNextStart = bodyEnd + 1
        }

        /// The delimiter word at `start` with its quotes removed (`'EOF'`,
        /// `"EOF"`, `\EOF` → `EOF`), up to a blank or one of `; & | ( ) < >`;
        /// nil when empty, when a quote does not close, or when longer than
        /// any line `HeredocTerminators` keeps. Reads at most that many units.
        private func heredocDelimiter(from start: Int, to end: Int) -> [UInt16]? {
            let longest = HeredocTerminators.longest
            var word: [UInt16] = []
            var at = start
            while at < end, word.count <= longest {
                let unit = units[at]
                if Self.isBlank(unit) || [0x3B, 0x26, 0x7C, 0x28, 0x29, 0x3C, 0x3E].contains(unit) { break }
                if unit == Self.singleQuote || unit == Self.doubleQuote {
                    var close = at + 1
                    while close < end, close - at <= longest + 1, units[close] != unit { close += 1 }
                    guard close < end, units[close] == unit else { return nil }
                    word.append(contentsOf: units[(at + 1)..<close])
                    at = close + 1
                } else if unit == Self.backslash, at + 1 < end {
                    word.append(units[at + 1])
                    at += 2
                } else {
                    word.append(unit)
                    at += 1
                }
            }
            return word.isEmpty || word.count > longest ? nil : word
        }

        /// The here-document body holding `index`, if one does. Asked in
        /// walk order, so the cursor only moves forward.
        private mutating func heredocBody(containing index: Int) -> Range<Int>? {
            while heredocCursor < heredocBodies.count, heredocBodies[heredocCursor].upperBound <= index {
                heredocCursor += 1
            }
            guard heredocCursor < heredocBodies.count, heredocBodies[heredocCursor].contains(index) else { return nil }
            return heredocBodies[heredocCursor]
        }

        private mutating func inHeredocBody(_ index: Int) -> Bool { heredocBody(containing: index) != nil }

        /// The block's lines by their text, made once per scan at the first
        /// `<<`, so finding a terminator line is a lookup: a search from
        /// every `<<` would run to the end of the block for each one that
        /// has none (a run of `x << y` shifts).
        private struct HeredocTerminators {
            /// A longer line is no delimiter anyone writes; it is not kept.
            static let longest = 64
            private var starts: [Int] = []
            private var ends: [Int] = []
            /// Line numbers by the line's text: lines without leading tabs,
            /// and lines with them by their text after the tabs.
            private var exact: [[UInt16]: [Int]] = [:]
            private var tabbed: [[UInt16]: [Int]] = [:]

            init(_ units: [UInt16]) {
                var start = 0
                var at = 0
                while true {
                    guard at == units.count || Walk.isTerminator(units[at]) else {
                        at += 1
                        continue
                    }
                    let line = starts.count
                    starts.append(start)
                    ends.append(at)
                    var text = start
                    while text < at, units[text] == Walk.tab { text += 1 }
                    if text < at, at - text <= Self.longest {
                        let key = Array(units[text..<at])
                        if text == start { exact[key, default: []].append(line) } else { tabbed[key, default: []].append(line) }
                    }
                    guard at < units.count else { break }
                    at += 1
                    start = at
                }
            }

            /// The end of the first line starting at or after `from` that is
            /// `delimiter` alone — after leading tabs too when `stripsTabs`.
            func terminatorEnd(_ delimiter: [UInt16], stripsTabs: Bool, from: Int) -> Int? {
                var line = firstLine(in: exact[delimiter], from: from)
                if stripsTabs, let tabbedLine = firstLine(in: tabbed[delimiter], from: from) {
                    line = min(line ?? tabbedLine, tabbedLine)
                }
                return line.map { ends[$0] }
            }

            private func firstLine(in lines: [Int]?, from: Int) -> Int? {
                guard let lines else { return nil }
                var low = 0, high = lines.count
                while low < high {
                    let mid = (low + high) / 2
                    if starts[lines[mid]] < from { low = mid + 1 } else { high = mid }
                }
                return low < lines.count ? lines[low] : nil
            }
        }

        // MARK: Searches

        private func find(_ unit: UInt16, from index: Int) -> Int? {
            var at = index
            while at < units.count { if units[at] == unit { return at }; at += 1 }
            return nil
        }

        private func findPair(_ first: UInt16, _ second: UInt16, from index: Int) -> Int? {
            var at = index
            while at + 1 < units.count {
                if units[at] == first, units[at + 1] == second { return at }
                at += 1
            }
            return nil
        }

        private func findTriple(_ unit: UInt16, from index: Int) -> Int? {
            var at = index
            while at + 2 < units.count {
                if units[at] == unit, units[at + 1] == unit, units[at + 2] == unit { return at }
                at += 1
            }
            return nil
        }

        /// Whether only blanks stand between the line's start and `index`.
        private func firstOnLine(_ index: Int) -> Bool {
            var at = index - 1
            while at >= 0, Self.isBlank(units[at]) { at -= 1 }
            return at < 0 || Self.isTerminator(units[at])
        }

        /// The line's end from `index` (its terminator, or the end), cached:
        /// the walk asks for it again at every opener of a line.
        private mutating func lineEnd(from index: Int) -> Int {
            if cachedFrom >= 0, index >= cachedFrom, index <= cachedEnd { return cachedEnd }
            var at = index
            while at < units.count, !Self.isTerminator(units[at]) { at += 1 }
            cachedFrom = index
            cachedEnd = at
            return at
        }

        /// The line's start from `index`, cached per line like its end: a
        /// recipe line of a Makefile is asked for it at every `#`.
        private mutating func startOfLine(_ index: Int) -> Int {
            let end = lineEnd(from: index)
            if end == cachedStartLineEnd { return cachedStart }
            var at = index
            while at > 0, !Self.isTerminator(units[at - 1]) { at -= 1 }
            cachedStartLineEnd = end
            cachedStart = at
            return at
        }

        // MARK: Characters

        /// What ends a line comment: ICU's line terminators, the characters
        /// `.` does not match in the generic pattern.
        private static func isTerminator(_ unit: UInt16) -> Bool {
            unit == 0x0A || unit == 0x0D || unit == 0x0B || unit == 0x0C || unit == 0x85
                || unit == 0x2028 || unit == 0x2029
        }

        private static func isBlank(_ unit: UInt16) -> Bool { unit == 0x20 || unit == 0x09 }
        private static func isLetter(_ unit: UInt16) -> Bool { (0x41...0x5A).contains(unit) || (0x61...0x7A).contains(unit) }
        private static func isDigit(_ unit: UInt16) -> Bool { (0x30...0x39).contains(unit) }
        /// A character of a JavaScript name (`$` and `_` included; any
        /// non-ASCII one but a line terminator counts, as a name is all it
        /// can be outside a string).
        private static func isWordCharacter(_ unit: UInt16) -> Bool {
            isLetter(unit) || isDigit(unit) || unit == 0x5F || unit == 0x24 || (unit >= 0x80 && !isTerminator(unit))
        }
        private static func isSchemeCharacter(_ unit: UInt16) -> Bool {
            isLetter(unit) || isDigit(unit) || unit == 0x2B || unit == 0x2E || unit == 0x2D   // + . -
        }
        private static func isOperatorSymbol(_ unit: UInt16) -> Bool {
            // ! # $ % & * + . / < = > ? @ \ ^ | ~ :
            [0x21, 0x23, 0x24, 0x25, 0x26, 0x2A, 0x2B, 0x2E, 0x2F, 0x3C, 0x3D, 0x3E, 0x3F, 0x40, 0x5C, 0x5E, 0x7C,
             0x7E, 0x3A].contains(unit)
        }
    }
}

// MARK: - Read-only NSTextView configuration

extension NSTextView {
    /// One-time setup for a read-only, externally-sized text view (used by every
    /// NSTextView-hosted block, and by the parity tests to reproduce a block's
    /// layout exactly).
    ///
    /// SwiftUI owns the frame: `isVerticallyResizable` is off so the text view
    /// never re-sizes itself after layout (an AppKit-side frame change would
    /// invalidate the SwiftUI host, which reassigns the frame, and the two
    /// ping-pong at 100 % CPU — constraints.md, "Block heights are synchronous").
    /// `lineFragmentPadding = 0` + zero inset are what make an independent
    /// TextKit stack (`BlockHeightMeasurer.exactHeight`) wrap identically.
    func configureForSelfSizing() {
        isEditable = false
        isSelectable = true
        drawsBackground = false
        textContainerInset = .zero
        textContainer?.lineFragmentPadding = 0
        textContainer?.widthTracksTextView = true
        isHorizontallyResizable = false
        isVerticallyResizable = false
        autoresizingMask = []
        allowsUndo = false
        usesFindBar = false
        // Touch the TextKit 1 layout manager up front (macOS 12+ text views
        // start in TextKit 2 and switch on first access) so display and
        // measurement share one text storage from the start. The document's
        // line rule (a task box never raises its line) follows the string:
        // the storage tells `TaskBoxLine` of every new string, and it gives
        // each stack on the storage the rule that string needs, before it is
        // laid out — as the measurer's stack gets it (`BlockHeightMeasurer.laidOut`).
        _ = layoutManager
        textStorage?.delegate = TaskBoxLine.rule
        if let textStorage { TaskBoxLine.applyRule(to: textStorage) }
    }

    /// A second TextKit 1 stack on this view's own text storage, to measure
    /// the text at a proposed width without touching the display container
    /// (`SelfSizingTextView.measuredHeight`): the container's width is set
    /// per measurement, its height unbounded, no padding, and the document's
    /// line rule (`TaskBoxLine`) — the recipe `BlockHeightMeasurer.exactHeight`
    /// runs, so a row reports the height it is measured at and drawn at.
    func addMeasuringStack() -> (layoutManager: NSLayoutManager, container: NSTextContainer) {
        let container = NSTextContainer(size: NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        let layoutManager = NSLayoutManager()
        layoutManager.delegate = textStorage.flatMap { TaskBoxLine.rule(for: $0) }
        layoutManager.addTextContainer(container)
        textStorage?.addLayoutManager(layoutManager)
        return (layoutManager, container)
    }
}

// MARK: - Document cell text view

/// The base of every text view the document list hosts (`SelfSizingTextView`,
/// `TableTextView`): a text view that never scrolls the document because it
/// was resized.
///
/// NSTextView keeps the part of itself that is visible visible while it
/// resizes: `_setFrameSize:forceScroll:` → `scrollRectToVisible:` on the
/// enclosing clip view. A text view lying in the list's top content inset is
/// visible to it but not to `scrollRectToVisible:`, which measures against the
/// inset-adjusted area — so any width change (Reading Mode, a sidebar, a window
/// resize) with a text row under the top inset scrolled the DOCUMENT until that
/// row's text sat at the content top (seen: -24.5 and -37.5 pt on leaving
/// Reading Mode, which moved the reader). These views are cells of the list,
/// and the list owns the scroll position. An explicit request (VoiceOver's
/// scroll to element) still scrolls.
///
/// Here rather than next to `SelfSizingTextView` so the unit tests, which
/// compile this file, run the very class.
class DocumentCellTextView: NSTextView {
    /// Nesting depth of `setFrameSize` — AppKit re-enters it from inside, so a
    /// flag would be cleared by the inner call before the outer one scrolls.
    private var frameSizeChanges = 0

    override func setFrameSize(_ newSize: NSSize) {
        frameSizeChanges += 1
        defer { frameSizeChanges -= 1 }
        super.setFrameSize(newSize)
    }

    override func scrollToVisible(_ rect: NSRect) -> Bool {
        if frameSizeChanges > 0 { return false }
        return super.scrollToVisible(rect)
    }
}

// MARK: - Printed container summary

/// A `<details>` summary as print draws it (`MarkdownPrintableBlockView`).
/// Print shows every container open (the parse keeps their blocks), so the
/// marker points down, in the control's column as on screen
/// (`BlockLayout.ContainerSummary` at 100 %), the caption beside it on one
/// first baseline — the marker's centre on the middle of the caption's
/// first-line capitals, the screen's rule (`printedMarkerBaseline`). Here
/// rather than in the export's file so the unit tests draw the very view.
/// SwiftUI `Text`, no representable: the HStack is safe. The caption is
/// print's lines (`PrintableMath.text`: in the window's line box,
/// `PrintedLines`), so its first baseline is the window's.
struct PrintedContainerSummary: View {
    let caption: PrintedLines
    /// The caption's first font (`captionFont(of:fallback:)`).
    let captionFont: NSFont
    /// The marker's colour and the caption's where its runs carry none: the
    /// print palette's text role (`PrintPalette.text`), the screen's
    /// `theme.textColor` in a themed export.
    let color: Color

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 0) {
            Image(systemName: "arrowtriangle.down.fill")
                .font(.system(size: BlockLayout.ContainerSummary.glyphSize))
                .foregroundColor(color)
                .frame(width: BlockLayout.ContainerSummary.controlWidth(fontScale: 1), alignment: .center)
                .alignmentGuide(.firstTextBaseline) { marker in
                    BlockLayout.ContainerSummary.printedMarkerBaseline(markerHeight: marker.height, font: captionFont)
                }
            caption.foregroundColor(color)
        }
    }

    /// The font of the caption's first run, as its text carries it (the
    /// renderer's AppKit scope); `fallback` when it carries none.
    static func captionFont(of caption: AttributedString, fallback: NSFont) -> NSFont {
        caption.runs.first?[AttributeScopes.AppKitAttributes.FontAttribute.self] ?? fallback
    }
}

// MARK: - Image caption

/// The italic alt-text line under an image (`ImageBlockView`). Here rather
/// than in the view's file so the unit tests host the very view the measurer
/// sizes (`BlockLayout.ImageBlock.captionHeight`): at least that tall, so the
/// row is exact whenever SwiftUI breaks the caption into the lines TextKit
/// counted.
struct ImageCaption: View {
    let alt: String
    let color: Color
    let fontScale: CGFloat
    let contentWidth: CGFloat
    /// The picture's (`ImageBlockView`, #68 T5): a caption of several lines
    /// lines each of them up so; natural draws exactly what it always drew.
    var alignment: MarkdownBlock.Alignment = .natural

    var body: some View {
        let caption = Text(alt)
            .font(.system(size: BlockLayout.ImageBlock.captionFontSize * fontScale))
            .foregroundColor(color)
            .italic()
        Group {
            if alignment == .natural {
                caption
            } else {
                caption.multilineTextAlignment(alignment.textAlignment)
            }
        }
        .frame(minHeight: BlockLayout.ImageBlock.captionHeight(alt: alt, fontScale: fontScale,
                                                               contentWidth: contentWidth),
               alignment: .topLeading)
    }
}

// MARK: - Block Height Cache

/// Remembers the last measured height of each block, keyed by block id.
/// LazyVStack destroys and recreates views during scroll; without this a
/// recreated view starts at a placeholder height and "jumps" when its real
/// height arrives, making upward scrolling stutter. Since 1.8.0 text and code
/// blocks size synchronously (`SelfSizingTextView.size(fitting:)`) and no longer
/// need it — Mermaid diagrams (height arrives from the WebView) still do.
///
/// Main-thread only BY CONVENTION (all reads/writes happen from SwiftUI view
/// inits / height callbacks dispatched to main). Deliberately NOT @MainActor:
/// view initializers are nonisolated on older SDKs where the SwiftUI View
/// protocol annotates only `body`, and an isolated init call there is a hard
/// compile error (caught by CI on the GitHub runner toolchain).
final class BlockHeightCache {
    private var heights: [String: CGFloat] = [:]
    /// The size of every image this document has shown (`NSImage.size`, the
    /// original pixel size), by its link as written. An `NSString` key, like
    /// `ImageLoader`'s caches: a multi-megabyte `data:` link hashes in
    /// constant time. Per document, because a relative link names another file
    /// in another folder. A re-parse keeps them: they are keyed by the link.
    private var imageSizes: [NSString: CGSize] = [:]

    func height(for id: String) -> CGFloat? { heights[id] }
    func set(_ height: CGFloat, for id: String) { heights[id] = height }
    /// Forgets the block-id heights (a re-parse: ids are positional).
    func removeAll() { heights.removeAll() }

    func setImageSize(_ size: CGSize, for url: String) {
        guard size.width > 0, size.height > 0 else { return }
        imageSizes[url as NSString] = size
    }
    func imageSize(for url: String) -> CGSize? { imageSizes[url as NSString] }

    /// A value copy for `BlockHeightMeasurer.measure(heightSeeds:)` — the
    /// measurer runs off-main and must not read this reference type from there.
    var snapshot: [String: CGFloat] { heights }
    /// The same for `measure(imageSizes:)`.
    var imageSizesSnapshot: [NSString: CGSize] { imageSizes }
}

// MARK: - Mermaid geometry

/// The geometry (`BlockLayout.Mermaid.Geometry`) of every diagram a web view
/// has rendered, by theme and source. With it a diagram that rendered once
/// never starts at the 200 pt default again: the measurer and the view's
/// first frame compute its height at any width and zoom. Process-wide, like
/// `MermaidSnapshotStore`, because a diagram re-created from a snapshot never
/// runs its web view — in this document or another. Locked: the measurer
/// reads it off-main.
enum MermaidGeometryStore {
    private static let lock = NSLock()
    private static var geometries: [NSString: BlockLayout.Mermaid.Geometry] = [:]
    /// Entries are tiny; the cap only keeps a session-long store bounded.
    static let limit = 1024

    private static func key(source: String, isDark: Bool) -> NSString { "\(isDark)|\(source)" as NSString }

    static func set(_ geometry: BlockLayout.Mermaid.Geometry, source: String, isDark: Bool) {
        guard geometry.naturalWidth > 0, geometry.naturalHeight > 0 else { return }
        let key = key(source: source, isDark: isDark)
        lock.lock()
        defer { lock.unlock() }
        if geometries.count >= limit, geometries[key] == nil { geometries.removeAll() }
        geometries[key] = geometry
    }

    static func geometry(source: String, isDark: Bool) -> BlockLayout.Mermaid.Geometry? {
        let key = key(source: source, isDark: isDark)
        lock.lock()
        defer { lock.unlock() }
        return geometries[key]
    }

    /// The diagram's height at `fontScale` and `contentWidth`, if it ever
    /// rendered in this theme.
    static func diagramHeight(source: String, isDark: Bool, fontScale: CGFloat,
                              contentWidth: CGFloat) -> CGFloat? {
        geometry(source: source, isDark: isDark).map {
            BlockLayout.Mermaid.diagramHeight($0, fontScale: fontScale, contentWidth: contentWidth)
        }
    }

    #if DEBUG
    /// Unit tests only: puts back the entry a test found before it `set` one
    /// (nil: there was none), so the process-wide store is left as it was
    /// (constraint 28: a later test never sees this one's diagram).
    static func restoreForTesting(_ geometry: BlockLayout.Mermaid.Geometry?, source: String, isDark: Bool) {
        let key = key(source: source, isDark: isDark)
        lock.lock()
        defer { lock.unlock() }
        geometries[key] = geometry
    }
    #endif
}

// MARK: - Mermaid snapshots

/// Shared store of diagram snapshots, keyed by (isDark, source).
///
/// Two kinds of entry, never mixed:
/// - SCREEN snapshots (`image` / `set`, `latest` / `setLatest`): what the
///   inline MermaidBlockView's page showed — a diagram, or Mermaid's error
///   text — for instant re-display when the row is re-created.
/// - PRINT pictures (`printPicture`): only diagrams whose render REPORTED
///   success (`BlockLayout.Mermaid.RenderReport.rendered`), per Mermaid
///   theme (light for Print and the default export, dark for an export in a
///   dark theme, v1.17), written by `recordInlineSnapshot` (at 100 %) and by
///   the offscreen renderer (`DiagramPictures`). A diagram whose last render
///   failed is marked instead, so print prints its source and never renders
///   it again; until 1.17 the inline view stored its snapshot of the error
///   text where print looked, and print showed that picture.
///
/// NSCache evicts under memory pressure. Here rather than in the view's file
/// so the unit tests compile it. Behind `ImageCache` only for its Debug test
/// seam (same NSCache, no limits, in Release).
enum MermaidSnapshotStore {
    private static let cache = ImageCache<NSImage>()
    /// Diagrams whose last render failed, by theme. Strings only, so a lock
    /// and a cap instead of an NSCache; written and read on main.
    private static let failedLock = NSLock()
    private static var failed: Set<NSString> = []
    static let failedLimit = 1024

    #if DEBUG
    /// Unit tests only: see `ImageCache.retainEntriesForTesting`. A test that
    /// asserts a snapshot IS stored must not depend on NSCache keeping it.
    static func retainSnapshotsForTesting(_ retain: Bool) {
        cache.retainEntriesForTesting(retain)
    }

    /// Unit tests only: forgets every failed-render mark (process-wide state,
    /// emptied in setUp and tearDown — constraints "Tests (v1.15)").
    static func forgetFailedDiagramsForTesting() {
        failedLock.lock()
        defer { failedLock.unlock() }
        failed.removeAll()
    }
    #endif

    private static func key(source: String, isDark: Bool) -> NSString {
        "\(isDark)|\(source)" as NSString
    }

    /// The inline view's screen key: its zoom and width decide the bitmap
    /// (constraints "Mermaid snapshots (PR #29)").
    static func screenKey(diagram: String, fontScale: CGFloat, contentWidth: CGFloat) -> String {
        "\(fontScale)|\(contentWidth)|\(diagram)"
    }

    static func image(source: String, isDark: Bool) -> NSImage? {
        cache.object(forKey: key(source: source, isDark: isDark))
    }

    static func set(_ image: NSImage, source: String, isDark: Bool) {
        cache.setObject(image, forKey: key(source: source, isDark: isDark))
    }

    /// The latest snapshot of `diagram` in this theme at ANY zoom and width:
    /// what a view without a snapshot of its own shows while its web view
    /// renders, instead of an empty box.
    static func latest(diagram: String, isDark: Bool) -> NSImage? {
        cache.object(forKey: key(source: "latest|" + diagram, isDark: isDark))
    }

    static func setLatest(_ image: NSImage, diagram: String, isDark: Bool) {
        cache.setObject(image, forKey: key(source: "latest|" + diagram, isDark: isDark))
    }

    // MARK: Print pictures

    /// What print and PDF know about `diagram` in one Mermaid theme.
    enum PrintPicture: Equatable {
        /// A picture of the rendered diagram.
        case picture(NSImage)
        /// Its last render failed: print its source, do not render it again.
        case failed
        /// Nothing yet: render it offscreen.
        case unknown
    }

    /// `isDark`: the export's Mermaid theme (`ExportOptions.isDark`).
    static func printPicture(diagram: String, isDark: Bool = false) -> PrintPicture {
        if hasFailed(diagram: diagram, isDark: isDark) { return .failed }
        if let image = cache.object(forKey: key(source: "print|" + diagram, isDark: isDark)) {
            return .picture(image)
        }
        return .unknown
    }

    /// A render of `diagram` reported success or failure (the template's
    /// explicit signal): a failure marks it, a success clears the mark — the
    /// mark is the LAST outcome in this theme, so a diagram that renders
    /// again is printed again.
    static func recordOutcome(rendered: Bool, diagram: String, isDark: Bool) {
        let key = key(source: diagram, isDark: isDark)
        failedLock.lock()
        defer { failedLock.unlock() }
        if rendered {
            failed.remove(key)
        } else {
            if failed.count >= failedLimit, !failed.contains(key) { failed.removeAll() }
            failed.insert(key)
        }
    }

    static func hasFailed(diagram: String, isDark: Bool) -> Bool {
        let key = key(source: diagram, isDark: isDark)
        failedLock.lock()
        defer { failedLock.unlock() }
        return failed.contains(key)
    }

    /// A rendered diagram's picture for print in one Mermaid theme (the
    /// offscreen renderer's, or the inline view's at 100 % in a window of
    /// that side).
    static func setPrintPicture(_ image: NSImage, diagram: String, isDark: Bool = false) {
        cache.setObject(image, forKey: key(source: "print|" + diagram, isDark: isDark))
    }

    /// The inline view's snapshot, taken after a report of `rendered`: the
    /// screen entries always (the row shows what the page showed, error text
    /// included); the print picture only for a diagram that RENDERED, at
    /// 100 % — the only snapshot print can use as is — in the window's
    /// Mermaid theme: a light window's for Print and the default export, a
    /// dark one's for an export in a dark theme (v1.17).
    static func recordInlineSnapshot(_ image: NSImage, rendered: Bool, diagram: String, isDark: Bool,
                                     fontScale: CGFloat, contentWidth: CGFloat) {
        set(image, source: screenKey(diagram: diagram, fontScale: fontScale, contentWidth: contentWidth),
            isDark: isDark)
        setLatest(image, diagram: diagram, isDark: isDark)
        if rendered, fontScale == 1 {
            setPrintPicture(image, diagram: diagram, isDark: isDark)
        }
    }
}

// MARK: - Height table

/// How a row's height was obtained, and therefore whether the placed view is
/// allowed to correct it (v1.9 D3).
enum RowKind: Equatable {
    /// Laid out here with the real string at the real width — the placed view
    /// cannot know better, and its height reports are ignored.
    case exact
    /// An estimate. The placed view reports its real height once, and the
    /// coordinator applies the correction.
    case reported
}

/// One height per block, in block order, for a specific content width.
struct BlockHeightTable: Equatable {
    /// The BLOCK's height: what its view lays out at, what a `.reported` row
    /// reports and what the parity tests pin. The list row is taller by
    /// `spacingAbove` (see `rowHeight`).
    let heights: [CGFloat]
    let kinds: [RowKind]
    /// The width the heights were measured at. A row height is only valid for
    /// this width — the list re-measures when it changes.
    let contentWidth: CGFloat
    /// The space above each block (`BlockLayout.Spacing`; row 0: 0). Part of
    /// the block's list row, above its view.
    let spacingAbove: [CGFloat]

    var count: Int { heights.count }

    /// The space above row `row`'s block; 0 outside the table.
    func spacing(_ row: Int) -> CGFloat {
        row >= 0 && row < spacingAbove.count ? spacingAbove[row] : 0
    }

    /// The list row's height: the space above the block, then the block.
    func rowHeight(_ row: Int) -> CGFloat {
        row >= 0 && row < heights.count ? spacing(row) + heights[row] : 0
    }

    /// This table with row `row`'s block height replaced — a `.reported` row
    /// measured itself. Only the block changes: its space above, and every
    /// other row, stay as measured.
    func replacingHeight(_ height: CGFloat, at row: Int) -> BlockHeightTable {
        guard row >= 0, row < heights.count else { return self }
        var heights = heights
        heights[row] = height
        return BlockHeightTable(heights: heights, kinds: kinds, contentWidth: contentWidth,
                                spacingAbove: spacingAbove)
    }

    static let empty = BlockHeightTable(heights: [], kinds: [], contentWidth: 0, spacingAbove: [])
}

/// `measure`'s output: the height table plus the NSAttributedStrings that had to
/// be built to produce it, so the views don't build them again on main (D12).
///
/// `@unchecked Sendable` because `NSAttributedString` is a reference type and the
/// value crosses back from the parse/measure task to the main actor. The strings
/// are built inside `measure` and never mutated afterwards, so this is a
/// single-ownership hand-off — the same pattern `CodeBlockView` uses for its
/// highlighted string. (Boxing here rather than storing the string on
/// `TextBlockMeta` keeps that struct's plain `Sendable` conformance intact.)
struct MeasuredBlocks: @unchecked Sendable {
    let table: BlockHeightTable
    /// Keyed by `MarkdownBlock.id`, for the blocks whose text renders through
    /// `TextBlockView` (paragraphs/footnotes, quote bodies, alert bodies, and
    /// heading titles — what `HeadingBlockView` converts, kept so a copy and a
    /// search of a heading-heavy document never convert them again).
    let converted: [String: NSAttributedString]
    /// Keyed by `MarkdownBlock.id`, for every `.table` block: the string and
    /// cell layout the row was measured with, which `TableTextView` installs
    /// as is (same D12 hand-off as `converted`).
    let tables: [String: TableText]
    /// Rows whose height could not be computed because `measure` was called
    /// without the math engine (`math: nil` — the off-main call, see the file
    /// header): paragraphs containing inline `$…$` and `.mathBlock` rows. Their
    /// `heights` entry is a placeholder and `converted` has no entry for them.
    /// The caller MUST hand them to `BlockHeightMeasurer.measureMathRows` on the
    /// main actor before using the table for layout. Empty whenever `measure`
    /// got a real engine.
    let mathPendingRows: [Int]
    /// Every row's input to `BlockLayout.Spacing` — what `table.spacingAbove`
    /// was derived from, kept so `measureMathRows` can update the rows it
    /// finishes and derive the column again without measuring anything else.
    let rhythm: [BlockLayout.Spacing.Row]

    /// This measurement with row `row`'s block height replaced (see
    /// `BlockHeightTable.replacingHeight`).
    func replacingHeight(_ height: CGFloat, at row: Int) -> MeasuredBlocks {
        MeasuredBlocks(table: table.replacingHeight(height, at: row), converted: converted,
                       tables: tables, mathPendingRows: mathPendingRows, rhythm: rhythm)
    }

    static let empty = MeasuredBlocks(table: .empty, converted: [:], tables: [:], mathPendingRows: [],
                                      rhythm: [])
}

// MARK: - Measurer

/// Computes a whole document's `BlockHeightTable` off the main thread.
///
/// Exact for the NSTextView-backed kinds (`.text`, `.blockquote`, `.alert`,
/// `.codeBlock`, and since v1.13 `.table`): the same string, the same width, the
/// same TextKit 1 settings. An estimate for the kinds whose size only exists once
/// a view is placed (`.heading`, `.mathBlock`, `.image`, `.mermaidDiagram`) —
/// those rows are `.reported` and get corrected once by the placed view.
enum BlockHeightMeasurer {

    /// Height of `ns` laid out at `width` by a standalone TextKit 1 stack.
    ///
    /// Deliberately the same recipe `SelfSizingTextView.measuredHeight` runs on
    /// its measuring stack (`addMeasuringStack`): `lineFragmentPadding = 0`, an unbounded
    /// container height, the line rule (`TaskBoxLine`), `ensureLayout`,
    /// `ceil(usedRect.height)` — `TableTextBuilder.textHeight`, which reads a
    /// body ending in a quoted table as a table row is read (v1.18). Anything
    /// else here breaks parity.
    static func exactHeight(text ns: NSAttributedString, width: CGFloat) -> CGFloat {
        autoreleasepool {
            let (layoutManager, container, storage) = laidOut(ns, width: width)
            return withExtendedLifetime(storage) {
                TableTextBuilder.textHeight(layoutManager: layoutManager, container: container)
            }
        }
    }

    /// How wide `ns` is laid out on lines as long as it likes: its widest
    /// line as TextKit sets it (`laidOut`), every paragraph flush left
    /// first, so the width is the text's and not where a centred line
    /// starts. A picture's caption (1.18, O28) is wrapped to this or its
    /// picture's column (`BlockLayout.ImageRow.columnWidth`) — the window's
    /// row and the measurer ask the same function.
    static func unwrappedWidth(text ns: NSAttributedString) -> CGFloat {
        autoreleasepool {
            let flush = NSMutableAttributedString(attributedString: ns)
            flush.enumerateAttribute(.paragraphStyle, in: NSRange(location: 0, length: flush.length)) { value, range, _ in
                guard let style = (value as? NSParagraphStyle)?.mutableCopy() as? NSMutableParagraphStyle else { return }
                style.alignment = .left
                flush.addAttribute(.paragraphStyle, value: style, range: range)
            }
            let (layoutManager, container, storage) = laidOut(flush, width: 100_000)
            return withExtendedLifetime(storage) { layoutManager.usedRect(for: container).width }
        }
    }

    /// `exactHeight`, plus where the text's ink starts and ends — the edges
    /// `BlockLayout.Spacing` measures optical gaps from. ONE layout pass: the
    /// baselines are read from the layout `exactHeight` computes anyway.
    ///
    /// Both run in their own autorelease pool: TextKit autoreleases parts of
    /// every stack it lays out, and one measure pass lays out every text row —
    /// thousands in a prose document, whose peak memory grew with the row
    /// count (5000 paragraphs: 37.7 MB → 26.1 MB, no time cost).
    ///
    /// `printed`: laid out as print lays it out (`TaskBoxLine.printRule`:
    /// no room for a script's ink at the text's ends), for `PrintRhythm`.
    static func textInk(text ns: NSAttributedString, width: CGFloat,
                        printed: Bool = false) -> BlockLayout.Spacing.TextInk {
        autoreleasepool { textInkInPool(text: ns, width: width, printed: printed) }
    }

    private static func textInkInPool(text ns: NSAttributedString, width: CGFloat,
                                      printed: Bool) -> BlockLayout.Spacing.TextInk {
        let (layoutManager, container, storage) = laidOut(ns, width: width, printed: printed)
        return withExtendedLifetime(storage) {
            let height = TableTextBuilder.textHeight(layoutManager: layoutManager, container: container)
            let glyphCount = layoutManager.numberOfGlyphs
            guard glyphCount > 0 else {
                return .init(height: height, firstBaseline: 0, firstCapHeight: 0, lastBaseline: height)
            }
            func baseline(ofGlyph glyph: Int) -> CGFloat {
                layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY
                    + layoutManager.lineBaseline(atGlyph: glyph)
            }
            var firstLine = NSRange()
            _ = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: &firstLine)
            let firstCharacters = layoutManager.characterRange(forGlyphRange: firstLine, actualGlyphRange: nil)
            var capHeight: CGFloat = 0
            storage.enumerateAttribute(.font, in: firstCharacters, options: []) { value, _, _ in
                if let font = value as? NSFont { capHeight = max(capHeight, font.capHeight) }
            }
            return .init(height: height, firstBaseline: baseline(ofGlyph: 0), firstCapHeight: capHeight,
                         lastBaseline: baseline(ofGlyph: glyphCount - 1))
        }
    }

    /// The TextKit 1 stack both functions above lay `ns` out on. The storage
    /// is returned too, and the caller must keep it alive while it reads the
    /// layout: the layout manager does not retain it.
    private static func laidOut(_ ns: NSAttributedString, width: CGFloat, printed: Bool = false)
        -> (NSLayoutManager, NSTextContainer, NSTextStorage) {
        let storage = NSTextStorage(attributedString: ns)
        let layoutManager = NSLayoutManager()
        // The text views' line rule, for a string that needs it (`TaskBoxLine.needsRule`);
        // print's for print's ink (`textInk(printed:)`).
        layoutManager.delegate = printed ? TaskBoxLine.printRule(for: ns) : TaskBoxLine.rule(for: ns)
        let container = NSTextContainer(size: NSSize(width: max(0, width),
                                                    height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        container.widthTracksTextView = false
        container.heightTracksTextView = false
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return (layoutManager, container, storage)
    }

    /// Measures every block for one `(blocks, theme, fontScale, contentWidth)`
    /// tuple.
    ///
    /// - Parameters:
    ///   - contentWidth: the width `MarkdownView.blockView(for:)` output gets —
    ///     the list column width minus `2 * Document.contentHorizontalPadding`.
    ///   - heightSeeds: last-known heights (`BlockHeightCache`) used to seed
    ///     Mermaid rows so a re-created diagram doesn't start at the default.
    ///   - imageSizes: the sizes of the images this document has shown
    ///     (`BlockHeightCache.imageSizesSnapshot`): such an image's row is
    ///     computed (`BlockLayout.ImageBlock`) instead of starting at the
    ///     loading view. SVG sizes come from `SVGImageDecoder`, diagram
    ///     geometry from `MermaidGeometryStore`.
    ///   - reusing: strings a PREVIOUS measurement of the same parse built,
    ///     keyed by block id — the caller's last `MeasuredBlocks.converted`.
    ///     Quote and alert bodies found here are laid out again as they are:
    ///     a paragraph's string is stored in its block, a quote's is rendered
    ///     from its source (`renderQuotedBody`), and that render is the whole
    ///     cost of a long quote (a 5,000-line one: ~370 ms of ~530). A width
    ///     change does not change a character, so the render is done once per
    ///     parse. Pass it ONLY for the same content, theme and zoom (the
    ///     `measureMathRows` contract); a new parse passes nothing.
    ///   - math: the math engine, or `nil` when the call is NOT on the main
    ///     thread — see the thread rule in the file header. With `nil`, rows
    ///     that need the engine come back at a placeholder height, listed in
    ///     `MeasuredBlocks.mathPendingRows`, for `measureMathRows` to finish on
    ///     main. `kinds` never depends on this: a row is classified the same way
    ///     either side of that split. Not defaulted on purpose — an implicit
    ///     `.none` would silently mis-measure math instead of deferring it.
    ///
    /// Whether a paragraph has inline math is decided HERE, with
    /// `BlockTextConverter.containsInlineMath` — the same function the parse task
    /// applies for `TextBlockMeta`. The measurer used to accept that flag as a
    /// parameter, which made it possible for the caller to hand in an answer that
    /// disagreed with the one the view computes, i.e. to measure a different
    /// string than the one displayed.
    static func measure(blocks: [MarkdownBlock],
                        theme: MarkdownTheme,
                        fontScale: CGFloat,
                        contentWidth: CGFloat,
                        heightSeeds: [String: CGFloat] = [:],
                        imageSizes: [NSString: CGSize] = [:],
                        reusing: [String: NSAttributedString] = [:],
                        math: MathRendering?) -> MeasuredBlocks {
        #if DEBUG
        let signpostID = heightSignpost.makeSignpostID()
        let signpostState = heightSignpost.beginInterval("measureHeights", id: signpostID,
                                                         "blocks=\(blocks.count) width=\(Int(contentWidth))")
        let started = DispatchTime.now()
        #endif

        // Chrome that depends only on the theme + zoom: compute once per
        // document, not once per block (each one allocates a layout manager).
        let alertTitleRowHeight = BlockLayout.Alert.titleRowHeight(theme: theme, fontScale: fontScale)
        let codeChromeWithLanguage = BlockLayout.Code.verticalChrome(hasLanguage: true, fontScale: fontScale)
        let codeChromeWithoutLanguage = BlockLayout.Code.verticalChrome(hasLanguage: false, fontScale: fontScale)
        let mathChrome = 2 * BlockLayout.Math.verticalPadding
            + 2 * BlockLayout.Document.mathOuterVerticalPadding
        // Stand-in for a paragraph deferred by `math: nil` — one body line, so a
        // pending row is at least the right order of magnitude on screen if it is
        // ever shown before `measureMathRows` runs: the spacing's line when it
        // sets one (`BodyLeading`).
        let renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)
        let pendingParagraphHeight = renderer.leading?.body?.height ?? BlockLayout.singleLineHeight(
            for: theme.fonts.appKit(size: 14 * fontScale))

        // `makeNSAttributedString` takes an engine even for strings that have no
        // math in them; those calls never reach it (`hasInlineMath: false`, and
        // paragraphs that do have math are deferred instead when `math` is nil).
        let engine = math ?? .none

        var heights: [CGFloat] = []
        var kinds: [RowKind] = []
        var rhythm: [BlockLayout.Spacing.Row] = []
        var converted: [String: NSAttributedString] = [:]
        var tables: [String: TableText] = [:]
        var mathPendingRows: [Int] = []
        heights.reserveCapacity(blocks.count)
        kinds.reserveCapacity(blocks.count)
        rhythm.reserveCapacity(blocks.count)

        for block in blocks {
            // Text and headings have their edges measured below; every other
            // kind's are fixed by its view (`boxRhythm`) — a quote's from its
            // text's ink.
            var textEdges: BlockLayout.Spacing.Edges?
            var quoteInk: BlockLayout.Spacing.TextInk?
            // The column the block's view is laid out in: the whole one, or —
            // under its list item — the one that starts at the item's text
            // (`ListInset`; the view pads by the same `listInset`). Derived
            // widths are clamped (see `BlockLayout.clampedWidth`).
            let listInset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: contentWidth)
            let column = contentWidth - listInset
            let textWidth = BlockLayout.clampedWidth(column)
            switch block.content {

            case .text(let attributed):
                let hasMath = BlockTextConverter.containsInlineMath(attributed)
                if hasMath, math == nil {
                    // Building the string means rendering `$…$` segments through
                    // the math engine, which this thread may not touch. The
                    // edges are a placeholder too, until `measureMathRows`.
                    mathPendingRows.append(heights.count)
                    heights.append(pendingParagraphHeight)
                    kinds.append(.exact)
                    textEdges = .box(top: 0, bottom: 0)
                } else {
                    let ns = BlockTextConverter.makeNSAttributedString(
                        from: attributed, hasInlineMath: hasMath,
                        theme: theme, fontScale: fontScale, math: engine)
                    converted[block.id] = ns
                    let ink = textInk(text: ns, width: BlockLayout.ContainerSummary.textWidth(
                        of: block, textWidth: textWidth, contentWidth: column, fontScale: fontScale))
                    heights.append(ink.height)
                    kinds.append(.exact)
                    textEdges = .text(ink)
                }

            case .blockquote(let content, let level):
                // The quote body is rendered exactly as BlockquoteView renders
                // it (`quotedBodyString`). A body with formulas needs the math
                // engine (v1.15): deferred like a math paragraph. A string the
                // previous measurement built is only laid out again
                // (`reusing`) — off-main only when it holds no formula image.
                guard let ns = quotedBodyString(content, block: block, renderer: renderer,
                                                reusing: reusing, math: math) else {
                    mathPendingRows.append(heights.count)
                    heights.append(pendingParagraphHeight + 2 * BlockLayout.Quote.verticalPadding)
                    kinds.append(.exact)
                    break
                }
                converted[block.id] = ns
                let width = BlockLayout.Quote.bodyWidth(contentWidth: column, level: level, listInset: listInset)
                let ink = textInk(text: ns, width: width)
                quoteInk = ink
                heights.append(ink.height + 2 * BlockLayout.Quote.verticalPadding)
                kinds.append(.exact)

            case .alert(let kind, let content):
                var height = alertTitleRowHeight
                    + 2 * BlockLayout.Alert.verticalPadding
                    + 2 * BlockLayout.Document.alertOuterVerticalPadding
                if !content.isEmpty {
                    // As a quote body (deferred when it has formulas), on the tint.
                    if let ns = quotedBodyString(content, block: block, renderer: renderer,
                                                 ground: MathGround.alert(kind, theme: theme),
                                                 reusing: reusing, math: math) {
                        converted[block.id] = ns
                        height += BlockLayout.Alert.stackSpacing
                            + exactHeight(text: ns, width: BlockLayout.Alert.bodyWidth(contentWidth: column))
                    } else {
                        mathPendingRows.append(heights.count)
                        height += BlockLayout.Alert.stackSpacing + pendingParagraphHeight
                    }
                }
                heights.append(height)
                kinds.append(.exact)

            case .codeBlock(let code, let language):
                heights.append(codeRowHeight(code: code, theme: theme, fontScale: fontScale,
                                             codeWidth: BlockLayout.Code.textWidth(contentWidth: contentWidth,
                                                                                   listIndent: block.listIndent),
                                             chrome: language.isEmpty ? codeChromeWithoutLanguage
                                                                      : codeChromeWithLanguage))
                kinds.append(.exact)

            case .heading(let level, let title, _):
                // A title with formulas needs the engine (v1.15): without it,
                // the row gets the title's height with the formulas' source
                // as an estimate (the row reports anyway) and no string.
                let attributed = renderer.renderHeading(title, level: level, row: block.itemHeading)
                let deferred = math == nil && BlockTextConverter.needsMath(attributed)
                let heading = headingRow(attributed, level: level, renderer: renderer,
                                         contentWidth: column, math: engine)
                if deferred {
                    mathPendingRows.append(heights.count)
                } else {
                    converted[block.id] = heading.string
                }
                heights.append(heading.height)
                kinds.append(.reported)
                textEdges = heading.edges

            case .table(let headers, let rows, let alignments, let style):
                // The string `TableTextView` installs (it is handed this very
                // instance), at the width its frame gets: the block's column.
                // A `.properties` key column's 40 % cap depends on that width,
                // so it is part of this measurement like wrapping is.
                // A table with a formula in a cell is built on the main
                // actor (v1.15): the cells' formulas need the engine.
                if math == nil, TableTextBuilder.needsMath(headers: headers, rows: rows, style: style,
                                                           renderer: renderer) {
                    mathPendingRows.append(heights.count)
                    heights.append(pendingParagraphHeight + 2 * BlockLayout.Document.tableOuterVerticalPadding)
                    kinds.append(.exact)
                    break
                }
                let table = TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments,
                                                   style: style, theme: theme, fontScale: fontScale,
                                                   math: engine)
                tables[block.id] = table
                heights.append(TableTextBuilder.height(of: table.string, width: textWidth)
                               + 2 * BlockLayout.Document.tableOuterVerticalPadding)
                kinds.append(.exact)

            case .mathBlock(let latex):
                if let math {
                    // Fitted to its column: under a list item, the item's.
                    heights.append(math.displayFormulaHeight(latex, theme: theme, fontScale: fontScale,
                                                             columnWidth: column) + mathChrome)
                } else {
                    mathPendingRows.append(heights.count)
                    heights.append(BlockLayout.Math.placeholderHeight + mathChrome)
                }
                kinds.append(.reported)

            case .image(let url, let alt, let htmlWidth, _):
                // An image this document has shown has a known size, and the
                // row is what the view draws for it (`ImageBlock.rowHeight`) at
                // any width and zoom. Until then: the loading view, 100 pt
                // plus the caption — also exact, until the image arrives. Still
                // `.reported`: a link whose file changed, or failed, reports.
                let picture = imageSizes[url as NSString].map {
                    BlockLayout.ImageBlock.pictureSize(imageSize: $0, htmlWidth: htmlWidth, fontScale: fontScale,
                                                       contentWidth: column).height
                } ?? BlockLayout.ImageBlock.placeholderHeight
                heights.append(BlockLayout.ImageBlock.rowHeight(picture: picture, alt: alt, fontScale: fontScale,
                                                                contentWidth: column))
                kinds.append(.reported)

            case .imageRow(let images):
                // The same line breaking `ImageFlowLayout` draws with, over
                // the pictures this document has shown (their sizes) and
                // loading squares for the rest; `.reported` like an image,
                // so each picture that arrives or fails corrects the row.
                // Captions under the pictures (O28) as their text views show
                // them.
                heights.append(BlockLayout.ImageRow.rowHeight(
                    images: images, imageSizes: imageSizes, fontScale: fontScale, contentWidth: column,
                    captions: BlockLayout.ImageRow.captionStrings(images, theme: theme, fontScale: fontScale)))
                kinds.append(.reported)

            case .svgImage(let source):
                // The markup is in the block, so its size is known here: decoded
                // once (off-main safe) and cached by `SVGImageDecoder`, where the
                // view finds it too. Markup that does not decode shows a notice
                // and reports.
                let picture = SVGImageDecoder.size(of: source).map {
                    BlockLayout.ImageBlock.pictureSize(imageSize: $0, htmlWidth: nil, fontScale: fontScale,
                                                       contentWidth: column).height
                } ?? BlockLayout.ImageBlock.placeholderHeight
                heights.append(picture + 2 * BlockLayout.Document.imageOuterVerticalPadding)
                kinds.append(.reported)

            case .mermaidDiagram(let source):
                // A diagram that rendered once (in either document, from either
                // its web view or the snapshot that came of it) has its height
                // computed for this width and zoom; else this block's last
                // height (a width-only re-measure), else the default.
                let diagram = MermaidGeometryStore.diagramHeight(source: source, isDark: theme.isDark,
                                                                 fontScale: fontScale, contentWidth: column)
                    ?? heightSeeds[block.id]
                    ?? BlockLayout.Mermaid.defaultHeight
                heights.append(BlockLayout.Mermaid.rowHeight(diagram: diagram))
                kinds.append(.reported)
            }
            rhythm.append(textEdges.map { rhythmRow(block, edges: $0, text: converted[block.id]) }
                          ?? boxRhythm(block, fontScale: fontScale, quoteInk: quoteInk))
        }

        #if DEBUG
        let elapsedMS = Double(DispatchTime.now().uptimeNanoseconds - started.uptimeNanoseconds) / 1_000_000
        heightSignpost.endInterval("measureHeights", signpostState)
        heightLog.debug("measureHeights: \(blocks.count) blocks, width=\(contentWidth, format: .fixed(precision: 1)), \(mathPendingRows.count) math rows deferred, \(elapsedMS, format: .fixed(precision: 2)) ms")
        #endif

        return MeasuredBlocks(
            table: BlockHeightTable(heights: heights, kinds: kinds, contentWidth: contentWidth,
                                    spacingAbove: BlockLayout.Spacing.column(rhythm, fontScale: fontScale)),
            converted: converted,
            tables: tables,
            mathPendingRows: mathPendingRows,
            rhythm: rhythm)
    }

    // MARK: - Rhythm inputs

    /// A text or heading row's rhythm input, from its measured edges. A text
    /// row that starts with a Comfortable item line carries the item gap its
    /// string's first line drops (`Spacing.Row.joinGap`), read from `text`,
    /// the string the view draws — so the view's space above the row is the
    /// measurer's.
    private static func rhythmRow(_ block: MarkdownBlock, edges: BlockLayout.Spacing.Edges,
                                  text: NSAttributedString? = nil) -> BlockLayout.Spacing.Row {
        let role: BlockLayout.Spacing.Role
        if case .heading(let level, _, _) = block.content {
            role = .heading(level: level)
        } else {
            role = .text
        }
        var row = BlockLayout.Spacing.Row(role: role, edges: edges, joinsPrevious: block.joinsPrevious)
        if role == .text, block.joinsPrevious, let text, text.length > 0 {
            row.joinGap = BodyLeading.itemGap(above: text.attribute(.paragraphStyle, at: 0, effectiveRange: nil)
                                              as? NSParagraphStyle)
        }
        return row
    }

    /// The rhythm input of a row whose edges its view fixes: the vertical
    /// padding between the row's edge and the visible box (or the picture) —
    /// where the eye sees the block start. Two blocks have no visible box: a
    /// quote is read by its text (`quoteInk`, its edges are a paragraph's,
    /// `Edges.text(_:padding:)`), a diagram by its first ink
    /// (`Mermaid.inkInset`). A display formula's picture IS its ink (measured:
    /// within 1.5 pt). Front matter (either form) is the parser's call.
    private static func boxRhythm(_ block: MarkdownBlock, fontScale: CGFloat,
                                  quoteInk: BlockLayout.Spacing.TextInk? = nil) -> BlockLayout.Spacing.Row {
        typealias Document = BlockLayout.Document
        let role: BlockLayout.Spacing.Role = block.isFrontMatter ? .frontMatter : .box
        let pad: CGFloat
        switch block.content {
        case .blockquote:
            pad = BlockLayout.Quote.verticalPadding
            if let quoteInk {
                return BlockLayout.Spacing.Row(role: role, edges: .text(quoteInk, padding: pad),
                                               joinsPrevious: block.joinsPrevious)
            }
        case .alert: pad = Document.alertOuterVerticalPadding
        case .codeBlock: pad = Document.codeOuterVerticalPadding
        case .table:
            pad = Document.tableOuterVerticalPadding
        case .mathBlock: pad = Document.mathOuterVerticalPadding + BlockLayout.Math.verticalPadding
        case .mermaidDiagram:
            pad = Document.mermaidOuterVerticalPadding + BlockLayout.Mermaid.verticalPadding
                + BlockLayout.Mermaid.inkInset * fontScale
        case .image, .imageRow, .svgImage: pad = Document.imageOuterVerticalPadding
        case .text, .heading: pad = 0  // measured, never here
        }
        return BlockLayout.Spacing.Row(role: role, edges: .box(top: pad, bottom: pad),
                                       joinsPrevious: block.joinsPrevious)
    }

    /// One `.codeBlock` row: the code laid out at `codeWidth` plus `chrome`
    /// (`BlockLayout.Code.verticalChrome` for the block's language state —
    /// passed in so `measure` computes it once per document, not per block).
    /// Shared by `measure` and `measureMathRows` (a display formula the engine
    /// cannot typeset becomes a code row there).
    private static func codeRowHeight(code: String, theme: MarkdownTheme, fontScale: CGFloat,
                                      codeWidth: CGFloat, chrome: CGFloat) -> CGFloat {
        let ns = BlockTextConverter.plainCode(code, theme: theme, fontScale: fontScale)
        let stack = exactHeight(text: ns, width: codeWidth) + chrome
        // The always-present copy button is the ZStack's other child, so it is
        // a floor under the row — see `Code.copyButtonFloorHeight`.
        return max(stack, BlockLayout.Code.copyButtonFloorHeight)
            + 2 * BlockLayout.Document.codeOuterVerticalPadding
    }

    /// Finishes the rows an off-main `measure(math: nil)` deferred.
    ///
    /// `@MainActor` because this is the only place in the measurement path
    /// allowed to touch the math engine (thread rule in the file header). The
    /// caller runs it after the background pass lands, before the table is used
    /// for layout.
    ///
    /// Nothing else about the table changes — same `kinds` (bar a substituted
    /// formula, see `blocks`), same `contentWidth`, every other height and
    /// converted string carried over — so
    /// `measureMathRows(m.mathPendingRows, in: m, …, math: engine)` equals a
    /// straight `measure(…, math: engine)`, row for row.
    ///
    /// - Parameters:
    ///   - pending: normally `measured.mathPendingRows`. Indices outside the
    ///     table, and rows that don't need the engine, are ignored.
    ///   - blocks: the same array `measured` was produced from (row *i* is
    ///     `blocks[i]`), or that array after
    ///     `MathRendering.substitutingUntypesettableMath`: a deferred
    ///     `.mathBlock` row that became a `.codeBlock` is measured as a code row
    ///     here and its kind turns `.exact`, exactly what `measure` gives it.
    ///   - contentWidth: MUST be the width `measured` was produced at.
    ///   - reusing: strings a PREVIOUS measurement of the same content already
    ///     built, keyed by block id — normally the caller's last
    ///     `MeasuredBlocks.converted`. A width change re-measures the whole
    ///     document, but it does not change a single character, a font or a math
    ///     image: only where the text wraps. So for a paragraph found here, the
    ///     string is taken as-is and only laid out again at the new width,
    ///     which skips the expensive part — rendering every `$…$` segment
    ///     through the math engine on the main thread. Pass it ONLY when the
    ///     content is unchanged (same `contentVersion`, theme and zoom); a new
    ///     parse must rebuild, so pass nothing.
    @MainActor
    static func measureMathRows(_ pending: [Int],
                                in measured: MeasuredBlocks,
                                blocks: [MarkdownBlock],
                                theme: MarkdownTheme,
                                fontScale: CGFloat,
                                contentWidth: CGFloat,
                                math: MathRendering,
                                reusing: [String: NSAttributedString] = [:],
                                reusingTables: [String: TableText] = [:]) -> MeasuredBlocks {
        guard !pending.isEmpty else {
            return MeasuredBlocks(table: measured.table, converted: measured.converted,
                                  tables: measured.tables, mathPendingRows: [], rhythm: measured.rhythm)
        }

        #if DEBUG
        let signpostID = heightSignpost.makeSignpostID()
        let signpostState = heightSignpost.beginInterval("measureMathRows", id: signpostID,
                                                         "rows=\(pending.count)")
        defer { heightSignpost.endInterval("measureMathRows", signpostState) }
        #endif

        var heights = measured.table.heights
        var kinds = measured.table.kinds
        var converted = measured.converted
        var tables = measured.tables
        let renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)
        // Row for row with `blocks` whenever `measured` came from them; the
        // guard only keeps a mismatched call from trapping.
        var rhythm = measured.rhythm.count == blocks.count
            ? measured.rhythm
            : blocks.map { boxRhythm($0, fontScale: fontScale) }
        for index in pending {
            guard index >= 0, index < heights.count, index < blocks.count else { continue }
            let block = blocks[index]
            // The block's column, as `measure` has it (`ListInset`).
            let listInset = BlockLayout.ListInset.leading(listIndent: block.listIndent, contentWidth: contentWidth)
            let column = contentWidth - listInset
            let textWidth = BlockLayout.clampedWidth(column)
            switch block.content {
            case .text(let attributed):
                if let existing = reusing[block.id] {
                    // Same characters, same theme, same zoom (the caller only
                    // reuses within one content version) — so the attachments in
                    // this string are still the right images and only the wrap
                    // has to be recomputed.
                    converted[block.id] = existing
                    let ink = textInk(text: existing, width: BlockLayout.ContainerSummary.textWidth(
                        of: block, textWidth: textWidth, contentWidth: column, fontScale: fontScale))
                    heights[index] = ink.height
                    rhythm[index] = rhythmRow(block, edges: .text(ink), text: existing)
                    continue
                }
                // Re-derive the flag rather than assuming it: the row is pending
                // *because* this test was true, and re-running it guarantees the
                // same string `measure` would have built with a live engine.
                let hasMath = BlockTextConverter.containsInlineMath(attributed)
                let ns = BlockTextConverter.makeNSAttributedString(
                    from: attributed, hasInlineMath: hasMath,
                    theme: theme, fontScale: fontScale, math: math)
                converted[block.id] = ns
                let ink = textInk(text: ns, width: BlockLayout.ContainerSummary.textWidth(
                    of: block, textWidth: textWidth, contentWidth: column, fontScale: fontScale))
                heights[index] = ink.height
                rhythm[index] = rhythmRow(block, edges: .text(ink), text: ns)

            case .blockquote(let content, let level):
                // A body with formulas (v1.15) — as `measure` with a live engine.
                let ns = reusing[block.id]
                    ?? BlockTextConverter.quotedBody(renderer.renderQuotedBody(content, tables: .carrier),
                                                     renderer: renderer, math: math)
                converted[block.id] = ns
                let ink = textInk(text: ns, width: BlockLayout.Quote.bodyWidth(contentWidth: column, level: level,
                                                                               listInset: listInset))
                heights[index] = ink.height + 2 * BlockLayout.Quote.verticalPadding
                rhythm[index] = boxRhythm(block, fontScale: fontScale, quoteInk: ink)

            case .alert(let kind, let content):
                let ns = reusing[block.id]
                    ?? BlockTextConverter.quotedBody(renderer.renderQuotedBody(content, tables: .carrier),
                                                     renderer: renderer,
                                                     ground: MathGround.alert(kind, theme: theme), math: math)
                converted[block.id] = ns
                heights[index] = BlockLayout.Alert.titleRowHeight(theme: theme, fontScale: fontScale)
                    + 2 * BlockLayout.Alert.verticalPadding
                    + 2 * BlockLayout.Document.alertOuterVerticalPadding
                    + BlockLayout.Alert.stackSpacing
                    + exactHeight(text: ns, width: BlockLayout.Alert.bodyWidth(contentWidth: column))

            case .heading(let level, let title, _):
                let heading = headingRow(renderer.renderHeading(title, level: level, row: block.itemHeading),
                                         level: level, renderer: renderer, contentWidth: column, math: math,
                                         built: reusing[block.id])
                converted[block.id] = heading.string
                heights[index] = heading.height
                rhythm[index] = rhythmRow(block, edges: heading.edges)

            case .table(let headers, let rows, let alignments, let style):
                // A table with formulas (v1.15): built here, where the engine
                // may run — or the previous pass's, when it is this very table
                // (a width change re-wraps, it does not re-typeset).
                let table = reusingTables[block.id].flatMap {
                    $0.matches(headers: headers, rows: rows, alignments: alignments, style: style,
                               theme: theme, fontScale: fontScale) ? $0 : nil
                } ?? TableTextBuilder.build(headers: headers, rows: rows, alignments: alignments, style: style,
                                            theme: theme, fontScale: fontScale, math: math)
                tables[block.id] = table
                heights[index] = TableTextBuilder.height(of: table.string, width: textWidth)
                    + 2 * BlockLayout.Document.tableOuterVerticalPadding

            case .mathBlock(let latex):
                // At this width: the formula's layout comes from the one
                // typeset (`MathFormula.cachedDisplay`, shared with the view
                // and every width) or, past the floor, the broken layout kept
                // for this width's bucket; the scale is arithmetic
                // (`Math.displayFrame`). Its column: under a list item, the item's.
                heights[index] = math.displayFormulaHeight(latex, theme: theme, fontScale: fontScale,
                                                           columnWidth: column)
                    + 2 * BlockLayout.Math.verticalPadding
                    + 2 * BlockLayout.Document.mathOuterVerticalPadding

            case .codeBlock(let code, let language):
                // Only a substituted formula gets here (a parsed code block is
                // never pending). Rare, so the chrome is computed per row.
                heights[index] = codeRowHeight(
                    code: code, theme: theme, fontScale: fontScale,
                    codeWidth: BlockLayout.Code.textWidth(contentWidth: contentWidth, listIndent: block.listIndent),
                    chrome: BlockLayout.Code.verticalChrome(hasLanguage: !language.isEmpty, fontScale: fontScale))
                kinds[index] = .exact
                rhythm[index] = boxRhythm(block, fontScale: fontScale)

            default:
                continue
            }
        }

        // The finished rows' edges may have changed (a formula on the first
        // line, a formula that became a code row), and with them the space
        // around them: derive the column again — arithmetic only.
        return MeasuredBlocks(
            table: BlockHeightTable(heights: heights, kinds: kinds,
                                    contentWidth: measured.table.contentWidth,
                                    spacingAbove: BlockLayout.Spacing.column(rhythm, fontScale: fontScale)),
            converted: converted,
            tables: tables,
            mathPendingRows: [],
            rhythm: rhythm)
    }

    // MARK: - Quote and alert bodies

    /// The string a quote or alert body shows (`BlockTextConverter.quotedBody`),
    /// or nil when building it needs the math engine and `math` is nil (the
    /// off-main pass: the row is deferred to `measureMathRows`). A string the
    /// previous measurement built (`reusing`) is taken as it is — unless it
    /// holds formula images and this pass is off-main: then the main-actor
    /// step lays it out (`measureMathRows` reuses it too).
    private static func quotedBodyString(_ content: String, block: MarkdownBlock, renderer: MarkdownRenderer,
                                         ground: NSColor? = nil,
                                         reusing: [String: NSAttributedString],
                                         math: MathRendering?) -> NSAttributedString? {
        if let reused = reusing[block.id] {
            return math == nil && reused.containsAttachments ? nil : reused
        }
        let attributed = renderer.renderQuotedBody(content, tables: .carrier)
        guard let math else {
            return BlockTextConverter.needsMath(attributed) ? nil
                : BlockTextConverter.quotedBody(attributed, renderer: renderer, math: .none)
        }
        return BlockTextConverter.quotedBody(attributed, renderer: renderer, ground: ground, math: math)
    }

    // MARK: - Headings

    /// `.heading` — the height `HeadingBlockView` lays out at and the edges of
    /// its title. Since v1.11 the title IS an NSTextView laid out with this
    /// string at the title's width, pushed down by the title inset that lines
    /// its first baseline up with the hover-to-copy button's
    /// (`BlockLayout.Heading.titleGeometry`), and the row is at least as tall
    /// as the button's bottom edge. The row stays `.reported`: the placed view
    /// still has the last word.
    /// `string` is the title exactly as the view shows and the selection
    /// copies it: `BlockTextConverter.headingTitle` of the same `renderHeader`
    /// output (formulas typeset at the heading's size since v1.15; without
    /// one it is the plain conversion). `attributed` is that output.
    /// `built`: the title string a previous pass of the same content built
    /// (`reusing` — a width change re-wraps a title, it never re-typesets it).
    private static func headingRow(_ title: AttributedString, level: Int,
                                   renderer: MarkdownRenderer, contentWidth: CGFloat, math: MathRendering,
                                   built: NSAttributedString? = nil)
        -> (height: CGFloat, edges: BlockLayout.Spacing.Edges, string: NSAttributedString) {
        let ns = built ?? BlockTextConverter.headingTitle(title, level: level, renderer: renderer, math: math)
        // The baseline reads the title's fonts (code in a title is smaller and
        // monospaced) and its formulas (`HeadingBlockView` makes the same call).
        let geometry = BlockLayout.Heading.titleGeometry(
            titleFirstBaseline: BlockLayout.Heading.titleFirstBaseline(
                of: title, headerFont: renderer.headerAppKitFont(level: level), shown: { ns }))
        let ink = textInk(text: ns, width: BlockLayout.Heading.titleWrapWidth(rowWidth: contentWidth))
        let height = max(geometry.titleTopInset + ink.height, geometry.minimumHeight)
        return (height, .text(ink, top: geometry.titleTopInset, rowHeight: height), ns)
    }

}
