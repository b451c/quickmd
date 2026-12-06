//
//  VerticalRhythm.swift
//  QuickMD
//
//  The space between blocks: one system for the document list and for
//  print/PDF. Compiled into the app AND the test target (no view code).
//

import AppKit

// MARK: - The rhythm

extension BlockLayout {

    /// How much space separates two blocks.
    ///
    /// Every gap is a multiple of the body size at the current zoom,
    /// `u = 14 × fontScale`, so the whole column scales with the text. A gap
    /// depends ONLY on the two blocks around it: never on whether the source
    /// had a blank line between them (the parser keeps blank lines out of the
    /// rows) and never on where a long block was cut into rows. Rows are
    /// CommonMark blocks, so the same pair of blocks is the same distance apart
    /// everywhere, in every document.
    ///
    /// A gap is measured one of two ways:
    /// - **edge to edge** between two non-heading blocks: from the bottom of
    ///   the upper block's last line box, or its box edge (the background of a
    ///   code block, a quote, a table), to the top of the lower one's;
    /// - **optically** around a heading: from the last BASELINE above it (or a
    ///   box edge) to the heading's CAP TOP, and from the heading's last
    ///   baseline to the next block's cap top or box edge. A heading then has
    ///   the same air under it whatever follows (a paragraph, a list, a code
    ///   block, a table) and the same air above it whatever precedes.
    ///
    /// A row carries its gap as space ABOVE its block (`BlockHeightTable
    /// .spacingAbove`); the first row has none. A row that only continues the
    /// one before it (`MarkdownBlock.joinsPrevious`) gets what its first line
    /// had above it in one uncut text (`Row.joinGap`): nothing, or
    /// Comfortable's item gap — so a cut adds and takes away nothing.
    enum Spacing {

        /// Body text size at 1.0 zoom: `MarkdownRenderer`'s paragraph font.
        static let bodySize: CGFloat = 14

        /// One unit of the rhythm at `fontScale`.
        static func unit(fontScale: CGFloat) -> CGFloat { bodySize * fontScale }

        /// Between two non-heading blocks, edge to edge: paragraphs, lists,
        /// rules and boxes alike. 24.5 pt at 100 %.
        static let blockMargin: CGFloat = 1.75

        /// Under every heading, optical: its last baseline to the next block's
        /// cap top or box edge. 31.5 pt at 100 %.
        static let headingBelow: CGFloat = 2.25

        /// A heading directly under its parent (a deeper level right after a
        /// shallower one), optical. A little tighter than `headingBelow`, so
        /// the two titles read as one unit. 28 pt at 100 %.
        static let headingUnderHeading: CGFloat = 2.0

        /// Above a heading of level 1…6, optical: the last baseline (or box
        /// edge) above it to its cap top. Larger for the higher levels, so a
        /// section break reads stronger than a subsection break.
        static let headingAbove: [CGFloat] = [4.75, 4.25, 3.75, 3.5, 3.5, 3.5]

        /// `headingAbove` for `level`, clamped to 1…6.
        static func headingAbove(level: Int) -> CGFloat {
            headingAbove[max(1, min(level, 6)) - 1]
        }

        /// What a row is, as far as spacing goes.
        enum Role: Equatable {
            /// Paragraphs, lists, rules: line boxes.
            case text
            case heading(level: Int)
            /// A block with a fixed edge: code, quote, alert, table, image,
            /// formula, diagram.
            case box
            /// The front-matter properties table at the top of a document. A
            /// heading right under it is the document's title, not a section
            /// break, so it gets `blockMargin`, edge to edge.
            case frontMatter
        }

        /// Air inside a row, between the row's edges and what the reader sees.
        struct Edges: Equatable {
            /// Row top → cap top of the first line (text, heading), or the box edge.
            var inkAbove: CGFloat
            /// Last baseline (text, heading), or the box edge → row bottom.
            var inkBelow: CGFloat
            /// Row top → the first line box, or the box edge (0 for text).
            var boxAbove: CGFloat
            /// The last line box, or the box edge → row bottom (0 for text).
            var boxBelow: CGFloat

            /// A box `top` / `bottom` points inside the row's edges: its ink
            /// and its box are the same edge.
            static func box(top: CGFloat, bottom: CGFloat) -> Edges {
                Edges(inkAbove: top, inkBelow: bottom, boxAbove: top, boxBelow: bottom)
            }

            /// Text set `padding` points inside the row on both sides, with no
            /// visible box around it: a quote, whose bars span the text's line
            /// boxes — the eye reads the TEXT. Optical edges on its ink, box
            /// edges on its line boxes, exactly as a paragraph's, so a quote's
            /// text sits where a paragraph's would, under a heading and
            /// between blocks.
            static func text(_ ink: TextInk, padding: CGFloat) -> Edges {
                Edges(inkAbove: padding + ink.firstBaseline - ink.firstCapHeight,
                      inkBelow: padding + ink.height - ink.lastBaseline,
                      boxAbove: padding, boxBelow: padding)
            }

            /// Text laid out as `ink` describes, `top` points below the row's
            /// top edge, in a row `rowHeight` tall (default: the text's own
            /// height plus `top`). Its line boxes are the row's edges.
            static func text(_ ink: TextInk, top: CGFloat = 0, rowHeight: CGFloat? = nil) -> Edges {
                let height = rowHeight ?? (top + ink.height)
                return Edges(inkAbove: top + ink.firstBaseline - ink.firstCapHeight,
                             inkBelow: height - top - ink.lastBaseline,
                             boxAbove: 0, boxBelow: 0)
            }
        }

        /// Where a laid-out string's ink starts and ends (TextKit 1, the same
        /// layout `BlockHeightMeasurer.exactHeight` runs): see
        /// `BlockHeightMeasurer.textInk`.
        struct TextInk: Equatable {
            /// `exactHeight` of the string.
            let height: CGFloat
            /// From the text's top to the first line's baseline.
            let firstBaseline: CGFloat
            /// The largest cap height among the first line's fonts.
            let firstCapHeight: CGFloat
            /// From the text's top to the last line's baseline.
            let lastBaseline: CGFloat
        }

        /// One row's input to the rhythm.
        struct Row: Equatable {
            let role: Role
            let edges: Edges
            /// `MarkdownBlock.joinsPrevious`.
            let joinsPrevious: Bool
            /// The space the row's first line has above it inside one text
            /// that TextKit drops where a text starts (a text's first
            /// paragraph gets no `paragraphSpacingBefore`): Comfortable's
            /// item gap when a text row starts with a list item line
            /// (`BodyLeading.itemGap(above:)`), 0 otherwise — always 0 in
            /// Compact and print. Used only when the row continues the one
            /// before it (`above`).
            var joinGap: CGFloat = 0
        }

        /// The space to put above `row`'s block when `previous` is the row
        /// before it (nil: the document's first row).
        ///
        /// The edges are subtracted from the target, so the reader sees the
        /// target whatever air the two blocks already have inside their rows.
        /// Whole points, never negative.
        ///
        /// A row that continues the one before it — a long list or paragraph
        /// cut into rows (`MarkdownBlockParser.textChunkLineLimit`) — is one
        /// block with it: it gets what its first line had above it in the
        /// uncut text (`Row.joinGap`), so item N and item N+1 are as far apart
        /// across a cut as inside a row. Every other pair keeps the rhythm's
        /// own gap and nothing is added to it: an item after a code block, a
        /// table, a picture, a quote or a formula under the item before it, an
        /// item after an item's heading row, the items of a loose list — the
        /// pair's block or heading gap is already the space between them
        /// (larger than an item gap, the same in both spacings), and an item
        /// gap separates two LINES of one text, which these are not.
        static func above(_ row: Row, after previous: Row?, fontScale: CGFloat) -> CGFloat {
            guard let previous else { return 0 }
            guard !row.joinsPrevious else { return row.joinGap }
            let (target, optical) = target(after: previous.role, for: row.role)
            let air = optical ? previous.edges.inkBelow + row.edges.inkAbove
                              : previous.edges.boxBelow + row.edges.boxAbove
            return max(0, (target * unit(fontScale: fontScale) - air).rounded())
        }

