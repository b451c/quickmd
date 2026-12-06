import Foundation
import AppKit

// MARK: - Document-wide text selection (v1.11 S1)
//
// The document is a virtualized list of blocks, each hosted in its own table
// cell, and a paragraph's text view only exists while its row is materialized.
// A native NSTextView selection therefore cannot be the source of truth: it
// lives in ONE view, dies with that view on cell reuse, and renders grey in
// every view that is not the first responder. The selection is a pure value
// instead — two (row, offset) points — and the views only draw the part of it
// that falls inside them (`SelectionController` in VirtualBlockList.swift).
//
// This file is compiled into BOTH the app and the test target (no view code,
// no SwiftMath), so everything here is unit-tested directly.

// MARK: - Selection points

/// A position in the document.
///
/// `offset` is a UTF-16 offset into the row's SELECTABLE STRING — exactly the
/// string the row's text view displays (`NSString` indexing, the same unit
/// TextKit uses, so a point maps to a glyph without conversion). For an atomic
/// row (image, display math, diagram — `SelectionRows.isAtomic`) the string is
/// a single unit: `0` = before the row, `1` = after it. A table is a text row
/// since v1.13 (TS-D5): its string is its cells (`TableTextLayout`).
struct SelectionPoint: Comparable, Hashable {
    var row: Int
    var offset: Int

    static func < (lhs: SelectionPoint, rhs: SelectionPoint) -> Bool {
        lhs.row != rhs.row ? lhs.row < rhs.row : lhs.offset < rhs.offset
    }
}

/// The document selection: where the gesture started (`anchor`) and where it is
/// now (`focus`). The two are NOT ordered — a drag upwards has the focus before
/// the anchor — because Shift-click extends from the anchor, so which end the
/// user started at has to survive. Use `normalized` for reading.
///
/// Pure value, no AppKit: everything that maps it to pixels lives in the views.
struct DocumentSelection: Equatable {
    var anchor: SelectionPoint
    var focus: SelectionPoint

    init(anchor: SelectionPoint, focus: SelectionPoint) {
        self.anchor = anchor
        self.focus = focus
    }

    /// An empty selection parked at `point` — what a plain click leaves behind,
    /// so a following Shift-click has something to extend from (Preview/Safari).
    init(collapsedAt point: SelectionPoint) {
        self.init(anchor: point, focus: point)
    }

    /// Start and end in document order.
    var normalized: (start: SelectionPoint, end: SelectionPoint) {
        anchor <= focus ? (anchor, focus) : (focus, anchor)
    }

    var isEmpty: Bool { anchor == focus }

    /// First and last row the selection touches (an empty selection touches
    /// nothing). A row in this span can still have an empty covered range — a
    /// selection that ends at offset 0 of a row does not cover any of it.
    var rowSpan: ClosedRange<Int>? {
        guard !isEmpty else { return nil }
        let (start, end) = normalized
        return start.row...end.row
    }

    /// The part of `row` the selection covers, as a range into the row's
    /// selectable string, or nil when it covers nothing of it.
    ///
    /// `rowLength` is the selectable string's UTF-16 length (1 for an atomic
    /// row). Offsets are clamped to it: a selection is built from strings that
    /// can be re-laid out but never change length within one content version,
    /// and clamping keeps a stale offset from producing an out-of-bounds range
    /// for a view to draw.
    func range(inRow row: Int, rowLength: Int) -> NSRange? {
        guard !isEmpty, rowLength > 0 else { return nil }
        let (start, end) = normalized
        guard row >= start.row, row <= end.row else { return nil }
        let lower = row == start.row ? min(max(0, start.offset), rowLength) : 0
        let upper = row == end.row ? min(max(0, end.offset), rowLength) : rowLength
        guard upper > lower else { return nil }
        return NSRange(location: lower, length: upper - lower)
    }

    /// ⌘A: from the start of the first row to the end of the last one.
    ///
    /// `lengths` is asked for the LAST row only — the selection is two points,
    /// so selecting a 10 000-row document does not have to build 10 000 strings.
    /// Nil for an empty document.
    static func selectAll(rowCount: Int, lengths: (Int) -> Int) -> DocumentSelection? {
        guard rowCount > 0 else { return nil }
        let last = rowCount - 1
        return DocumentSelection(anchor: SelectionPoint(row: 0, offset: 0),
                                 focus: SelectionPoint(row: last, offset: max(0, lengths(last))))
    }

    /// The selection during a drag that started at `anchor`.
    ///
    /// When the drag started INSIDE an atomic row the row is selected whole as
    /// soon as the pointer leaves it — in whichever direction — and a drag that
    /// stays inside it selects nothing (an image or a diagram has no text; S-D3).
    /// So the anchor's offset is not where the press happened but the edge
    /// that puts the row inside the selection: before it (0) when the focus is
    /// below, after it (1) when the focus is above.
    static func dragging(from anchor: SelectionPoint, anchorIsAtomic: Bool,
                         to focus: SelectionPoint) -> DocumentSelection {
        guard anchorIsAtomic else { return DocumentSelection(anchor: anchor, focus: focus) }
        if focus.row > anchor.row {
            return DocumentSelection(anchor: SelectionPoint(row: anchor.row, offset: 0), focus: focus)
        }
        if focus.row < anchor.row {
            return DocumentSelection(anchor: SelectionPoint(row: anchor.row, offset: 1), focus: focus)
        }
        return DocumentSelection(collapsedAt: SelectionPoint(row: anchor.row, offset: 0))
    }

    /// The selection during a drag that followed a double/triple click.
    ///
    /// `unit` is the word/paragraph the multi-click selected. While the focus
    /// is inside it, the unit stays selected; outside it, the selection runs
    /// from the unit's FAR edge to the focus, so the clicked word never gets
    /// cut in half. (Extending by character rather than by word/paragraph is
    /// the accepted simplification of S-D6.)
    static func extending(unit: (start: SelectionPoint, end: SelectionPoint),
                          to focus: SelectionPoint) -> DocumentSelection {
        if focus < unit.start { return DocumentSelection(anchor: unit.end, focus: focus) }
        if focus > unit.end { return DocumentSelection(anchor: unit.start, focus: focus) }
        return DocumentSelection(anchor: unit.start, focus: unit.end)
    }

    /// This selection in another row list of the SAME parse — a `<details>`
    /// was toggled (`BlockListUpdate.Rows.otherRows`) — or nil when part of
    /// it is no longer shown.
    ///
    /// `previousId` names the block of an old row, `newRow` finds a block's
    /// row in the new list. Every row from the first to the last the
    /// selection touches must still be shown; then anchor and focus move to
    /// their blocks' new rows with their offsets unchanged (same parse, same
    /// strings). Rows that appear between them (a section opened inside the
    /// selection) become part of it, as in a browser. An empty selection
    /// (the point a click parked) is carried the same way.
    func carried(previousId: (Int) -> String?, newRow: (String) -> Int?) -> DocumentSelection? {
        let (start, end) = normalized
        guard start.row >= 0, start.row <= end.row else { return nil }
        for row in start.row...end.row {
            guard let id = previousId(row), newRow(id) != nil else { return nil }
        }
        guard let anchorId = previousId(anchor.row), let anchorRow = newRow(anchorId),
              let focusId = previousId(focus.row), let focusRow = newRow(focusId) else { return nil }
        return DocumentSelection(anchor: SelectionPoint(row: anchorRow, offset: anchor.offset),
                                 focus: SelectionPoint(row: focusRow, offset: focus.offset))
    }

    /// What a list install does to the document selection — the decision
    /// `SelectionController.install` applies.
    enum AfterInstall: Equatable {
        /// The same rows (a width-only reinstall, S-D11): the selection and
        /// the per-row string lengths hold.
        case unchanged
        /// The rows changed: per-row lengths are dropped, and the selection
        /// becomes this (nil: cleared).
        case replaced(DocumentSelection?)
    }

    /// - A new parse (`sameParse` false) clears it: its offsets point into
    ///   the old strings.
    /// - The same rows of the same parse keep it.
    /// - Other rows of the same parse (a `<details>` toggled,
    ///   `.otherRows`) carry it by block id (`carried`), or clear it when
    ///   part of it is no longer shown.
    static func afterInstall(_ selection: DocumentSelection?, sameParse: Bool, rows: BlockListUpdate.Rows,
                             sameCount: Bool, previousId: (Int) -> String?,
                             newRow: (String) -> Int?) -> AfterInstall {
        if sameParse, rows == .sameRows, sameCount { return .unchanged }
        guard sameParse, rows == .otherRows, let selection else { return .replaced(nil) }
        return .replaced(selection.carried(previousId: previousId, newRow: newRow))
    }
}

// MARK: - Autoscroll at the screen edge

/// Drag-autoscroll normally starts when the pointer leaves the document's
/// clip view. That is impossible when the clip view's edge IS the screen's
/// edge (full screen, a zoomed window with the Dock hidden): the pointer
/// stops at the last pixel. So when an edge of the clip view lies on the
/// screen's edge, a thin zone inside it counts as "outside".
enum SelectionAutoscroll {
    /// Depth of the zone inside the clip view, in points.
    static let edgeZone: CGFloat = 6
    /// How close the clip's edge must be to the screen's edge to count as on it.
    static let edgeTolerance: CGFloat = 2

    /// +1 (scroll down) / −1 (scroll up) / nil. Screen coordinates: y grows
    /// upwards, so the clip's BOTTOM edge is `minY`.
    static func screenEdgeDirection(clipOnScreen clip: NSRect, screenFrame screen: NSRect,
                                    pointer: NSPoint) -> CGFloat? {
        if abs(clip.minY - screen.minY) <= edgeTolerance, pointer.y <= clip.minY + edgeZone {
            return 1
        }
        if abs(clip.maxY - screen.maxY) <= edgeTolerance, pointer.y >= clip.maxY - edgeZone {
            return -1
        }
        return nil
    }
}

// MARK: - Drawing the selection in a text view

/// The layout manager of a document text view (`SelfSizingTextView`), and the
/// one place the document selection is painted inside text.
///
/// The view paints the selection in `drawBackground(in:)` (`drawSelection`),
/// i.e. BEFORE the layout manager draws the text's own `.backgroundColor`
/// runs — and an inline `code` chip's background is opaque, so it covered the
/// selection. `fillBackgroundRectArray` therefore leaves the selected part of
/// such a run UNPAINTED (the selection's rects are clipped out of it): the
/// selection shows through with exactly its own colour, alpha and rects.
/// Search highlights are TEMPORARY attributes and are filled normally, so
/// they still draw on top of the selection.
///
/// The fill order, bottom to top: a quote's code box and the selection
/// (the view's `drawBackground(in:)`), a chip (selection clipped out), a search match
/// (over the selection), the footnote landing mark (`drawGlyphs`, before
/// the glyphs), the glyphs, the link underlines of formulas. A chip, a
/// match and the mark are filled line by line around their own glyphs by
/// one walker (`lineGlyphRects`).
///
/// Drawing only: nothing here touches glyph generation or layout, so a view
/// with this layout manager wraps exactly like the measurer's plain stack
/// (pinned by `DocumentSelectionTests.testSelectionLayoutManagerKeepsLayout`).
final class DocumentSelectionLayoutManager: NSLayoutManager {

    /// The part of the text the document selection covers (set by the view).
    var selectionCoveredRange: NSRange?

    /// Where the selection runs on through a cut at this text's start or end
    /// into the row the text continues in (set by the view,
    /// `SelectionRows.joins`).
    var selectionJoins: SelectionJoins = []

    /// Emphasized in the key window, unemphasized otherwise — like a native
    /// selection.
    static func selectionColor(for view: NSView) -> NSColor {
        (view.window?.isKeyWindow ?? false) ? .selectedTextBackgroundColor
                                            : .unemphasizedSelectedTextBackgroundColor
    }

    /// The selection's rects in `textView` coordinates (empty when nothing of
    /// this text is covered), for the part of the selection inside `limit`
    /// (all of it by default). `withinSelectedGlyphRange` is always the WHOLE
    /// covered range, so wrapped lines extend to the container edge as a
    /// native selection does, and a limited call returns exactly its share of
    /// the unlimited rects.
    func selectionRects(in textView: NSTextView, limitedTo limit: NSRange? = nil) -> [NSRect] {
        guard let covered = selectionCoveredRange, covered.length > 0,
              let storage = textStorage, NSMaxRange(covered) <= storage.length,
              let container = textView.textContainer else { return [] }
        let part = limit.map { NSIntersectionRange(covered, $0) } ?? covered
        guard part.length > 0 else { return [] }
        let selected = glyphRange(forCharacterRange: covered, actualCharacterRange: nil)
        let glyphs = glyphRange(forCharacterRange: part, actualCharacterRange: nil)
        guard glyphs.length > 0 else { return [] }
        let origin = textView.textContainerOrigin
        var rects: [NSRect] = []
        enumerateEnclosingRects(forGlyphRange: glyphs, withinSelectedGlyphRange: selected,
                                in: container) { rect, _ in
            rects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
        }
        if !selectionJoins.isEmpty {
            rects = runningThroughCuts(rects, covered: covered, part: part, length: storage.length, origin: origin)
        }
        return Self.leavingOut(itemGaps(forGlyphRange: glyphs, originY: origin.y), of: rects)
    }

