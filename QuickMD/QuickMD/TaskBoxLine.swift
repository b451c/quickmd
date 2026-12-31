import AppKit

// MARK: - A task box never raises its line (1.17)

/// The tag `MarkdownRenderer.renderItemLine` puts on a task item's box
/// character ("☐", "☑"): what `TaskBoxLine` keeps out of the line's height.
///
/// It reaches the text views and the measurer through
/// `AttributeScopes.DocumentTextAttributes` (`BlockTextConverter`). SwiftUI
/// `Text` (print, PDF) ignores it and needs no such rule: it never let a
/// fallback font's metrics into a line, so print stays as it was.
enum TaskBoxAttribute: AttributedStringKey {
    typealias Value = Bool
    static let name = "qmdTaskBox"
}

extension NSAttributedString.Key {
    /// `TaskBoxAttribute` in an installed string.
    static let taskBox = NSAttributedString.Key(TaskBoxAttribute.name)
}

/// Lays out the line that holds a task box as if the box were not there.
///
/// Most body fonts have no "☐" (the system font has "☑" only), so TextKit
/// draws the box in a fallback font, and TextKit 1 lets the fallback's
/// descender and leading into the line: until 1.17 an item with an unchecked
/// box was 2.17 pt taller than a plain or a checked one at 14 pt with the
/// system font, and with Georgia, Helvetica or Palatino both boxes were.
///
/// The box itself stays the reader's: its glyph, font, size and place are
/// TextKit's own, exactly as before. Only the line fragment that holds a
/// tagged box (`TaskBoxAttribute`) changes: it loses the height the box adds
/// to it, and its baseline moves by what the box moves it (nothing, for every
/// font measured: the box only adds below the baseline). What the box adds
/// is measured by TextKit 1 itself on two one-line probes, the line's runs
/// with and without the box (one character per run): its line height is not
/// a plain function of the font metrics. So a box line is exactly as tall as
/// the same line in a plain item, also when the line holds code, an emoji,
/// CJK or a formula, and the box's ink stays inside it (pinned at every zoom
/// step: `FontTests`). The lines a task's text wraps onto hold no box and
/// keep the plain pitch.
///
/// The same delegate adds a quoted code box's vertical padding to the box's
/// first and last line fragments (`QuotedCodeBox.padding`, 1.17), and keeps
/// a line holding a sub- or superscript (`ScriptAttribute`, 1.18) at the
/// height and baseline of the same line with the scripts on its baseline:
/// TextKit 1 grows a line by what a moved run's font reaches past it, so
/// `x<sup>2</sup>` on the middle line of a paragraph spread its lines apart;
/// the script's ink stays inside the line (`ScriptPlace`'s numbers), as in a
/// well-set book.
///
/// ONE rule for every TextKit stack that lays out document text: a text view
/// (its storage's delegate, `configureForSelfSizing`), a text view's measuring stack
/// (`addMeasuringStack`), the measurer (`BlockHeightMeasurer.laidOut`) and
/// print's line breaks (`PrintedText.windowLines`, as `printRule`) make it
/// their layout manager's delegate, so the measured row is the drawn one (constraint 1) —
/// but only for a string that holds one of its marks (`needsRule`; today a
/// task box or a quote's code box): on any other the
/// rule changes no line, and a delegate costs TextKit a callback per line
/// fragment (cost bisect 2026-11-28: 3 % of a list's measure). A box line's
/// change is cached per runs of metrics (`LineRuns`).
///
/// The window's stacks also give a script's ink room at a text's top
/// (`scriptInkAbove`, 1.18; its bottom: `scriptInkBelow`); print's
/// (`printRule`) do not: paper does not clip a text's ink.
final class TaskBoxLine: NSObject, NSLayoutManagerDelegate, NSTextStorageDelegate, @unchecked Sendable {

    /// The one instance every window stack uses — a text view's, its
    /// measuring stack, the measurer (a layout manager holds its delegate
    /// weakly).
    static let rule = TaskBoxLine(roomForScriptInk: true)

