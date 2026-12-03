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
/// The fill order, bottom to top: the selection (the view's
/// `drawBackground(in:)`), a chip (selection clipped out), a search match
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
        return Self.leavingOut(itemGaps(forGlyphRange: glyphs, originY: origin.y), of: rects)
    }

    /// The item gaps among the lines of `glyphs` (Settings ▸ Spacing ▸
    /// Comfortable: the space above a list item, its `paragraphSpacingBefore`,
    /// `BodyLeading`), as vertical spans moved by `originY`. AppKit's rects
    /// of a selection that runs over several lines take each line's whole
    /// fragment, that space included (measured: 23 pt for a 19.5 pt item
    /// line under a 3.5 pt gap); the selection leaves it out, as it leaves
    /// out the space between two blocks, so every selected line is its line
    /// box with its glyphs in the middle. Only a line whose style has a
    /// minimum height — a Comfortable body line — is asked: compact text (a
    /// display formula's own paragraph spacing too) keeps AppKit's rects.
    private func itemGaps(forGlyphRange glyphs: NSRange, originY: CGFloat) -> [ClosedRange<CGFloat>] {
        guard let storage = textStorage, glyphs.length > 0 else { return [] }
        var gaps: [ClosedRange<CGFloat>] = []
        enumerateLineFragments(forGlyphRange: glyphs) { fragment, used, _, line, _ in
            guard used.minY > fragment.minY else { return }
            let character = self.characterIndexForGlyph(at: line.location)
            guard character < storage.length,
                  let style = storage.attribute(.paragraphStyle, at: character, effectiveRange: nil) as? NSParagraphStyle,
                  style.minimumLineHeight > 0, style.paragraphSpacingBefore > 0 else { return }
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

    /// Paints the selection under the text. Call from `drawBackground(in:)`.
    func drawSelection(in dirtyRect: NSRect, of textView: NSTextView) {
        let rects = selectionRects(in: textView).filter { $0.intersects(dirtyRect) }
        guard !rects.isEmpty else { return }
        Self.selectionColor(for: textView).setFill()
        for rect in rects { rect.fill(using: .sourceOver) }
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
    /// a wrapped `code` chip and a wrapped search match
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
    /// every background (the selection, a chip, a search match).
    override func drawGlyphs(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        if let mark = landingMark {
            mark.color.setFill()
            for rect in landingMarkRects(origin: origin, within: glyphsToShow) { rect.fill(using: .sourceOver) }
        }
        super.drawGlyphs(forGlyphRange: glyphsToShow, at: origin)
        FittingMathAttachment.drawLinkUnderlines(of: self, forGlyphRange: glyphsToShow, at: origin)
    }

    /// The underline of a raised run (Settings ▸ Spacing ▸ Comfortable:
    /// every run of a body line carries `.baselineOffset`, half the extra in
    /// half points, `BodyLeading`). AppKit moves the glyphs by the exact
    /// offset but rounds the underline its own way, so under raised text it
    /// can land a device pixel off where it sits under unraised text
    /// (measured on macOS 27: at 2× a 1.5 pt raise put it in the glyphs'
    /// bottom pixel row; at 1× and 125 % — a 2 pt raise on a 24.5 pt pitch —
    /// on every other line, the one whose baseline falls on a half pixel).
    /// The value AppKit is handed is moved by `underlineShift`, found on a
    /// rebuilt copy of this line (font, raise, line height and depth, screen
    /// scale, pixel phase), so the glyphs and the underline keep the free pixel rows they
    /// have in Compact on every line and at every zoom — and a linked
    /// formula's underline (`FittingMathAttachment.drawLinkUnderlines`) takes
    /// the same correction and stays on the text's. Unraised text (Compact
    /// has no `.baselineOffset` at all) passes unchanged. Drawing only:
    /// layout, and so the measurer, never sees it.
    override func drawUnderline(forGlyphRange glyphRange: NSRange, underlineType: NSUnderlineStyle,
                                baselineOffset: CGFloat, lineFragmentRect: NSRect,
                                lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
        var lineBaseline = baselineOffset
        if let storage = textStorage, glyphRange.length > 0 {
            let character = characterIndexForGlyph(at: glyphRange.location)
            if character < storage.length,
               let raise = storage.attribute(.baselineOffset, at: character, effectiveRange: nil) as? NSNumber,
               raise.doubleValue != 0,
               let font = storage.attribute(.font, at: character, effectiveRange: nil) as? NSFont {
                lineBaseline += Self.underlineShift(
                    font: font, raise: CGFloat(raise.doubleValue), baselineOffset: baselineOffset,
                    lineFragment: lineFragmentRect.offsetBy(dx: containerOrigin.x, dy: containerOrigin.y))
            }
        }
        super.drawUnderline(forGlyphRange: glyphRange, underlineType: underlineType, baselineOffset: lineBaseline,
                            lineFragmentRect: lineFragmentRect, lineFragmentGlyphRange: lineFragmentGlyphRange,
                            containerOrigin: containerOrigin)
    }

    /// What to add to the `baselineOffset` AppKit's `drawUnderline` gets for
    /// a run of `font` raised by `raise` on a line `lineFragment` (in the
    /// current context's user space) whose baseline lies `baselineOffset`
    /// above its bottom. The scale and the pixel phase are read from the
    /// context, so a window moved between a 1× and a 2× screen draws each
    /// with its own; layout never changes. Found by RESULT, not from a model
    /// of AppKit's rounding (its answer depends on fractions of what it is
    /// handed, not monotonically). Kept per key — a handful in a session —
    /// and dropped wholesale past 64; drawing runs on the main thread only,
    /// so does this cache.
    static func underlineShift(font: NSFont, raise: CGFloat, baselineOffset: CGFloat, lineFragment: NSRect,
                               in context: CGContext? = NSGraphicsContext.current?.cgContext) -> CGFloat {
        guard let context else { return 0 }
        let toDevice = context.userSpaceToDeviceSpaceTransform
        let drawn = lineFragment.maxY - baselineOffset - raise
        let device = CGPoint(x: lineFragment.minX, y: drawn).applying(toDevice)
        let key = UnderlineCalibration.Key(
            font: font, raise: raise, scale: max(1, abs(toDevice.d)),
            phase: UnderlineCalibration.sixteenths(of: -device.y),
            baselineOffset: UnderlineCalibration.sixtyFourths(baselineOffset),
            height: UnderlineCalibration.sixtyFourths(lineFragment.height))
        if let known = UnderlineCalibration.shifts[key] { return known }
        if UnderlineCalibration.shifts.count >= 64 { UnderlineCalibration.shifts.removeAll() }
        let found = UnderlineCalibration.shift(for: key)
        UnderlineCalibration.shifts[key] = found
        return found
    }

    /// What `underlineShift` measures, and AppKit's underline with the value
    /// it is handed moved by `shift` (also the layout manager of a linked
    /// formula's underline, `UnderlineScratch` in BlockHeightMeasurer.swift,
    /// so it takes the text's correction). A run of "l" (flat stems that end
    /// on the baseline) in the key's font and raise, on a rebuilt copy of
    /// the view's line, is drawn by AppKit at the key's scale with its
    /// baseline on the key's pixel phase. The target is
    /// unraised text on its own line at phase 0 — Compact: as many free pixel
    /// rows between the glyphs' bottom and the underline. The first
    /// candidate that keeps them wins; when none does, the one that comes
    /// closest; 0 (AppKit's own drawing) when nothing could be drawn.
    final class UnderlineCalibration: NSLayoutManager {
        struct Key: Hashable {
            let font: NSFont
            let raise: CGFloat
            let scale: CGFloat
            /// The drawn baseline's place inside its device pixel row.
            let phase: Int
            let baselineOffset: Int
            let height: Int
        }

        static var shifts: [Key: CGFloat] = [:]
        /// Values AppKit reads mostly by their fraction, a quarter point
        /// apart; -0.5 for the fonts whose answer is not periodic (Georgia,
        /// Baskerville, Gill Sans at 70 %: rev-s, 12 families × 11 zooms).
        static let candidates: [CGFloat] = [0, 0.5, -0.5, 0.25, 0.75]
        var shift: CGFloat = 0

        static func sixteenths(of value: CGFloat) -> Int {
            Int(((value - value.rounded(.down)) * 16).rounded()) % 16
        }

        static func sixtyFourths(_ value: CGFloat) -> Int { Int((value * 64).rounded()) }

        override func drawUnderline(forGlyphRange glyphRange: NSRange, underlineType: NSUnderlineStyle,
                                    baselineOffset: CGFloat, lineFragmentRect: NSRect,
                                    lineFragmentGlyphRange: NSRange, containerOrigin: NSPoint) {
            super.drawUnderline(forGlyphRange: glyphRange, underlineType: underlineType,
                                baselineOffset: baselineOffset + shift, lineFragmentRect: lineFragmentRect,
                                lineFragmentGlyphRange: lineFragmentGlyphRange, containerOrigin: containerOrigin)
        }

        static func shift(for key: Key) -> CGFloat {
            guard let target = freeRows(key.font, raise: 0, scale: key.scale, phase: 0, line: nil, shift: 0)
            else { return 0 }
            let line = (baselineOffset: CGFloat(key.baselineOffset) / 64, height: CGFloat(key.height) / 64)
            var closest: (shift: CGFloat, miss: Int)?
            for shift in candidates {
                guard let rows = freeRows(key.font, raise: key.raise, scale: key.scale, phase: key.phase, line: line,
                                          shift: shift) else { continue }
                if rows == target { return shift }
                if abs(rows - target) < closest?.miss ?? .max { closest = (shift, abs(rows - target)) }
            }
            return closest?.shift ?? 0
        }

        /// The free pixel rows between the bottom of underlined "llllllll"
        /// and its underline, drawn by AppKit (with `shift`) flipped, as a
        /// text view draws, at `scale` with the drawn baseline on `phase`
        /// (sixteenths of a pixel). `line`: the view's line rebuilt — as
        /// tall (a minimum line height) and with as much below the baseline
        /// (an empty attachment that deep, as a formula reaches); nil: the
        /// run's own line. Nil: not drawn, or the line could not be rebuilt.
        private static func freeRows(_ font: NSFont, raise: CGFloat, scale: CGFloat, phase: Int,
                                     line wanted: (baselineOffset: CGFloat, height: CGFloat)?,
                                     shift: CGFloat) -> Int? {
            var depth: CGFloat = 0
            for _ in 0..<3 {
                let storage = NSTextStorage()
                if wanted != nil {
                    let anchor = NSTextAttachment()
                    anchor.bounds = CGRect(x: 0, y: -depth, width: 0.01, height: 0.01)
                    storage.append(NSAttributedString(attachment: anchor))
                }
                let first = storage.length
                storage.append(NSAttributedString(string: String(repeating: "l", count: 8), attributes: [
                    .font: font, .foregroundColor: NSColor.black, .underlineStyle: NSUnderlineStyle.single.rawValue,
                ]))
                let whole = NSRange(location: 0, length: storage.length)
                if raise != 0 { storage.addAttribute(.baselineOffset, value: raise, range: whole) }
                if let style = wanted.map({ wanted -> NSParagraphStyle in
                    let style = NSMutableParagraphStyle()
                    style.minimumLineHeight = wanted.height
                    return style
                }) { storage.addAttribute(.paragraphStyle, value: style, range: whole) }
                let layoutManager = UnderlineCalibration()
                layoutManager.shift = shift
                let container = NSTextContainer(size: NSSize(width: 1_000, height: 1_000))
                container.lineFragmentPadding = 0
                layoutManager.addTextContainer(container)
                storage.addLayoutManager(layoutManager)
                layoutManager.ensureLayout(for: container)
                let glyph = layoutManager.glyphIndexForCharacter(at: first)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                // The drawn baseline (a glyph's location includes its raise).
                let baseline = fragment.minY + layoutManager.location(forGlyphAt: glyph).y
                if let wanted {
                    let below = fragment.maxY - (baseline + raise)
                    if abs(below - wanted.baselineOffset) > 1.0 / 64 || abs(fragment.height - wanted.height) > 1.0 / 64 {
                        // Reach deeper (or less deep) by what is missing.
                        depth = max(0, depth + wanted.baselineOffset - below)
                        continue
                    }
                }
                let run = layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 8), in: container)
                return draw(layoutManager, baseline: baseline, lineHeight: fragment.height, run: run, scale: scale,
                            phase: phase)
            }
            return nil
        }

        /// Draws `layoutManager`'s text with its baseline on `phase` and
        /// counts the free rows under the glyphs of `run`.
        private static func draw(_ layoutManager: NSLayoutManager, baseline: CGFloat, lineHeight: CGFloat,
                                 run: CGRect, scale: CGFloat, phase: Int) -> Int? {
            let row = baseline * scale
            var lift = (CGFloat(phase) / 16 - (row - row.rounded(.down))) / scale
            if lift < 0 { lift += 1 / scale }
            let size = NSSize(width: ceil(run.maxX) + 4, height: ceil(lineHeight + lift) + 8)
            let pixels = (Int(size.width * scale), Int((size.height * scale).rounded(.up)))
            guard run.width > 0,
                  let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels.0, pixelsHigh: pixels.1,
                                                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
                                                isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0,
                                                bitsPerPixel: 0),
                  let bitmapContext = NSGraphicsContext(bitmapImageRep: bitmap) else { return nil }
            // Flipped, as a text view draws: AppKit's rounding follows it.
            let cgContext = bitmapContext.cgContext
            cgContext.scaleBy(x: scale, y: scale)
            cgContext.translateBy(x: 0, y: CGFloat(pixels.1) / scale)
            cgContext.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: cgContext, flipped: true)
            layoutManager.drawGlyphs(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs),
                                     at: NSPoint(x: 2, y: 4 + lift))
            NSGraphicsContext.restoreGraphicsState()
            // Rows: the underline covers the run's whole width; the stems a
            // part of it.
            let columns = Int((2 + run.minX) * scale)..<Int((2 + run.maxX) * scale)
            let cover: [Double] = (0..<bitmap.pixelsHigh).map { y in
                columns.reduce(0.0) { $0 + Double(bitmap.colorAt(x: $1, y: y)?.alphaComponent ?? 0) }
                    / Double(columns.count)
            }
            guard let underline = cover.lastIndex(where: { $0 > 0.85 }).map({ last in
                (cover[..<last].lastIndex { $0 <= 0.85 } ?? -1) + 1
            }), let ink = cover[..<underline].lastIndex(where: { $0 > 0.05 }) else { return nil }
            return underline - ink - 1
        }
    }

    /// Where `drawBackground(forGlyphRange:at:)` draws the container: the
    /// rects `fillBackgroundRectArray` receives are container rects moved by
    /// it, and so must be the ones `wrappedBackgroundRects` makes.
    private var backgroundOrigin: NSPoint = .zero

    override func drawBackground(forGlyphRange glyphsToShow: NSRange, at origin: NSPoint) {
        backgroundOrigin = origin
        super.drawBackground(forGlyphRange: glyphsToShow, at: origin)
    }

    /// A background run that wraps — an inline `code` chip (the text's
    /// `.backgroundColor`) or a search match (the find bar's TEMPORARY
    /// `.backgroundColor`, the focused match's orange too): AppKit computes
    /// its rects as it computes a SELECTION's, so every line but the last
    /// runs on to the container's right edge and every line but the first
    /// starts at its left edge, under a list item's hang (T5g, since 1.11;
    /// S1 for matches). Here each line fragment gets the rects of the run's
    /// glyphs on that line alone (`lineGlyphRects`) — exactly what AppKit
    /// fills for a run that fits on one line, which is left as AppKit draws
    /// it (one rect, never asked here). A space the line ends with is a
    /// glyph of the run and stays covered, as print (SwiftUI `Text`) covers
    /// it. A line break (`MarkdownRenderer.lineBreak`) the line ends with is
    /// NOT: a search match may run across a `<br>` (B7), and AppKit's rect
    /// for the break runs on to the right edge, as a selected line end's
    /// does — so a run on one line that ends with a break is asked here too,
    /// and a run that is nothing but a break draws nothing.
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

    /// `MarkdownRenderer.lineBreak` as the one UTF-16 unit it is.
    private static let lineBreakUnit = (MarkdownRenderer.lineBreak as NSString).character(at: 0)

    /// Whether the run `charRange` ends with a line break: AppKit's single
    /// rect for it would run to the right edge (see `wrappedBackgroundRects`).
    private func endsWithLineBreak(_ charRange: NSRange) -> Bool {
        guard charRange.length > 0, let storage = textStorage, NSMaxRange(charRange) <= storage.length else {
            return false
        }
        return (storage.string as NSString).character(at: NSMaxRange(charRange) - 1) == Self.lineBreakUnit
    }

    override func fillBackgroundRectArray(_ rectArray: UnsafePointer<NSRect>, count rectCount: Int,
                                          forCharacterRange charRange: NSRange, color: NSColor) {
        // A run on one line is ONE rect: AppKit's own, untouched — unless it
        // ends with a line break, whose rect runs to the right edge.
        if rectCount > 1 || endsWithLineBreak(charRange),
           let rects = wrappedBackgroundRects(forCharacterRange: charRange, origin: backgroundOrigin) {
            rects.withUnsafeBufferPointer { buffer in
                guard let first = buffer.baseAddress else { return }
                fillOutsideSelection(first, count: buffer.count, forCharacterRange: charRange, color: color)
            }
            return
        }
        fillOutsideSelection(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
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
        for rect in selected { outside.appendRect(rect) }
        outside.windingRule = .evenOdd
        outside.addClip()
        super.fillBackgroundRectArray(rectArray, count: rectCount, forCharacterRange: charRange, color: color)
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
    private static func removeLineSpacing(from text: NSMutableAttributedString) {
        let full = NSRange(location: 0, length: text.length)
        text.removeAttribute(.baselineOffset, range: full)
        text.enumerateAttribute(.paragraphStyle, in: full) { value, range, _ in
            guard let style = value as? NSParagraphStyle,
                  style.minimumLineHeight > 0 || style.paragraphSpacingBefore > 0,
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

    private static func attributed(for piece: SelectionPiece) -> NSAttributedString {
        switch piece {
        case .text(let text):
            let cleaned = replacingAttachments(in: text)
            holdEmptyLines(cleaned)
            // A note's ↩ is the view's way back, not the note's text (v1.17).
            FootnoteLinks.removeBackLinks(from: cleaned)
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
    /// `trimBlankLines`; a line of no-break spaces is text and stays.
    private static func emptyWhitespaceLines(_ text: NSMutableAttributedString) {
        guard let whitespaceLine else { return }
        let matches = whitespaceLine.matches(in: text.string, range: NSRange(location: 0, length: text.length))
        for match in matches.reversed() {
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
    private static func collapseBlankLineRuns(_ text: NSMutableAttributedString) {
        guard let blankLineRun else { return }
        let matches = blankLineRun.matches(in: text.string, range: NSRange(location: 0, length: text.length))
        for match in matches.reversed() {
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