        /// The gap a pair of blocks asks for, in units, and whether it is
        /// measured optically (`above`; a quote's headings too,
        /// `quotedHeading`): the ONE table of the document's pairs.
        static func target(after previous: Role, for row: Role) -> (target: CGFloat, optical: Bool) {
            let target: CGFloat
            let optical: Bool
            switch (previous, row) {
            case (.heading(let upper), .heading(let lower)) where lower > upper:
                target = headingUnderHeading
                optical = true
            case (.frontMatter, .heading):
                target = blockMargin
                optical = false
            case (_, .heading(let level)):
                target = headingAbove(level: level)
                optical = true
            case (.heading, _):
                target = headingBelow
                optical = true
            default:
                target = blockMargin
                optical = false
            }
            return (target, optical)
        }

        /// Inside a quote's or an alert's body (1.17) a heading keeps the
        /// document's optical gaps — `target(after:for:)` for the pair of
        /// lines around it, a box (a fenced or indented code block, a
        /// display formula) by its edge — at the body's scale: `quoteScale`
        /// of them. The body is a tighter column than the document: its
        /// paragraph break is one blank line, about three quarters of the
        /// document's (`headingBelow`, the same distance, optically). At
        /// that scale the air under a heading is one such break and the air
        /// over it the document's share more, by level. A rhythm number:
        /// the owner's (board of 12-03; D57).
        static let quoteScale: CGFloat = 0.75

        /// A quote's or an alert's paragraph break — its blank `>` line,
        /// a line of the body's text but none of its letters — in units:
        /// one, 14 pt at 100 %, growing with the zoom, in both spacings
        /// (D57). Until then the blank line had no font and TextKit drew it
        /// at its default font's height, 14 pt at every zoom: at 200 % the
        /// break was half of what the text around it needed. Next to a
        /// quoted heading it takes no height (the heading's air is the
        /// pair's, `BlockLayout.QuotedHeading.collapse`). A rhythm number:
        /// the owner's.
        static let quoteParagraphBreak: CGFloat = 1.0

        /// `quoteParagraphBreak` at `fontScale`, on whole points as the
        /// item gap is (`BodyLeading`; owner 2026-12-03, variant W: every
        /// line starts on a whole point, or AppKit puts a link's underline
        /// a pixel off on a 1× screen): 10, 11, 13, 14, 15, 18, 21, 25, 28,
        /// 35, 42 pt at the zoom steps 70 … 300 %.
        static func quoteParagraphBreak(fontScale: CGFloat) -> CGFloat {
            (quoteParagraphBreak * unit(fontScale: fontScale)).rounded()
        }

        /// The paragraph spacing a heading of a quote's body takes on one
        /// side (`MarkdownRenderer.spacingQuotedHeadings`): the pair's
        /// target at `quoteScale`, less the `air` the two lines already
        /// have between the upper one's last baseline (or box edge) and the
        /// lower one's cap top (or box edge) — the blank lines between them
        /// counted in it, so they never add to the gap: a function of the
        /// pair, as every gap of the column (constraint 18). Whole points,
        /// never negative.
        static func quotedHeading(after previous: Role, for row: Role, air: CGFloat, fontScale: CGFloat) -> CGFloat {
            max(0, (target(after: previous, for: row).target * quoteScale * unit(fontScale: fontScale) - air).rounded())
        }

        /// `above` for every row of a document, in order.
        static func column(_ rows: [Row], fontScale: CGFloat) -> [CGFloat] {
            var spacing: [CGFloat] = []
            spacing.reserveCapacity(rows.count)
            for index in rows.indices {
                spacing.append(above(rows[index], after: index > 0 ? rows[index - 1] : nil,
                                     fontScale: fontScale))
            }
            return spacing
        }
    }
}

// MARK: - A row of the document list

/// Where a block sits inside its row of `VirtualBlockList`.
///
/// A row is the space above its block (`BlockHeightTable.spacing(_:)`) and
/// then the block, top-aligned. `NSTableView` is flipped, so `minY` is the
/// row's top edge. Every place that turns a row into a position goes through
/// here: a jump lands on the BLOCK, not on the space above it.
enum RowGeometry {

    /// The block's part of `rowRect`: everything below the space above.
    static func contentRect(rowRect: NSRect, spacingAbove: CGFloat) -> NSRect {
        let inset = min(max(0, spacingAbove), rowRect.height)
        return NSRect(x: rowRect.minX, y: rowRect.minY + inset,
                      width: rowRect.width, height: rowRect.height - inset)
    }

    /// The document y a `.top` jump puts at the top of the content area: the
    /// block's top. The space above the block stays above the viewport, so
    /// the content inset alone is the gap the reader sees — the same as above
    /// the document's first block.
    static func topTarget(rowRect: NSRect, spacingAbove: CGFloat) -> CGFloat {
        contentRect(rowRect: rowRect, spacingAbove: spacingAbove).minY
    }

    /// The document y a `.center` jump puts at the top of a content area
    /// `visibleHeight` tall: the block's middle in the middle of it.
    static func centerTarget(rowRect: NSRect, spacingAbove: CGFloat, visibleHeight: CGFloat) -> CGFloat {
        contentRect(rowRect: rowRect, spacingAbove: spacingAbove).midY - visibleHeight / 2
    }

    /// Where a search jump (⌘G) puts the content top. The block's middle at
    /// the centre — unless the block is taller than the content area (a big
    /// table, a long code block): then the focused MATCH's middle
    /// (`matchMidY`, document y) at the centre, so every match in the block is
    /// brought to the eye and stepping between them scrolls. `needsMatch`: a
    /// tall block whose match is not known yet (its view is not on display) —
    /// the jump goes to the block and aims at the match when it lands.
    ///
    /// `withinBlock`: a step between two matches of the same block. A block
    /// that fits the content area is not moved for it (nil) — it was centred
    /// when the search arrived in it.
    static func searchTarget(rowRect: NSRect, spacingAbove: CGFloat, visibleHeight: CGFloat,
                             matchMidY: CGFloat?, withinBlock: Bool = false) -> (target: CGFloat, needsMatch: Bool)? {
        let block = contentRect(rowRect: rowRect, spacingAbove: spacingAbove)
        guard block.height > visibleHeight else {
            if withinBlock { return nil }
            return (centerTarget(rowRect: rowRect, spacingAbove: spacingAbove, visibleHeight: visibleHeight), false)
        }
        if let matchMidY { return (matchMidY - visibleHeight / 2, false) }
        return (centerTarget(rowRect: rowRect, spacingAbove: spacingAbove, visibleHeight: visibleHeight), true)
    }

    /// The scroll anchor: how far below the row's BLOCK top the content top
    /// is. Negative when the content top is in the space above the block.
    /// Relative to the block, not to the row's edge, because that space
    /// changes with zoom and with the block's neighbours; the reader's place
    /// in the block does not.
    static func anchorOffset(contentTop: CGFloat, rowRect: NSRect, spacingAbove: CGFloat) -> CGFloat {
        contentTop - topTarget(rowRect: rowRect, spacingAbove: spacingAbove)
    }