    /// The instance print's stacks use (`PrintedLines.windowLines`,
    /// `TextKitParagraph`, `PrintRhythm`'s ink): the same lines without
    /// room for a script's ink (`scriptInkAbove`, `scriptInkBelow`). Print draws a text's lines unclipped
    /// (`PrintRhythm.segmentClip` lets bare text's ink out, a box's text
    /// sits inside its padding: every foot and accent of a script prints
    /// whole, measured 2026-12-17), so a printed block keeps its height.
    static let printRule = TaskBoxLine(roomForScriptInk: false)

    /// Whether a text's first line gets `scriptInkAbove` (the window's rule).
    private let roomForScriptInk: Bool

    private init(roomForScriptInk: Bool) {
        self.roomForScriptInk = roomForScriptInk
        super.init()
    }

    /// The delegate a stack laying out `string` takes: `rule` when the string
    /// needs it (`needsRule`), none otherwise (the rule would change no line).
    static func rule(for string: NSAttributedString) -> TaskBoxLine? {
        needsRule(string) ? rule : nil
    }

    /// `rule(for:)` for print's stacks: `printRule`.
    static func printRule(for string: NSAttributedString) -> TaskBoxLine? {
        needsRule(string) ? printRule : nil
    }

    /// The marks whose lines this rule changes, one key per mark: a string
    /// that holds none of them lays out without the rule. A mark the rule
    /// learns to handle adds its key here, and nowhere else.
    static let marks: [NSAttributedString.Key] = [
        .taskBox,   // a task item's box (`TaskBoxAttribute`)
        .quotedCode,   // a quote's code box: its vertical padding (`QuotedCodeBox`, 1.17)
        .script,   // a sub- or superscript: the line keeps its pitch (`ScriptRun`, 1.18)
        .keyCap,   // a key: room for its outline at a line's start (`KeyCap.roomAtLineStart`, 1.19)
    ]

    /// THE test of whether a stack laying out `string` needs the line rule:
    /// the string holds one of `marks`. Every stack asks it (`rule(for:)`,
    /// `applyRule(to:)`).
    static func needsRule(_ string: NSAttributedString) -> Bool {
        let whole = NSRange(location: 0, length: string.length)
        guard whole.length > 0 else { return false }
        // One lookup per mark, no block per run: a string without the mark is
        // one run of "none" from its start to its end. (Every string of the
        // document is asked: three walks with a block per run cost a plain
        // 20 000-paragraph document 0.5 % of its opening.)
        return marks.contains { key in
            var none = NSRange(location: 0, length: 0)
            return string.attribute(key, at: 0, longestEffectiveRange: &none, in: whole) != nil
                || NSMaxRange(none) < whole.length
        }
    }

    /// Every stack on `storage` (a text view's display and measuring stacks)
    /// with the delegate its current string needs.
    static func applyRule(to storage: NSTextStorage) {
        let needed = rule(for: storage)
        for layoutManager in storage.layoutManagers where layoutManager.delegate !== needed {
            layoutManager.delegate = needed
        }
    }

    /// A document text view's storage got a new string (`configureForSelfSizing`
    /// makes this its delegate): its stacks take the rule the string needs,
    /// before TextKit lays it out.
    func textStorage(_ textStorage: NSTextStorage, didProcessEditing editedMask: NSTextStorageEditActions,
                     range editedRange: NSRange, changeInLength delta: Int) {
        Self.applyRule(to: textStorage)
    }

    #if DEBUG
    private static let callbackCountLock = NSLock()
    private static var callbacks = 0

    /// Tests: line fragments the rule was asked about so far, process-wide
    /// (a work counter; a stack without a box asks none).
    static var callbacksForTesting: Int {
        callbackCountLock.lock()
        defer { callbackCountLock.unlock() }
        return callbacks
    }
    #endif

    /// What a box adds to its line: to the height, and to the baseline's
    /// distance from the line's top.
    struct Change: Equatable {
        let height: CGFloat
        let baseline: CGFloat

        static let zero = Change(height: 0, baseline: 0)
    }

