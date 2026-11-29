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
            ? SystemMonospacedFonts.shared.font(size: size, weight: weight)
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

// MARK: - System monospaced face

/// The system monospaced face (the code font when no family is chosen, the
/// code block's language label) at a size and weight: made once per process
/// and kept.
///
/// WHY kept: `NSFont.monospacedSystemFont(ofSize:weight:)` — an API Swift
/// imports as non-optional — hands back nil when it is asked again for a size
/// and weight whose last instance has just been freed (macOS 27.2: a few
/// percent of such calls, now and then dozens of calls in a row;
/// `systemFont` never does). A nil font in an attribute dictionary throws
/// "attempt to insert nil object" when the text is laid out —
/// `PrintPagesTests` crashed so once, its helper asking for the face a
/// second time — and a nil font measures a line 0 pt tall. A kept instance
/// is never freed, so the factory is asked once per size and weight, and
/// that call goes through its Objective-C entry point typed with the
/// optional it really returns: a Swift nil check on the imported call can be
/// compiled away.
///
/// Holds one font per size and weight the app draws code at (zoom steps × a
/// few roles): a few dozen small objects. Nothing else in the project, app
/// or tests, calls the factory (nor `labelFont(ofSize:)`, which fails the
/// same way): `FontTests.testNothingElseAsksAppKitForTheMonospacedFace`.
final class SystemMonospacedFonts: @unchecked Sendable {
    static let shared = SystemMonospacedFonts()

    typealias Factory = @Sendable (CGFloat, NSFont.Weight) -> NSFont?

    private struct Key: Hashable {
        let size: CGFloat
        let weight: CGFloat
    }

    private let factory: Factory
    private let lock = NSLock()
    private var kept: [Key: NSFont] = [:]

    /// `factory`: AppKit's own unless a test hands in one that fails as the
    /// OS does.
    init(factory: @escaping Factory = { SystemMonospacedFonts.appKitFactory(size: $0, weight: $1) }) {
        self.factory = factory
    }

    /// The kept face; the first call for a size and weight makes it. The
    /// parse runs off the main thread, hence the lock (held while making:
    /// a factory call, no call back into this type).
    func font(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        let key = Key(size: size, weight: weight.rawValue)
        lock.lock()
        defer { lock.unlock() }
        #if DEBUG
        handedOut += 1
        #endif
        if let font = kept[key] { return font }
        let font = make(size: size, weight: weight)
        kept[key] = font
        return font
    }

    #if DEBUG
    /// Unit tests only: how many faces were handed out — every place that
    /// draws in the system monospaced face asks here.
    private var handedOut = 0
    var handedOutForTesting: Int { lock.lock(); defer { lock.unlock() }; return handedOut }
    #endif

    /// How many times the factory is asked before the descriptor route.
    static let attempts = 3

    /// `+[NSFont monospacedSystemFont:weight:]` itself, nil when it fails.
    static func appKitFactory(size: CGFloat, weight: NSFont.Weight) -> NSFont? {
        typealias Method = @convention(c) (AnyClass, Selector, CGFloat, CGFloat) -> NSFont?
        let selector = #selector(NSFont.monospacedSystemFont(ofSize:weight:))
        guard let method = class_getClassMethod(NSFont.self, selector) else { return nil }
        let call = unsafeBitCast(method_getImplementation(method), to: Method.self)
        return call(NSFont.self, selector, size, weight.rawValue)
    }

    /// The factory's own instance when it gives one within `attempts`;
    /// else the same face through its descriptor (same name, metrics and
    /// advances at every size and weight, a different descriptor; never seen
    /// failing); the proportional system font only if both fail.
    private func make(size: CGFloat, weight: NSFont.Weight) -> NSFont {
        for _ in 0..<Self.attempts {
            if let font = factory(size, weight) { return font }
        }
        let system = NSFont.systemFont(ofSize: size, weight: weight)
        if let descriptor = system.fontDescriptor.withDesign(.monospaced),
           let font = NSFont(descriptor: descriptor, size: size) {
            return font
        }
        return system
    }
}