    /// The content top that puts the reader back at `anchorOffset` below the
    /// row's block top — in whatever layout the row has now.
    static func contentTop(anchorOffset: CGFloat, rowRect: NSRect, spacingAbove: CGFloat) -> CGFloat {
        topTarget(rowRect: rowRect, spacingAbove: spacingAbove) + anchorOffset
    }

    /// Whether the content top is still exactly where `anchorOffset` below the
    /// row's block top puts it (to half a point) — i.e. nothing has scrolled
    /// since the anchor was set, other than compensations that moved the block
    /// and the content top together.
    static func isAt(anchorOffset: CGFloat, contentTop: CGFloat, rowRect: NSRect, spacingAbove: CGFloat) -> Bool {
        abs(contentTop - self.contentTop(anchorOffset: anchorOffset, rowRect: rowRect,
                                         spacingAbove: spacingAbove)) < 0.5
    }

    /// Where to put the content top for a reader `offset` below a block whose
    /// height in the current layout is `blockHeight`: at `offset`, unless the
    /// block would then be wholly above the visible area (`topInset`, the top
    /// content inset, still shows content) while its height is only an
    /// estimate — an image placeholder, the diagram default. Its view would
    /// never be built, never report its real height, and the reader would
    /// stay in whatever follows the estimate. The content top then goes to the
    /// block's last point instead, so the block is on screen and reports, and
    /// the anchor is placed again at `offset` when it does (`reportAction`).
    static func anchorPlacement(offset: CGFloat, blockHeight: CGFloat, topInset: CGFloat,
                                heightIsEstimate: Bool) -> CGFloat {
        guard heightIsEstimate, offset - topInset >= blockHeight else { return offset }
        return max(0, blockHeight - 1)
    }

    /// What a `.reported` row's height change does to the scroll offset.
    enum ReportAction: Equatable {
        /// Nothing: the change is below what the reader is anchored on.
        case keep
        /// Move the content top by the change: it is above the anchor, so the
        /// anchor stays where it is on screen.
        case shift
        /// The anchored block itself: place the anchor again (`anchorPlacement`)
        /// against the block's new height.
        case placeAnchor
    }

    /// The rule for a height report of `row`. A block changes height at its
    /// BOTTOM (rows are top-aligned), so the change moves everything below it.
    ///
    /// With an anchor (`anchorRow`: the list's last anchor while the content
    /// top is still where it put it, or the target of a jump in flight) the
    /// anchored block is what stays put: rows above it shift the content top
    /// with them — rows in view above a jump target included, so a search hit
    /// stays centred while the images above it load — and the anchored block
    /// itself is placed again. Its offset was measured at its real height
    /// while the block sat at an estimate; compensating would move the reader
    /// by the estimate's error, a whole image.
    ///
    /// Without one (the reader scrolled), a block whose top is above the
    /// content top — the one straddling it included — shifts the content top,
    /// and a block whose top is in view needs nothing. `contentTop` must be
    /// read BEFORE the table applies the change (at the end of the document
    /// AppKit clamps the clip origin when the table shrinks).
    static func reportAction(row: Int, anchorRow: Int?, blockTop: CGFloat, contentTop: CGFloat) -> ReportAction {
        guard let anchorRow else { return blockTop < contentTop ? .shift : .keep }
        if row < anchorRow { return .shift }
        return row == anchorRow ? .placeAnchor : .keep
    }

    /// Whether a point at `y` in a row belongs to the row BEFORE it: the upper
    /// half of the space above a block is nearer the previous block, so a drag
    /// that stops there ends after that block, not before this one.
    static func belongsToPreviousRow(y: CGFloat, rowRect: NSRect, spacingAbove: CGFloat) -> Bool {
        y < rowRect.minY + min(max(0, spacingAbove), rowRect.height) / 2
    }

    /// Whether `y` is in the upper half of the row's BLOCK — the space above
    /// the block does not count. An atomic row (an image, a formula) is
    /// selected once a drag passes its middle.
    static func isInUpperHalf(y: CGFloat, rowRect: NSRect, spacingAbove: CGFloat) -> Bool {
        y < contentRect(rowRect: rowRect, spacingAbove: spacingAbove).midY
    }
}

// MARK: - Search jump: the aim at the match

/// A search jump into a block taller than the window whose match could not
/// be located yet (its view was not on display): the jump goes to the block,
/// and this aims it at the match once it has landed
/// (`VirtualBlockList.aimAtPendingMatch`, `RowGeometry.searchTarget`).
///
/// Anything the reader does to the scroll position after the request — the
/// wheel or trackpad, a scroller drag, a scroll key, a drag-select at the
/// edge — takes the aim away: they have taken over, and a glide to the match
/// when the jump lands would yank the view from where they scrolled to. A
/// new table drops it too.
///
/// A footnote link's jump (v1.17 T2d) is aimed the same way, at its line
/// (`footnote`) instead of the search match: the footnote list is one block.
struct PendingMatchAim: Equatable {
    /// The block the jump went to; nil when nothing is pending.
    private(set) var blockId: String?
    /// What to aim at in it when that is a footnote link's line; nil for a
    /// search match.
    private(set) var footnote: FootnoteAim?

    /// A search jump was sent to `blockId`; `needsMatch`: its match is not
    /// known yet (`RowGeometry.searchTarget`).
    mutating func jumped(to blockId: String, needsMatch: Bool) {
        self.blockId = needsMatch ? blockId : nil
        footnote = nil
    }

    /// A footnote link's jump was sent to `blockId`, whose view could not
    /// say where the line is yet (`FootnoteAim.contentTop`).
    mutating func jumped(to blockId: String, aimingAt footnote: FootnoteAim) {
        self.blockId = blockId
        self.footnote = footnote
    }

    /// The reader moved the document themselves.
    mutating func readerScrolled() { drop() }

    /// Taken, given up, or a new table.
    mutating func drop() {
        blockId = nil
        footnote = nil
    }

    /// Whether a scroll-wheel event is the reader's scroll: it moves the
    /// document (a vertical delta), or a gesture or its momentum begins or
    /// goes on. Fingers resting on the trackpad (`.mayBegin`), a gesture's
    /// end and zero-delta events move nothing and leave the aim alone.
    static func isReaderScroll(_ phase: NSEvent.Phase, _ momentumPhase: NSEvent.Phase,
                               _ deltaY: CGFloat) -> Bool {
        if deltaY != 0 { return true }
        let moving: NSEvent.Phase = [.began, .changed]
        return !phase.isDisjoint(with: moving) || !momentumPhase.isDisjoint(with: moving)
    }
}

/// The animated scroll of a jump (⌘G / a search result: 0.25 s,
/// `VirtualBlockList.setContentTop`) and the reader's scroll during it.
///
/// The reader wins: a scroll they START while the glide runs — a mouse
/// wheel tick, a trackpad gesture that begins (and its momentum), a scroller
/// drag, a scroll key — stops it where the view is (`stop(_:)`) and their
/// scroll goes on from there. Until 1.15 the glide won — AppKit's animation
/// kept setting the clip origin every frame, so the reader's scroll was
/// undone and the view landed on the match anyway.
///
/// What does NOT stop it (`scrollWheel`): the momentum tail or the fingers
/// of a gesture that began BEFORE the glide (flick, then ⌘G: the jump must
/// still arrive), and a mostly horizontal swipe (the document never scrolls
/// sideways).
///
/// Each glide has a token; the animation's completion counts only for the
/// glide that is still running. A stopped glide's completion still arrives
/// (AppKit ends the replaced animation group) and must do nothing: no aim at
/// the match, no second jump. The next glide starts afresh.
struct ScrollGlide: Equatable {
    /// A glide is on its way and nothing has stopped it.
    private(set) var isRunning = false
    private var token = 0
    /// A trackpad gesture began during THIS glide: its later events
    /// (changes, momentum) are the reader's new scroll.
    private var gestureBeganDuringGlide = false