    func layoutManager(_ layoutManager: NSLayoutManager,
                       shouldSetLineFragmentRect lineFragmentRect: UnsafeMutablePointer<NSRect>,
                       lineFragmentUsedRect: UnsafeMutablePointer<NSRect>,
                       baselineOffset: UnsafeMutablePointer<CGFloat>,
                       in textContainer: NSTextContainer,
                       forGlyphRange glyphRange: NSRange) -> Bool {
        #if DEBUG
        Self.callbackCountLock.lock()
        Self.callbacks += 1
        Self.callbackCountLock.unlock()
        #endif
        guard let storage = layoutManager.textStorage else { return false }
        let line = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        var changed = false
        let box = Self.box(in: storage, line: line)
        // A box line changes for its box whatever else it holds: its scripts
        // count on the text's first line alone (the room below).
        let holdsScript = (box == nil || line.location == 0) && Self.holdsScript(storage, line: line)
        if box != nil || holdsScript {
            let change = change(in: storage, line: line, box: box ?? NSRange(location: NSNotFound, length: 0),
                                lineFragment: lineFragmentRect.pointee, container: textContainer)
            if change.height > 0 {
                lineFragmentRect.pointee.size.height -= change.height
                lineFragmentUsedRect.pointee.size.height -= change.height
                baselineOffset.pointee -= change.baseline
                changed = true
            }
        }
        // A script's ink above the text's top gets its room: the first line
        // moves down by it, its box and baseline as they were — so its own
        // box (a selection's or a Find match's band, a code chip) stays the
        // line's, as the last line's does (`scriptInkAbove`; the room below
        // is the text's height's, `scriptInkBelow`; the text's height reads
        // the used rect's bottom, `TableTextBuilder.textHeight`).
        // A heading row's title (`TitleScriptRoomAttribute`) takes the room
        // of every script in it, read as its copy button's place is
        // (`wholeTextScriptRoom`), wherever the title wraps.
        if roomForScriptInk, line.location == 0, storage.length > 0,
           let room = Self.firstLineScriptRoom(in: storage, line: line, holdsScript: holdsScript, glyphs: glyphRange,
                                               layoutManager: layoutManager, baseline: baselineOffset.pointee) {
            lineFragmentRect.pointee.origin.y += room
            lineFragmentUsedRect.pointee.origin.y += room
            changed = true
        }
        // A line that starts with a key moves right by the key's air: its
        // outline starts where the text does. The breaks are made by then,
        // so no line and no height changes.
        if roomForScriptInk {
            let room = KeyCap.roomAtLineStart(in: storage, line: line, fragment: lineFragmentRect.pointee,
                                              used: lineFragmentUsedRect.pointee)
            if room > 0 {
                lineFragmentRect.pointee.origin.x += room
                lineFragmentRect.pointee.size.width -= room
                lineFragmentUsedRect.pointee.origin.x += room
                lineFragmentUsedRect.pointee.size.width = min(lineFragmentUsedRect.pointee.width,
                                                              lineFragmentRect.pointee.maxX - lineFragmentUsedRect.pointee.minX)
                changed = true
            }
        }
        // The same rule lays out a quoted code box's vertical padding
        // (`QuotedCodeBox`, 1.17) on the box's first and last line
        // fragments: the line grows by it, in its used rect too (what a
        // text's height is measured by), the glyphs moving down by the top
        // padding. Paragraph spacing cannot do it: TextKit drops it before a
        // text's first paragraph and leaves it out of the used rect after
        // its last, where a box may stand.
        if let padding = QuotedCodeBox.padding(in: storage, line: line) {
            lineFragmentRect.pointee.size.height += padding.top + padding.bottom
            lineFragmentUsedRect.pointee.size.height += padding.top + padding.bottom
            baselineOffset.pointee += padding.top
            changed = true
        }
        return changed
    }

    /// The tagged box among `line`'s characters, or nil. An item line holds
    /// one box at most (its last marker), so the first tagged run is it.
    static func box(in storage: NSAttributedString, line: NSRange) -> NSRange? {
        guard line.length > 0, NSMaxRange(line) <= storage.length else { return nil }
        var run = NSRange()
        if storage.attribute(.taskBox, at: line.location, longestEffectiveRange: &run, in: line) != nil {
            return run
        }
        let next = NSMaxRange(run)
        guard next < NSMaxRange(line) else { return nil }
        return storage.attribute(.taskBox, at: next, longestEffectiveRange: &run, in: line) != nil ? run : nil
    }