    /// `rects` where the selection runs on through a cut (`selectionJoins`:
    /// this text is one row of a longer one, `SelectionRows.joins`): the
    /// line at the cut as the uncut text has it — the last line to its
    /// fragment's right edge (in the uncut text its line break is selected),
    /// the first line from its fragment's left edge (the selection began on
    /// an earlier line). Only when the selection covers that edge of the
    /// text (and, for a limited call, its share does), and only on a line
    /// that is all left-to-right: where a right-to-left run is on it, the
    /// logical end of the line is not its right edge, and AppKit's rects —
    /// the ones 1.16 drew — stay as they are (widened, unselected glyphs
    /// were painted as selected).
    private func runningThroughCuts(_ rects: [NSRect], covered: NSRange, part: NSRange, length: Int,
                                    origin: NSPoint) -> [NSRect] {
        guard numberOfGlyphs > 0 else { return rects }
        var result = rects
        func widen(lineOf glyph: Int, _ edge: (NSRect, NSRect) -> NSRect) {
            var glyphs = NSRange()
            let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &glyphs)
            guard isLeftToRight(glyphs) else { return }
            let line = fragment.offsetBy(dx: origin.x, dy: origin.y)
            result = result.map { rect in
                rect.minY >= line.minY - 0.01 && rect.maxY <= line.maxY + 0.01 ? edge(rect, line) : rect
            }
        }
        if selectionJoins.contains(.intoNext), NSMaxRange(covered) == length, NSMaxRange(part) == length {
            widen(lineOf: numberOfGlyphs - 1) { rect, line in
                NSRect(x: rect.minX, y: rect.minY, width: max(rect.width, line.maxX - rect.minX), height: rect.height)
            }
        }
        if selectionJoins.contains(.fromPrevious), covered.location == 0, part.location == 0 {
            widen(lineOf: 0) { rect, line in
                NSRect(x: min(rect.minX, line.minX), y: rect.minY, width: rect.maxX - min(rect.minX, line.minX),
                       height: rect.height)
            }
        }
        return result
    }

    /// Whether every glyph in `glyphs` is laid out left to right at the
    /// paragraph's base level (bidi level 0: a left-to-right paragraph, no
    /// right-to-left run).
    private func isLeftToRight(_ glyphs: NSRange) -> Bool {
        guard glyphs.length > 0 else { return true }
        var levels = [UInt8](repeating: 0, count: glyphs.length)
        let count = levels.withUnsafeMutableBufferPointer { buffer in
            getGlyphs(in: glyphs, glyphs: nil, properties: nil, characterIndexes: nil, bidiLevels: buffer.baseAddress)
        }
        return levels.prefix(count).allSatisfy { $0 == 0 }
    }

    /// The item gaps among the lines of `glyphs` (Settings ▸ Spacing ▸
    /// Comfortable: the space above a list item, its `paragraphSpacingBefore`,
    /// `BodyLeading`), as vertical spans moved by `originY`. AppKit's rects
    /// of a selection that runs over several lines take each line's whole
    /// fragment, that space included (24 pt for a 20 pt item line under a
    /// 4 pt gap); the selection leaves it out, as it leaves
    /// out the space between two blocks, so every selected line is its line
    /// box with its glyphs in the middle. Only a line that carries an item
    /// gap (`BodyLeading.itemGap(above:)`) is asked: compact text (a display
    /// formula's own paragraph spacing too) keeps AppKit's rects.
    private func itemGaps(forGlyphRange glyphs: NSRange, originY: CGFloat) -> [ClosedRange<CGFloat>] {
        guard let storage = textStorage, glyphs.length > 0 else { return [] }
        var gaps: [ClosedRange<CGFloat>] = []
        enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, line, _ in
            guard used.minY > fragment.minY else { return }
            let character = self.characterIndexForGlyph(at: line.location)
            guard character < storage.length,
                  BodyLeading.itemGap(above: storage.attribute(.paragraphStyle, at: character, effectiveRange: nil)
                                      as? NSParagraphStyle) > 0 else { return }
            gaps.append((fragment.minY + originY)...(used.minY + originY))
        }
        return gaps
    }

    /// `rects` with every part that lies in one of `gaps` cut out.
    private static func leavingOut(_ gaps: [ClosedRange<CGFloat>], of rects: [NSRect]) -> [NSRect] {
        guard !gaps.isEmpty else { return rects }
        var pieces = rects
        for gap in gaps {
            pieces = pieces.flatMap { rect -> [NSRect] in
                guard rect.minY < gap.upperBound, rect.maxY > gap.lowerBound else { return [rect] }
                var kept: [NSRect] = []
                if rect.minY < gap.lowerBound {
                    kept.append(NSRect(x: rect.minX, y: rect.minY, width: rect.width, height: gap.lowerBound - rect.minY))
                }
                if rect.maxY > gap.upperBound {
                    kept.append(NSRect(x: rect.minX, y: gap.upperBound, width: rect.width,
                                       height: rect.maxY - gap.upperBound))
                }
                return kept
            }
        }
        return pieces
    }

    /// Paints the boxes of a quote's fenced blocks (`QuotedCodeBox`, 1.17)
    /// that meet `dirtyRect`, under the selection, the search highlights and
    /// the text. Call from `drawBackground(in:)` BEFORE `drawSelection`.
    /// Drawing only: the box's room is already in the layout (its padding,
    /// `QuotedCodeBox`), so the view still lays out as the measurer does.
    func drawQuotedCodeBoxes(in dirtyRect: NSRect, of textView: NSTextView) {
        for (rect, box) in quotedCodeBoxRects(origin: textView.textContainerOrigin) where rect.intersects(dirtyRect) {
            box.fill.setFill()
            NSBezierPath(roundedRect: rect, xRadius: box.cornerRadius, yRadius: box.cornerRadius).fill()
        }
    }

    /// Every quoted code box of the text, in the coordinates `origin` puts
    /// the container at: from the box's leading x (`QuotedCodeBox.leading`:
    /// the body's margin, or the text of the item that owns the block) to
    /// the line fragments' right edge, and from its first line's used rect
    /// to its last's — the vertical padding the line rule added to them
    /// included (`TaskBoxLine`), the air around it (paragraph spacing) not.
    func quotedCodeBoxRects(origin: NSPoint) -> [(rect: NSRect, box: QuotedCodeBox)] {
        guard let storage = textStorage, storage.length > 0 else { return [] }
        var boxes: [(rect: NSRect, box: QuotedCodeBox)] = []
        storage.enumerateAttribute(.quotedCode, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
            guard let box = value as? QuotedCodeBox else { return }
            let glyphs = glyphRange(forCharacterRange: range, actualCharacterRange: nil)
            guard glyphs.length > 0 else { return }
            var bounds = NSRect.null
            enumerateLineFragments(forGlyphRange: glyphs) { rect, used, _, _, _ in
                bounds = bounds.union(NSRect(x: rect.minX + box.leading, y: used.minY,
                                             width: max(0, rect.width - box.leading), height: used.height))
            }
            guard !bounds.isNull else { return }
            boxes.append((bounds.offsetBy(dx: origin.x, dy: origin.y), box))
        }
        return boxes
    }

    /// Paints the selection under the text. Call from `drawBackground(in:)`.
    /// Its rects are filled on whole device pixels (`onDevicePixels`), and
    /// snapped BEFORE they are matched with `dirtyRect`: what is filled is
    /// the snapped rect, whose edge can reach into a dirty rect the rect's
    /// own edge stops short of — filtered first, that sliver of the redrawn
    /// area would be left without the selection's colour.
    func drawSelection(in dirtyRect: NSRect, of textView: NSTextView) {
        let rects = Self.onDevicePixels(selectionRects(in: textView)).filter { $0.intersects(dirtyRect) }
        guard !rects.isEmpty else { return }
        Self.selectionColor(for: textView).setFill()
        for rect in rects { rect.fill(using: .sourceOver) }
    }

    /// `rects` with their top and bottom edges moved to the nearest device
    /// pixel row of the context being drawn into (the window's backing, a
    /// cached bitmap). A text view can sit a fraction of a device pixel off
    /// the grid (a scroll position, its place in the row), and then every
    /// edge where two fills meet — two rects of one selection, the last
    /// line of a row and the first of the row it continues in — is a
    /// half-covered pixel row painted twice: a visible lighter hairline
    /// (measured 2026-12-03 at 2x: 73 against a selection of 86 on a ground
    /// of 31, the line between items 30 and 31 of a cut list). Snapped, two
    /// edges at one place land on the same pixel row, inside one view or
    /// across two, and no line of a selected run is lighter than the rest.
    /// Left and right edges stay where AppKit puts them (no two fills meet
    /// side by side).
    static func onDevicePixels(_ rects: [NSRect]) -> [NSRect] {
        guard let context = NSGraphicsContext.current?.cgContext else { return rects }
        return rects.map { onDevicePixels($0, in: context) }
    }

    /// `rects` on whole device pixels of the context being drawn into: the
    /// top and bottom on the nearest pixel rows, as `onDevicePixels` puts the
    /// selection's (so a fill and a selection that share an edge share its
    /// row); the left side on the nearest column and the width rounded, as
    /// AppKit aligns a background run on one line to a window's backing
    /// pixels (its rect for a chip is the glyph rect so aligned: measured
    /// 2026-12-04, a one-line chip of 43 documents drawn in 1× and 2×
    /// windows is filled on the same pixels). Done where the rect is drawn,
    /// so it holds wherever the view sits (a scroll position, a cached
    /// bitmap), and for every line of a wrapped run alike
    /// (`fillBackgroundRectArray`).
    ///
    /// `beside`: the rects of the glyphs of other fills right beside the
    /// run on its lines, by position (`glyphRectsOfFillsBeside`). A rect
    /// whose right side meets the left side of one of them on its line ends
    /// on the column that fill starts on (its left side rounded, as its own
    /// is): each run's width rounded on its own, two runs that touch — a
    /// search match and the rest of the chip it lies in, a chip and a match
    /// right after it — left a column of the page between them, or filled
    /// one twice (rev-s5 2026-12-04: a match and the wrapped rest of its
    /// chip, x 314 at 1×; the release already left 37 such pixels at 1×
    /// between one-line runs).
    /// A rect nothing touches keeps AppKit's rule exactly.
    static func onDevicePixelGrid(_ rects: [NSRect], beside: [NSRect] = []) -> [NSRect] {
        guard let context = NSGraphicsContext.current?.cgContext else { return rects }
        return rects.map { rect in
            let device = context.convertToDeviceSpace(rect)
            let minX = device.minX.rounded(), minY = device.minY.rounded(), maxY = device.maxY.rounded()
            var maxX = minX + device.width.rounded()
            if let next = beside.first(where: {
                abs($0.minX - rect.maxX) < 0.01 && $0.minY < rect.maxY && $0.maxY > rect.minY
            }) {
                maxX = max(minX, context.convertToDeviceSpace(next).minX.rounded())
            }
            return context.convertToUserSpace(CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY))
        }
    }

    /// One rect of `onDevicePixels`, in `context`.
    private static func onDevicePixels(_ rect: NSRect, in context: CGContext) -> NSRect {
        let device = context.convertToDeviceSpace(rect)
        let top = device.minY.rounded(), bottom = device.maxY.rounded()
        let snapped = context.convertToUserSpace(CGRect(x: device.minX, y: top, width: device.width,
                                                       height: bottom - top))
        return NSRect(x: rect.minX, y: snapped.minY, width: rect.width, height: snapped.height)
    }

    /// `fill` with each top or bottom edge that lies on an edge of one of
    /// `holes` moved to the pixel row `onDevicePixels` moves that hole's edge
    /// to; its other edges stay where they are.
    ///
    /// Why (`fillOutsideSelection`): a fill whose top or bottom is its line's
    /// shares it with its hole. The holes are snapped; AppKit fills a
    /// background to the whole pixel row its edge cuts into. Where the two
    /// disagreed, that row showed the fill's colour over the selection — a
    /// line along the top (½, ¾ of a pixel off the grid) or the bottom (¼) of
    /// every selected chip (measured 2026-12-03 at 1× and, offset in the
    /// drawing transform, at 2×). A chip's and a match's line rects come here
    /// already on their rows (`fillBackgroundRectArray`); this keeps any fill
    /// AppKit computed itself from crossing a hole's row. An edge no hole
    /// shares — a table cell's band, whose holes are its text lines inside
    /// the padding — stays AppKit's: snapped, a selected header band lost or
    /// gained a pixel row against the unselected one (measured: up to the
    /// table's whole width at ¼, ½, ¾).
    static func onHolePixelRows(_ fill: NSRect, holes: [NSRect]) -> NSRect {
        func onAHoleEdge(_ y: CGFloat) -> Bool {
            holes.contains { abs($0.minY - y) < 0.001 || abs($0.maxY - y) < 0.001 }
        }
        let top = onAHoleEdge(fill.minY), bottom = onAHoleEdge(fill.maxY)
        guard top || bottom, let context = NSGraphicsContext.current?.cgContext else { return fill }
        let snapped = onDevicePixels(fill, in: context)
        let minY = top ? snapped.minY : fill.minY, maxY = bottom ? snapped.maxY : fill.maxY
        return NSRect(x: fill.minX, y: minY, width: fill.width, height: max(0, maxY - minY))
    }

    /// A footnote landing's mark (v1.17 T2d, `FootnoteLandingMarkPresenter`):
    /// the characters and the fill, whose alpha is the fade's. Nil: none.
    var landingMark: (range: NSRange, color: NSColor)?

    /// The landing mark's rects in the coordinates `origin` puts the
    /// container at, line by line (`lineGlyphRects`). `limit`: only the
    /// mark's glyphs among these (one drawing pass's), so no part is filled
    /// twice.
    func landingMarkRects(origin: NSPoint, within limit: NSRange? = nil) -> [NSRect] {
        guard let mark = landingMark, mark.range.length > 0, let storage = textStorage,
              NSMaxRange(mark.range) <= storage.length else { return [] }
        var glyphs = glyphRange(forCharacterRange: mark.range, actualCharacterRange: nil)
        if let limit { glyphs = NSIntersectionRange(glyphs, limit) }
        return lineGlyphRects(forGlyphRange: glyphs, origin: origin).rects
    }

    /// The ONE per-line walker for what is filled behind its own glyphs —
    /// a `code` chip and a search match, wrapped or not
    /// (`wrappedBackgroundRects`, T5g / S1) and the footnote landing mark
    /// (`landingMarkRects`, T2d): per line fragment, the rect of `glyphs` on
    /// that line alone, exactly what AppKit fills for a range on one line —
    /// never on to the container's edges, as a selection's wrapped lines
    /// run. A line's ending newline — a paragraph end, a `<br>`
    /// (`MarkdownRenderer.lineBreak`) — is left out (its rect runs to the
    /// right edge, as a selected line end's does; `leftOutLineEnd` says one
    /// was); a space the line ends with is a glyph like any other and stays
    /// covered, as print (SwiftUI `Text`) covers it. In the coordinates
    /// `origin` puts the container at. Drawing only, no layout: the laid-out
    /// line fragments, and only the lines of `glyphs`.
    func lineGlyphRects(forGlyphRange glyphs: NSRange, origin: NSPoint) -> (rects: [NSRect], leftOutLineEnd: Bool) {
        guard glyphs.length > 0, let storage = textStorage,
              let container = textContainer(forGlyphAt: glyphs.location, effectiveRange: nil,
                                            withoutAdditionalLayout: true) else { return ([], false) }
        let string = storage.string as NSString
        var rects: [NSRect] = []
        var leftOutLineEnd = false
        var index = glyphs.location
        while index < NSMaxRange(glyphs) {
            var line = NSRange()
            _ = lineFragmentRect(forGlyphAt: index, effectiveRange: &line, withoutAdditionalLayout: true)
            var part = NSIntersectionRange(glyphs, line)
            guard part.length > 0 else { break }
            while part.length > 0 {
                let character = characterIndexForGlyph(at: NSMaxRange(part) - 1)
                guard character < string.length, let scalar = UnicodeScalar(string.character(at: character)),
                      CharacterSet.newlines.contains(scalar) else { break }
                part.length -= 1
                leftOutLineEnd = true
            }
            if part.length > 0 {
                enumerateEnclosingRects(forGlyphRange: part, withinSelectedGlyphRange: part, in: container) { rect, _ in
                    rects.append(rect.offsetBy(dx: origin.x, dy: origin.y))
                }
            }
            index = NSMaxRange(line)
        }
        return (rects, leftOutLineEnd)
    }

    /// The glyphs, then the underline of every formula that is link text
    /// (`FittingMathAttachment.drawLinkUnderlines`, v1.16): TextKit skips an
    /// attachment when it underlines a link. Drawing only, like everything
    /// here. A footnote landing's mark goes first: under the glyphs, over
    /// every background (the selection, a chip, a search match), its line
    /// rects on whole device pixels (`onDevicePixels`): filled one by one in
    /// a translucent colour, two lines of a wrapped mark met on a pixel row
    /// both covered in part — a lighter line through the mark wherever the
    /// view sits a fraction of a device pixel off the grid (measured
    /// 2026-12-03: every line boundary of a five-line mark at 1× ¼, ½, ¾
    /// and 2× ¼, ¾). On the grid nothing moves.
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let mark = landingMark {
            mark.color.setFill()
            for rect in Self.onDevicePixels(landingMarkRects(origin: origin, within: glyphsToShow)) {
                rect.fill(using: .sourceOver)
            }
        }
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        FittingMathAttachment.drawLinkUnderlines(of: self, forGlyphRange: glyphsToShow, at: origin,
                                                 spaces: hasSpaceBetweenLinkedFormulas)
    }

    /// Whether this text holds white space between two linked formulas
    /// (`FittingMathAttachment.hasSpaceBetweenLinkedFormulas`), read once
    /// per edit of the text (`processEditing` forgets it; the text's
    /// identity and length guard a text swapped in without one): every
    /// underlined run asks `drawUnderline` below, every draw.
    private var spaceBetweenFormulas: (text: ObjectIdentifier, length: Int, has: Bool)?

    private var hasSpaceBetweenLinkedFormulas: Bool {
        guard let storage = textStorage else { return false }
        let text = ObjectIdentifier(storage)
        if let known = spaceBetweenFormulas, known.text == text, known.length == storage.length { return known.has }
        let has = FittingMathAttachment.hasSpaceBetweenLinkedFormulas(in: storage)
        spaceBetweenFormulas = (text, storage.length, has)
        return has
    }

    /// A run of nothing but white space between two linked formulas of one
    /// link is underlined on their line by
    /// `FittingMathAttachment.drawSpaceUnderline` (round 6): AppKit's own
    /// line there sits by the attachments' depth, under the words' — a step
    /// in the link's line (`FittingMathAttachment.linkedFormulas(aroundSpaceAt:in:)`
    /// says which runs). Every other run is AppKit's: in a text with no such
    /// run (`hasSpaceBetweenLinkedFormulas`) nothing is asked, and a run
    /// with a letter in it is answered at its first glyph.
    override func drawUnderline(forGlyphRange glyphRange: NSRange, underlineType: NSUnderlineStyle,
                                baselineOffset: CGFloat, lineFragmentRect: NSRect,
                                lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
        #if DEBUG
        // The release's drawing (boards, tests) kept AppKit's line.
        let asRelease = FittingMathAttachment.drawsAsReleaseForTesting
        #else
        let asRelease = false
        #endif
        if !asRelease, hasSpaceBetweenLinkedFormulas,
           FittingMathAttachment.linkedFormulas(aroundSpaceAt: glyphRange, in: self) != nil { return }
        super.drawUnderline(forGlyphRange: glyphRange, underlineType: underlineType, baselineOffset: baselineOffset,
                            lineFragmentRect: lineFragmentRect, lineFragmentGlyphRange: lineFragmentGlyphRange,
                            containerOrigin: containerOrigin)
    }

    /// Where `drawBackground(forGlyphRange:at:)` draws the container: the
    /// rects `fillBackgroundRectArray` receives are container rects moved by
    /// it, and so must be the ones `wrappedBackgroundRects` makes.
    private var backgroundOrigin: NSPoint = .zero

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        backgroundOrigin = origin
        drawnLines = [:]
        passPlain = nil
        defer { drawnLines = nil; passPlain = nil }
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// `isPlain` of the text: found at the first background pass that asks
    /// and kept until the text changes (`processEditing`, `storageEdited`)
    /// or the storage does — a scan of the whole text on every pass cost a
    /// paragraph of 2000 chips about 1 % more per draw (measured 2026-12-05).
    /// The storage is held weakly, not by its `ObjectIdentifier`: a freed
    /// storage's identifier was handed out again in 999 of 1000 allocations
    /// (rev-s9 2026-12-05); a freed one leaves nil, which matches no storage.
    private var plainText: PlainFlag?

    private struct PlainFlag {
        weak var storage: NSTextStorage?
        let plain: Bool
    }

    /// `textIsPlain` of the background pass running: the weak storage is
    /// compared once a pass, not once a fill — once a fill cost 1.5–2 % per
    /// draw (rev-s10 2026-12-06).
    private var passPlain: Bool?

    /// The storage whose edits `storageEdited` hears. An edit made while the
    /// storage has no layout manager reaches no `processEditing`, yet the
    /// storage still posts `didProcessEditingNotification` (measured
    /// 2026-12-06), so the same storage detached, edited and attached again
    /// is looked at again. Not an override of `textStorage`, which AppKit
    /// reads all through a draw: a Swift override of it (even one that only
    /// adds a `didSet`) cost every draw 6–8 % (measured 2026-12-06).
    private weak var watchedStorage: NSTextStorage?

    @objc private func storageEdited(_ notification: Notification) {
        plainText = nil
    }

    private func watchEdits(of storage: NSTextStorage) {
        guard watchedStorage !== storage else { return }
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSTextStorage.didProcessEditingNotification, object: nil)
        center.addObserver(self, selector: #selector(storageEdited(_:)),
                           name: NSTextStorage.didProcessEditingNotification, object: storage)
        watchedStorage = storage
    }

    override func processEditing(for textStorage: NSTextStorage, edited editMask: NSTextStorageEditActions,
                                 range newCharRange: NSRange, changeInLength delta: Int,
                                 invalidatedRange invalidatedCharRange: NSRange) {
        plainText = nil   // characters or attributes changed: look again
        spaceBetweenFormulas = nil
        super.processEditing(for: textStorage, edited: editMask, range: newCharRange, changeInLength: delta,
                             invalidatedRange: invalidatedCharRange)
    }

    /// Whether the text a background pass draws is plain (`isPlain`): then
    /// a fill's neighbours are the two glyphs right beside it in the
    /// characters' order, as the release took them, with no line's levels
    /// read and no character looked at (`holdsAPlace` and the drawn order
    /// answer the same there). Outside a pass (the tests) never: the whole
    /// rule. 2000 left-to-right chips cost 7 % more with the whole rule
    /// (measured 2026-12-05, half of it the levels read).
    private var textIsPlain: Bool {
        guard drawnLines != nil else { return false }
        if let known = passPlain { return known }
        guard let storage = textStorage else { return false }
        let found: Bool
        if let known = plainText, known.storage === storage {
            found = known.plain
        } else {
            found = Self.isPlain(storage)
            plainText = PlainFlag(storage: storage, plain: found)
            watchEdits(of: storage)
        }
        passPlain = found
        return found
    }

    /// Whether `text` holds nothing that can put a glyph at another bidi
    /// level than 0 or make a glyph hold no place (`holdsAPlace`): no
    /// right-to-left letter or Arabic digit, no direction mark, embedding or
    /// isolate, no default-ignorable character, no combining mark, no
    /// `.writingDirection`, no paragraph whose base direction is right to
    /// left — nor one left natural where the user's language reads right to
    /// left (a paragraph of digits alone takes that direction). Internal for
    /// the tests.
    static func isPlain(_ text: NSAttributedString) -> Bool {
        let whole = NSRange(location: 0, length: text.length)
        guard (text.string as NSString).rangeOfCharacter(from: notPlain).location == NSNotFound else { return false }
        var range = NSRange()
        if text.length > 0, text.attribute(.writingDirection, at: 0, longestEffectiveRange: &range, in: whole) != nil
            || range != whole { return false }
        var plain = true
        text.enumerateAttribute(.paragraphStyle, in: whole) { value, _, stop in
            let direction = (value as? NSParagraphStyle)?.baseWritingDirection ?? .natural
            if direction == .rightToLeft || (direction == .natural && naturalReadsRightToLeft) {
                plain = false
                stop.pointee = true
            }
        }
        return plain
    }

    /// The characters `isPlain` looks for: right-to-left scripts and Arabic
    /// digits (Hebrew to Arabic Extended-A, the presentation forms, the
    /// right-to-left blocks of planes 1), every default-ignorable code point
    /// (direction marks, embeddings and isolates among them) and the
    /// combining marks.
    private static let notPlain: CharacterSet = {
        var set = CharacterSet.nonBaseCharacters
        let ranges: [ClosedRange<UInt32>] = [
            0x0590...0x08FF, 0xFB1D...0xFDFF, 0xFE70...0xFEFF, 0x10800...0x10FFF, 0x1E800...0x1EFFF,
            // Default_Ignorable_Code_Point
            0x00AD...0x00AD, 0x034F...0x034F, 0x061C...0x061C, 0x115F...0x1160, 0x17B4...0x17B5, 0x180B...0x180F,
            0x200B...0x200F, 0x202A...0x202E, 0x2060...0x206F, 0x3164...0x3164, 0xFE00...0xFE0F, 0xFFA0...0xFFA0,
            0xFFF0...0xFFF8, 0x1BCA0...0x1BCA3, 0x1D173...0x1D17A, 0xE0000...0xE0FFF,
        ]
        for range in ranges {
            guard let low = Unicode.Scalar(range.lowerBound), let high = Unicode.Scalar(range.upperBound) else { continue }
            set.insert(charactersIn: low...high)
        }
        return set
    }()

    /// The user's language reads right to left: a natural paragraph with no
    /// strong character takes that direction.
    private static let naturalReadsRightToLeft = NSParagraphStyle.defaultWritingDirection(forLanguage: nil) == .rightToLeft

    /// `drawnLine` of the lines a background pass has asked about, by their
    /// first glyph: the fills of one line ask once (a paragraph of 500 chips
    /// each with a match after it: a line's levels read once per draw, not
    /// once per fill). Only while `drawBackground` runs; nil otherwise, when
    /// layout may have changed.
    private var drawnLines: [Int: DrawnLine]?

    /// How a laid-out line's glyphs stand from left to right.
    enum DrawnLine: Equatable {
        /// Every glyph at one bidi level: in the characters' order, or all in
        /// its reverse.
        case oneWay
        /// Split by direction: the line's glyphs (offsets from its first)
        /// from left to right, and each glyph's place in that order.
        case mixed(order: [Int], place: [Int])
    }

    /// The line rects of a background run — an inline `code` chip (the
    /// text's `.backgroundColor`) or a search match (the find bar's
    /// TEMPORARY `.backgroundColor`, the focused match's orange too). For a
    /// run that wraps AppKit computes its rects as it computes a SELECTION's,
    /// so every line but the last runs on to the container's right edge and
    /// every line but the first starts at its left edge, under a list item's
    /// hang (T5g, since 1.11; S1 for matches). Here each line fragment gets
    /// the rects of the run's glyphs on that line alone (`lineGlyphRects`) —
    /// exactly what AppKit fills for a run that fits on one line, which comes
    /// here too since 1.17 (`fillBackgroundRectArray` puts every run's rects
    /// on device pixel rows). A space the line ends with is a glyph of the
    /// run and stays covered, as print (SwiftUI `Text`) covers it. A line
    /// break (`MarkdownRenderer.lineBreak`) the line ends with is NOT: a
    /// search match may run across a `<br>` (B7), and AppKit's rect for the
    /// break runs on to the right edge, as a selected line end's does; a run
    /// that is nothing but a break draws nothing.
    ///
    /// Nil — draw AppKit's rects — when the fill is not one such run over
    /// all of `charRange` (a table cell's block background has no background
    /// attribute; a cell's range also holds its paragraph end). Drawing
    /// only, no layout: the rects come from the laid-out line fragments, and
    /// only the run's own lines are visited.
    func wrappedBackgroundRects(forCharacterRange charRange: NSRange, origin: NSPoint) -> [NSRect]? {
        guard charRange.length > 0, let storage = textStorage, NSMaxRange(charRange) <= storage.length else {
            return nil
        }
        var run = NSRange()
        // A temporary background wins where it lies (AppKit draws it instead
        // of the text's own), so it is the run this fill is for.
        if temporaryAttribute(.backgroundColor, atCharacterIndex: charRange.location, longestEffectiveRange: &run,
                              in: charRange) == nil {
            guard storage.attribute(.backgroundColor, at: charRange.location, longestEffectiveRange: &run,
                                    in: charRange) != nil else { return nil }
        }
        guard run == charRange else { return nil }
        let walked = lineGlyphRects(forGlyphRange: glyphRange(forCharacterRange: charRange, actualCharacterRange: nil),
                                    origin: origin)
        // Empty: a run of line ends alone draws nothing; anything else AppKit's.
        return walked.rects.isEmpty && !walked.leftOutLineEnd ? nil : walked.rects
    }

    /// The rects of the glyphs right beside `charRange` on its lines that
    /// carry a background of their own (a search match, the text's
    /// background: another chip, the rest of the chip a match lies in), as
    /// `lineGlyphRects` gives them: another fill starts or ends there
    /// (`onDevicePixelGrid(_:beside:)`, which compares the sides: a glyph
    /// that does not start where a rect of the run ends is passed over).
    /// "Beside" by POSITION on the line, not by the characters' order. On a
    /// line laid out in one direction (`DrawnLine.oneWay`) the glyph before
    /// and the one after the run's part in the characters' order are the
    /// ones beside it (in a right-to-left line the one on its right comes
    /// BEFORE it). On a line split by direction they need not be: "abc `abc
    /// קוד`עולם xyz", Find "עולם" — the chip's two rects hold the match
    /// between them, and the left one meets the match's LAST letter; taken
    /// by the characters' order the chip's neighbour was the match's first
    /// letter, drawn at its right end, and the left rect was rounded on its
    /// own (16 columns of the page between them and 8 filled twice in 352
    /// checks, rev-s6 2026-12-04). There the glyph right of each of the
    /// run's glyphs in the line's drawn order (`DrawnLine.mixed`) that is
    /// not the run's: the glyph each of its rects meets on the right, where
    /// `onDevicePixelGrid` moves a side (a rect's left side is rounded on
    /// its own, and the fill on its left meets it there). On such a line the
    /// two glyphs of the characters' order are candidates too: the sides are
    /// compared (`onDevicePixelGrid`), so a candidate that is not beside the
    /// run is passed over, and the result is never worse than the
    /// characters' order alone (rev-s7 2026-12-04).
    ///
    /// A neighbour is the next glyph that holds a place on the line
    /// (`holdsAPlace`): a direction mark, a joiner, a soft hyphen inside a
    /// line, a combining mark (its rect is its base's) stood in for the
    /// fill behind it ("abc `abc קוד`" U+200F "עולם xyz", Find "עולם": 36
    /// gaps and 42 overlaps of the reviewer's checks, rev-s7; U+200D,
    /// U+200C, U+034F, rev-s8; U+093F, rev-s9); a default-ignorable that
    /// TextKit draws with an advance (U+3164) holds one (rev-s9). A tab and
    /// a formula hold a place: the fill a tab is part of meets its
    /// neighbours there, the fills on a formula's two sides do not meet. A
    /// glyph that holds a place but is drawn with no width parts nothing:
    /// it is taken (when a fill holds it) and the walk goes on — TextKit
    /// draws a tab in a right-to-left paragraph 0 wide, and the fills on
    /// its two sides touch ("שלום `abc`" TAB "def
    /// סוף", Find "def": 76 gaps and 27 overlaps in 328 checks, as in the
    /// release, measured 2026-12-05). A rect of no width is kept: the sides
    /// are compared by position (0ad3fc4 dropped them, and with its rule the
    /// U+200C a chip ends in lost the chip: "abc `می‌`خواهم xyz", rev-s8).
    /// Empty — the common case — when no fill touches the run. Drawing only,
    /// no layout: the levels the typesetter gave the line, read once per
    /// line per pass.
    func glyphRectsOfFillsBeside(_ charRange: NSRange, origin: NSPoint) -> [NSRect] {
        guard let storage = textStorage else { return [] }
        let glyphs = glyphRange(forCharacterRange: charRange, actualCharacterRange: nil)
        if textIsPlain {
            // Every line one way, every glyph in a place: the two glyphs
            // right beside the part in the characters' order — the release's
            // loop, ahead of the walk's state (each fill of 2000 chips asks).
            var rects: [NSRect] = []
            var index = glyphs.location
            while index < NSMaxRange(glyphs) {
                var line = NSRange()
                _ = lineFragmentRect(forGlyphAt: index, effectiveRange: &line, withoutAdditionalLayout: true)
                let part = NSIntersectionRange(glyphs, line)
                guard part.length > 0 else { break }
                for glyph in [part.location - 1, NSMaxRange(part)] where NSLocationInRange(glyph, line) {
                    let character = characterIndexForGlyph(at: glyph)
                    guard character < storage.length, !NSLocationInRange(character, charRange),
                          temporaryAttribute(.backgroundColor, atCharacterIndex: character, effectiveRange: nil) != nil
                            || storage.attribute(.backgroundColor, at: character, effectiveRange: nil) != nil else { continue }
                    rects += lineGlyphRects(forGlyphRange: NSRange(location: glyph, length: 1), origin: origin).rects
                }
                index = NSMaxRange(line)
            }
            return rects
        }
        // Read in place: `storage.string` bridged to Swift copies the whole text on every call.
        let string = storage.mutableString
        var beside: [NSRect] = []
        var looked: [Int: Bool] = [:]   // a line's candidates, each looked at once: whether a walk ends there
        var sequence = Self.noSequence   // the composed sequence last looked up (`holdsAPlace`)
        func holds(_ glyph: Int) -> Bool {
            holdsAPlace(glyph, property: propertyForGlyph(at: glyph), character: characterIndexForGlyph(at: glyph),
                        in: string, sequence: &sequence)
        }
        /// The composed character sequence `character` is in.
        func composedSequence(at character: Int) -> NSRange {
            if !NSLocationInRange(character, sequence) { sequence = string.rangeOfComposedCharacterSequence(at: character) }
            return sequence
        }
        /// Whether another fill than the run holds `character`.
        func filled(_ character: Int) -> Bool {
            character < storage.length && !NSLocationInRange(character, charRange)
                && (temporaryAttribute(.backgroundColor, atCharacterIndex: character, effectiveRange: nil) != nil
                    || storage.attribute(.backgroundColor, at: character, effectiveRange: nil) != nil)
        }
        // A glyph that holds no place is drawn in the rect of the glyph of
        // its composed sequence that holds one before it (a Khmer cluster's
        // coeng and subscript letter in their base's), and so is the fill
        // that holds it: a run that starts with such glyphs — Find matching
        // the subscript letter of "ក្ក" — is filled over that glyph too, and
        // its neighbour lies before it. Likewise a neighbour that holds no
        // other fill is filled when one of the glyphs drawn in its rect is
        // (rev-s10 2026-12-05: "abc `code`ក្ក xyz", Find "ក", 61 gaps and 74
        // overlaps of 792 checks, as in the release). Not the whole composed
        // sequence: NSString's runs on across a joiner ("e" U+200D "x" is
        // one), TextKit draws "e" and "x" each in its own rect.
        var runGlyphs = glyphs
        if glyphs.length > 0, !holds(glyphs.location) {
            let own = composedSequence(at: characterIndexForGlyph(at: glyphs.location))
            var base = glyphs.location - 1
            while base >= 0, characterIndexForGlyph(at: base) >= own.location, !holds(base) { base -= 1 }
            if base >= 0, characterIndexForGlyph(at: base) >= own.location {
                runGlyphs = NSRange(location: base, length: NSMaxRange(glyphs) - base)
            }
        }
        /// Whether a glyph drawn in `glyph`'s rect after it (holding no
        /// place, of its composed sequence — or a null glyph, a ligature's
        /// component, whatever its sequence) is held by another fill.
        /// Lam-alef is one glyph on the lam, its alef a null glyph and a
        /// sequence of its own: a match on that alef holds the lam's rect
        /// (rev-s11 2026-12-06: "كلوا حلالا طيبا", Find "ا", 52 gaps and 18
        /// overlaps of 264 checks, none in the release).
        func filledInItsRect(_ glyph: Int, character: Int) -> Bool {
            var next = glyph + 1
            guard isValidGlyphIndex(next), !holds(next) else { return false }   // the common case: a glyph of its own
            let own = composedSequence(at: character)
            while isValidGlyphIndex(next) {
                let nextCharacter = characterIndexForGlyph(at: next)
                guard NSLocationInRange(nextCharacter, own) || propertyForGlyph(at: next).contains(.null),
                      !holds(next) else { return false }
                if filled(nextCharacter) { return true }
                next += 1
            }
            return false
        }
        /// `glyph`'s rects when another fill holds it.
        func rectsIfFilled(_ glyph: Int, character: Int) -> [NSRect]? {
            guard character < storage.length, !NSLocationInRange(character, charRange),
                  filled(character) || filledInItsRect(glyph, character: character) else { return nil }
            return lineGlyphRects(forGlyphRange: NSRange(location: glyph, length: 1), origin: origin).rects
        }
        /// Whether a walk ends at `glyph`: it holds a place (`holdsAPlace`)
        /// and is drawn with a width. Takes its rects when a fill holds it.
        /// Without a fill only a control glyph is read for its width: a tab
        /// is the one drawn 0 wide among the fills' neighbours; white space
        /// drawn 0 wide ends its line (nothing lies past it on the line in
        /// either order) — reading every neighbour's rects cost 2000
        /// left-to-right chips 27 % (measured 2026-12-05).
        func ends(at glyph: Int) -> Bool {
            if let known = looked[glyph] { return known }
            let property = propertyForGlyph(at: glyph), character = characterIndexForGlyph(at: glyph)
            var result = holdsAPlace(glyph, property: property, character: character, in: string, sequence: &sequence)
            if result, let rects = rectsIfFilled(glyph, character: character) {
                beside += rects
                result = rects.contains { $0.width > 0 }
            } else if result, property.contains(.controlCharacter) {
                result = lineGlyphRects(forGlyphRange: NSRange(location: glyph, length: 1), origin: origin).rects
                    .contains { $0.width > 0 }
            }
            looked[glyph] = result
            return result
        }
        var index = runGlyphs.location
        while index < NSMaxRange(runGlyphs) {
            var line = NSRange()
            _ = lineFragmentRect(forGlyphAt: index, effectiveRange: &line, withoutAdditionalLayout: true)
            let part = NSIntersectionRange(runGlyphs, line)
            guard part.length > 0 else { break }
            looked.removeAll(keepingCapacity: true)
            // The glyphs before and after the part in the characters' order
            // that hold a place and are drawn with a width.
            var before = part.location - 1
            while before >= line.location, !ends(at: before) { before -= 1 }
            var after = NSMaxRange(part)
            while after < NSMaxRange(line), !ends(at: after) { after += 1 }
            if case .mixed(let order, let place) = drawnLine(line) {
                // Each run glyph's right neighbour in the drawn order: a glyph
                // of the run ends the walk (that glyph's own walk goes on from
                // there), one that holds no place or has no width is passed.
                for glyph in part.location..<NSMaxRange(part) {
                    var right = place[glyph - line.location] + 1
                    while right < order.count {
                        let neighbour = line.location + order[right]
                        if NSLocationInRange(neighbour, part) { break }
                        if ends(at: neighbour) { break }
                        right += 1
                    }
                }
            }
            index = NSMaxRange(line)
        }
        return beside
    }

    /// Whether `glyph` holds a place of its own on its line — the one rule
    /// for a fill's neighbours and for the white space that says a line's
    /// direction. By the CHARACTER and by what TextKit draws for it, not by
    /// `.controlCharacter` (a tab and a formula's U+FFFC are control glyphs
    /// and hold a place; a ZWNJ is not and holds none). None: a null glyph
    /// (the rest of a ligature, lam-alef's alef); a line's end; and, unless
    /// TextKit draws it on its own (`drawnOnItsOwn`), a glyph TextKit marks
    /// `.nonBaseCharacter`, a combining mark (general category M: Mn, Mc,
    /// Me) or a character Unicode makes default-ignorable (joiners U+200C /
    /// U+200D, U+034F, direction marks, embeddings and isolates, U+200B,
    /// U+2060, U+FEFF, variation selectors, the soft hyphen). The non-base
    /// property does not say a glyph is part of its base's cluster: a LONE
    /// Hangul vowel or final jamo has it, yet begins its sequence and is
    /// drawn on its own, 11.24 pt wide at 14 pt (rev-s10 2026-12-05: "abc
    /// xyz`ᅡcode` end", Find "xyz", 36 gaps and 16 overlaps of 472 checks;
    /// of the 368 conjoining jamo, every one of U+1161–U+11F9 — the
    /// extended blocks U+A960–A97F and U+D7B0–D7FF are plain glyphs,
    /// properties 0, measured 2026-12-06).
    /// A mark's glyph property does not say it either: the
    /// Devanagari i-matra U+093F and the Thai U+0E34 have none, and their
    /// rect is their cluster's (rev-s9 2026-12-05: "abc कि`code` xyz", Find
    /// "क", 23 gaps and 36 overlaps of 528 checks). Nor does being
    /// default-ignorable say it is not drawn: U+3164 (11.84 pt at 14 pt),
    /// U+FFA0, U+180E and every unassigned one (a 15.40 pt box) are drawn
    /// with an advance of their own (rev-s9: "abc xyz`ㅤcode` end", Find
    /// "xyz", 72 gaps and 33 overlaps of 504 — a page column between the
    /// match and the chip). One exception, measured 2026-12-05: where a
    /// line wraps after a soft hyphen TextKit adds a glyph for it, a hyphen
    /// (not a control glyph, 6.45 pt at 14 pt) drawn inside its run, and
    /// that one holds a place; the soft hyphen's own control glyph, there
    /// and elsewhere, is 0 wide.
    ///
    /// `sequence`: the composed character sequence `drawnOnItsOwn` last
    /// looked up, kept by a caller that asks about many glyphs of one text
    /// while it does not change (`noSequence` to start).
    func holdsAPlace(_ glyph: Int, property: GlyphProperty, character: Int, in string: NSString,
                     sequence: inout NSRange) -> Bool {
        if property.contains(.null) { return false }
        guard character < string.length else { return false }
        if property.contains(.nonBaseCharacter) {
            // Only a conjoining jamo may be drawn on its own; every other
            // non-base glyph (each Arabic haraka) holds none at once — the
            // rect check for all of them cost an Arabic paragraph's drawing
            // 1.4 % (rev-s11 2026-12-06).
            guard (0x1100...0x11FF).contains(string.character(at: character)) else { return false }
            return drawnOnItsOwn(glyph, property: property, character: character, in: string, sequence: &sequence)
        }
        let unit = string.character(at: character)
        switch unit {
        case 0x0A, 0x0D, 0x85, 0x2028, 0x2029: return false   // a line's end
        case 0xAD: return !property.contains(.controlCharacter)
        case ..<0x300: return true   // below U+0300 no mark, and no default-ignorable but the soft hyphen
        default: break
        }
        var value = UInt32(unit)
        if UTF16.isLeadSurrogate(unit), character + 1 < string.length {
            let trail = string.character(at: character + 1)
            if UTF16.isTrailSurrogate(trail) { value = 0x10000 + (UInt32(unit) - 0xD800) << 10 + (UInt32(trail) - 0xDC00) }
        }
        guard let scalar = Unicode.Scalar(value) else { return true }
        switch scalar.properties.generalCategory {
        case .nonspacingMark, .spacingMark, .enclosingMark: break
        default: guard scalar.properties.isDefaultIgnorableCodePoint else { return true }
        }
        return drawnOnItsOwn(glyph, property: property, character: character, in: string, sequence: &sequence)
    }

    /// No composed character sequence looked up yet (`holdsAPlace`).
    static let noSequence = NSRange(location: NSNotFound, length: 0)

    /// Whether TextKit draws the glyph of a mark or of a default-ignorable
    /// character on its own: not a control glyph, its character begins a
    /// composed character sequence (otherwise its rect is the cluster's —
    /// a joiner, U+034F, a Mongolian variation selector, a mark after its
    /// base or after a space: all hold the base's place), and its rect has a
    /// width. Measured 2026-12-05 over every default-ignorable code point
    /// (plane 14 sampled) between two Latin and between two Hebrew letters:
    /// drawn so are U+180E, U+3164, U+FFA0 and the unassigned ones; no
    /// control glyph begins a sequence with a width. A Hangul filler drawn
    /// as a syllable's first character (U+115F U+1161) holds the syllable's
    /// place; alone it is 0 wide. A spacing mark that must hold a place was
    /// not found: TextKit gives Devanagari's and Myanmar's (U+093F, U+102B,
    /// U+102C, U+103B) their cluster's rect. Read only for these characters,
    /// and only where the walk or a line's direction asks.
    ///
    /// The sequence is looked up once per sequence, not once per character
    /// (`sequence` keeps the last one; inside it a character begins it only
    /// at its start): the lookup scans to both ends of the sequence, and a
    /// run of K joiners or marks is ONE sequence, so a walk across it cost
    /// K × K — 2.6 s per draw for 8 000 U+200D beside a chip, linear before
    /// (rev-s10 2026-12-05). Where NSString's lookups disagree with each
    /// other the sequence does not decide: right after a U+200D (a lookup at
    /// "a" in "a" U+200D U+3164 runs on over U+3164, one at U+3164 starts
    /// there) and after a jungseong U+11A3–U+11A7 (the second of two:
    /// apart in a lookup at it, together in one at the first) — the only
    /// two places in 57 942 strings of every mark, default-ignorable and
    /// conjoining jamo after a letter, a space, a joiner, itself and before
    /// a joiner (measured 2026-12-06). There TextKit's rects do: the glyph
    /// is drawn on its own when its rect is not the glyph's before it
    /// (U+3164 and a lone U+1161 after a joiner have their own, U+0301 and
    /// a second joiner the cluster's; two U+11A3 share one).
    private func drawnOnItsOwn(_ glyph: Int, property: GlyphProperty, character: Int, in string: NSString,
                               sequence: inout NSRange) -> Bool {
        guard !property.contains(.controlCharacter) else { return false }
        /// The glyph's enclosing rects: their union and the widest one's width.
        func rects(_ glyph: Int, in container: NSTextContainer) -> (union: NSRect, width: CGFloat) {
            let one = NSRange(location: glyph, length: 1)
            var union = NSRect.null, width: CGFloat = 0
            enumerateEnclosingRects(forGlyphRange: one, withinSelectedGlyphRange: one, in: container) { rect, _ in
                union = union.union(rect)
                width = max(width, rect.width)
            }
            return (union, width)
        }
        func container() -> NSTextContainer? {
            textContainer(forGlyphAt: glyph, effectiveRange: nil, withoutAdditionalLayout: true)
        }
        let before = character > 0 ? string.character(at: character - 1) : 0
        if (before == 0x200D && string.character(at: character) != 0x200D) || (0x11A3...0x11A7).contains(before) {
            guard let container = container() else { return false }
            let own = rects(glyph, in: container)
            return own.width > 0 && (glyph == 0 || own.union != rects(glyph - 1, in: container).union)
        }
        // The sequence before the container: a mark inside a sequence (a run
        // of U+0301 after its base) is answered without a container looked up.
        if !NSLocationInRange(character, sequence) { sequence = string.rangeOfComposedCharacterSequence(at: character) }
        guard sequence.location == character, let container = container() else { return false }
        return rects(glyph, in: container).width > 0
    }

    /// How `line`'s glyphs stand (`DrawnLine`) as TextKit DRAWS them: the
    /// bidi levels the typesetter laid them out at
    /// (`getGlyphs(in:…bidiLevels:)`) are from BEFORE Unicode's rule L1, and
    /// TextKit draws a line's trailing white space at the paragraph's level —
    /// a wrapped line's last space on the paragraph's side, not inside the
    /// run of the other direction it was resolved into (rev-s7 2026-12-04:
    /// "… qq `קוד עולם` xyz" wrapped after "קוד ", Find "קוד": the match's ק
    /// had no right neighbour, 307 gaps and 282 overlaps of 13 728 checks).
    /// So L1 (`levelsAsDrawn`), then L2 (`drawnLine(levels:)`). Internal for
    /// the tests; cached only while `drawBackground` runs.
    func drawnLine(_ line: NSRange) -> DrawnLine {
        if let known = drawnLines?[line.location] { return known }
        let found = readDrawnLine(line)
        drawnLines?[line.location] = found
        return found
    }

    private func readDrawnLine(_ line: NSRange) -> DrawnLine {
        let count = line.length
        var levels = [UInt8](repeating: 0, count: count)
        // The levels alone first: a line all at level 0 — every line of
        // left-to-right text — needs nothing more (rev-s8: reading all three
        // buffers cost 2000 chips 5.3 %).
        let read = levels.withUnsafeMutableBufferPointer {
            getGlyphs(in: line, glyphs: nil, properties: nil, characterIndexes: nil, bidiLevels: $0.baseAddress)
        }
        // A line whose glyphs could not all be read keeps the characters' order.
        guard read == count, let storage = textStorage, levels.contains(where: { $0 != 0 }) else { return .oneWay }
        var characters = [Int](repeating: 0, count: count)
        var properties = [GlyphProperty](repeating: [], count: count)
        let readAgain = characters.withUnsafeMutableBufferPointer { characterBuffer in
            properties.withUnsafeMutableBufferPointer { propertyBuffer in
                getGlyphs(in: line, glyphs: nil, properties: propertyBuffer.baseAddress,
                          characterIndexes: characterBuffer.baseAddress, bidiLevels: nil)
            }
        }
        guard readAgain == count else { return .oneWay }
        let string = storage.mutableString   // in place, not a bridged copy
        let roles = characters.indices.map { index -> LineEndRole in
            let character = characters[index]
            guard character < string.length else { return .separator }
            let unit = string.character(at: character)
            // The hyphen drawn for a soft hyphen at a wrap stays in its run.
            if unit == 0xAD, !properties[index].contains(.controlCharacter) { return .other }
            return Self.lineEndRole(of: unit)
        }
        let reset = Self.resetByRuleL1(roles)
        guard reset.contains(true) else { return Self.drawnLine(levels: levels) }
        var sequence = Self.noSequence   // the composed sequence last looked up (`holdsAPlace`)
        func drawn(_ index: Int) -> Bool {
            holdsAPlace(line.location + index, property: properties[index], character: characters[index], in: string,
                        sequence: &sequence)
        }
        // The paragraph's level: every level is it or higher, and it is 0 or
        // 1 — a glyph L1 leaves alone at 0 says 0 (a line's end holds no
        // place: TextKit gives it 0 even in a right-to-left paragraph).
        // Otherwise where TextKit drew the reset glyph says it: on the same
        // side of the line's first kept glyph as in the characters' order
        // (white space after it drawn right of it, a tab before it drawn left
        // of it, the line "\tקוד " of a chip that starts with a tab), the
        // paragraph runs left to right.
        var lowest: UInt8?, firstKept: Int?, firstReset: Int?
        for index in 0..<count where drawn(index) {
            if reset[index] {
                if firstReset == nil { firstReset = index }
            } else {
                lowest = min(lowest ?? levels[index], levels[index])
                if firstKept == nil { firstKept = index }
            }
        }
        let paragraphLevel: UInt8
        if lowest == 0 {
            paragraphLevel = 0
        } else if let kept = firstKept, let first = firstReset {
            let drawnRight = location(forGlyphAt: line.location + first).x > location(forGlyphAt: line.location + kept).x
            paragraphLevel = drawnRight == (first > kept) ? 0 : 1
        } else {
            paragraphLevel = (lowest ?? 0) & 1   // nothing drawn on one side: no glyph to place
        }
        return Self.drawnLine(levels: Self.levelsAsDrawn(levels, reset: reset, paragraphLevel: paragraphLevel))
    }

    /// What Unicode's rule L1 (UAX #9) makes of a character on a line.
    enum LineEndRole: Equatable {
        /// Keeps its level.
        case other
        /// White space — with the controls that draw nothing (isolates,
        /// embeddings, zero-width ones: UAX #9 5.2) — which takes the
        /// paragraph's level before a separator or at the line's end.
        case space
        /// A segment or paragraph separator (a tab, a line end): the
        /// paragraph's level.
        case separator
    }

    static func lineEndRole(of unit: unichar) -> LineEndRole {
        switch unit {
        case 0x09, 0x0A, 0x0B, 0x0D, 0x1C...0x1F, 0x85, 0x2029:
            return .separator
        case 0x20, 0x0C, 0x1680, 0x2000...0x200A, 0x2028, 0x205F, 0x3000,
             0x2066...0x2069, 0x202A...0x202E, 0x200B...0x200D, 0x2060...0x2064, 0xFEFF, 0xAD:
            return .space
        default:
            return .other
        }
    }

    /// The glyphs L1 resets to the paragraph's level, by their roles in the
    /// characters' order: every separator, and the white space right before
    /// one or at the line's end. One pass from the end.
    static func resetByRuleL1(_ roles: [LineEndRole]) -> [Bool] {
        var reset = [Bool](repeating: false, count: roles.count)
        var resetting = true
        for index in roles.indices.reversed() {
            switch roles[index] {
            case .separator: reset[index] = true; resetting = true
            case .space: reset[index] = resetting
            case .other: resetting = false
            }
        }
        return reset
    }

    /// `levels` as TextKit draws them: the glyphs `reset` marks at
    /// `paragraphLevel` (rule L1).
    static func levelsAsDrawn(_ levels: [UInt8], reset: [Bool], paragraphLevel: UInt8) -> [UInt8] {
        zip(levels, reset).map { $1 ? paragraphLevel : $0 }
    }

    /// The order of a line's glyphs, from left to right, given their bidi
    /// levels in the characters' order (after L1, `levelsAsDrawn`):
    /// Unicode's reordering (UAX #9, L2) —
    /// from the highest level down to the lowest odd one, every run of
    /// glyphs at that level or higher reversed. One level: `.oneWay`.
    static func drawnLine(levels: [UInt8]) -> DrawnLine {
        guard let highest = levels.max(), let lowest = levels.min(), highest != lowest else { return .oneWay }
        var order = Array(levels.indices)
        var drawn = levels
        let lowestOdd = lowest % 2 == 1 ? lowest : lowest + 1
        var level = highest
        while level >= lowestOdd {
            var start = 0
            while start < drawn.count {
                guard drawn[start] >= level else { start += 1; continue }
                var end = start
                while end < drawn.count, drawn[end] >= level { end += 1 }
                order[start..<end].reverse()
                drawn[start..<end].reverse()
                start = end
            }
            level -= 1
        }
        var place = [Int](repeating: 0, count: order.count)
        for (index, glyph) in order.enumerated() { place[glyph] = index }
        return .mixed(order: order, place: place)
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        // Every chip and every search match — on one line or wrapped — is
        // filled line by line behind its own glyphs (`wrappedBackgroundRects`;
        // on one line that is the run's glyph rect, unless it ends with a
        // line break, whose rect runs to the right edge), on whole device
        // pixels (`onDevicePixelGrid`): its rows the nearest ones, as the
        // selection's and the landing mark's, its columns as AppKit aligns a
        // one-line run in a window. One rule for all we fill (on the grid a
        // one-line chip is drawn as before: 43 documents in 1× and 2×
        // windows, no pixel apart). AppKit aligns a one-line run to the
        // view's backing pixels when it lays out, not where it draws, and
        // fills whatever it is given out to every pixel its sides cut into:
        // a chip on the line next to a selection's edge covered the
        // selection's edge row in the chip's colour (Compact lists, `<br>`
        // lines: 34 configurations, rev-s3 2026-12-04), and a one-line run
        // and a wrapped one on one line sat a row apart. Off the grid a side
        // moves by less than a pixel. A wrapped run's lines, filled out to
        // every column their sides cut into until 1.17, are aligned as a
        // one-line run is. A table cell's band is not such a run (nil):
        // AppKit's. Two runs that touch on a line share the column where they
        // meet (`onDevicePixelGrid(_:beside:)`).
        if let rects = wrappedBackgroundRects(forCharacterRange: charRange, origin: backgroundOrigin) {
            let snapped = Self.onDevicePixelGrid(rects, beside: glyphRectsOfFillsBeside(charRange,
                                                                                      origin: backgroundOrigin))
            snapped.withUnsafeBufferPointer { buffer in
                guard let first = buffer.baseAddress else { return }
                fillOutsideSelection(first, count: buffer.count, forCharacterRange: charRange, color: color)
            }
            return
        }
        fillOutsideSelection(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
    }

    /// `hole` with each left or right side that lies within a device pixel
    /// of a left or right side of one of `fills` moved onto that side; its
    /// other sides stay.
    ///
    /// Why: a hole over a fill's characters has the fill's sides — before
    /// the fill is put on whole device columns. A chip AppKit filled out to
    /// the column its side cut into, and the hole cut that column only in
    /// part: a column of the chip's colour showed at each end of every
    /// selected chip (rev-s3 2026-12-04: x 110 and 158 at 1×, 221 and 317 at
    /// 2×, f2f2f2 in dcdcdc). On the fill's side, the hole takes exactly the
    /// columns the fill covers, and the selection shows there as it does with
    /// no chip. A side inside the fill — where a selection starts or ends
    /// within a chip, a character or more from its sides — stays: the
    /// selection's own edge cuts that column, and the chip's colour beside
    /// it belongs to the unselected part. Right-to-left runs alike: sides are
    /// compared, not the order of the characters. Only the fill's lines on
    /// the hole's rows count: a wrapped chip's next line ending within a
    /// pixel of a selection's edge on the line above moved that edge, and
    /// the column it cuts showed the selection where the chip's unselected
    /// part belongs (rev-s5 2026-12-04: x 289 at 2×).
    static func onFillSides(_ hole: NSRect, fills: UnsafeBufferPointer<NSRect>, in context: CGContext) -> NSRect {
        func fillSide(near x: CGFloat) -> CGFloat? {
            var nearest: (side: CGFloat, distance: CGFloat)?
            func consider(_ side: CGFloat) {
                let distance = abs(context.convertToDeviceSpace(CGSize(width: side - x, height: 0)).width)
                if distance < 1, distance < nearest?.distance ?? .infinity { nearest = (side, distance) }
            }
            for fill in fills where fill.minY < hole.maxY && fill.maxY > hole.minY {
                consider(fill.minX)
                consider(fill.maxX)
            }
            return nearest?.side
        }
        let minX = fillSide(near: hole.minX) ?? hole.minX, maxX = fillSide(near: hole.maxX) ?? hole.maxX
        guard minX != hole.minX || maxX != hole.maxX else { return hole }
        return NSRect(x: minX, y: hole.minY, width: max(0, maxX - minX), height: hole.height)
    }

    /// AppKit's fill of `rectArray`, minus the document selection's rects.
    private func fillOutsideSelection(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                      forCharacterRange charRange: NSRange, color: NSColor) {
        guard let covered = selectionCoveredRange,
              NSIntersectionRange(covered, charRange).length > 0,
              // A temporary background (search highlight) is drawn as is.
              temporaryAttribute(.backgroundColor, atCharacterIndex: charRange.location,
                                 effectiveRange: nil) == nil,
              let textView = firstTextView,
              let context = NSGraphicsContext.current else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        // Only the selection inside this fill's characters can overlap it.
        // A table fills a background (and borders) per CELL: the whole
        // selection per call made ⌘A on a 200-row table take seconds and GBs.
        let selected = selectionRects(in: textView, limitedTo: charRange)
        guard !selected.isEmpty else {
            super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
            return
        }
        // Everything EXCEPT the selection's rects (even-odd: an outer rect
        // around the whole view, the selection rects as holes).
        context.saveGraphicsState()
        let outside = NSBezierPath(rect: textView.bounds.insetBy(dx: -1_000, dy: -1_000))
        // The holes where the selection is drawn: on its device pixels, and
        // a hole's side that is the fill's own on the fill's column
        // (`onFillSides`).
        let fillRects = UnsafeBufferPointer(start: rectArray, count: rectCount)
        for rect in Self.onDevicePixels(selected) {
            outside.appendRect(Self.onFillSides(rect, fills: fillRects, in: context.cgContext))
        }
        outside.windingRule = .evenOdd
        outside.addClip()
        // An edge the fill shares with a hole on the hole's pixel row
        // (`onHolePixelRows`; a chip's or a match's rects are there already).
        let fills = (0..<rectCount).map { Self.onHolePixelRows(rectArray[$0], holes: selected) }
        fills.withUnsafeBufferPointer { buffer in
            guard let first = buffer.baseAddress else { return }
            super.fillBackgroundRectArray(first, count: buffer.count, forCharacterRange: charRange, color: color)
        }
        context.restoreGraphicsState()
    }
}

