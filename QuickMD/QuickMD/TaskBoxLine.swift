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
/// print's line breaks (`PrintedText.windowLines`) make it their layout
/// manager's delegate, so the measured row is the drawn one (constraint 1) —
/// but only for a string that holds one of its marks (`needsRule`; today a
/// task box or a quote's code box): on any other the
/// rule changes no line, and a delegate costs TextKit a callback per line
/// fragment (cost bisect 2026-11-28: 3 % of a list's measure). A box line's
/// change is cached per runs of metrics (`LineRuns`).
final class TaskBoxLine: NSObject, NSLayoutManagerDelegate, NSTextStorageDelegate, @unchecked Sendable {

    /// The one instance every stack uses (a layout manager holds its
    /// delegate weakly).
    static let rule = TaskBoxLine()

    /// The delegate a stack laying out `string` takes: `rule` when the string
    /// needs it (`needsRule`), none otherwise (the rule would change no line).
    static func rule(for string: NSAttributedString) -> TaskBoxLine? {
        needsRule(string) ? rule : nil
    }

    /// The marks whose lines this rule changes, one key per mark: a string
    /// that holds none of them lays out without the rule. A mark the rule
    /// learns to handle adds its key here, and nowhere else.
    static let marks: [NSAttributedString.Key] = [
        .taskBox,   // a task item's box (`TaskBoxAttribute`)
        .quotedCode,   // a quote's code box: its vertical padding (`QuotedCodeBox`, 1.17)
        .script,   // a sub- or superscript: the line keeps its pitch (`ScriptRun`, 1.18)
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
        if box != nil || Self.holdsScript(storage, line: line) {
            let change = change(in: storage, line: line, box: box ?? NSRange(location: NSNotFound, length: 0),
                                lineFragment: lineFragmentRect.pointee, container: textContainer)
            if change.height > 0 {
                lineFragmentRect.pointee.size.height -= change.height
                lineFragmentUsedRect.pointee.size.height -= change.height
                baselineOffset.pointee -= change.baseline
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