    // MARK: Room for a script's ink at a text's edges (1.18)
    //
    // The rule keeps a script line at the face's pitch (`change`), so a
    // script's ink may reach past its line: a subscript's g, j, p, q, y or
    // bracket below, a superscript's accent or bracket above. Between two
    // lines of one text that is ink in the line next to it, as in a book. At
    // the text's edge it is past the text view's bounds, which clip it on
    // macOS 13 (every view clips to its bounds there; `clipsToBounds` is
    // macOS 14's), and past its row's, which clip it in every version: in
    // Compact a paragraph's x<sub>j</sub> lost the foot of its j (system
    // face, 100 %: 1.46 pt below the view; Georgia, 300 %: 5.1 pt), and a
    // superscript's Å its ring at a view's top (1.0 pt; Hiragino Sans, 300 %:
    // 9.3 pt), measured 2026-12-17. So a text is taller by exactly the ink
    // that leaves it, for the view and the measurer alike (one rule, one
    // height function): a block with a script grows only where its ink needs
    // it, and the script's size, drop and raise and the lines' pitch stay as
    // they were. Above, the first line moves down (`scriptInkAbove`, its
    // box with it); below, the text's height takes the room after its last
    // line (`scriptInkBelow`), so either line's own box — a selection's or
    // a Find match's band, a code chip — stays the line's.
    //
    // The room above is whole points (`wholeRoom`): TextKit sets a line's
    // baseline on a whole point, and a first line moved by a fraction drew
    // its glyphs off the pixel grid and made a heading's row fractional,
    // shifting every row below it off whole points (measured 2026-12-17).
    // The room below needs no rounding: the text's height is whole points
    // (`TableTextBuilder.textHeight` rounds up).
    //
    // The ink is the glyphs' outlines (`CTFontGetBoundingRectsForGlyphs`) at
    // the run's baseline offset, and `scriptInkMargin` past them; an
    // attachment (a formula) is its line's box already. A table's cell (a
    // text block) has its padding around it and is left alone, as is a text
    // ending in a line break (its empty last line is below).

    /// The room the scripts of `line` (characters of `storage`, the text's
    /// first line, laid out as `glyphs`) need above the line's top, whose
    /// baseline is `baseline` below it: nil when none.
    static func scriptInkAbove(in storage: NSAttributedString, line: NSRange, glyphs: NSRange,
                               layoutManager: NSLayoutManager, baseline: CGFloat) -> CGFloat? {
        guard !inTextBlock(storage, line: line) else { return nil }
        var reach = -CGFloat.greatestFiniteMagnitude
        forEachScriptPiece(in: storage, line: line, glyphs: glyphs, layoutManager: layoutManager) { ink, offset, _ in
            reach = max(reach, offset + ink.maxY)
        }
        let room = wholeRoom(reach + scriptInkMargin - baseline)
        return room > 0 ? room : nil
    }

    /// The room a text's first line takes above it for its scripts' ink: a
    /// heading row's title's (`TitleScriptRoomAttribute`) for every script
    /// in it (`wholeTextScriptRoom`), any other text's for its own line's
    /// (`scriptInkAbove`); nil when none.
    private static func firstLineScriptRoom(in storage: NSAttributedString, line: NSRange, holdsScript: Bool,
                                            glyphs: NSRange, layoutManager: NSLayoutManager,
                                            baseline: CGFloat) -> CGFloat? {
        if storage.attribute(.titleScriptRoom, at: 0, effectiveRange: nil) != nil {
            return wholeTextScriptRoom(of: storage, baseline: baseline)
        }
        guard holdsScript else { return nil }
        return scriptInkAbove(in: storage, line: line, glyphs: glyphs, layoutManager: layoutManager, baseline: baseline)
    }

    /// `room` in whole points, up: what is left over a whole point by less
    /// than `scriptInkTolerance` (float noise between two reads of one
    /// baseline) is not another point — `scriptInkMargin` is still there.
    private static func wholeRoom(_ room: CGFloat) -> CGFloat {
        max(0, (room - scriptInkTolerance).rounded(.up))
    }