extension NSTextView {
    /// Swaps in `DocumentSelectionLayoutManager`, keeping text storage and
    /// container. Call once, right after `configureForSelfSizing()` and before
    /// the first measurement.
    ///
    /// The read-only configuration is applied AGAIN afterwards: `isEditable`,
    /// `isSelectable`, `allowsUndo` and `usesFindBar` live in state that
    /// belongs to the layout-manager group, so a replacement must not be
    /// trusted to carry them over (pinned by
    /// `DocumentSelectionTests.testLayoutManagerSwapKeepsTheReadOnlyConfiguration`).
    func installDocumentSelectionLayoutManager() {
        guard !(layoutManager is DocumentSelectionLayoutManager), let textContainer else { return }
        textContainer.replaceLayoutManager(DocumentSelectionLayoutManager())
        configureForSelfSizing()
    }
}

// MARK: - Inline math source

extension NSAttributedString.Key {
    /// The LaTeX source of an inline `$…$` math attachment, set by
    /// `BlockTextConverter` on the attachment character.
    ///
    /// An `NSTextAttachment` is U+FFFC in the string, so without this a copied
    /// paragraph would carry "the integral of" → "\u{FFFC}". The copy builder
    /// writes `$<latex>$` in its place. A custom key draws nothing and changes
    /// no layout, so the measured height of the paragraph is unaffected.
    static let qmdInlineMathSource = NSAttributedString.Key("pl.falami.studio.QuickMD.inlineMathSource")