    /// A glide starts; pass the token to `landed` from its completion.
    mutating func start() -> Int {
        token += 1
        isRunning = true
        gestureBeganDuringGlide = false
        return token
    }

    /// The glide with `token` finished animating. True only for the latest
    /// glide the reader did not stop — the caller then finishes the jump
    /// (aims at a match that was not on display, `PendingMatchAim`).
    mutating func landed(_ token: Int) -> Bool {
        guard token == self.token else { return false }
        isRunning = false
        return true
    }

    /// A scroll-wheel event reached the document. True when it is a vertical
    /// scroll the reader started during the running glide: the caller stops
    /// the glide now (`stop(_:)`), and its completion will be ignored.
    /// - no phase and no momentum phase: a mouse wheel tick — new input;
    /// - a gesture phase or momentum: only if the gesture `.began` during
    ///   this glide (a flick's tail from before ⌘G is ignored);
    /// - `|dx| > |dy|` or no vertical delta: never.
    mutating func scrollWheel(phase: NSEvent.Phase, momentumPhase: NSEvent.Phase,
                              deltaX: CGFloat, deltaY: CGFloat) -> Bool {
        guard isRunning else { return false }
        if phase.contains(.began) { gestureBeganDuringGlide = true }
        let isWheelTick = phase.isEmpty && momentumPhase.isEmpty
        guard isWheelTick || gestureBeganDuringGlide,
              deltaY != 0, abs(deltaY) >= abs(deltaX) else { return false }
        return readerScrolled()
    }

    /// Input that always starts now — a scroller drag or a click in its
    /// track, a scroll key, a drag-select at the edge. True when a glide was
    /// running: the caller stops it now (`stop(_:)`), and its completion
    /// will be ignored.
    mutating func readerScrolled() -> Bool {
        guard isRunning else { return false }
        isRunning = false
        token += 1
        return true
    }

    /// The scroll position was set without animation, or the table was
    /// replaced: not jumping any more. (Unchanged pre-1.15 semantics: a
    /// glide still in flight is not stopped here, and its completion still
    /// finishes the jump.)
    mutating func settle() { isRunning = false }

    /// Stops an animated scroll of `clipView` where it is now: a zero-length
    /// animation of the same property replaces the running one, and the
    /// clip origin (which AppKit updates every frame) is its current place.
    /// No rounding of our own: `NSClipView.setBoundsOrigin` already snaps
    /// to whole device pixels (measured: 1234.3 → 1234.0 at 1x), so the
    /// resting origin is never fractional.
    /// `VerticalRhythmTests.testAGlideStoppedMidFlightStaysWhereItWas`.
    static func stop(_ clipView: NSClipView) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0
            clipView.animator().setBoundsOrigin(clipView.bounds.origin)
        }
    }
}

// MARK: - Print / PDF

extension BlockLayout.Quote {
    /// A quote's own indent in PRINT, for the quote drawn as in the window
    /// (a themed export): under a list item the bar starts at the item's
    /// text, at the margin `leadingInset` — the window's rule. Since print
    /// moves an owned block in by the window's inset (`printedListIndent`,
    /// 1.17: the 16 pt gutter included, as print now draws the item's text
    /// where the window does) this answers what `leadingInset(listInset:)`
    /// does; before, print left the gutter out and the window's rule on the
    /// printed indent left a 5 pt step (an item's 11 pt).
    static func printedLeadingInset(printedListIndent: CGFloat) -> CGFloat {
        printedListIndent > 0 ? 0 : leadingInset
    }
}

/// The rhythm for print and PDF (`PDFExportManager.generateMultiPagePDF`):
/// the same `BlockLayout.Spacing` rules, applied to the edges of the PRINTED
/// views (`MarkdownPrintableBlockView`), which have no outer paddings and no
/// heading copy button.
enum PrintRhythm {

    /// Role and edges of `block` as `MarkdownPrintableBlockView` prints it at
    /// `width`, at 1.0 zoom.
    ///
    /// Text and headings print through SwiftUI `Text`, which ignores paragraph
    /// styles, so their ink is measured without them — except a text block's
    /// hanging paragraphs (list items, definitions) and an item's heading row
    /// (`MarkdownBlock.itemHeading`), which print hang as in the window: they
    /// keep theirs (`PrintedText.measured`). Every box (code, quote,
    /// alert, table, image, diagram) prints its background or its picture from
    /// its frame's edge; a display formula has its vertical padding.
    /// Front matter (either form) is the parser's call: `isFrontMatter`.
    ///
    /// A quote printed in print's box (`quoteBox`, the standard look) keeps
    /// its box edge; one printed as the window draws it (a themed export) is
    /// read by its text, as on screen: `Quote.verticalPadding` plus its
    /// first printed line's ink above, its last line's below
    /// (`Edges.text(_:padding:)`'s rule, the lines as print sets them). A
    /// diagram printed as a picture (`diagramIsPicture`; without one it
    /// prints its source as a code block) starts where its ink does,
    /// `Mermaid.inkInset` inside the picture, as on screen.
    static func row(for block: MarkdownBlock, renderer: MarkdownRenderer, width: CGFloat,
                    diagramIsPicture: Bool = false, quoteBox: Bool = true) -> BlockLayout.Spacing.Row {
        typealias Spacing = BlockLayout.Spacing
        let role: Spacing.Role
        let edges: Spacing.Edges
        // A block its list item owns prints at the item's text, in a column
        // that much narrower (`MarkdownPrintableBlockView`).
        let width = width - MarkdownRenderer.printedListIndent(block.listIndent)
        switch block.content {
        case .text(let attributed):
            role = .text
            // A list keeps its hang: print draws it hanging (`PrintedText`).
            edges = .text(BlockHeightMeasurer.textInk(text: PrintedText.measured(attributed), width: width))
        case .heading(let level, let title, _):
            role = .heading(level: level)
            // An item's heading row prints hanging, as its list does
            // (`PrintedText`): measured with its hang kept.
            let heading = renderer.renderHeading(title, level: level, row: block.itemHeading)
            edges = .text(BlockHeightMeasurer.textInk(
                text: block.itemHeading != nil ? PrintedText.measured(heading) : printed(heading), width: width))
        case .mathBlock:
            role = .box
            edges = .box(top: BlockLayout.Math.verticalPadding, bottom: BlockLayout.Math.verticalPadding)
        case .mermaidDiagram where diagramIsPicture:
            role = .box
            edges = .box(top: BlockLayout.Mermaid.inkInset, bottom: BlockLayout.Mermaid.inkInset)
        case .blockquote(let content, let level) where !quoteBox:
            role = .box
            edges = windowQuoteEdges(content, level: level, renderer: renderer,
                                     width: width - BlockLayout.Quote.printedLeadingInset(
                                        printedListIndent: MarkdownRenderer.printedListIndent(block.listIndent))
                                        - CGFloat(level) * (BlockLayout.Quote.barWidth + BlockLayout.Quote.barGap))
        case .table, .codeBlock, .blockquote, .alert, .image, .imageRow, .svgImage, .mermaidDiagram:
            role = .box
            edges = .box(top: 0, bottom: 0)
        }
        return Spacing.Row(role: block.isFrontMatter ? .frontMatter : role, edges: edges,
                           joinsPrevious: block.joinsPrevious)
    }

