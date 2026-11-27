import AppKit

// MARK: - A task box never raises its line (T5h, 1.17)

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

extension AttributeScopes {
    /// What a document text view's string carries: AppKit's attributes and
    /// the task box's tag. `NSAttributedString(_, including: \.appKit)` drops
    /// every key outside the AppKit scope, the tag included.
    struct DocumentTextAttributes: AttributeScope {
        let taskBox: TaskBoxAttribute
        let appKit: AttributeScopes.AppKitAttributes
    }

    var documentText: DocumentTextAttributes.Type { DocumentTextAttributes.self }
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
/// is measured by TextKit 1 itself on two one-line probes, the line's fonts
/// with and without the box (one character per run): its line height is not
/// a plain function of the font metrics. So a box line is exactly as tall as
/// the same line in a plain item, also when the line holds code, an emoji,
/// CJK or a formula, and the box's ink stays inside it (pinned at every zoom
/// step: `FontTests`). The lines a task's text wraps onto hold no box and
/// keep the plain pitch.
///
/// ONE rule for every TextKit stack that lays out document text: a text view
/// (`configureForSelfSizing`), a text view's measuring layout manager
/// (`SelfSizingTextView`) and the measurer (`BlockHeightMeasurer.laidOut`)
/// make it their layout manager's delegate, so the measured row is the drawn
/// one (constraint 1). A line without a tag costs two attribute lookups;
/// a box line's change is cached per run of fonts (`FontRuns`).
final class TaskBoxLine: NSObject, NSLayoutManagerDelegate, @unchecked Sendable {

    /// The one instance every stack uses (a layout manager holds its
    /// delegate weakly).
    static let rule = TaskBoxLine()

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
        guard let storage = layoutManager.textStorage else { return false }
        let line = layoutManager.characterRange(forGlyphRange: glyphRange, actualGlyphRange: nil)
        guard let box = Self.box(in: storage, line: line) else { return false }
        let change = change(in: storage, line: line, box: box)
        guard change.height > 0 else { return false }
        lineFragmentRect.pointee.size.height -= change.height
        lineFragmentUsedRect.pointee.size.height -= change.height
        baselineOffset.pointee -= change.baseline
        return true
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

    /// What the box in `box` adds to `line` (characters of `storage`).
    func change(in storage: NSAttributedString, line: NSRange, box: NSRange) -> Change {
        let text = storage.string as NSString
        guard let (runs, starts) = Self.fontRuns(of: storage, text: text, line: line, box: box) else {
            // A formula, a footnote mark or a raised run on the line: measured
            // every time (the cache must not keep a document's formulas alive).
            return Self.measured(Self.probes(of: storage, text: text, line: line, box: box))
        }
        // The box shares its font with the text (the system font has "☑"):
        // it adds nothing.
        guard runs.box >= 0 else { return .zero }
        if let known = cache.change(for: runs) { return known }
        let with = NSMutableAttributedString(), without = NSMutableAttributedString()
        for (index, font) in runs.fonts.enumerated() {
            let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: starts[index]))
            let piece = NSAttributedString(string: character, attributes: [.font: font])
            with.append(piece)
            if index != runs.box { without.append(piece) }
        }
        let change = Self.measured((with, without))
        cache.store(change, for: runs)
        return change
    }

    /// A line of plain text, as far as its height goes: its fonts run by run
    /// (one per run of one font, in order) and which of them is the box's (-1:
    /// the box's font is the text's too). The cache's key.
    private struct FontRuns: Hashable {
        let fonts: [NSFont]
        let box: Int
    }

    /// `line`'s `FontRuns` and where each run starts, or nil when anything
    /// but fonts moves the line too (an attachment, a baseline offset, a
    /// superscript). The paragraph's end is left out: TextKit does not count
    /// its font in the line (measured: an item's trailing "\n" has none of its
    /// own).
    private static func fontRuns(of storage: NSAttributedString, text: NSString, line: NSRange, box: NSRange)
        -> (FontRuns, [Int])? {
        for key in [NSAttributedString.Key.attachment, .baselineOffset, .superscript] {
            var run = NSRange()
            if storage.attribute(key, at: line.location, longestEffectiveRange: &run, in: line) != nil
                || NSMaxRange(run) < NSMaxRange(line) { return nil }
        }
        var fonts: [NSFont] = [], starts: [Int] = [], boxIndex = -1
        var location = line.location
        while location < NSMaxRange(line) {
            var run = NSRange()
            let font = storage.attribute(.font, at: location, longestEffectiveRange: &run, in: line) as? NSFont
            location = NSMaxRange(run)
            guard !isNewline(text, at: run.location) else { continue }
            guard let font else { return nil }
            if run == box { boxIndex = fonts.count }
            fonts.append(font)
            starts.append(run.location)
        }
        return (FontRuns(fonts: fonts, box: boxIndex), starts)
    }

    /// The probes for a line `fontRuns` cannot describe: one character per
    /// run of distinct metric attributes (the run's first, so a fallback
    /// font keeps a character it has), with and without the box's run.
    private static func probes(of storage: NSAttributedString, text: NSString, line: NSRange, box: NSRange)
        -> (with: NSAttributedString, without: NSAttributedString) {
        let with = NSMutableAttributedString(), without = NSMutableAttributedString()
        // A run whose metrics equal the previous one's in the same probe
        // (a change of colour, link or the like) adds nothing to it.
        var lastWith: [NSAttributedString.Key: NSObject]?, lastWithout: [NSAttributedString.Key: NSObject]?
        storage.enumerateAttributes(in: line, options: []) { attributes, range, _ in
            guard !isNewline(text, at: range.location) else { return }
            var metrics: [NSAttributedString.Key: NSObject] = [:]
            for key in metricKeys { if let value = attributes[key] as? NSObject { metrics[key] = value } }
            let isBox = NSIntersectionRange(range, box).length > 0
            let intoWith = isBox || metrics != lastWith, intoWithout = !isBox && metrics != lastWithout
            guard intoWith || intoWithout else { return }
            let character = text.substring(with: text.rangeOfComposedCharacterSequence(at: range.location))
            let piece = NSAttributedString(string: character, attributes: metrics)
            if intoWith { with.append(piece); lastWith = metrics }
            if intoWithout { without.append(piece); lastWithout = metrics }
        }
        return (with, without)
    }

    /// The attributes that decide a TextKit 1 line's height and baseline.
    /// (Paragraph style is left out: both probes would carry the same, and
    /// what the box adds is their difference.)
    private static let metricKeys: [NSAttributedString.Key] = [.font, .baselineOffset, .superscript, .attachment]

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
        autoreleasepool {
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
                    layoutManager.location(forGlyphAt: 0).y)
        }
    }

    // MARK: Cache

    private let cache = ChangeCache()

    /// One measurement per distinct `FontRuns` (a handful in a document:
    /// the body font and the box, a code or emoji run now and then, per
    /// size), lock-guarded: the measurer runs off the main thread. Dropped
    /// wholesale past `limit`.
    private final class ChangeCache: @unchecked Sendable {
        static let limit = 512
        private let lock = NSLock()
        private var changes: [FontRuns: Change] = [:]

        func change(for runs: FontRuns) -> Change? {
            lock.lock()
            defer { lock.unlock() }
            return changes[runs]
        }

        func store(_ change: Change, for runs: FontRuns) {
            lock.lock()
            defer { lock.unlock() }
            if changes.count >= Self.limit { changes.removeAll() }
            changes[runs] = change
        }
    }
}