    /// The delimiter of an in-text `$$…$$` formula (v1.15; absent = `$`).
    /// Copy writes it around `qmdInlineMathSource`.
    static let qmdInlineMathDelimiter = NSAttributedString.Key("pl.falami.studio.QuickMD.inlineMathDelimiter")

    /// The LaTeX of a display formula inside a quote or alert body (v1.15,
    /// `BlockTextConverter.makeMathString`): copied as `$$⏎<latex>⏎$$`, as a
    /// `$$` block copies (`SelectionPiece.displayMath`).
    static let qmdDisplayMathSource = NSAttributedString.Key("pl.falami.studio.QuickMD.displayMathSource")
}

// MARK: - Copy output (S-D8)

/// One row's contribution to a copy, already cut to what the selection covers.
enum SelectionPiece {
    /// Paragraphs, list chunks, quote and alert bodies, headings: the covered
    /// substring of the row's selectable string. Leading/trailing blank lines
    /// are layout (a text chunk starts with the blank lines that separated it
    /// from the previous block), runs of blank lines inside collapse.
    case text(NSAttributedString)
    /// A code block's covered substring — VERBATIM. Blank lines inside code are
    /// content, so none of the paragraph clean-up applies.
    case code(NSAttributedString)
    /// A WHOLE table, as tab-separated values of the cells' RENDERED text (no
    /// `**`) — exactly 1.12's copy. `headers` is nil for a headerless table
    /// (the view shows no header band).
    case table(headers: [String]?, rows: [[String]])
    /// PART of a table spanning several cells (v1.13 TS-D8): the covered part
    /// of each covered cell, per band — tab-separated, one line per band. The
    /// first and last band hold only the cells from / up to where the
    /// selection starts / ends (`SelectionRows.tablePiece`).
    case tableCells(bands: [[String]])
    /// An image or SVG block: its alt text, or nothing when it has none.
    case image(alt: String)
    /// A display-math block: `$$\n<latex>\n$$`.
    case displayMath(latex: String)
    /// A Mermaid diagram: its source in a ```mermaid fence.
    case mermaid(source: String)
}

