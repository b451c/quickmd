//
//  MTFontV2.swift
//
//
//  Created by Peter Tang on 15/9/2023.
//

import Foundation
import CoreGraphics
import CoreText

extension MathFont {
    public func mtfont(size: CGFloat) -> MTFontV2 {
        MTFontV2(font: self, size: size)
    }
}
public final class MTFontV2: MTFont {
    let font: MathFont
    let size: CGFloat
    private let _cgFont: CGFont
    private let _ctFont: CTFont
    private let unitsPerEm: UInt
    private var _mathTab: MTFontMathTableV2?
    init(font: MathFont = .latinModernFont, size: CGFloat) {
        self.font = font
        self.size = size
        // MathFont cgfont and ctfont are fast & threadsafe, keep a local copy is cheaper than
        // handling via NSLock
        self._cgFont = font.cgFont()
        self._ctFont = font.ctFont(withSize: size)
        self.unitsPerEm = self._ctFont.unitsPerEm
        super.init()
        
        super.defaultCGFont = nil
        super.ctFont = nil
        super.mathTable = nil
        super.rawMathTable = nil
    }
    override var defaultCGFont: CGFont! {
        set { fatalError("\(#function): change to \(font.fontName) not allowed.") }
        get { _cgFont }
    }
    override var ctFont: CTFont! {
        set { fatalError("\(#function): change to \(font.fontName) not allowed.") }
        get { _ctFont }
    }
    private let mtfontV2LockOnMathTable = NSLock()
    override var mathTable: MTFontMathTable? {
        set { fatalError("\(#function): change to \(font.rawValue) not allowed.") }
        get {
            guard _mathTab == nil else { return _mathTab }
            //Note: lazy _mathTab initialization is now threadsafe.
            mtfontV2LockOnMathTable.lock()
            defer { mtfontV2LockOnMathTable.unlock() }
            if _mathTab == nil {
                _mathTab = MTFontMathTableV2(mathFont: font, size: size, unitsPerEm: unitsPerEm)
            }
            return _mathTab
        }
    }
    override var rawMathTable: NSDictionary? {
        set { fatalError("\(#function): change to \(font.rawValue) not allowed.") }
        get { fatalError("\(#function): access to \(font.rawValue) not allowed.") }
    }
    public override func copy(withSize size: CGFloat) -> MTFont {
        MTFontV2(font: font, size: size)
    }
    /// QuickMD (v1.17): read once per font (`GlyphNames`).
    override func get(nameForGlyph glyph: CGGlyph) -> String {
        GlyphNames.name(of: glyph, in: font, cgFont: _cgFont)
    }
    override func get(glyphWithName name: String) -> CGGlyph {
        GlyphNames.glyph(named: name, in: font, cgFont: _cgFont)
    }
}

/// QuickMD (v1.17): a glyph's name and a name's glyph, read from CoreGraphics
/// once per bundled font. The math table is keyed by glyph NAME, so every
/// accent, delimiter, large operator and italic correction asks for names, and
/// CoreGraphics builds the name string on every call: picking an accent's
/// variant took 30 µs of an accent's 57 (7 with the names kept), and since
/// v1.17 every accented letter of a styled word is an accent (`\textbf{źdźbło}`
/// x 2000: 0.36 s). A font's names never change; the key is the bundled font
/// itself, so no other font is ever answered from another's names.
enum GlyphNames {
    private static var names: [MathFont: [CGGlyph: String]] = [:]
    private static var glyphs: [MathFont: [String: CGGlyph]] = [:]
    private static let lock = NSLock()

    static func name(of glyph: CGGlyph, in font: MathFont, cgFont: CGFont) -> String {
        lock.lock()
        defer { lock.unlock() }
        if let known = names[font]?[glyph] { return known }
        let name = (cgFont.name(for: glyph) as? String) ?? ""
        names[font, default: [:]][glyph] = name
        return name
    }

    static func glyph(named name: String, in font: MathFont, cgFont: CGFont) -> CGGlyph {
        lock.lock()
        defer { lock.unlock() }
        if let known = glyphs[font]?[name] { return known }
        let glyph = cgFont.getGlyphWithGlyphName(name: name as CFString)
        glyphs[font, default: [:]][name] = glyph
        return glyph
    }
}
