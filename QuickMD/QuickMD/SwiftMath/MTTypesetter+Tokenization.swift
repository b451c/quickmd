//
//  MTTypesetter+Tokenization.swift
//  SwiftMath
//
//  Created by Claude Code on 2025-12-16.
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

import Foundation
import CoreGraphics
import CoreText

extension MTTypesetter {

    /// Create a line for a math list using the new tokenization approach
    /// This is an alternative to the existing createLineForMathList that uses
    /// pre-tokenization and greedy line fitting
    static func createLineForMathListWithTokenization(
        _ mathList: MTMathList?,
        font: MTFont?,
        style: MTLineStyle,
        cramped: Bool,
        spaced: Bool,
        maxWidth: CGFloat
    ) -> MTMathListDisplay? {
        guard let mathList = mathList else { return nil }
        guard let font = font else { return nil }
        guard !mathList.atoms.isEmpty else {
            // Return empty display instead of nil (matches KaTeX behavior)
            return MTMathListDisplay(withDisplays: [], range: NSMakeRange(0, 0))
        }

        // Phase 0: Preprocess atoms to fuse ordinary characters
        // This is critical for accents and other structures where multi-character
        // text like "xyzw" should stay together as a single atom
        //
        // INVARIANT: typesetting never changes its input.
        // `preprocessMathList` mutates the atoms it is handed (it rewrites `type`
        // and `nucleus`, and `MTMathAtom.fuse(with:)` appends the next atom's
        // nucleus onto the previous atom). Every internal typeset request funnels
        // through this function, and several of them typeset the same list more
        // than once (delimiter measurement, accent re-layout), so preprocessing
        // the caller's atoms made typesetting non-idempotent: pass 1 fused
        // "3","y" into "3y", pass 2 fused "3y","y" into "3yy" (issue #66).
        // Preprocess a deep copy instead. `MTMathAtom.copy()` is the
        // type-dispatched deep copy (sublists included); `finalized` is
        // deliberately not used here because it re-applies TeX rules 5 & 6.
        let atomsToPreprocess = MTMathList()
        atomsToPreprocess.atoms = MTTypesetter.preparingStyledLetters(mathList.atoms.map { $0.copy() }, font: font)
        let preprocessedAtoms = MTTypesetter.preprocessMathList(atomsToPreprocess)

        // Phase 1: Tokenize atoms into breakable elements
        let tokenizer = MTAtomTokenizer(font: font, style: style, cramped: cramped, maxWidth: maxWidth)
        let elements = tokenizer.tokenize(preprocessedAtoms)

        // A list that draws nothing (`\color{red}{}`, `\displaystyle` alone)
        // is an empty list: the same empty display, never nil. Nil trapped
        // every caller that unwraps its inner line (`\left(\color{red}{}
        // \right)`, `\sqrt{\displaystyle}`, `\overline{\color{red}{}}`,
        // in 1.16 too); the callers that test for nil now draw what they
        // draw for `{}`.
        guard !elements.isEmpty else { return MTMathListDisplay(withDisplays: [], range: NSMakeRange(0, 0)) }

        // Phase 2: Fit elements into lines
        let margin = spaced ? font.mathTable?.muUnit ?? 0 : 0
        let fitter = MTLineFitter(maxWidth: maxWidth, margin: margin, spaceAfterScript: font.mathTable?.spaceAfterScript ?? 0)
        let fittedLines = fitter.fitLines(elements)

        // Phase 3: Generate displays from fitted lines
        let generator = MTDisplayGenerator(font: font, style: style)
        let displays = generator.generateDisplays(from: fittedLines, startPosition: CGPoint.zero)

        // Determine range from atoms
        let range: NSRange
        if let firstAtom = mathList.atoms.first, let lastAtom = mathList.atoms.last {
            let start = firstAtom.indexRange.location
            let end = NSMaxRange(lastAtom.indexRange)
            range = NSMakeRange(start, end - start)
        } else {
            range = NSMakeRange(0, 0)
        }

        // Create and return the math list display
        let mathListDisplay = MTMathListDisplay(withDisplays: displays, range: range)

        return mathListDisplay
    }
}