/// What a copy writes to the pasteboard. `plain` is `rtf.string` with every
/// `<br>` break (U+2028, `MarkdownRenderer.lineBreak`) as a new line: plain
/// text has no line inside a paragraph, and every app reads "\n" as one;
/// RTF keeps U+2028, the break inside its paragraph as drawn (T5n). Every
/// other character is the same in both, except the characters plain text
/// writes after a break in an item or a definition (`plainText`): the way
/// to the item's text that RTF's paragraph style gives the line.
struct DocumentCopyOutput {
    /// What `.string` carries.
    let plain: String
    /// Theme colours removed: pasting a dark-theme selection into Mail must not
    /// produce white text on white paper. Fonts, traits, links and paragraph
    /// styles are kept; attachments are not (inline math becomes its source).
    let rtf: NSAttributedString
}

/// Turns covered pieces into clipboard text. Pure: the caller decides what is
/// covered, this decides how it reads once pasted.
enum DocumentCopyBuilder {

    /// Rows are joined with one blank line, like Markdown paragraphs.
    static let rowSeparator = "\n\n"
    /// A row that only continues the row before it (`MarkdownBlock
    /// .joinsPrevious`) is joined with the line break the cut replaced.
    static let continuationSeparator = "\n"

    /// One covered row's piece, and whether its row continues the row of the
    /// piece before it (`SelectionRows.parts`).
    struct Part {
        let piece: SelectionPiece
        let continuesPrevious: Bool
    }