    /// Float noise between two reads of one baseline (a layout's, a
    /// title's fonts'): a 64th of a point.
    private static let scriptInkTolerance: CGFloat = 1.0 / 64

    /// The room the scripts of the text laid out by `layoutManager` in
    /// `container` need below its last line's used rect: 0 when none, and
    /// always 0 for a stack without the window's rule (a string without a
    /// mark, print's stacks). Added to the text's height
    /// (`TableTextBuilder.textHeight`) — the view's and the measurer's.
    static func scriptInkBelow(layoutManager: NSLayoutManager, container: NSTextContainer) -> CGFloat {
        guard layoutManager.delegate === rule, let storage = layoutManager.textStorage, storage.length > 0,
              !isNewline(storage.string as NSString, at: storage.length - 1) else { return 0 }
        let glyphCount = layoutManager.numberOfGlyphs
        guard glyphCount > 0 else { return 0 }
        var glyphs = NSRange()
        let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyphCount - 1, effectiveRange: &glyphs)
        let line = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        guard holdsScript(storage, line: line), !inTextBlock(storage, line: line) else { return 0 }
        var lowest = -CGFloat.greatestFiniteMagnitude
        forEachScriptPiece(in: storage, line: line, glyphs: glyphs, layoutManager: layoutManager) { ink, _, first in
            // Where TextKit set the piece: on the line's baseline, moved by its offset.
            lowest = max(lowest, fragment.minY + layoutManager.location(forGlyphAt: first).y - ink.minY)
        }
        let room = lowest + scriptInkMargin - layoutManager.usedRect(for: container).maxY
        return max(0, room)
    }

    /// Where the window's rule sets the first baseline of `string`, whose
    /// first line's own baseline is `baseline`, for its scripts' ink
    /// (`scriptInkAbove`): lower by the room the highest script ink in it
    /// needs, read from the whole string as if on one line (glyphs only, no
    /// layout); `baseline` when no ink needs room. For a heading title's copy
    /// button and fold chevron, which sit on the first baseline
    /// (`BlockLayout.Heading.titleFirstBaseline(of:headerFont:shown:)`).
    static func firstBaselineForScriptInk(of string: NSAttributedString, baseline: CGFloat) -> CGFloat {
        baseline + (wholeTextScriptRoom(of: string, baseline: baseline) ?? 0)
    }

    /// The room `firstBaselineForScriptInk` moves the first baseline by: nil
    /// when none. Also what a heading row's title's first line takes
    /// (`TitleScriptRoomAttribute`): one read, on its own copy of the string
    /// (no layout of the stack being laid out).
    static func wholeTextScriptRoom(of string: NSAttributedString, baseline: CGFloat) -> CGFloat? {
        guard string.length > 0 else { return nil }
        let storage = NSTextStorage(attributedString: string)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let whole = NSRange(location: 0, length: storage.length)
        let glyphs = layoutManager.glyphRange(forCharacterRange: whole, actualCharacterRange: nil)
        var reach: CGFloat?
        forEachScriptPiece(in: storage, line: whole, glyphs: glyphs, layoutManager: layoutManager) { ink, offset, _ in
            reach = max(reach ?? -.greatestFiniteMagnitude, offset + ink.maxY)
        }
        guard let reach else { return nil }
        let room = wholeRoom(reach + scriptInkMargin - baseline)
        return room > 0 ? room : nil
    }

    /// Calls `body` for each run of `line`'s script characters in one font
    /// and baseline offset that draws glyphs: their ink (the union of the
    /// glyphs' outlines, y up from their baseline), the run's baseline
    /// offset and its first drawn glyph.
    private static func forEachScriptPiece(in storage: NSAttributedString, line: NSRange, glyphs: NSRange,
                                           layoutManager: NSLayoutManager,
                                           _ body: (CGRect, CGFloat, Int) -> Void) {
        storage.enumerateAttribute(.script, in: line) { value, run, _ in
            guard value != nil else { return }
            storage.enumerateAttributes(in: run) { attributes, piece, _ in
                guard attributes[.attachment] == nil, let font = attributes[.font] as? NSFont else { return }
                let offset = (attributes[.baselineOffset] as? NSNumber).map { CGFloat($0.doubleValue) } ?? 0
                let pieceGlyphs = NSIntersectionRange(
                    layoutManager.glyphRange(forCharacterRange: piece, actualCharacterRange: nil), glyphs)
                var drawn: [CGGlyph] = []
                var first = -1
                for index in pieceGlyphs.location..<NSMaxRange(pieceGlyphs) {
                    let property = layoutManager.propertyForGlyph(at: index)
                    guard !property.contains(.null), !property.contains(.controlCharacter) else { continue }
                    if first < 0 { first = index }
                    drawn.append(layoutManager.cgGlyph(at: index))
                }
                guard first >= 0 else { return }
                let ink = CTFontGetBoundingRectsForGlyphs(font as CTFont, .horizontal, drawn, nil, drawn.count)
                guard !ink.isNull, !ink.isEmpty else { return }
                body(ink, offset, first)
            }
        }
    }

    /// Whether `line` is in a table's cell (its paragraph has text blocks).
    private static func inTextBlock(_ storage: NSAttributedString, line: NSRange) -> Bool {
        guard line.length > 0, line.location < storage.length else { return false }
        let style = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
        return style?.textBlocks.isEmpty == false
    }

    /// The room a script's ink keeps from a text's edge: half a point.
    /// AppKit draws a line's glyphs on its baseline rounded to the screen's
    /// pixels, up to half a pixel from where TextKit set it; on a 1× screen
    /// an outline touching the edge lost its last row of ink half the time
    /// (an H1's subscript foot, measured 2026-12-17).
    static let scriptInkMargin: CGFloat = 0.5

    /// Whether `line` (characters of `storage`) holds a sub- or superscript
    /// run: one attribute lookup (as `box`).
    static func holdsScript(_ storage: NSAttributedString, line: NSRange) -> Bool {
        guard line.length > 0, NSMaxRange(line) <= storage.length else { return false }
        var run = NSRange()
        if storage.attribute(.script, at: line.location, longestEffectiveRange: &run, in: line) != nil { return true }
        // The stretch without one ends where one starts, or at the line's end.
        return NSMaxRange(run) < NSMaxRange(line)
    }

    /// What the box in `box` (none: `location` NSNotFound) and the moves of
    /// the line's sub- and superscripts add to `line` (characters of
    /// `storage`), laid out on `lineFragment` in `container` (where an
    /// attachment on the line gets its size): the line with them against
    /// the line without the box and with every script on the line's
    /// baseline (its own offset taken off, Settings ▸ Spacing's raise kept).
    /// Cached per `LineRuns`: a document's box and script lines share a
    /// handful.
    func change(in storage: NSAttributedString, line: NSRange, box: NSRange,
                lineFragment: NSRect, container: NSTextContainer?) -> Change {
        let text = storage.string as NSString
        let (runs, starts) = Self.lineRuns(of: storage, text: text, line: line, box: box,
                                           lineFragment: lineFragment, container: container)
        // The box shares its font with the text (the system font has "☑"):
        // it adds nothing; neither does a line with no script on it.
        guard runs.box >= 0 || runs.runs.contains(where: { $0.script != nil }) else { return .zero }
        if let known = cache.change(for: runs) { return known }
        let with = NSMutableAttributedString(), without = NSMutableAttributedString()
        for (index, run) in runs.runs.enumerated() {
            let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: starts[index]))
            let piece = run.probe(character)
            with.append(piece)
            if index != runs.box { without.append(run.script == nil ? piece : run.onBaseline.probe(character)) }
        }
        if runs.minimumHeight > 0 {
            // Both probes at the line's minimum height: what the box adds is
            // what it adds to THAT line — nothing while the line is taller
            // than the box's own (Settings ▸ Spacing, `BodyLeading`).
            let style = NSMutableParagraphStyle()
            style.minimumLineHeight = runs.minimumHeight
            for probe in [with, without] where probe.length > 0 {
                probe.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: probe.length))
            }
        }
        let change = Self.measured((with, without))
        cache.store(change, for: runs)
        return change
    }

    /// What one run brings to a line's height: its font, a baseline offset,
    /// a superscript, the box an attachment is laid out in. Values only, so
    /// the cache keeps no document object (a formula) alive.
    private struct RunMetrics: Hashable {
        var font: NSFont?
        var baselineOffset: CGFloat?
        var superscript: Int?
        var attachment: AttachmentBox?
        /// A sub- or superscript's own offset (`ScriptRun`), part of
        /// `baselineOffset`.
        var script: ScriptRun?

        /// The run with its script's move taken off: on the line's baseline.
        var onBaseline: RunMetrics {
            var metrics = self
            if let script {
                let rest = (baselineOffset ?? 0) - script.offset
                metrics.baselineOffset = rest == 0 ? nil : rest
                metrics.script = nil
            }
            return metrics
        }

        /// `character` (the run's first) with these metrics; an attachment
        /// is a stand-in laid out in the same box.
        func probe(_ character: String) -> NSAttributedString {
            var attributes: [NSAttributedString.Key: Any] = [:]
            if let font { attributes[.font] = font }
            if let baselineOffset { attributes[.baselineOffset] = baselineOffset }
            if let superscript { attributes[.superscript] = superscript }
            if let attachment { attributes[.attachment] = StandInAttachment(attachment.rect) }
            // The mark too: the probe's baseline is read past the script's own move (`lineBaseline`).
            if let script { attributes[.script] = script }
            return NSAttributedString(string: character, attributes: attributes)
        }
    }

    /// An attachment's laid-out box (`attachmentBounds`).
    private struct AttachmentBox: Hashable {
        let x, y, width, height: CGFloat

        init(_ rect: CGRect) { (x, y, width, height) = (rect.minX, rect.minY, rect.width, rect.height) }

        var rect: CGRect { CGRect(x: x, y: y, width: width, height: height) }
    }

    /// Lays out in a fixed box: an attachment of the line, in a probe.
    private final class StandInAttachment: NSTextAttachment {
        private let box: CGRect

        init(_ box: CGRect) {
            self.box = box
            super.init(data: nil, ofType: nil)
            if box.width > 0, box.height > 0 { image = NSImage(size: box.size) }
        }

        required init?(coder: NSCoder) { nil }

        override func attachmentBounds(for textContainer: NSTextContainer?, proposedLineFragment lineFrag: CGRect,
                                       glyphPosition position: CGPoint, characterIndex charIndex: Int) -> CGRect {
            box
        }
    }

    /// A line, as far as its height goes: its runs' metrics in order (one
    /// per run of equal metrics), which of them is the box's (-1: the box's
    /// font is the text's too) and its paragraph's minimum line height (0:
    /// none; the spacing's line, `BodyLeading`). The cache's key.
    private struct LineRuns: Hashable {
        let runs: [RunMetrics]
        let box: Int
        var minimumHeight: CGFloat = 0
    }

    /// `line`'s `LineRuns` and where each run starts. A line of fonts alone
    /// (nearly every one) is read run of font by run of font; one with an
    /// attachment, a baseline offset or a superscript run by run, an
    /// attachment's box asked of the attachment as TextKit asks it. The
    /// paragraph's end is left out: TextKit does not count its font in the
    /// line (measured: an item's trailing "\n" has none of its own).
    private static func lineRuns(of storage: NSAttributedString, text: NSString, line: NSRange, box: NSRange,
                                 lineFragment: NSRect, container: NSTextContainer?) -> (LineRuns, [Int]) {
        var runs: [RunMetrics] = [], starts: [Int] = [], boxIndex = -1
        let fontsAlone = [NSAttributedString.Key.attachment, .baselineOffset, .superscript].allSatisfy { key in
            var run = NSRange()
            return storage.attribute(key, at: line.location, longestEffectiveRange: &run, in: line) == nil
                && NSMaxRange(run) >= NSMaxRange(line)
        }
        if fontsAlone {
            var location = line.location
            while location < NSMaxRange(line) {
                var run = NSRange()
                let font = storage.attribute(.font, at: location, longestEffectiveRange: &run, in: line) as? NSFont
                location = NSMaxRange(run)
                guard !isNewline(text, at: run.location) else { continue }
                if run == box { boxIndex = runs.count }
                runs.append(RunMetrics(font: font))
                starts.append(run.location)
            }
        } else {
            storage.enumerateAttributes(in: line, options: []) { attributes, range, _ in
                guard !isNewline(text, at: range.location) else { return }
                var metrics = RunMetrics(font: attributes[.font] as? NSFont)
                metrics.baselineOffset = (attributes[.baselineOffset] as? NSNumber).map { CGFloat($0.doubleValue) }
                metrics.superscript = (attributes[.superscript] as? NSNumber)?.intValue
                metrics.script = attributes[.script] as? ScriptRun
                if let attachment = attributes[.attachment] as? NSTextAttachment {
                    metrics.attachment = AttachmentBox(attachment.attachmentBounds(
                        for: container, proposedLineFragment: lineFragment, glyphPosition: .zero,
                        characterIndex: range.location))
                }
                let isBox = NSIntersectionRange(range, box).length > 0
                // A change of colour, link or the like adds nothing.
                if !isBox, boxIndex != runs.count - 1, metrics == runs.last { return }
                if isBox { boxIndex = runs.count }
                runs.append(metrics)
                starts.append(range.location)
            }
        }
        let style = storage.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
        return (LineRuns(runs: runs, box: boxIndex, minimumHeight: style?.minimumLineHeight ?? 0), starts)
    }

    private static func isNewline(_ text: NSString, at index: Int) -> Bool {
        guard let scalar = Unicode.Scalar(text.character(at: index)) else { return false }
        return CharacterSet.newlines.contains(scalar)
    }

    /// The difference between the probes' lines. A line of nothing but the
    /// box has no line to compare with (an item's markers always put a space
    /// after it): nothing changes.
    private static func measured(_ probes: (with: NSAttributedString, without: NSAttributedString)) -> Change {
        guard probes.without.length > 0 else { return .zero }
        let full = lineBox(of: probes.with), bare = lineBox(of: probes.without)
        return Change(height: full.height - bare.height, baseline: full.baseline - bare.baseline)
    }

    /// The height of the one line TextKit 1 lays `probe` out in, and its
    /// baseline's distance from that line's top. A private stack: safe off
    /// the main thread, where the measurer runs.
    private static func lineBox(of probe: NSAttributedString) -> (height: CGFloat, baseline: CGFloat) {
        #if DEBUG
        countProbe()
        #endif
        return autoreleasepool {
            guard probe.length > 0 else { return (0, 0) }
            let storage = NSTextStorage(attributedString: probe)
            let layoutManager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: 100_000, height: CGFloat.greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            guard layoutManager.numberOfGlyphs > 0 else { return (0, 0) }
            return (layoutManager.lineFragmentUsedRect(forGlyphAt: 0, effectiveRange: nil).height,
                    layoutManager.lineBaseline(atGlyph: 0))
        }
    }

    #if DEBUG
    private static let probeCountLock = NSLock()
    private static var probesLaidOut = 0

    private static func countProbe() {
        probeCountLock.lock()
        probesLaidOut += 1
        probeCountLock.unlock()
    }

    /// Tests: probes laid out so far, process-wide (a work counter: one
    /// TextKit stack each).
    static var probesLaidOutForTesting: Int {
        probeCountLock.lock()
        defer { probeCountLock.unlock() }
        return probesLaidOut
    }
    #endif

    // MARK: Cache

    private let cache = ChangeCache()

    /// One measurement per distinct `LineRuns` (a handful in a document:
    /// the body font and the box, a code, emoji or formula run now and then,
    /// per size), lock-guarded: the measurer runs off the main thread.
    /// Dropped wholesale past `limit`.
    private final class ChangeCache: @unchecked Sendable {
        static let limit = 512
        private let lock = NSLock()
        private var changes: [LineRuns: Change] = [:]

        func change(for runs: LineRuns) -> Change? {
            lock.lock()
            defer { lock.unlock() }
            return changes[runs]
        }

        func store(_ change: Change, for runs: LineRuns) {
            lock.lock()
            defer { lock.unlock() }
            if changes.count >= Self.limit { changes.removeAll() }
            changes[runs] = change
        }
    }
}
