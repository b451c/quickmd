import SwiftUI
import AppKit

// MARK: - Document Fonts (issue #18)

/// Font families for document content: body text (paragraphs, headings,
/// lists, tables, quotes, alerts) and code (fenced blocks, inline code).
/// `nil` means the system font — San Francisco / SF Mono — i.e. exactly what
/// QuickMD rendered before this setting existed.
///
/// Chosen globally in Settings → Fonts; a custom theme can override either
/// family with `bodyFontFamily` / `codeFontFamily` in its JSON.
/// `MarkdownTheme.resolvingFonts(defaults:)` merges the two (theme wins).
/// Only the document is affected — the app chrome (sidebar, search bar,
/// buttons, TOC) always keeps the system UI font.
///
/// Sizes and zoom are untouched: callers keep passing the same point sizes,
/// only the family changes. Resolution goes through `NSFontDescriptor` and is
/// cached; an uninstalled family resolves to the system font, so a stale
/// Settings value or a misspelled theme key can never break rendering.
struct DocumentFonts: Sendable, Hashable {
    /// Family for body text, or nil for the system font.
    var body: String?
    /// Family for code, or nil for the system monospaced font.
    var code: String?

    static let system = DocumentFonts()

    init(body: String? = nil, code: String? = nil) {
        self.body = Self.cleaned(body)
        self.code = Self.cleaned(code)
    }

    /// Empty / whitespace-only → nil (the Settings pickers store "" for "System").
    private static func cleaned(_ family: String?) -> String? {
        guard let trimmed = family?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty else { return nil }
        return trimmed
    }

    // MARK: - Settings (global choice)

    static let bodyDefaultsKey = "bodyFontFamily"
    static let codeDefaultsKey = "codeFontFamily"

    /// The global Settings choice. Missing / "" = system.
    static func fromUserDefaults(_ defaults: UserDefaults = .standard) -> DocumentFonts {
        DocumentFonts(body: defaults.string(forKey: bodyDefaultsKey),
                      code: defaults.string(forKey: codeDefaultsKey))
    }

    /// Fills the families this value leaves unset from `defaults` — a theme's
    /// explicit choice wins over the global setting.
    func resolving(defaults: DocumentFonts) -> DocumentFonts {
        DocumentFonts(body: body ?? defaults.body, code: code ?? defaults.code)
    }

    // MARK: - Availability

    /// Whether a family with this name is installed. Same lookup the resolver
    /// uses, so "installed" here means "will actually render in that family".
    static func isInstalled(_ family: String) -> Bool {
        guard let family = cleaned(family) else { return false }
        return cachedFont(family: family, size: 12, weight: .regular, italic: false) != nil
    }