    /// Pieces of separate blocks: every row joined with `rowSeparator`.
    static func build(_ pieces: [SelectionPiece]) -> DocumentCopyOutput {
        build(parts: pieces.map { Part(piece: $0, continuesPrevious: false) })
    }

    static func build(parts: [Part]) -> DocumentCopyOutput {
        let result = NSMutableAttributedString()
        let rowBreak = NSAttributedString(string: rowSeparator)
        let lineBreak = NSAttributedString(string: continuationSeparator)
        for part in parts {
            let text = attributed(for: part.piece)
            guard text.length > 0 else { continue }
            if result.length > 0 {
                result.append(part.continuesPrevious ? lineBreak : rowBreak)
            }
            result.append(text)
        }
        let full = NSRange(location: 0, length: result.length)
        // Colours come from the theme the document is displayed in, not from
        // the content — see `DocumentCopyOutput.rtf`.
        result.removeAttribute(.foregroundColor, range: full)
        result.removeAttribute(.backgroundColor, range: full)
        result.removeAttribute(.qmdInlineMathSource, range: full)
        result.removeAttribute(.qmdDisplayMathSource, range: full)
        result.removeAttribute(.qmdInlineMathDelimiter, range: full)
        result.removeAttribute(.quotedCode, range: full)
        removeLineSpacing(from: result)
        // A `<details>` summary's toggle is the view's, not a link to paste.
        HTMLBlockSyntax.removeToggleLinks(from: result)
        // A line of space is copied EMPTY: its stand-ins held it through
        // the clean-up (`holdEmptyLines`).
        result.mutableString.replaceOccurrences(of: emptyLineStandIn, with: "", options: [],
                                                range: NSRange(location: 0, length: result.length))
        // A `<br>` draws U+2028 (`MarkdownRenderer.lineBreak`): plain text
        // gets a new line, which every app reads as one; RTF keeps the break
        // inside its paragraph, as drawn.
        let plain = plainText(of: result)
        // The stand-ins are gone: `full` is longer than the text now.
        result.removeAttribute(.copiedLineLead, range: NSRange(location: 0, length: result.length))
        return DocumentCopyOutput(plain: plain, rtf: result)
    }