// MARK: - Styled letters (QuickMD, v1.17)

extension MTTypesetter {

    /// `atoms` (the typesetter's working copies) with every Latin letter its
    /// style has no form of drawn in one design with its word, decided per font
    /// (`\textbf{źdźbło}` drew ź and ł regular, upright: another font beside
    /// the bold letters; owner, 2026-12-04):
    /// 1. a letter the style has under accents above (ź ó ñ č ř, capitals too)
    ///    is that letter under those accents (`MTAccent`, `isFromCharacter`), as
    ///    `\mathbf{ź}` is: the accent placed by the accent code;
    /// 2. one that is not (ł ą ç ø ß æ) is the font's own glyph MADE to the
    ///    style (`MTMadeLetter` → `MTMadeGlyphDisplay`) in the bold and italic
    ///    styles and as a math letter (italic by default);
    /// 3. never a glyph of another font while the formula's font holds the
    ///    letter in any form: upright text (`\text`, `\mathrm`) keeps the font's
    ///    own letter (a cluster with no precomposed form, x̂, whole), or builds
    ///    it from its base and accents where the font has no such letter
    ///    (Euler, KpMath, Noto Sans and Lete Sans have none of
    ///    ą ć ę ł ń ó ś ź ż); an ASCII letter missing from a styled alphabet the
    ///    font has is its math letter (`\mathcal{o}`: Latin Modern has no U+2134
    ///    and drew Apple Symbols' ℴ; upright in bold, sans serif and typewriter).
    ///    Left to the system's fallback font: what no form of the font holds (đ in
    ///    Latin Modern) and a styled alphabet the font lacks as a whole (Fira's
    ///    script capitals: another letter would change the meaning).
    /// Sans serif, typewriter, double-struck, script and fraktur have no made
    /// form: a letter of rule 2 keeps the font's upright letter there.
    /// Works on copies only (the input list is never changed: constraint 29).
    static func preparingStyledLetters(_ atoms: [MTMathAtom], font: MTFont) -> [MTMathAtom] {
        guard let ctFont = font.ctFont else { return atoms }
        return atoms.map { styledLetter($0, in: ctFont) ?? $0 }
    }

    /// What `atom` is drawn as, or nil to draw it as it is.
    private static func styledLetter(_ atom: MTMathAtom, in font: CTFont) -> MTMathAtom? {
        guard !(atom is MTMadeLetter), atom.nucleus.count == 1,
              let character = atom.nucleus.first else { return nil }
        switch atom.type {
        case .variable, .number:
            // An ASCII letter or digit missing from a styled alphabet the font HAS (a hole:
            // Latin Modern's script e, g, o, which Unicode keeps apart, U+212F, U+210A, U+2134):
            // the font's own letter, upright for an upright style, else the math letter, as
            // the engine draws every other lowercase `\mathcal` letter. Where the font lacks
            // the whole alphabet (Fira has no script capitals, no sans serif, no fraktur;
            // KpMath no double-struck lowercase but k) the system's fallback font draws it, as
            // before v1.17: a script L must stay a script L (rev-a3, the lead's decision).
            guard atom.fontStyle != .defaultStyle, atom.fontStyle != .roman,
                  !holds(styleCharacter(character, fontStyle: atom.fontStyle), in: font),
                  holdsAlphabet(of: character, fontStyle: atom.fontStyle, in: font) else { return nil }
            switch atom.fontStyle {
            case .bold, .sansSerif, .typewriter: atom.fontStyle = .roman
            default: atom.fontStyle = .defaultStyle
            }
            return atom
        case .ordinary:
            guard isLatinLetterBeyondASCII(character) else { return nil }
        default:
            return nil
        }
        // A cluster with more marks than a letter carries stays as typed (composing it costs the
        // square of its marks) and `atom(forMarkedCharacter:)` keeps it whole: drawn as text.
        let composed = MTMathAtomFactory.canonicallyComposed(String(character)).unicodeScalars
        let hasOwnGlyph = composed.count == 1 && holds(composed.first!.value, in: font)
        let built = (MTMathAtomFactory.atom(forMarkedCharacter: character, inTextMode: false) as? MTAccent)
            .flatMap { holdsMarks(of: $0, in: font) ? $0 : nil }
        switch atom.fontStyle {
        case .roman:
            // A letter with no precomposed form (x̂) stays whole: the font draws every
            // scalar of it (testALetterWithACombiningMarkKeepsTheLetterAndItsMark).
            return hasOwnGlyph || composed.count > 1 ? nil : built.map { styled($0, like: atom) }
        case .bold, .italic, .boldItalic, .defaultStyle:
            if let built { return styled(built, like: atom) }
            return hasOwnGlyph ? MTMadeLetter(atom) : nil
        case .sansSerif, .typewriter, .blackboard, .caligraphic, .fraktur:
            return built.map { styled($0, like: atom) }
        }
    }