    /// Families available for the Settings pickers, sorted for display.
    /// (~3 ms — fine for a settings pane, never called on a render path.)
    /// Also forgets remembered misses: the picker is the one place a family
    /// installed mid-session becomes selectable, so it must resolve again.
    static func installedFamilies() -> [String] {
        cache.forgetMisses()
        return NSFontManager.shared.availableFontFamilies
            .sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    // MARK: - Resolution

    /// AppKit font for the NSTextView pipelines (renderer AppKit scope, code
    /// blocks, list-marker measurement).
    func appKit(size: CGFloat, weight: NSFont.Weight = .regular, italic: Bool = false,
                monospaced: Bool = false) -> NSFont {
        if let family = monospaced ? code : body,
           let font = Self.cachedFont(family: family, size: size, weight: weight, italic: italic) {
            return font
        }
        let base: NSFont = monospaced
            ? .monospacedSystemFont(ofSize: size, weight: weight)
            : .systemFont(ofSize: size, weight: weight)
        guard italic else { return base }
        let descriptor = base.fontDescriptor.withSymbolicTraits(
            base.fontDescriptor.symbolicTraits.union(.italic))
        return NSFont(descriptor: descriptor, size: size) ?? base
    }

    /// SwiftUI font for the `Text` pipelines (renderer SwiftUI scope, table
    /// cells, print/PDF views). A custom family wraps the very same NSFont the
    /// AppKit pipeline gets, so both scopes always agree on the face.
    func swiftUI(size: CGFloat, weight: Font.Weight = .regular, italic: Bool = false,
                 monospaced: Bool = false) -> Font {
        if let family = monospaced ? code : body,
           let font = Self.cachedFont(family: family, size: size,
                                      weight: Self.nsWeight(weight), italic: italic) {
            return Font(font as CTFont)
        }
        var font: Font = monospaced
            ? .system(size: size, weight: weight, design: .monospaced)
            : .system(size: size, weight: weight)
        if italic { font = font.italic() }
        return font
    }

    // MARK: - Task boxes (T5h)

    /// How a task's box ("☐", "☑") is drawn in the NSTextView pipeline when
    /// the body font has no glyph for it.
    ///
    /// TextKit then draws the box in a fallback font, and TextKit 1 lets the
    /// fallback's metrics into the line: "☐" came from a font with a deeper
    /// descender and a leading, so an unchecked item's line was 2.17 pt
    /// taller than a checked or plain one at 14 pt (most other body families
    /// have neither box, so there both were taller). The box is therefore set
    /// in ONE known font that has both glyphs and no leading (`fontName`), at
    /// the largest size that leaves a plain item's line height unchanged (the
    /// body size itself for the system font and most families) — measured
    /// with TextKit 1 itself, since its line height is not a plain function
    /// of the font metrics — and kerned to the room the fallback box took, so
    /// the item's text and its hang stay exactly where they were
    /// (`MarkdownRenderer.width(of:)` still measures the fallback).
    ///
    /// AppKit scope only, on purpose (like NSParagraphStyle): SwiftUI `Text`
    /// (print, PDF) never counted a fallback font's metrics, and this font
    /// there would make the line TALLER for families whose own metrics are
    /// smaller (Helvetica, Hiragino Sans, Palatino: measured).
    struct TaskBox {
        /// The box's font: `fontName` at a size ≤ the body size.
        let font: NSFont
        /// Added after the box: the fallback box's advance minus this one's.
        let kern: CGFloat

        /// Has both boxes and no leading; ships with every macOS since 10.6.
        static let fontName = "Menlo-Regular"
    }

    /// How `box` is drawn after a task marker at `size` (the body size of
    /// the item line), or nil when the body font draws it itself (the system
    /// font has "☑": unchanged) or nothing fits. One TextKit fit per body
    /// family, size and box per process (`taskBoxes`), never per line.
    func taskBox(_ box: Character, size: CGFloat) -> TaskBox? {
        let key = TaskBoxKey(family: body, size: size, box: box)
        return Self.taskBoxes.look(for: key) { Self.fittedTaskBox(box, body: appKit(size: size)) }
    }

    private static func fittedTaskBox(_ box: Character, body: NSFont) -> TaskBox? {
        let text = String(box)
        guard !hasGlyphs(text, in: body) else { return nil }
        let size = body.pointSize
        func boxFont(_ k: Int) -> NSFont? { NSFont(name: TaskBox.fontName, size: size * CGFloat(k) / 64) }
        guard let full = boxFont(64), hasGlyphs(text, in: full) else { return nil }
        // A plain item's line: a marker and text, all in the body font.
        let plain = lineHeight(NSAttributedString(string: "• x", attributes: [.font: body]))
        func fits(_ font: NSFont) -> Bool {
            let line = NSMutableAttributedString(string: text + " x", attributes: [.font: body])
            line.addAttribute(.font, value: font, range: NSRange(location: 0, length: (text as NSString).length))
            return lineHeight(line) <= plain
        }
        // The largest size in 1/64 steps of the body size, down to half of
        // it (a line only grows with the box's size).
        var best = full
        if !fits(full) {
            guard let half = boxFont(32), fits(half) else { return nil }
            var low = 32, high = 64
            best = half
            while high - low > 1 {
                let middle = (low + high) / 2
                guard let font = boxFont(middle) else { return nil }
                if fits(font) { low = middle; best = font } else { high = middle }
            }
        }
        let advance: (NSFont) -> CGFloat = { (text as NSString).size(withAttributes: [.font: $0]).width }
        return TaskBox(font: best, kern: advance(body) - advance(best))
    }

    private static func hasGlyphs(_ text: String, in font: NSFont) -> Bool {
        let characters = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        return CTFontGetGlyphsForCharacters(font as CTFont, characters, &glyphs, characters.count)
    }

    /// The height of the first line TextKit 1 lays `text` out in (a private
    /// stack: safe off the main thread, as the measurer's).
    private static func lineHeight(_ text: NSAttributedString) -> CGFloat {
        let storage = NSTextStorage(attributedString: text)
        let layoutManager = NSLayoutManager()
        let container = NSTextContainer(size: NSSize(width: 10_000, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        storage.addLayoutManager(layoutManager)
        layoutManager.ensureLayout(for: container)
        return layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil).height
    }

    private struct TaskBoxKey: Hashable {
        let family: String?
        let size: CGFloat
        let box: Character
    }

    /// One fit per key, misses included; lock-guarded like `FontCache` (the
    /// parse runs off the main thread).
    private final class TaskBoxCache: @unchecked Sendable {
        private let lock = NSLock()
        private var looks: [TaskBoxKey: TaskBox?] = [:]

        func look(for key: TaskBoxKey, fit: () -> TaskBox?) -> TaskBox? {
            lock.lock()
            if let known = looks[key] { lock.unlock(); return known }
            lock.unlock()
            let fitted = fit()
            lock.lock()
            looks[key] = .some(fitted)
            lock.unlock()
            return fitted
        }
    }

    private static let taskBoxes = TaskBoxCache()

    private static func nsWeight(_ weight: Font.Weight) -> NSFont.Weight {
        switch weight {
        case .ultraLight: return .ultraLight
        case .thin: return .thin
        case .light: return .light
        case .medium: return .medium
        case .semibold: return .semibold
        case .bold: return .bold
        case .heavy: return .heavy
        case .black: return .black
        default: return .regular
        }
    }

    // MARK: - Descriptor lookup + cache

    /// Family + weight + italic through `NSFontDescriptor`. CoreText returns
    /// nil for an unknown family (→ system fallback) and the closest installed
    /// face otherwise: a family without a bold cut degrades to its regular
    /// face rather than to a different family. The family-name check guards
    /// against a fuzzy match landing in some other family.
    ///
    /// A family without an italic or oblique cut (Hiragino Sans, many CJK
    /// and display families) degrades the same way, and until 1.17 emphasis
    /// was then drawn upright — not visible at all. Such a face is slanted
    /// instead (`obliqued`), as browsers synthesize an oblique.
    private static func resolvedFont(family: String, size: CGFloat, weight: NSFont.Weight,
                                     italic: Bool) -> NSFont? {
        var traits: [NSFontDescriptor.TraitKey: Any] = [.weight: weight.rawValue]
        if italic { traits[.symbolic] = NSFontDescriptor.SymbolicTraits.italic.rawValue }
        let descriptor = NSFontDescriptor(fontAttributes: [.family: family, .traits: traits])
        guard let font = NSFont(descriptor: descriptor, size: size),
              font.familyName?.caseInsensitiveCompare(family) == .orderedSame else { return nil }
        guard italic, !isItalic(font) else { return font }
        return obliqued(font)
    }

    // MARK: - Synthesized oblique (T5e)

    /// The slant of a synthesized oblique: about what browsers use, and
    /// close to the angle of most designed italics.
    static let obliqueAngle: CGFloat = 12

    /// `font` slanted by `obliqueAngle`: the same face, size, line metrics
    /// and glyph advances (a skew leaves the baseline and each advance where
    /// they were; CoreText kerns a pair a little tighter under a matrix), so
    /// only the ink leans. The skew lives in the font's text matrix (size
    /// included, as `NSFont` keeps it), which TextKit and SwiftUI `Text`
    /// (print, PDF: `Font(_ ctFont:)`) both draw. A descriptor round trip
    /// drops it: derive from `uprightFace(of:)`, then slant again.
    static func obliqued(_ font: NSFont) -> NSFont {
        let size = font.pointSize
        let slant = tan(obliqueAngle * .pi / 180)
        let matrix = AffineTransform(m11: size, m12: 0, m21: size * slant, m22: size, tX: 0, tY: 0)
        return NSFont(descriptor: font.fontDescriptor, textTransform: matrix) ?? font
    }

    /// Whether `font` draws as italic: an italic or oblique face, or a face
    /// slanted by `obliqued`. What every "is this run italic" question asks
    /// (a synthesized slant has no italic trait).
    static func isItalic(_ font: NSFont) -> Bool {
        font.fontDescriptor.symbolicTraits.contains(.italic) || font.textTransform.m21 != 0
    }

    /// The upright face of a font slanted by `obliqued` (nil for any other
    /// font): what to derive another weight from before slanting it again.
    static func uprightFace(of font: NSFont) -> NSFont? {
        guard font.textTransform.m21 != 0 else { return nil }
        return NSFont(descriptor: font.fontDescriptor, size: font.pointSize)
    }

    private struct FontKey: Hashable {
        let family: String
        let size: CGFloat
        let weight: CGFloat
        let italic: Bool
    }

    /// Descriptor matching costs ~25 µs (vs ~3 µs for a system font) and the
    /// renderer asks once per styled run, so a large document would pay
    /// hundreds of milliseconds without this. NSFont is immutable and safe to
    /// share; the parse runs off the main thread, hence the lock. Misses are
    /// remembered too, so an uninstalled family doesn't re-query CoreText per run.
    private final class FontCache: @unchecked Sendable {
        private let lock = NSLock()
        private var hits: [FontKey: NSFont] = [:]
        private var misses: Set<FontKey> = []

        func font(for key: FontKey, resolve: () -> NSFont?) -> NSFont? {
            lock.lock()
            if let hit = hits[key] { lock.unlock(); return hit }
            if misses.contains(key) { lock.unlock(); return nil }
            lock.unlock()

            let resolved = resolve()

            lock.lock()
            if let resolved { hits[key] = resolved } else { misses.insert(key) }
            lock.unlock()
            return resolved
        }

        func forgetMisses() {
            lock.lock(); misses.removeAll(); lock.unlock()
        }
    }

    private static let cache = FontCache()

    private static func cachedFont(family: String, size: CGFloat, weight: NSFont.Weight,
                                   italic: Bool) -> NSFont? {
        let key = FontKey(family: family, size: size, weight: weight.rawValue, italic: italic)
        return cache.font(for: key) {
            resolvedFont(family: family, size: size, weight: weight, italic: italic)
        }
    }
}