    /// The window's line spacing (Settings ▸ Spacing, `BodyLeading`) is the
    /// window's, as its colours are: a copy carries neither the raised runs
    /// (`baselineOffset`) nor a line's minimum height nor the space above a
    /// list item, so text pasted into Pages or Mail sits on its own lines
    /// there. Indents stay (they are the text's shape). A line whose style
    /// held nothing else (a paragraph, a term, a quote's text) loses the
    /// style, as Compact never had one: the RTF is Compact's, byte for byte
    /// (no `\pard` and `\cf0` per paragraph). Compact sets none of them:
    /// its copy is the one it always was.
    ///
    /// Only a line the spacing leads is touched: the one with a minimum line
    /// height (nothing else in the app sets one; an item's gap sits on such
    /// a line, `applyHangingIndent`). The space above a quote's code box and
    /// a display formula is theirs, in both values, and stays.
    private static func removeLineSpacing(from text: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: text.length)
        text.removeAttribute(.baselineOffset, range: full)
        text.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in
            guard let style = value as? NSParagraphStyle, style.minimumLineHeight > 0,
                  let plain = style.mutableCopy() as? NSMutableParagraphStyle else { return }
            plain.minimumLineHeight = 0
            plain.paragraphSpacingBefore = 0
            if plain.isEqual(NSParagraphStyle.default) {
                text.removeAttribute(.paragraphStyle, range: range)
            } else {
                text.addAttribute(.paragraphStyle, value: plain, range: range)
            }
        }
    }

    /// `text` as plain text: every break (U+2028) a new line, and after a
    /// break in an item or a definition the characters `markBreaks` marks
    /// it with (`CopiedLineLeadAttribute`: the item's text column in
    /// spaces): plain text has no hanging indent, so `- a␣␣⏎  b` pastes as
    /// "• a⏎    b", the second line under the item's text, where the window
    /// and print draw it and as copy wrote it before T5p (a hard break was
    /// then a new paragraph that started with those characters). A line the break
    /// leaves empty (another break, the end) gets none: an empty line is
    /// copied empty (`emptyWhitespaceLines`). One pass over the breaks.
    private static func plainText(of text: NSAttributedString) -> String {
        let string = text.string as NSString
        let breakUnit = (MarkdownRenderer.lineBreak as NSString).character(at: 0)
        var plain = ""
        var copied = 0
        var search = NSRange(location: 0, length: string.length)
        while true {
            let found = string.range(of: MarkdownRenderer.lineBreak, options: .literal, range: search)
            guard found.location != NSNotFound else { break }
            plain += string.substring(with: NSRange(location: copied, length: found.location - copied))
            plain += "\n"
            let next = NSMaxRange(found)
            if next < string.length, string.character(at: next) != breakUnit, string.character(at: next) != 0x0A,
               let lead = text.attribute(.copiedLineLead, at: found.location, effectiveRange: nil) as? String {
                plain += lead
            }
            copied = next
            search = NSRange(location: copied, length: string.length - copied)
        }
        plain += string.substring(from: copied)
        return plain
    }

    /// The characters the window holds for its layout only
    /// (`NSAttributedString.Key.layoutOnlyMark`): not the document's text.
    /// Every reader that hands a window string's text on — ⌘C, Services
    /// and Speech (this builder), a table's cells (`SelectionRows`), Source
    /// Edit's carry-over — leaves them out; Find reads across them
    /// (`ReadText`).
    static func removeLayoutMarks(from text: NSMutableAttributedString) {
        var ranges: [NSRange] = []
        text.enumerateAttribute(.layoutOnlyMark, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if value != nil { ranges.append(range) }
        }
        for range in ranges.reversed() { text.deleteCharacters(in: range) }
    }

    /// Whether `text` holds a character for the window's layout only
    /// (`removeLayoutMarks`): one walk over its attribute runs.
    static func holdsLayoutMarks(_ text: NSAttributedString) -> Bool {
        var found = false
        text.enumerateAttribute(.layoutOnlyMark, in: NSRange(location: 0, length: text.length)) { value, _, stop in
            if value != nil { found = true; stop.pointee = true }
        }
        return found
    }

    /// `range` of `text` as plain text without the window's layout marks
    /// (`removeLayoutMarks`).
    static func textWithoutLayoutMarks(_ text: NSAttributedString, in range: NSRange) -> String {
        guard range.length > 0 else { return "" }
        let part = NSMutableAttributedString(attributedString: text.attributedSubstring(from: range))
        removeLayoutMarks(from: part)
        return part.string
    }

    private static func attributed(for piece: SelectionPiece) -> NSAttributedString {
        switch piece {
        case .text(let text):
            let cleaned = replacingAttachments(in: text)
            holdEmptyLines(cleaned)
            // A note's ↩ is the view's way back, not the note's text (v1.17).
            FootnoteLinks.removeBackLinks(from: cleaned)
            removeLayoutMarks(from: cleaned)
            trimBlankLines(cleaned)
            emptyWhitespaceLines(cleaned)
            collapseBlankLineRuns(cleaned)
            return cleaned
        case .code(let code):
            return replacingAttachments(in: code)
        case .table(let headers, let rows):
            return NSAttributedString(string: tsv(headers: headers, rows: rows))
        case .tableCells(let bands):
            return NSAttributedString(string: bands.map { $0.map(tsvField).joined(separator: "\t") }
                .joined(separator: "\n"))
        case .image(let alt):
            return NSAttributedString(string: alt.trimmingCharacters(in: .whitespacesAndNewlines))
        case .displayMath(let latex):
            return NSAttributedString(string: "$$\n" + latex + "\n$$")
        case .mermaid(let source):
            return NSAttributedString(string: "```mermaid\n" + source + "\n```")
        }
    }

    /// Tab-separated values: one line per row, header first when there is one.
    /// A tab or line break inside a cell would split it, so those become spaces.
    static func tsv(headers: [String]?, rows: [[String]]) -> String {
        let columnCount = max(headers?.count ?? 0, rows.map(\.count).max() ?? 0)
        func line(_ cells: [String]) -> String {
            (0..<columnCount).map { index in
                tsvField(index < cells.count ? cells[index] : "")
            }.joined(separator: "\t")
        }
        var lines: [String] = []
        if let headers { lines.append(line(headers)) }
        lines.append(contentsOf: rows.map(line))
        return lines.joined(separator: "\n")
    }

    /// One TSV field: a tab or line break inside a cell would split it, so
    /// those become spaces — except U+2028, which only a front-matter list
    /// puts in a cell (one item per line because an item holds a comma,
    /// `FrontMatter.joinedItems`): a space would run "Doe, Jane" and "Smith"
    /// together again, so those items are joined with "; ".
    private static func tsvField(_ cell: String) -> String {
        cell.replacingOccurrences(of: FrontMatter.itemLineSeparator, with: "; ")
            .components(separatedBy: CharacterSet(charactersIn: "\t\n\r\u{2029}"))
            .joined(separator: " ")
    }

    /// Inline-math attachments become `$<latex>$` in the font of the text
    /// before them, display formulas (quote and alert bodies) `$$⏎<latex>⏎$$`;
    /// any other attachment is dropped (RTF cannot carry it and a U+FFFC in
    /// plain text is noise). Table cells use it too (`SelectionRows`).
    static func replacingAttachments(in text: NSAttributedString) -> NSMutableAttributedString {
        let result = NSMutableAttributedString(attributedString: text)
        var attachmentRanges: [NSRange] = []
        result.enumerateAttribute(.attachment, in: NSRange(location: 0, length: result.length)) { value, range, _ in
            if value != nil { attachmentRanges.append(range) }
        }
        // Back to front, so earlier ranges stay valid while later ones change length.
        for range in attachmentRanges.reversed() {
            var replacement = NSAttributedString(string: "")
            if let latex = result.attribute(.qmdInlineMathSource, at: range.location, effectiveRange: nil) as? String {
                var attributes: [NSAttributedString.Key: Any] = [:]
                if range.location > 0 {
                    attributes = result.attributes(at: range.location - 1, effectiveRange: nil)
                    attributes[.attachment] = nil
                    attributes[.qmdInlineMathSource] = nil
                    attributes[.qmdInlineMathDelimiter] = nil
                    attributes[.link] = nil
                }
                let delimiter = result.attribute(.qmdInlineMathDelimiter, at: range.location,
                                                 effectiveRange: nil) as? String ?? "$"
                replacement = NSAttributedString(string: delimiter + latex + delimiter, attributes: attributes)
            } else if let latex = result.attribute(.qmdDisplayMathSource, at: range.location,
                                                   effectiveRange: nil) as? String {
                var attributes = result.attributes(at: range.location, effectiveRange: nil)
                attributes[.attachment] = nil
                attributes[.qmdDisplayMathSource] = nil
                attributes[.paragraphStyle] = nil
                replacement = NSAttributedString(string: "$$\n" + latex + "\n$$", attributes: attributes)
            }
            result.replaceCharacters(in: range, with: replacement)
        }
        return result
    }

    /// Removes leading and trailing BLANK LINES — whitespace up to and including
    /// a line break — but not the indentation of the first line (nested list
    /// items carry their nesting in leading spaces) and not trailing spaces on
    /// the last line (they were selected and they are not a line).
    private static func trimBlankLines(_ text: NSMutableAttributedString) {
        let string = text.string as NSString
        let whitespace = CharacterSet.whitespacesAndNewlines
        func isWhitespace(_ index: Int) -> Bool {
            guard let scalar = Unicode.Scalar(string.character(at: index)) else { return false }
            return whitespace.contains(scalar)
        }
        func isLineBreak(_ index: Int) -> Bool {
            let unit = string.character(at: index)
            return unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029
        }

        // Trailing: the whitespace run at the end, from its FIRST line break on.
        var tailStart = string.length
        while tailStart > 0, isWhitespace(tailStart - 1) { tailStart -= 1 }
        var cut = string.length
        for index in tailStart..<string.length where isLineBreak(index) {
            cut = index
            break
        }
        if cut < string.length {
            text.deleteCharacters(in: NSRange(location: cut, length: string.length - cut))
        }

        // Leading: the whitespace run at the start, up to its LAST line break.
        let current = text.string as NSString
        var headEnd = 0
        while headEnd < current.length {
            guard let scalar = Unicode.Scalar(current.character(at: headEnd)),
                  whitespace.contains(scalar) else { break }
            headEnd += 1
        }
        var lastBreak = -1
        for index in 0..<headEnd {
            let unit = current.character(at: index)
            if unit == 0x0A || unit == 0x0D || unit == 0x2028 || unit == 0x2029 { lastBreak = index }
        }
        if headEnd == current.length {
            // Nothing but whitespace: no content at all.
            text.deleteCharacters(in: NSRange(location: 0, length: current.length))
        } else if lastBreak >= 0 {
            text.deleteCharacters(in: NSRange(location: 0, length: lastBreak + 1))
        }
    }

    private static let whitespaceLine = try? NSRegularExpression(pattern: "^[ \t]+$",
                                                                 options: .anchorsMatchLines)

    /// A line of nothing but spaces and tabs becomes an empty line: a quote
    /// or alert body draws a blank line as one space so it keeps its height
    /// (`renderQuotedBody`), and a paragraph break must paste as an empty
    /// line, not as a space. Only lines between others are left by
    /// `trimBlankLines`; a line of no-break spaces is text and stays. Not a
    /// line of a quote's fenced block (`QuotedCodeAttribute`, 1.17): its
    /// white space is code, copied as written, as a code block's is
    /// (`SelectionPiece.code`); the space an empty last line of the block is
    /// drawn as is a line of space (`holdEmptyLines`).
    private static func emptyWhitespaceLines(_ text: NSMutableAttributedString) {
        guard let whitespaceLine else { return }
        let matches = whitespaceLine.matches(in: text.string, range: NSRange(location: 0, length: text.length))
        for match in matches.reversed() {
            if text.attribute(.quotedCode, at: match.range.location, effectiveRange: nil) != nil { continue }
            text.replaceCharacters(in: match.range, with: "")
        }
    }

    /// What a line of space (`.emptyLine`, a standing `<br>`) holds while
    /// the clean-up runs: no white space, so no blank-line rule takes the
    /// line (they are for layout lines, and a line of space is the reader's);
    /// `build` removes it, so the line is copied EMPTY, never as a space.
    private static let emptyLineStandIn = "\u{E000}"

    /// Each space of a line of space becomes `emptyLineStandIn`; its breaks
    /// stay (one line per tag).
    private static func holdEmptyLines(_ text: NSMutableAttributedString) {
        var marked: [NSRange] = []
        text.enumerateAttribute(.emptyLine, in: NSRange(location: 0, length: text.length)) { value, range, _ in
            if (value as? Bool) == true { marked.append(range) }
        }
        let characters = text.mutableString
        for range in marked.reversed() {
            characters.replaceOccurrences(of: " ", with: emptyLineStandIn, options: [], range: range)
        }
    }

    private static let blankLineRun = try? NSRegularExpression(pattern: "\n{3,}")

    /// Three or more consecutive line breaks become two: a renderer chunk
    /// separates paragraphs with an extra blank line that is spacing, not text.
    /// Not inside a quote's fenced block (`QuotedCodeAttribute`, 1.17): its
    /// blank lines are content, as in a code block (`SelectionPiece.code`).
    private static func collapseBlankLineRuns(_ text: NSMutableAttributedString) {
        guard let blankLineRun else { return }
        let matches = blankLineRun.matches(in: text.string, range: NSRange(location: 0, length: text.length))
        for match in matches.reversed() {
            var inCode = false
            text.enumerateAttribute(.quotedCode, in: match.range) { value, _, stop in
                if value != nil { inCode = true; stop.pointee = true }
            }
            if inCode { continue }
            text.replaceCharacters(in: NSRange(location: match.range.location + 2,
                                               length: match.range.length - 2), with: "")
        }
    }
}