    /// A quote drawn as in the window, read by its text: padding, then the
    /// ink of its first printed line above and of its last below — the
    /// lines print DRAWS (`printedQuotedBody`: a list line with its marker,
    /// measured with its hang kept, `PrintedText.measured`), `width` wide; a
    /// formula or a blank line at either end is its box.
    private static func windowQuoteEdges(_ content: String, level: Int, renderer: MarkdownRenderer,
                                         width: CGFloat) -> BlockLayout.Spacing.Edges {
        let pad = BlockLayout.Quote.verticalPadding
        let lines = renderer.printedQuotedBody(content)
        func ink(_ line: MarkdownRenderer.PrintedQuoteLine?) -> BlockLayout.Spacing.TextInk? {
            guard case .text(let text)? = line else { return nil }
            return BlockHeightMeasurer.textInk(text: PrintedText.measured(text), width: width)
        }
        let first = ink(lines.first), last = ink(lines.last)
        return BlockLayout.Spacing.Edges(
            inkAbove: pad + (first.map { $0.firstBaseline - $0.firstCapHeight } ?? 0),
            inkBelow: pad + (last.map { $0.height - $0.lastBaseline } ?? 0),
            boxAbove: pad, boxBelow: pad)
    }

    /// The string as SwiftUI `Text` lays it out: no paragraph styles, and no
    /// AppKit baseline offset (the window's line spacing raises runs with
    /// one, `BodyLeading`; `Text` draws none — and print parses compact,
    /// `ExportOptions`, so none is there).
    private static func printed(_ attributed: AttributedString) -> NSAttributedString {
        let ns = NSMutableAttributedString(attributedString:
            (try? NSAttributedString(attributed, including: \.appKit))
                ?? NSAttributedString(string: String(attributed.characters)))
        ns.removeAttribute(.paragraphStyle, range: NSRange(location: 0, length: ns.length))
        ns.removeAttribute(.baselineOffset, range: NSRange(location: 0, length: ns.length))
        return ns
    }

    /// A block to print: its height, the space above it, and whether it must
    /// not end a page (a heading keeps with the block after it).
    struct Block: Equatable {
        let height: CGFloat
        let spacingAbove: CGFloat
        let keepsWithNext: Bool
        /// Where a slice of this block may end, as offsets from its top, in
        /// order (a table's row boundaries, `tableBreaks`); empty: anywhere.
        var cuts: [CGFloat] = []
        /// A slice that follows a cut starts this much above it: the rule
        /// that closes a table's last row on one page opens its next row on
        /// the next.
        var cutOverlap: CGFloat = 0
        /// The part of the block's top drawn again above every slice after
        /// the first (a table's header band); 0: none.
        var repeatedHead: CGFloat = 0
        /// Where a slice may end between two lines of text
        /// (`PrintedLineCuts`), in order: used where no `cuts` point fits (a
        /// block of text, a table row taller than the room); the slice after
        /// one starts at its `start`, no overlap.
        var lineCuts: [LineCut] = []
        /// Added to `repeatedHead` above a slice that starts inside a row
        /// (between two of its lines, not at a `cuts` point): the rule under
        /// the repeated header and the air a row keeps above its first line
        /// (G of the rev-t8 review: the line sat 1.6 pt under the band, with
        /// no rule). Set for a table only.
        var rowContinuationHead: CGFloat = 0
        /// A table whose rows are cut between their lines: a page ends at
        /// the last CLEAN line cut that fits within `minimumStartHere` of the
        /// room's end, when one does, not at the last gap — two cells in
        /// different fonts share a clean gap only now and then (E of the
        /// rev-t8 review: the narrow gaps they share put a line in the text
        /// of both pages). Farther up, the last gap, as for text (K).
        var prefersCleanLineCuts = false
    }

    /// A place between two lines of text where a block taller than a page
    /// may be cut (`PrintedLineCuts`, V3), as offsets from the block's top:
    /// the slice above ends at `end`, the slice below starts at `start`
    /// (`start >= end`). The strip between them holds no glyph and is drawn
    /// on neither page. Clean (`isClean`): both edges keep
    /// `PrintedLineCuts.textReach` from the other side's glyphs, so PDFKit
    /// reads each line into the text of the page that draws it and of no
    /// other. A gap too narrow for that is cut in its middle (`end ==
    /// start`): the ink stays whole, the line at the cut is in the text of
    /// both pages.
    struct LineCut: Equatable {
        var end: CGFloat
        var start: CGFloat
        var isClean: Bool

        /// The same cut `distance` further down (a row's cuts in its table).
        func shifted(by distance: CGFloat) -> LineCut {
            LineCut(end: end + distance, start: start + distance, isClean: isClean)
        }
    }

    /// One printed piece of a block — the whole block, or one slice of a
    /// block taller than the room it gets: its part of the block (`offset`,
    /// `height`), its page and its y from the top of the page's content area.
    /// `head`: the block's repeated head drawn first, at `y`, with the slice
    /// right under it (a continued table's header band); 0 for none.
    struct Slice: Equatable {
        let block: Int
        let offset: CGFloat
        let height: CGFloat
        let page: Int
        let y: CGFloat
        var head: CGFloat = 0
    }

    /// Where a printed table may break (`PrintableTableView.bandHeights`:
    /// the header band, nil without one, then each row; `rule`: the line
    /// between two bands). A slice ends only right under the rule below a
    /// row, so no row is cut in two and the page's part of the table is
    /// closed by that rule; the next slice starts with the same rule
    /// (`cutOverlap`), under the header band drawn again (`repeatedHead`).
    /// Nil when the bands do not add up to the table's height (`total`,
    /// within half a point): the table is then cut as any block, never at a
    /// wrong place.
    static func tableBreaks(header: CGFloat?, rows: [CGFloat], rule: CGFloat,
                            total: CGFloat) -> (cuts: [CGFloat], cutOverlap: CGFloat, repeatedHead: CGFloat)? {
        guard abs(tableHeight(header: header, rows: rows, rule: rule) - total) <= 0.5 else { return nil }
        var cuts: [CGFloat] = []
        var y = header.map { $0 + rule } ?? 0
        for (index, row) in rows.enumerated() {
            y += row
            if index < rows.count - 1 {
                y += rule
                cuts.append(y)
            }
        }
        return (cuts, rule, header ?? 0)
    }

    /// The head a table repeats above each slice after its first: its
    /// header band, unless that would take half the page (then none).
    static func repeatedHead(_ head: CGFloat, pageHeight: CGFloat) -> CGFloat {
        head < pageHeight / 2 ? head : 0
    }

    /// The rows of a table broken between rows that are taller than a page
    /// (F of the rev-t8 review): taller than a page that continues the
    /// table holds under its repeated `head` — with the rule above the row
    /// (the overlap) and the one under it. Only these are cut between their
    /// lines and print their cells from the top (E); every other row fits
    /// a page and is never cut. The first row always sits under the whole
    /// header band, repeated or not: its room is the page less that band
    /// (L of the rev-t8 delta review: under a header of half a page, which
    /// is not repeated, it was measured against the whole page and its page
    /// ended through its lines).
    static func rowsTallerThanAPage(rows: [CGFloat], head: CGFloat, rule: CGFloat,
                                    pageHeight: CGFloat) -> Set<Int> {
        let room = pageHeight - repeatedHead(head, pageHeight: pageHeight) - 2 * rule
        let firstRoom = pageHeight - head - 2 * rule
        return Set(rows.indices.filter { rows[$0] > ($0 == 0 ? firstRoom : room) })
    }

    /// A printed table's height from its bands (`PrintedBands.bandHeights`:
    /// the header, nil without one, then each row; `rule`: the line between
    /// two bands) — the grid's own stack, so the page generator measures a
    /// table without laying the whole grid out (V2 of the rev-t8 review: a
    /// 5 000-row grid laid out at once peaked at 678 MB).
    static func tableHeight(header: CGFloat?, rows: [CGFloat], rule: CGFloat) -> CGFloat {
        (header.map { $0 + rule } ?? 0) + rows.reduce(0, +) + rule * CGFloat(max(0, rows.count - 1))
    }