    /// A Latin letter that is not plain ASCII: precomposed (ł ź æ ß) or an
    /// ASCII letter with marks.
    private static func isLatinLetterBeyondASCII(_ character: Character) -> Bool {
        guard character.isLetter, let first = character.unicodeScalars.first else { return false }
        let value = first.value
        if value < 0x80 { return character.unicodeScalars.count > 1 && first.properties.isAlphabetic }
        return (0xC0...0x24F).contains(value) || (0x1E00...0x1EFF).contains(value)
    }

    /// Whether `font` has the styled alphabet `character` belongs to (A–Z,
    /// a–z or 0–9 in `fontStyle`): it holds at least half of it. The twelve
    /// fonts hold 23 to 26 letters of an alphabet they have and at most one
    /// of one they lack (KpMath's double-struck k).
    private static func holdsAlphabet(of character: Character, fontStyle: MTFontStyle, in font: CTFont) -> Bool {
        let alphabet: [Character]
        if character.isUpperEnglish {
            alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ")
        } else if character.isLowerEnglish {
            alphabet = Array("abcdefghijklmnopqrstuvwxyz")
        } else if character.isNumber {
            alphabet = Array("0123456789")
        } else {
            return false
        }
        let held = alphabet.filter { holds(styleCharacter($0, fontStyle: fontStyle), in: font) }.count
        return 2 * held >= alphabet.count
    }

    private static func holds(_ scalar: UInt32, in font: CTFont) -> Bool {
        guard let unicode = Unicode.Scalar(scalar) else { return false }
        let utf16 = Array(String(unicode).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        return CTFontGetGlyphsForCharacters(font, utf16, &glyphs, utf16.count) && glyphs[0] != 0
    }

    /// Every mark of `accent`'s nest is a glyph of `font`.
    private static func holdsMarks(of accent: MTAccent, in font: CTFont) -> Bool {
        var level: MTAccent? = accent
        while let current = level {
            guard current.nucleus.unicodeScalars.allSatisfy({ holds($0.value, in: font) }) else { return false }
            level = current.innerList?.atoms.first as? MTAccent
        }
        return true
    }

    /// `accent` (built from `atom`'s letter) in `atom`'s place: its style at
    /// every level, its range and its scripts.
    private static func styled(_ accent: MTAccent, like atom: MTMathAtom) -> MTAccent {
        var level: MTAccent? = accent
        while let current = level {
            current.fontStyle = atom.fontStyle
            current.indexRange = atom.indexRange
            for inner in current.innerList?.atoms ?? [] {
                inner.fontStyle = atom.fontStyle
                inner.indexRange = atom.indexRange
            }
            level = current.innerList?.atoms.first as? MTAccent
        }
        accent.superScript = atom.superScript
        accent.subScript = atom.subScript
        return accent
    }
}