// MARK: - Clipboard + copy summary (S-D8 / S-D9)

/// The ONE place a copy reaches the pasteboard (S-D9): the selection (⌘C,
/// context menu, auto-copy), Copy Markdown (⌘⇧C), Copy section (heading
/// button, ToC) and the code block's copy button. One path, so every copy
/// shows the same "Copied N characters · M words" toast for what was written.
enum DocumentClipboard {

    /// Writes plain text and, when given, RTF in one pasteboard transaction
    /// (`rtf: nil` for Markdown source and code — plain text is what they are).
    /// Returns the toast text for this copy (`summary(for:)`), so the caller
    /// that owns the toast cannot show a different count than was copied.
    @discardableResult
    static func write(plain: String, rtf: NSAttributedString?,
                      to pasteboard: NSPasteboard = .general) -> String {
        pasteboard.clearContents()
        var types: [NSPasteboard.PasteboardType] = [.string]
        let rtfData = rtf.flatMap {
            try? $0.data(from: NSRange(location: 0, length: $0.length),
                         documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
        }
        if rtfData != nil { types.append(.rtf) }
        pasteboard.declareTypes(types, owner: nil)
        pasteboard.setString(plain, forType: .string)
        if let rtfData { pasteboard.setData(rtfData, forType: .rtf) }
        return summary(for: plain)
    }

    /// "Copied 1,234 characters · 210 words".
    ///
    /// Characters are `Character`s (what a reader counts: "é" is one, an emoji
    /// is one), words are whitespace-separated tokens. "1 character" is
    /// singular; the word count is left out below 2, where it says nothing
    /// the character count did not. Numbers use the locale's grouping.
    static func summary(for plain: String, locale: Locale = .current) -> String {
        let formatter = NumberFormatter()
        formatter.numberStyle = .decimal
        formatter.locale = locale
        func format(_ value: Int) -> String {
            formatter.string(from: NSNumber(value: value)) ?? String(value)
        }
        let characters = plain.count
        var text = "Copied \(format(characters)) " + (characters == 1 ? "character" : "characters")
        let words = plain.split(whereSeparator: { $0.isWhitespace }).count
        if words >= 2 {
            text += " \u{00B7} \(format(words)) words"
        }
        return text
    }
}

// MARK: - Auto-copy (S-D10)

/// How the document selection reached its current value — what decides
/// whether "Copy selected text automatically" copies it.
enum SelectionChange: Equatable {
    /// The mouse went up after a drag from a plain press.
    case drag
    /// A double- (word) or triple-click (paragraph), with or without a drag
    /// after it.
    case multiClick
    /// Shift-click (or Shift-drag) extending the existing selection.
    case shiftClick
    /// ⌘A, Edit ▸ Select All, the context menu's Select All.
    case selectAll
    /// A press and release without movement — it collapses the selection.
    case click
    /// Code changed it, not the reader (search, a model install, the AX
    /// setter). Never copied: the reader did not ask for anything.
    case programmatic

    /// The gesture a finished mouse press was. Shift wins over the click
    /// count (a Shift-double-click extends, like a native text view), and a
    /// multi-click stays one even if the pointer moved afterwards.
    static func mouseGesture(isExtending: Bool, isMultiClick: Bool, dragged: Bool) -> SelectionChange {
        if isExtending { return .shiftClick }
        if isMultiClick { return .multiClick }
        return dragged ? .drag : .click
    }
}

/// Settings ▸ General ▸ "Copy selected text automatically".
///
/// Off by default: an automatic copy REPLACES whatever the reader copied in
/// another app, so it has to be something they chose. When on, the copy
/// happens once, at the END of a gesture — never during a drag (dozens of
/// pasteboard writes and toasts per second) and never for a change the
/// reader did not make.
enum SelectionAutoCopy {
    /// `@AppStorage` key (Settings) and the defaults key the controller reads.
    static let defaultsKey = "autoCopySelection"

    /// Read at each gesture end rather than pushed into every open document:
    /// `@AppStorage` writes `UserDefaults.standard` synchronously, so the
    /// Settings toggle is in effect for the very next gesture in every tab.
    static func isEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: defaultsKey)
    }

    /// Whether the selection left by `change` is copied.
    static func shouldCopy(after change: SelectionChange, selection: DocumentSelection?,
                           enabled: Bool) -> Bool {
        guard enabled, let selection, !selection.isEmpty else { return false }
        switch change {
        case .drag, .multiClick, .shiftClick, .selectAll:
            return true
        case .click, .programmatic:
            return false
        }
    }
}