    /// The rows of a printed table one slice draws (H2 of the T3h review):
    /// a slice of a table broken between rows is drawn as a table of ITS
    /// rows only — never the whole table clipped, which cost every page the
    /// whole table (quadratic) — with the header band when it starts the
    /// table or repeats it, and rounded only at the table's real ends.
    struct TableSlice: Equatable {
        /// The rows, as indices into the table's rows.
        let rows: Range<Int>
        /// The header band above them: the table's first slice, or one that
        /// repeats it (`Slice.head`).
        let showsHeader: Bool
        /// The rule above the first row when no header band is (a continued
        /// slice of a table whose header is not repeated): the overlap.
        let leadingRule: Bool
        /// The rule under the last row: the slice ends at a cut, not at the
        /// table's end.
        let trailingRule: Bool
        /// Rounded corners: only at the table's real top and bottom.
        let roundsTop: Bool
        let roundsBottom: Bool
        /// Rows taller than a page (`rowsTallerThanAPage`): their cells start
        /// at the row's top, not centred (E of the rev-t8 review: centred
        /// cells whose line counts differ by an odd number sit half a line
        /// apart, share no gap between lines, and the page ended through the
        /// lines of both).
        var topAlignedRows: Set<Int> = []
        /// An empty band this tall under the header's rule: the air above
        /// the first line of a row continued between its lines (G).
        var air: CGFloat = 0

        /// The same slice, `rows` starting their cells at their tops.
        func topAligning(_ rows: Set<Int>) -> TableSlice {
            var slice = self
            slice.topAlignedRows = rows
            return slice
        }
    }

    /// The rows slice (`offset`, `height`, `head`) of a table whose bands
    /// are `header`, `rows` and `rule` (`tableBreaks`' input) draws; nil when
    /// the slice does not start at the table's top or under a row, or does
    /// not end at a cut or the table's end (a row taller than a page, cut
    /// where the page ends): that slice is drawn as before, clipped. The
    /// view it describes is exactly `head + height` tall.
    static func tableSlice(offset: CGFloat, height: CGFloat, head: CGFloat,
                           header: CGFloat?, rows: [CGFloat], rule: CGFloat) -> TableSlice? {
        guard !rows.isEmpty else { return nil }
        let tolerance: CGFloat = 0.001
        var bottoms: [CGFloat] = []
        var y = header.map { $0 + rule } ?? 0
        for row in rows {
            y += row
            bottoms.append(y)
            y += rule
        }
        let total = bottoms[bottoms.count - 1]
        let first: Int
        if abs(offset) <= tolerance {
            first = 0
        } else if let row = bottoms.firstIndex(where: { abs($0 - offset) <= tolerance }), row + 1 < rows.count {
            first = row + 1
        } else {
            return nil
        }
        let end = offset + height
        let last: Int
        let closesTable: Bool
        if abs(end - total) <= tolerance {
            last = rows.count - 1
            closesTable = true
        } else if let row = bottoms.firstIndex(where: { abs($0 + rule - end) <= tolerance }) {
            last = row
            closesTable = false
        } else {
            return nil
        }
        guard last >= first else { return nil }
        let startsTable = first == 0
        return TableSlice(rows: first..<(last + 1), showsHeader: startsTable ? header != nil : head > 0,
                          leadingRule: !startsTable && head <= 0, trailingRule: !closesTable,
                          roundsTop: startsTable, roundsBottom: closesTable)
    }

    /// A slice of a printed table that starts or ends inside a row — a row
    /// taller than a page, cut between its lines, where `tableSlice` is nil
    /// — drawn as a table of only the rows it touches (R3 of the rev-t8
    /// review: drawn as the whole table, clipped, a 3 000-row table with one
    /// tall row was laid out four times per page of that row).
    struct RowSlice: Equatable {
        /// The rows the slice touches; the table's header band only when the
        /// slice starts the table.
        let rows: TableSlice
        /// Where the slice starts in the view of `rows`, from its top.
        let offset: CGFloat
        /// The header band drawn again above the slice (`Slice.head`): a
        /// table of the header alone, square at its top as a continued
        /// page's; nil when the slice repeats none.
        let header: TableSlice?
    }

    /// The `RowSlice` of the slice (`offset`, `height`, `head`) of a table
    /// whose bands are `header`, `rows` and `rule` (`tableBreaks`' input).
    /// The view of its rows holds the slice: the rule above its first row
    /// when it does not start the table (a slice after a row cut starts on
    /// that rule), the rule under its last when that is not the table's
    /// last. Nil for a slice that starts inside the header band or reaches
    /// past the table.
    static func rowSlice(offset: CGFloat, height: CGFloat, head: CGFloat,
                         header: CGFloat?, rows: [CGFloat], rule: CGFloat) -> RowSlice? {
        guard !rows.isEmpty else { return nil }
        let tolerance: CGFloat = 0.001
        let headerBand = header.map { $0 + rule } ?? 0
        var tops: [CGFloat] = []
        var y = headerBand
        for row in rows {
            tops.append(y)
            y += row + rule
        }
        let total = y - rule
        let end = offset + height
        let startsTable = offset <= tolerance
        guard startsTable || offset >= headerBand - rule - tolerance, end <= total + tolerance,
              let first = rows.indices.first(where: { tops[$0] + rows[$0] > offset + tolerance }),
              let last = rows.indices.last(where: { tops[$0] < end - tolerance }), last >= first else { return nil }
        let showsHeader = startsTable && header != nil
        let leadingRule = !startsTable && first > 0
        let top = showsHeader ? headerBand : (leadingRule ? rule : 0)
        let repeated = head > 0 && !startsTable
        return RowSlice(
            rows: TableSlice(rows: first..<(last + 1), showsHeader: showsHeader, leadingRule: leadingRule,
                             trailingRule: last < rows.count - 1, roundsTop: startsTable,
                             roundsBottom: abs(end - total) <= tolerance),
            offset: offset - tops[first] + top,
            header: repeated ? TableSlice(rows: first..<first, showsHeader: true, leadingRule: false,
                                          trailingRule: false, roundsTop: false, roundsBottom: false,
                                          air: max(0, head - (header ?? 0) - rule)) : nil)
    }

    /// The least of a sliced block that has to fit below a heading kept with
    /// it: two lines of body text.
    static let minimumFirstSlice: CGFloat = 40

    /// The least of a block of text taller than a page that starts in the
    /// room left below other blocks (V4): four lines of body text (17 pt
    /// each at 14 pt type). It is cut anyway, so it starts where the reader
    /// is; less than this at the foot of a page would be a stub.
    static let minimumStartHere: CGFloat = 72

    /// How far the ink of bare text printed whole may reach above and below
    /// its frame (`segmentClip`): what real fonts need — SwiftUI gives
    /// Hiragino Sans a line its Å rises 6 pt above, its g and y fall 2.75 pt
    /// below — with room to spare. Stacked combining marks reach further and
    /// are cut here: never over the block above or a table's header, and at
    /// a page's foot never into the bottom margin's page number (8 pt into a
    /// 40 pt margin).
    static let textInkAllowance: CGFloat = 8

    /// Whether `block` prints as bare text (a heading, a paragraph, a list
    /// item: SwiftUI `Text`, no box), whose glyphs may reach outside its
    /// frame (`segmentClip`). A box — code, quote, alert, table, front
    /// matter, picture — keeps its frame's clip: its text sits inside its
    /// padding, and its border is drawn as it always was.
    static func inkMayLeaveFrame(_ block: MarkdownBlock) -> Bool {
        switch block.content {
        case .heading, .text: return true
        default: return false
        }
    }

    /// Draws one placed segment on its PDF page (`PDFExportManager`): the
    /// block's view (`render`, `viewHeight` tall) at `yOffset` below the
    /// top margin, showing its slice `sliceOffset` ..< `sliceOffset +
    /// sliceHeight`, clipped by `segmentClip`. PDF coordinates: origin at
    /// the page's bottom left.
    static func drawSegment(in context: CGContext, pageHeight: CGFloat, margin: CGFloat, contentWidth: CGFloat,
                            yOffset: CGFloat, viewHeight: CGFloat, sliceOffset: CGFloat, sliceHeight: CGFloat,
                            inkMayLeaveFrame: Bool, render: (CGContext) -> Void) {
        context.saveGState()
        context.clip(to: segmentClip(pageHeight: pageHeight, margin: margin, contentWidth: contentWidth,
                                     yOffset: yOffset, viewHeight: viewHeight,
                                     sliceOffset: sliceOffset, sliceHeight: sliceHeight,
                                     inkMayLeaveFrame: inkMayLeaveFrame))
        // The view draws upright: ImageRenderer flips it itself.
        context.translateBy(x: margin, y: pageHeight - margin - yOffset - viewHeight + sliceOffset)
        render(context)
        context.restoreGState()
    }

    /// Where a segment may draw on its page: the column, and
    /// - bare text printed whole (`inkMayLeaveFrame`): its frame and
    ///   `textInkAllowance` above and below it, on the page. Its ink may
    ///   leave its frame — SwiftUI `Text` gives some fonts a line shorter
    ///   than their glyphs (Hiragino Sans: an H1's g and y 2.75 pt below
    ///   the frame, the ring of Å 6 pt above it), and clipped to the frame
    ///   a printed heading lost them (P2 of the T3f review; in 1.16 too).
    ///   The frame, its height and every block's place stay as they were:
    ///   only the clip is taller, and the gap to the next block holds the
    ///   ink. Not the page's height (P3 of the rev-t9 review): stacked marks
    ///   printed to the page's edge.
    /// - anything else: its frame, as before; a slice of a block taller than
    ///   a page: the slice — that cut is the page break.
    static func segmentClip(pageHeight: CGFloat, margin: CGFloat, contentWidth: CGFloat, yOffset: CGFloat,
                            viewHeight: CGFloat, sliceOffset: CGFloat, sliceHeight: CGFloat,
                            inkMayLeaveFrame: Bool) -> CGRect {
        let frame = CGRect(x: margin, y: pageHeight - margin - yOffset - sliceHeight,
                           width: contentWidth, height: sliceHeight)
        let isWhole = sliceOffset <= 0 && sliceHeight >= viewHeight - 0.5
        guard inkMayLeaveFrame && isWhole else { return frame }
        // Never past the page's top or bottom edge.
        let top = min(frame.maxY + textInkAllowance, pageHeight)
        let bottom = max(frame.minY - textInkAllowance, 0)
        return CGRect(x: frame.minX, y: bottom, width: frame.width, height: top - bottom)
    }

    /// Lays `blocks` out top to bottom on pages `pageHeight` tall.
    ///
    /// - A block gets its `spacingAbove` unless it is first on its page — the
    ///   page's margin already separates it from the page above.
    /// - A block that does not fit below the last one starts a new page; a
    ///   block taller than a page starts one and is sliced, a page per slice.
    /// - Keep with next: a run of headings (`keepsWithNext`, an H2 and the H3
    ///   under it) never ends a page. When the block after the run starts a
    ///   new page, the run moves to that page with it — if the run and the
    ///   block fit on one page; otherwise nothing would be gained and the run
    ///   stays. A block taller than a page is not moved: its first slice
    ///   fills the rest of the run's page (moving the run first when not even
    ///   `minimumFirstSlice` fits there), so a heading is kept with that first
    ///   slice and nothing loops.
    /// - A block with cut points (`Block.cuts`: a table) is sliced only at
    ///   them — each slice as long as the room allows; the next one starts
    ///   `cutOverlap` above the cut — and every slice after the first is
    ///   drawn under its `repeatedHead` (the header band, unless it would
    ///   take half the page). Where no cut point fits (a block of text, one
    ///   row taller than a page) it is cut between two lines
    ///   (`Block.lineCuts`), the last gap that fits; only where none fits
    ///   either, at the room's end. Its first
    ///   slice starts on the current page, below what is there, when it can
    ///   end at a cut point at least `minimumFirstSlice` down; else it starts
    ///   the next page (a heading run before it moves with it, as above).
    /// - A block of text taller than a page (V4) starts in the room left on
    ///   the current page, below what is there, when its first slice can
    ///   end at a clean line cut at least `minimumStartHere` down; else it
    ///   starts the next page, as before. Blocks that fit on a page keep
    ///   the rules above. So does a table's row taller than a page (V4 for
    ///   rows, `tallRowStart`): it starts below the rows before it, its
    ///   table's header too when it is the first row.
    static func paginate(_ blocks: [Block], pageHeight: CGFloat) -> [Slice] {
        var paginator = Paginator(pageHeight: pageHeight, capacity: blocks.count)
        for block in blocks { paginator.add(block) }
        return paginator.slices
    }

    /// `paginate` one block at a time: the page generator adds each block as
    /// soon as it is measured and draws every page before `page` at once (J
    /// of the 1.17 cost review: a block's renderer is kept from its measure
    /// to its drawing, so it is laid out once — kept for every block of the
    /// document, a 1 800-block list held 319 MB). A block added later never
    /// changes those pages: it goes on `page` or after it, and the one thing
    /// that moves back (a heading run, `moveToNewPage`) moves from `page`
    /// only. The same slices as `paginate`, which is this loop.
    struct Paginator {
        let pageHeight: CGFloat
        private(set) var blocks: [Block] = []
        private(set) var slices: [Slice] = []
        /// The page the last slice is on: every page before it is final.
        private(set) var page = 0
        private var bottom: CGFloat = 0        // of the last slice on `page`
        private var pageIsEmpty = true

        init(pageHeight: CGFloat, capacity: Int = 0) {
            self.pageHeight = pageHeight
            blocks.reserveCapacity(capacity)
            slices.reserveCapacity(capacity)
        }

        /// Places `block` after the blocks added before it.
        mutating func add(_ block: Block) {
            let index = blocks.count
            blocks.append(block)
            let y = pageIsEmpty ? 0 : bottom + block.spacingAbove
            let run = headingRun(before: index)
            if block.height <= pageHeight {
                if pageIsEmpty || y + block.height <= pageHeight {
                    put(index, height: block.height, at: y)
                } else if canMove(run), runHeight(run) + block.spacingAbove + block.height <= pageHeight {
                    moveToNewPage(run)
                    put(index, height: block.height, at: bottom + block.spacingAbove)
                } else {
                    newPage()
                    put(index, height: block.height, at: 0)
                }
                return
            }

            // Taller than a page: sliced, a page per slice — except the first
            // slice after a heading run, which fills the rest of the run's page,
            // and the first of a block with cut points (a table, broken between
            // rows), which starts below whatever its page already holds.
            var offset: CGFloat = 0
            if !run.isEmpty, Self.firstSlice(of: block, room: pageHeight - y) == nil, canMove(run) {
                moveToNewPage(run)
            }
            let top = pageIsEmpty ? 0 : bottom + block.spacingAbove
            let first: (end: CGFloat, next: CGFloat)?
            if !run.isEmpty || (!block.cuts.isEmpty && !pageIsEmpty) {
                first = Self.firstSlice(of: block, room: pageHeight - top)
            } else if !pageIsEmpty {
                first = Self.startHere(block, room: pageHeight - top)
            } else {
                first = nil
            }
            if let first {
                put(index, height: first.end, at: top)
                offset = first.next
            }
            // A head that would take half the page is not repeated.
            let head = PrintRhythm.repeatedHead(block.repeatedHead, pageHeight: pageHeight)
            while offset < block.height {
                if !pageIsEmpty { newPage() }
                // A slice that starts inside a row (between two of its lines)
                // has the rule and the row's air under the header too (G).
                let insideRow = block.rowContinuationHead > 0
                    && !block.cuts.contains { abs($0 - block.cutOverlap - offset) <= 0.001 }
                let repeated = offset > 0 ? head + (head > 0 && insideRow ? block.rowContinuationHead : 0) : 0
                let end = Self.slice(of: block, from: offset, room: pageHeight - repeated)
                put(index, offset: offset, height: end.end - offset, head: repeated, at: 0)
                offset = end.next
            }
        }

        private mutating func put(_ block: Int, offset: CGFloat = 0, height: CGFloat, head: CGFloat = 0,
                                  at y: CGFloat) {
            slices.append(Slice(block: block, offset: offset, height: height, page: page, y: y, head: head))
            bottom = y + head + height
            pageIsEmpty = false
        }
        /// Where the first slice of a block taller than a page ends in `room`
        /// below a heading run, and where the slice after it starts (`next`):
        /// its last cut point that fits, the next starting `cutOverlap` above
        /// it (the rule under the last row comes again); else its line cut
        /// (`lineCut`); else, for a block without either, all of the room.
        /// Nil when less than `minimumFirstSlice` fits.
        private static func firstSlice(of block: Block, room: CGFloat) -> (end: CGFloat, next: CGFloat)? {
            if !block.cuts.isEmpty {
                let cut = block.cuts.last(where: { $0 <= room })
                // The row after it (the first row when none fits) is taller
                // than a page: it starts here when enough of it fits.
                let firstRow = block.repeatedHead > 0 ? block.repeatedHead + block.cutOverlap : 0
                if let line = tallRowStart(of: block, after: cut ?? firstRow, upTo: room) {
                    return line
                }
                guard let cut, cut >= PrintRhythm.minimumFirstSlice else { return nil }
                return (cut, cut - block.cutOverlap)
            }
            if block.lineCuts.isEmpty { return room >= PrintRhythm.minimumFirstSlice ? (room, room) : nil }
            guard let line = lineCut(of: block, from: 0, room: room),
                  line.end >= PrintRhythm.minimumFirstSlice else { return nil }
            return (line.end, line.start)
        }
        /// Where the first slice of a block of text taller than a page ends in
        /// the `room` left below other blocks (V4), and where the next slice
        /// starts: its last CLEAN line cut that fits, at least
        /// `minimumStartHere` down. Nil for a block without line cuts (no
        /// place to end but the room's end, through a line) or with cut
        /// points (a table: `firstSlice`).
        private static func startHere(_ block: Block, room: CGFloat) -> (end: CGFloat, next: CGFloat)? {
            guard block.cuts.isEmpty,
                  let line = block.lineCuts.last(where: { $0.isClean && $0.end <= room }),
                  line.end >= PrintRhythm.minimumStartHere else { return nil }
            return (line.end, line.start)
        }
        /// Where the slice of `block` from `offset` in `room` ends, and where
        /// the next one starts: the block's end when the rest fits; else the
        /// last cut point that fits (and holds more than the overlap, so
        /// every slice moves on) — the cut ITSELF, never `offset` plus a
        /// difference that rounds — the next `cutOverlap` above it; else a
        /// line cut (`lineCut`), the next at its `start`; else the room's end.
        private static func slice(of block: Block, from offset: CGFloat, room: CGFloat)
            -> (end: CGFloat, next: CGFloat) {
            guard block.height - offset > room else { return (block.height, block.height) }
            if let cut = block.cuts.last(where: { $0 > offset + block.cutOverlap && $0 <= offset + room }) {
                if let line = tallRowStart(of: block, after: cut, upTo: offset + room) { return line }
                return (cut, cut - block.cutOverlap)
            }
            if let line = lineCut(of: block, from: offset, room: room) { return (line.end, line.start) }
            return (offset + room, offset + room)
        }
        /// V4 for rows: when the row of a table that starts at `top` (a row
        /// cut, or the first row's top) is taller than a page — it has line
        /// cuts: it will be cut anyway — the slice runs into it and ends at
        /// its last CLEAN line cut up to `end`, when that holds at least
        /// `minimumStartHere` of the row; nil otherwise (the slice ends at
        /// the row cut, as for any row). No page then holds only a table's
        /// header and a short row above a tall one.
        private static func tallRowStart(of block: Block, after top: CGFloat, upTo end: CGFloat)
            -> (end: CGFloat, next: CGFloat)? {
            let bottom = block.cuts.first(where: { $0 > top + 0.001 }) ?? block.height
            guard let line = block.lineCuts.last(where: {
                $0.isClean && $0.end > top && $0.end < bottom && $0.end <= end
            }), line.end - top >= PrintRhythm.minimumStartHere else { return nil }
            return (line.end, line.start)
        }
        /// The line cut a slice from `offset` in `room` ends at: the last one
        /// that fits, clean or not — the same gap V3 chose. Its `start` is
        /// at or below its `end`, so the next slice's room reaches at least
        /// as far down as before: never a page more. A table's rows
        /// (`prefersCleanLineCuts`) take the last CLEAN one that fits when it
        /// lies within `minimumStartHere` of the room's end (the 72 pt V4
        /// asks of a start): a page ends at most that much higher. A clean
        /// cut higher up is not taken (K of the rev-t8 delta review: a
        /// formula's taller line put two cells out of phase, page 1 ended at
        /// 274 pt instead of 699 and the table took a page more, the later
        /// pages ending at narrow gaps anyway).
        private static func lineCut(of block: Block, from offset: CGFloat, room: CGFloat) -> LineCut? {
            let fits = { (cut: LineCut) in cut.end > offset && cut.end <= offset + room }
            if block.prefersCleanLineCuts, let clean = block.lineCuts.last(where: { $0.isClean && fits($0) }),
               clean.end >= offset + room - PrintRhythm.minimumStartHere {
                return clean
            }
            return block.lineCuts.last(where: fits)
        }
        private mutating func newPage() {
            page += 1
            bottom = 0
            pageIsEmpty = true
        }
        /// The headings that end the current page right before `block`, as
        /// indices into `slices` (empty: none).
        private func headingRun(before block: Int) -> Range<Int> {
            var first = slices.count
            var expected = block - 1
            while first > 0 {
                let last = slices[first - 1]
                guard last.page == page, last.block == expected, last.offset == 0,
                      blocks[last.block].keepsWithNext else { break }
                first -= 1
                expected -= 1
            }
            return first..<slices.count
        }
        /// Moving a run helps only when something precedes it on its page.
        private func canMove(_ run: Range<Int>) -> Bool { !run.isEmpty && slices[run.lowerBound].y > 0 }
        /// Moves `run` to the top of a new page.
        private mutating func moveToNewPage(_ run: Range<Int>) {
            let moved = Array(slices[run])
            slices.removeSubrange(run)
            newPage()
            for slice in moved {
                put(slice.block, height: slice.height,
                    at: pageIsEmpty ? 0 : bottom + blocks[slice.block].spacingAbove)
            }
        }
        private func runHeight(_ run: Range<Int>) -> CGFloat {
            guard let first = run.first else { return 0 }
            return slices[run.last ?? first].y + slices[run.last ?? first].height - slices[first].y
        }
    }
}
