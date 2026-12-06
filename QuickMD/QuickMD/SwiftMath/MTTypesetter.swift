//
//  Created by Mike Griebling on 2022-12-31.
//  Translated from an Objective-C implementation by Kostub Deshmukh.
//
//  This software may be modified and distributed under the terms of the
//  MIT license. See the LICENSE file for details.
//

import Foundation
import CoreText

// MARK: - Inter Element Spacing

enum InterElementSpaceType : Int {
    case invalid = -1
    case none = 0
    case thin
    case nsThin    // Thin but not in script mode
    case nsMedium
    case nsThick
}

var interElementSpaceArray = [[InterElementSpaceType]]()
private let interElementLock = NSLock()

func getInterElementSpaces() -> [[InterElementSpaceType]] {
    if interElementSpaceArray.isEmpty {
        
        interElementLock.lock()
        defer { interElementLock.unlock() }
        guard interElementSpaceArray.isEmpty else { return interElementSpaceArray }
        
        interElementSpaceArray =
        //   ordinary   operator   binary     relation  open       close     punct     fraction
        [  [.none,     .thin,     .nsMedium, .nsThick, .none,     .none,    .none,    .nsThin],    // ordinary
           [.thin,     .thin,     .invalid,  .nsThick, .none,     .none,    .none,    .nsThin],    // operator
           [.nsMedium, .nsMedium, .invalid,  .invalid, .nsMedium, .invalid, .invalid, .nsMedium],  // binary
           [.nsThick,  .nsThick,  .invalid,  .none,    .nsThick,  .none,    .none,    .nsThick],   // relation
           [.none,     .none,     .invalid,  .none,    .none,     .none,    .none,    .none],      // open
           [.none,     .thin,     .nsMedium, .nsThick, .none,     .none,    .none,    .nsThin],    // close
           [.nsThin,   .nsThin,   .invalid,  .nsThin,  .nsThin,   .nsThin,  .nsThin,  .nsThin],    // punct
           [.nsThin,   .thin,     .nsMedium, .nsThick, .nsThin,   .none,    .nsThin,  .nsThin],    // fraction
           [.nsMedium, .nsThin,   .nsMedium, .nsThick, .none,     .none,    .none,    .nsThin]]    // radical
    }
    return interElementSpaceArray
}


// Get's the index for the given type. If row is true, the index is for the row (i.e. left element) otherwise it is for the column (right element)
func getInterElementSpaceArrayIndexForType(_ type:MTMathAtomType, row:Bool) -> Int {
    switch type {
        case .color, .textcolor, .colorBox, .ordinary, .placeholder:   // A placeholder is treated as ordinary
            return 0
        case .largeOperator:
            return 1
        case .binaryOperator:
            return 2;
        case .relation:
            return 3;
        case .open:
            return 4;
        case .close:
            return 5;
        case .punctuation:
            return 6;
        case .fraction,  // Fraction, inner and table are treated the same.
             .inner,
             .table:
            return 7;
        case .radical:
            if row {
                // Radicals have inter element spaces only when on the left side.
                // Note: This is a departure from latex but we don't want \sqrt{4}4 to look weird so we put a space in between.
                // They have the same spacing as ordinary except with ordinary.
                return 8;
            } else {
                // Treat radical as ordinary on the right side
                return 0
            }
        // Numbers, variables, and unary operators are treated as ordinary
        case .number, .variable, .unaryOperator:
            return 0
        // Decorative types (accent, underline, overline, boxed) are treated as ordinary
        case .accent, .underline, .overline, .boxed:
            return 0
        // Special types that don't typically participate in spacing are treated as ordinary
        case .boundary, .space, .style:
            return 0
    }
}

// MARK: - Italics
// mathit
func getItalicized(_ ch:Character) -> UTF32Char  {
    var unicode = ch.utf32Char

    // Special cases for italics
    if ch == "h" { return UnicodeSymbol.planksConstant }
    // Dotless i (U+0131) → Mathematical Italic Small Dotless I (U+1D6A4)
    if ch == "\u{0131}" { return 0x1D6A4 }
    // Dotless j (U+0237) → Mathematical Italic Small Dotless J (U+1D6A5)
    if ch == "\u{0237}" { return 0x1D6A5 }

    if ch.isUpperEnglish {
        unicode = UnicodeSymbol.capitalItalicStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        unicode = UnicodeSymbol.lowerItalicStart + (ch.utf32Char - Character("a").utf32Char)
    } else if ch.isCapitalGreek {
        // Capital Greek characters
        unicode = UnicodeSymbol.greekCapitalItalicStart + (ch.utf32Char - UnicodeSymbol.capitalGreekStart)
    } else if ch.isLowerGreek {
        // Greek characters
        unicode = UnicodeSymbol.greekLowerItalicStart + (ch.utf32Char - UnicodeSymbol.lowerGreekStart)
    } else if ch.isGreekSymbol {
        return UnicodeSymbol.greekSymbolItalicStart + ch.greekSymbolOrder!
    }
    // Note there are no italicized numbers in unicode so we don't support italicizing numbers.
    return unicode
}

// mathbf
func getBold(_ ch:Character) -> UTF32Char {
    var unicode = ch.utf32Char
    if ch.isUpperEnglish {
        unicode = UnicodeSymbol.mathCapitalBoldStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        unicode = UnicodeSymbol.mathLowerBoldStart + (ch.utf32Char - Character("a").utf32Char)
    } else if ch.isCapitalGreek {
        // Capital Greek characters
        unicode = UnicodeSymbol.greekCapitalBoldStart + (ch.utf32Char - UnicodeSymbol.capitalGreekStart);
    } else if ch.isLowerGreek {
        // Greek characters
        unicode = UnicodeSymbol.greekLowerBoldStart + (ch.utf32Char - UnicodeSymbol.lowerGreekStart);
    } else if ch.isGreekSymbol {
        return UnicodeSymbol.greekSymbolBoldStart + ch.greekSymbolOrder!
    } else if ch.isNumber {
        unicode = UnicodeSymbol.numberBoldStart + (ch.utf32Char - Character("0").utf32Char)
    }
    return unicode
}

// mathbfit
func getBoldItalic(_ ch:Character) -> UTF32Char {
    var unicode = ch.utf32Char
    if ch.isUpperEnglish {
        unicode = UnicodeSymbol.mathCapitalBoldItalicStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        unicode = UnicodeSymbol.mathLowerBoldItalicStart + (ch.utf32Char - Character("a").utf32Char)
    } else if ch.isCapitalGreek {
        // Capital Greek characters
        unicode = UnicodeSymbol.greekCapitalBoldItalicStart + (ch.utf32Char - UnicodeSymbol.capitalGreekStart);
    } else if ch.isLowerGreek {
        // Greek characters
        unicode = UnicodeSymbol.greekLowerBoldItalicStart + (ch.utf32Char - UnicodeSymbol.lowerGreekStart);
    } else if ch.isGreekSymbol {
        return UnicodeSymbol.greekSymbolBoldItalicStart + ch.greekSymbolOrder!
    } else if ch.isNumber {
        // No bold italic for numbers so we just bold them.
        unicode = getBold(ch);
    }
    return unicode;
}

// LaTeX default
func getDefaultStyle(_ ch:Character) -> UTF32Char {
    if ch.isLowerEnglish || ch.isUpperEnglish || ch.isLowerGreek || ch.isGreekSymbol {
        return getItalicized(ch);
    } else if ch == "\u{0131}" || ch == "\u{0237}" {
        // Dotless i (U+0131) and dotless j (U+0237) should be italicized in default style
        return getItalicized(ch);
    } else if ch.isNumber || ch.isCapitalGreek {
        // In the default style numbers and capital greek is roman
        return ch.utf32Char
    } else if ch == "." {
        // . is treated as a number in our code, but it doesn't change fonts.
        return ch.utf32Char
    } else {
        NSException(name: NSExceptionName("IllegalCharacter"), reason: "Unknown character \(ch) for default style.").raise()
    }
    return ch.utf32Char
}

// mathcal/mathscr (caligraphic or script)
func getCaligraphic(_ ch:Character) -> UTF32Char {
    // Caligraphic has lots of exceptions:
    switch ch {
        case "B":
            return 0x212C;   // Script B (bernoulli)
        case "E":
            return 0x2130;   // Script E (emf)
        case "F":
            return 0x2131;   // Script F (fourier)
        case "H":
            return 0x210B;   // Script H (hamiltonian)
        case "I":
            return 0x2110;   // Script I
        case "L":
            return 0x2112;   // Script L (laplace)
        case "M":
            return 0x2133;   // Script M (M-matrix)
        case "R":
            return 0x211B;   // Script R (Riemann integral)
        case "e":
            return 0x212F;   // Script e (Natural exponent)
        case "g":
            return 0x210A;   // Script g (real number)
        case "o":
            return 0x2134;   // Script o (order)
        default:
            break;
    }
    var unicode:UTF32Char
    if ch.isUpperEnglish {
        unicode = UnicodeSymbol.mathCapitalScriptStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        // Latin Modern Math does not have lower case caligraphic characters, so we use
        // the default style instead of showing a ?
        unicode = getDefaultStyle(ch)
    } else {
        // Caligraphic characters don't exist for greek or numbers, we give them the
        // default treatment.
        unicode = getDefaultStyle(ch)
    }
    return unicode;
}

// mathtt (monospace)
func getTypewriter(_ ch:Character) -> UTF32Char {
    if ch.isUpperEnglish {
        return UnicodeSymbol.mathCapitalTTStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        return UnicodeSymbol.mathLowerTTStart + (ch.utf32Char - Character("a").utf32Char)
    } else if ch.isNumber {
        return UnicodeSymbol.numberTTStart + (ch.utf32Char - Character("0").utf32Char)
    }
    // Monospace characters don't exist for greek, we give them the
    // default treatment.
    return getDefaultStyle(ch);
}

// mathsf
func getSansSerif(_ ch:Character) -> UTF32Char {
    if ch.isUpperEnglish {
        return UnicodeSymbol.mathCapitalSansSerifStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        return UnicodeSymbol.mathLowerSansSerifStart + (ch.utf32Char - Character("a").utf32Char)
    } else if ch.isNumber {
        return UnicodeSymbol.numberSansSerifStart + (ch.utf32Char - Character("0").utf32Char)
    }
    // Sans-serif characters don't exist for greek, we give them the
    // default treatment.
    return getDefaultStyle(ch);
}

// mathfrak
func getFraktur(_ ch:Character) -> UTF32Char {
    // Fraktur has exceptions:
    switch ch {
        case "C":
            return 0x212D;   // C Fraktur
        case "H":
            return 0x210C;   // Hilbert space
        case "I":
            return 0x2111;   // Imaginary
        case "R":
            return 0x211C;   // Real
        case "Z":
            return 0x2128;   // Z Fraktur
        default:
            break;
    }
    if ch.isUpperEnglish {
        return UnicodeSymbol.mathCapitalFrakturStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        return UnicodeSymbol.mathLowerFrakturStart + (ch.utf32Char - Character("a").utf32Char)
    }
    // Fraktur characters don't exist for greek & numbers, we give them the
    // default treatment.
    return getDefaultStyle(ch);
}

// mathbb (double struck)
func getBlackboard(_ ch:Character) -> UTF32Char {
    // Blackboard has lots of exceptions:
    switch(ch) {
        case "C":
            return 0x2102;   // Complex numbers
        case "H":
            return 0x210D;   // Quarternions
        case "N":
            return 0x2115;   // Natural numbers
        case "P":
            return 0x2119;   // Primes
        case "Q":
            return 0x211A;   // Rationals
        case "R":
            return 0x211D;   // Reals
        case "Z":
            return 0x2124;   // Integers
        default:
            break;
    }
    if ch.isUpperEnglish {
        return UnicodeSymbol.mathCapitalBlackboardStart + (ch.utf32Char - Character("A").utf32Char)
    } else if ch.isLowerEnglish {
        return UnicodeSymbol.mathLowerBlackboardStart + (ch.utf32Char - Character("a").utf32Char)
    } else if ch.isNumber {
        return UnicodeSymbol.numberBlackboardStart + (ch.utf32Char - Character("0").utf32Char)
    }
    // Blackboard characters don't exist for greek, we give them the
    // default treatment.
    return getDefaultStyle(ch);
}

func styleCharacter(_ ch:Character, fontStyle:MTFontStyle) -> UTF32Char {
    switch fontStyle {
        case .defaultStyle:
            return getDefaultStyle(ch);
        case .roman:
            return ch.utf32Char
        case .bold:
            return getBold(ch);
        case .italic:
            return getItalicized(ch);
        case .boldItalic:
            return getBoldItalic(ch);
        case .caligraphic:
            return getCaligraphic(ch);
        case .typewriter:
            return getTypewriter(ch);
        case .sansSerif:
            return getSansSerif(ch);
        case .fraktur:
            return getFraktur(ch);
        case .blackboard:
            return getBlackboard(ch);
    }
}

func changeFont(_ str:String, fontStyle:MTFontStyle) -> String {
    var retval = ""
    let codes = Array(str)
    for i in 0..<str.count {
        let ch = codes[i]
        var unicode = styleCharacter(ch, fontStyle: fontStyle);
        unicode = NSSwapHostIntToLittle(unicode)
        let charStr = String(UnicodeScalar(unicode)!)
        retval.append(charStr)
    }
    return retval
}

func getBboxDetails(_ bbox:CGRect, ascent:inout CGFloat, descent:inout CGFloat) {
    ascent = max(0, CGRectGetMaxY(bbox) - 0)
    
    // Descent is how much the line goes below the origin. However if the line is all above the origin, then descent can't be negative.
    descent = max(0, 0 - CGRectGetMinY(bbox))
}

// MARK: - MTTypesetter

/**
 `MTTypesetter` is the core rendering engine that converts mathematical atom structures (`MTMathList`)
 into displayable visual representations (`MTMathListDisplay`).

 ## Overview

 This class implements the fundamental typesetting algorithm for mathematical equations, following TeX's
 typesetting rules for spacing, positioning, and layout. It handles:

 - **Atom processing**: Converts mathematical atoms into display objects with proper positioning
 - **Inter-element spacing**: Applies TeX spacing rules between different atom types (operators, relations, etc.)
 - **Script positioning**: Places superscripts and subscripts at appropriate positions and sizes
 - **Line breaking**: Supports automatic line wrapping with intelligent breaking points
 - **Complex structures**: Handles fractions, radicals, matrices, delimiters, accents, and large operators

 ## Architecture

 The typesetter uses a stateful approach where it maintains:
 - Current position (`currentPosition`) for placing elements
 - Display atom array (`displayAtoms`) collecting rendered elements
 - Font and style information for determining sizes and positioning
 - Line breaking state when width constraints are active

 ## Line Breaking

 SwiftMath implements sophisticated multiline support with two complementary mechanisms:

 ### 1. Interatom Line Breaking (Primary)
 Breaks equations **between atoms** when content exceeds width constraints. This preserves semantic
 structure and respects TeX spacing rules. Supported for:
 - Variables, operators, relations, punctuation
 - Fractions, radicals, large operators (inline when they fit)
 - Delimited expressions, colored sections, matrices
 - Atoms with scripts (superscripts/subscripts)

 ### 2. Universal Line Breaking (Fallback)
 Uses Core Text for Unicode-aware breaking within very long text atoms, with number protection
 to prevent splitting numerical values.

 ### Advanced Features
 - **Dynamic line height**: Adjusts spacing based on actual content height (tall fractions get more space)
 - **Break quality scoring**: Prefers breaking after operators rather than arbitrary positions
 - **Look-ahead optimization**: Considers upcoming atoms to find better break points
 - **Early exit optimization**: Skips expensive checks when remaining content clearly fits

 ## Usage

 The main entry point is the static `createLineForMathList` method:

 ```swift
 // Basic rendering (no line breaking)
 let display = MTTypesetter.createLineForMathList(mathList, font: font, style: .display)

 // With line breaking support
 let display = MTTypesetter.createLineForMathList(mathList, font: font, style: .display, maxWidth: 300)
 ```

 ## Implementation Notes

 - Total implementation: ~7,900 lines including helper functions and spacing rules
 - Tokenization infrastructure: Additional ~2,000 lines for advanced line breaking (see `Tokenization/` folder)
 - Threading: Uses locks for thread-safe access to spacing tables
 - Performance: Includes early-exit optimizations when content fits within constraints

 For detailed line breaking implementation notes, see `MULTILINE_IMPLEMENTATION_NOTES.md`.
 */
class MTTypesetter {
    var font:MTFont!
    var displayAtoms = [MTDisplay]()
    var currentPosition = CGPoint.zero
    var style:MTLineStyle { didSet { _styleFont = nil } }
    private var _styleFont:MTFont?
    var styleFont:MTFont {
        if _styleFont == nil {
            _styleFont = font.copy(withSize: Self.getStyleSize(style, font: font))
        }
        return _styleFont!
    }
    var cramped = false
    var spaced = false
    var maxWidth: CGFloat = 0  // Maximum width for line breaking, 0 means no constraint

    static func createLineForMathList(_ mathList:MTMathList?, font:MTFont?, style:MTLineStyle) -> MTMathListDisplay? {
        let finalizedList = mathList?.finalized
        // default is not cramped, no width constraint
        return self.createLineForMathList(finalizedList, font:font, style:style, cramped:false, maxWidth: 0)
    }

    static func createLineForMathList(_ mathList:MTMathList?, font:MTFont?, style:MTLineStyle, maxWidth:CGFloat) -> MTMathListDisplay? {
        let finalizedList = mathList?.finalized
        // default is not cramped
        return self.createLineForMathList(finalizedList, font:font, style:style, cramped:false, maxWidth: maxWidth)
    }

    // Internal
    static func createLineForMathList(_ mathList:MTMathList?, font:MTFont?, style:MTLineStyle, cramped:Bool) -> MTMathListDisplay? {
        return self.createLineForMathList(mathList, font:font, style:style, cramped:cramped, spaced:false, maxWidth: 0)
    }

    // Internal
    static func createLineForMathList(_ mathList:MTMathList?, font:MTFont?, style:MTLineStyle, cramped:Bool, maxWidth:CGFloat) -> MTMathListDisplay? {
        return self.createLineForMathList(mathList, font:font, style:style, cramped:cramped, spaced:false, maxWidth: maxWidth)
    }

    // Internal
    static func createLineForMathList(_ mathList:MTMathList?, font:MTFont?, style:MTLineStyle, cramped:Bool, spaced:Bool) -> MTMathListDisplay? {
        return self.createLineForMathList(mathList, font:font, style:style, cramped:cramped, spaced:spaced, maxWidth: 0)
    }

    // Internal
    static func createLineForMathList(_ mathList:MTMathList?, font:MTFont?, style:MTLineStyle, cramped:Bool, spaced:Bool, maxWidth:CGFloat) -> MTMathListDisplay? {
        assert(font != nil)

        // Always use tokenization approach
        // The tokenization path handles both constrained (maxWidth > 0) and unconstrained (maxWidth = 0) rendering
        return createLineForMathListWithTokenization(
            mathList,
            font: font,
            style: style,
            cramped: cramped,
            spaced: spaced,
            maxWidth: maxWidth
        )
    }
    
    static var placeholderColor: MTColor { MTColor.blue }

    /// Layout conventions for fractions and limits, see `MTLayoutConventions.current`
    static var conventions: MTLayoutConventions { MTLayoutConventions.current }

    init(withFont font:MTFont?, style:MTLineStyle, cramped:Bool, spaced:Bool, maxWidth:CGFloat = 0) {
        self.font = font
        self.displayAtoms = [MTDisplay]()
        self.currentPosition = CGPoint.zero
        self.cramped = cramped
        self.spaced = spaced
        self.maxWidth = maxWidth
        self.style = style
    }
    
    static func preprocessMathList(_ ml:MTMathList?) -> [MTMathAtom] {
        // Note: Some of the preprocessing described by the TeX algorithm is done in the finalize method of MTMathList.
        // Specifically rules 5 & 6 in Appendix G are handled by finalize.
        // This function does not do a complete preprocessing as specified by TeX either. It removes any special atom types
        // that are not included in TeX and applies Rule 14 to merge ordinary characters.
        var preprocessed = [MTMathAtom]() //  arrayWithCapacity:ml.atoms.count)
        var prevNode:MTMathAtom! = nil
        // TeX's "most recent previous atom" for Rule 5 (QuickMD): style changes
        // and spaces are not atoms. `prevNode` stays the immediate neighbour,
        // which is what fusing needs.
        var prevNoad:MTMathAtom? = nil
        preprocessed.reserveCapacity(ml!.atoms.count)
        for atom in ml!.atoms {
            if atom.type == .variable || atom.type == .number {
                // This is not a TeX type node. TeX does this during parsing the input.
                // switch to using the italic math font
                // We convert it to ordinary
                let newFont = changeFont(atom.nucleus, fontStyle: atom.fontStyle) // mathItalicize(atom.nucleus)
                atom.type = .ordinary
                atom.nucleus = newFont
            } else if atom.type == .unaryOperator {
                // Neither of these are TeX nodes. TeX treats these as Ordinary. So will we.
                atom.type = .ordinary
            } else if atom.type == .binaryOperator {
                // CRITICAL FIX: Convert binary operators to ordinary (unary) in appropriate contexts
                // According to TeX rules (TeXbook Appendix G, Rule 5), a binary operator is converted
                // to ordinary when it appears after: Bin, Op, Rel, Open, Punct, or at the beginning
                // This handles cases like "=-2" where minus should be unary, not binary
                let shouldConvertToOrdinary: Bool
                if let prevNoad {
                    switch prevNoad.type {
                    case .binaryOperator, .relation, .open, .punctuation, .largeOperator:
                        shouldConvertToOrdinary = true
                    default:
                        shouldConvertToOrdinary = false
                    }
                } else {
                    // At the beginning of the list
                    shouldConvertToOrdinary = true
                }

                if shouldConvertToOrdinary {
                    atom.type = .ordinary
                }
            }

            if atom.type == .ordinary {
                // This is Rule 14 to merge ordinary characters.
                // combine ordinary atoms together
                // CRITICAL FIX: Only fuse atoms with the same fontStyle
                // This prevents fusing roman text (\text{...}) with italic math variables (A, B, etc.)
                // which would cause incorrect line breaking when the combined string is tokenized
                // QuickMD (v1.17): a made letter is drawn by a display of its own
                // (`MTMadeLetter`), never fused into a glyph run.
                if prevNode != nil && prevNode.type == .ordinary && prevNode.subScript == nil && prevNode.superScript == nil && prevNode.fontStyle == atom.fontStyle
                    && !(prevNode is MTMadeLetter) && !(atom is MTMadeLetter) {
                    prevNode.fuse(with: atom)
                    // skip the current node, we are done here.
                    continue
                }
            }
            
            // TODO: add italic correction here or in second pass?
            prevNode = atom
            if atom.type != .style && atom.type != .space { prevNoad = atom }
            preprocessed.append(atom)
        }
        return preprocessed
    }
    
    // returns the size of the font in this style
    static func getStyleSize(_ style:MTLineStyle, font:MTFont?) -> CGFloat {
        let original = font!.fontSize
        let scaled: CGFloat
        switch style {
            case .display, .text:
                scaled = original
            case .script:
                scaled = original * font!.mathTable!.scriptScaleDown
            case .scriptOfScript:
                scaled = original * font!.mathTable!.scriptScriptScaleDown
        }
        // Apply minimum font size threshold to prevent deeply nested exponents
        // from becoming unreadable (common for expressions like 2^{2^{2^2}})
        // Minimum of 6pt ensures readability while maintaining proper hierarchy
        return max(scaled, 6.0)
    }
    
    // MARK: - Spacing
    
    // Returned in units of mu = 1/18 em.
    func getSpacingInMu(_ type: InterElementSpaceType) -> Int {
        // let valid = [MTLineStyle.display, .text]
        switch type {
            case .invalid:  return -1
            case .none:     return 0
            case .thin:     return 3
            case .nsThin:   return style.isNotScript ? 3 : 0;
            case .nsMedium: return style.isNotScript ? 4 : 0;
            case .nsThick:  return style.isNotScript ? 5 : 0;
        }
    }
    
    func getInterElementSpace(_ left: MTMathAtomType, right:MTMathAtomType) -> CGFloat {
        let leftIndex = getInterElementSpaceArrayIndexForType(left, row: true)
        let rightIndex = getInterElementSpaceArrayIndexForType(right, row: false)
        let spaceArray = getInterElementSpaces()[Int(leftIndex)]
        let spaceTypeObj = spaceArray[Int(rightIndex)]
        let spaceType = spaceTypeObj
        // An "invalid" adjacency (e.g. a Relation immediately followed by a
        // Binary Operator, as in `x = -1`) is a valid math list that simply has
        // no defined inter-element spacing. Render it with zero spacing instead
        // of trapping: the previous `assert(spaceType != .invalid, ...)` crashed
        // debug builds on perfectly valid equations, while release builds (where
        // assertions are compiled out) already fell through to `return 0`.
        if spaceType == .invalid { return 0 }

        let spaceMultipler = self.getSpacingInMu(spaceType)
        if spaceMultipler > 0 {
            // 1 em = size of font in pt. space multipler is in multiples mu or 1/18 em
            return CGFloat(spaceMultipler) * styleFont.mathTable!.muUnit
        }
        return 0
    }
    
    
    // MARK: - Subscript/Superscript
    
    func scriptStyle() -> MTLineStyle {
        switch style {
            case .display, .text:          return .script
            case .script, .scriptOfScript: return .scriptOfScript
        }
    }
    
    // subscript is always cramped
    func subscriptCramped() -> Bool { true }
    
    // superscript is cramped only if the current style is cramped
    func superScriptCramped() -> Bool { cramped }
    
    func superScriptShiftUp() -> CGFloat {
        if cramped {
            return styleFont.mathTable!.superscriptShiftUpCramped;
        } else {
            return styleFont.mathTable!.superscriptShiftUp;
        }
    }
    
    // make scripts for the last atom
    // index is the index of the element which is getting the sub/super scripts.
    func makeScripts(_ atom: MTMathAtom?, display:MTDisplay?, index:UInt, delta:CGFloat) {
        guard let atom = atom else { return }
        guard atom.subScript != nil || atom.superScript != nil else { return }
        guard let mathTable = styleFont.mathTable else { return }

        var superScriptShiftUp = 0.0
        var subscriptShiftDown = 0.0

        display?.hasScript = true
        if !(display is MTCTLineDisplay), let display = display {
            // get the font in script style
            let scriptFontSize = Self.getStyleSize(self.scriptStyle(), font:font)
            let scriptFont = font.copy(withSize: scriptFontSize)
            let scriptFontMetrics = scriptFont.mathTable

            // if it is not a simple line then
            if let scriptFontMetrics = scriptFontMetrics {
                superScriptShiftUp = display.ascent - scriptFontMetrics.superscriptBaselineDropMax
                subscriptShiftDown = display.descent + scriptFontMetrics.subscriptBaselineDropMin
            }
        }

        if atom.superScript == nil {
            guard let _subscript = MTTypesetter.createLineForMathList(atom.subScript, font:font, style:self.scriptStyle(), cramped:self.subscriptCramped()) else { return }
            _subscript.type = .ssubscript
            _subscript.index = Int(index)

            subscriptShiftDown = fmax(subscriptShiftDown, mathTable.subscriptShiftDown);
            subscriptShiftDown = fmax(subscriptShiftDown, _subscript.ascent - mathTable.subscriptTopMax);
            // add the subscript
            _subscript.position = CGPointMake(currentPosition.x, currentPosition.y - subscriptShiftDown);
            displayAtoms.append(_subscript)
            // update the position
            currentPosition.x += _subscript.width + mathTable.spaceAfterScript;
            return;
        }
        
        guard let superScript = MTTypesetter.createLineForMathList(atom.superScript, font:font, style:self.scriptStyle(), cramped:self.superScriptCramped()) else { return }
        superScript.type = .superscript
        superScript.index = Int(index);
        superScriptShiftUp = fmax(superScriptShiftUp, self.superScriptShiftUp());
        superScriptShiftUp = fmax(superScriptShiftUp, superScript.descent + mathTable.superscriptBottomMin);

        if atom.subScript == nil {
            superScript.position = CGPointMake(currentPosition.x, currentPosition.y + superScriptShiftUp);
            displayAtoms.append(superScript)
            // update the position
            currentPosition.x += superScript.width + mathTable.spaceAfterScript;
            return;
        }
        guard let ssubscript = MTTypesetter.createLineForMathList(atom.subScript, font:font, style:self.scriptStyle(), cramped:self.subscriptCramped()) else { return }
        ssubscript.type = .ssubscript
        ssubscript.index = Int(index)
        subscriptShiftDown = fmax(subscriptShiftDown, mathTable.subscriptShiftDown);

        // joint positioning of subscript & superscript
        let subSuperScriptGap = (superScriptShiftUp - superScript.descent) + (subscriptShiftDown - ssubscript.ascent);
        if (subSuperScriptGap < mathTable.subSuperscriptGapMin) {
            // Set the gap to atleast as much
            subscriptShiftDown += mathTable.subSuperscriptGapMin - subSuperScriptGap;
            let superscriptBottomDelta = mathTable.superscriptBottomMaxWithSubscript - (superScriptShiftUp - superScript.descent);
            if (superscriptBottomDelta > 0) {
                // superscript is lower than the max allowed by the font with a subscript.
                superScriptShiftUp += superscriptBottomDelta;
                subscriptShiftDown -= superscriptBottomDelta;
            }
        }
        // The delta is the italic correction above that shift superscript position
        superScript.position = CGPointMake(currentPosition.x + delta, currentPosition.y + superScriptShiftUp);
        displayAtoms.append(superScript)
        ssubscript.position = CGPointMake(currentPosition.x, currentPosition.y - subscriptShiftDown);
        displayAtoms.append(ssubscript)
        currentPosition.x += max(superScript.width + delta, ssubscript.width) + mathTable.spaceAfterScript;
    }
    
    // MARK: - Helper Functions

    /// Safely converts an NSRange location to UInt, returning 0 if the location is invalid (NSNotFound)
    /// This prevents "Negative value is not representable" crashes when converting NSNotFound to UInt
    private func safeUIntFromLocation(_ location: Int) -> UInt {
        if location == NSNotFound || location < 0 {
            return 0
        }
        return UInt(location)
    }

    // MARK: - Fractions

    func numeratorShiftUp(_ hasRule:Bool) -> CGFloat {
        if hasRule {
            if style == .display {
                return styleFont.mathTable!.fractionNumeratorDisplayStyleShiftUp
            } else {
                return styleFont.mathTable!.fractionNumeratorShiftUp
            }
        } else {
            if style == .display {
                return styleFont.mathTable!.stackTopDisplayStyleShiftUp
            } else {
                return styleFont.mathTable!.stackTopShiftUp
            }
        }
    }
    
    func numeratorGapMin() -> CGFloat {
        // TeX/KaTeX use the (small) text-style gap min for inline fractions, which
        // makes the numerator hug the bar. We intentionally use the larger
        // display-style clearance for text style too, so inline fractions get the
        // same breathing room as display fractions. The smaller script styles keep
        // their compact gap so deeply nested fractions are not over-spaced.
        if style == .display || style == .text {
            return styleFont.mathTable!.fractionNumeratorDisplayStyleGapMin;
        } else {
            return styleFont.mathTable!.fractionNumeratorGapMin;
        }
    }
    
    func denominatorShiftDown(_ hasRule:Bool) -> CGFloat {
        if hasRule {
            if style == .display {
                return styleFont.mathTable!.fractionDenominatorDisplayStyleShiftDown;
            } else {
                return styleFont.mathTable!.fractionDenominatorShiftDown;
            }
        } else {
            if style == .display {
                return styleFont.mathTable!.stackBottomDisplayStyleShiftDown;
            } else {
                return styleFont.mathTable!.stackBottomShiftDown;
            }
        }
    }
    
    func denominatorGapMin() -> CGFloat {
        // See numeratorGapMin(): inline (text) fractions use the larger
        // display-style clearance so the denominator does not hug the bar.
        if style == .display || style == .text {
            return styleFont.mathTable!.fractionDenominatorDisplayStyleGapMin;
        } else {
            return styleFont.mathTable!.fractionDenominatorGapMin;
        }
    }
    
    func stackGapMin() -> CGFloat {
        if style == .display {
            return styleFont.mathTable!.stackDisplayStyleGapMin;
        } else {
            return styleFont.mathTable!.stackGapMin;
        }
    }
    
    func fractionDelimiterHeight()-> CGFloat {
        if style == .display {
            return styleFont.mathTable!.fractionDelimiterDisplayStyleSize;
        } else {
            return styleFont.mathTable!.fractionDelimiterSize;
        }
    }
    
    func fractionStyle() -> MTLineStyle {
        if Self.conventions == .tex {
            // TeX: numerator and denominator one style smaller (display → text → script → scriptscript)
            return style == .scriptOfScript ? .scriptOfScript : style.inc()
        }
        // Keep fractions at the same style level instead of incrementing.
        // This ensures that fraction numerators/denominators have the same
        // font size as regular text, preventing them from appearing too small
        // in inline mode or when nested.
        return style
    }

    /// Whether the limits of an operator with limits (\sum, \lim, ...) go above and below it in the
    /// current style; otherwise they are set to its side like scripts.
    func limitsAboveAndBelow(_ op: MTLargeOperator) -> Bool {
        Self.limitsAboveAndBelow(op, style: style)
    }

    static func limitsAboveAndBelow(_ op: MTLargeOperator, style: MTLineStyle) -> Bool {
        guard op.limits else { return false }
        return style == .display || (style == .text && conventions == .readable)
    }

    /// The font for laying out a part in `newStyle` inside a list laid out in `style` with `font`,
    /// which already has the size of `style`.
    static func font(_ font: MTFont, from style: MTLineStyle, to newStyle: MTLineStyle) -> MTFont {
        guard newStyle != style, let mathTable = font.mathTable else { return font }
        func scale(_ style: MTLineStyle) -> CGFloat {
            switch style {
            case .display, .text: return 1
            case .script: return mathTable.scriptScaleDown
            case .scriptOfScript: return mathTable.scriptScriptScaleDown
            }
        }
        let ratio = scale(newStyle) / scale(style)
        return ratio == 1 ? font : font.copy(withSize: max(font.fontSize * ratio, 6.0))
    }
    
    func makeFraction(_ frac:MTFraction?) -> MTDisplay? {
        guard let frac = frac else { return nil }

        // lay out the parts of the fraction
        let numeratorStyle: MTLineStyle
        let denominatorStyle: MTLineStyle

        if frac.isContinuedFraction {
            // Continued fractions always use display style
            numeratorStyle = .display
            denominatorStyle = .display
        } else {
            // Regular fractions use adaptive style; \dfrac and \tfrac start both parts with the style to use
            let fractionStyle = self.fractionStyle;
            numeratorStyle = (frac.numerator?.atoms.first as? MTMathStyle)?.style ?? fractionStyle()
            denominatorStyle = (frac.denominator?.atoms.first as? MTMathStyle)?.style ?? fractionStyle()
        }

        let numeratorDisplay = MTTypesetter.createLineForMathList(frac.numerator, font:Self.font(font, from: style, to: numeratorStyle), style:numeratorStyle, cramped:false)
        let denominatorDisplay = MTTypesetter.createLineForMathList(frac.denominator, font:Self.font(font, from: style, to: denominatorStyle), style:denominatorStyle, cramped:true)

        // Handle empty numerator or denominator by creating empty displays
        let numDisplay = numeratorDisplay ?? MTMathListDisplay(withDisplays: [], range: NSMakeRange(0, 0))
        let denomDisplay = denominatorDisplay ?? MTMathListDisplay(withDisplays: [], range: NSMakeRange(0, 0))

        // determine the location of the numerator
        var numeratorShiftUp = self.numeratorShiftUp(frac.hasRule)
        var denominatorShiftDown = self.denominatorShiftDown(frac.hasRule)
        let barLocation = styleFont.mathTable!.axisHeight
        let barThickness = frac.hasRule ? styleFont.mathTable!.fractionRuleThickness : 0

        if frac.hasRule {
            // This is the difference between the lowest edge of the numerator and the top edge of the fraction bar
            let distanceFromNumeratorToBar = (numeratorShiftUp - numDisplay.descent) - (barLocation + barThickness/2);
            // The distance should at least be displayGap
            let minNumeratorGap = self.numeratorGapMin;
            if distanceFromNumeratorToBar < minNumeratorGap() {
                // This makes the distance between the bottom of the numerator and the top edge of the fraction bar
                // at least minNumeratorGap.
                numeratorShiftUp += (minNumeratorGap() - distanceFromNumeratorToBar);
            }

            // Do the same for the denominator
            // This is the difference between the top edge of the denominator and the bottom edge of the fraction bar
            let distanceFromDenominatorToBar = (barLocation - barThickness/2) - (denomDisplay.ascent - denominatorShiftDown);
            // The distance should at least be denominator gap
            let minDenominatorGap = self.denominatorGapMin;
            if distanceFromDenominatorToBar < minDenominatorGap() {
                // This makes the distance between the top of the denominator and the bottom of the fraction bar to be exactly
                // minDenominatorGap
                denominatorShiftDown += (minDenominatorGap() - distanceFromDenominatorToBar);
            }
        } else {
            // This is the distance between the numerator and the denominator
            let clearance = (numeratorShiftUp - numDisplay.descent) - (denomDisplay.ascent - denominatorShiftDown);
            // This is the minimum clearance between the numerator and denominator.
            // For ruleless fractions (like binom, choose, atop), use 1.5x the standard gap
            // for better visual separation, following TeX's approach for binomial coefficients
            let minGap = self.stackGapMin() * 1.5
            if clearance < minGap {
                numeratorShiftUp += (minGap - clearance)/2;
                denominatorShiftDown += (minGap - clearance)/2;
            }
        }

        let display = MTFractionDisplay(withNumerator: numDisplay, denominator: denomDisplay, position: currentPosition, range: frac.indexRange)

        display.numeratorUp = numeratorShiftUp;
        display.denominatorDown = denominatorShiftDown;
        display.lineThickness = barThickness;
        display.linePosition = barLocation;
        if frac.leftDelimiter.isEmpty && frac.rightDelimiter.isEmpty {
            if Self.conventions == .tex {
                // TeX encloses a fraction in null delimiters of \nulldelimiterspace (1.2pt = 0.12em)
                let space = styleFont.fontSize * 0.12
                display.position = CGPoint(x: space, y: 0)
                let padded = MTMathListDisplay(withDisplays: [display], range: frac.indexRange)
                padded.width = display.width + 2 * space
                padded.position = currentPosition
                return padded
            }
            return display
        } else {
            return self.addDelimitersToFractionDisplay(display, forFraction: frac)
        }
    }

    func addDelimitersToFractionDisplay(_ display: MTFractionDisplay, forFraction frac: MTFraction) -> MTDisplay {
        assert(!frac.leftDelimiter.isEmpty || !frac.rightDelimiter.isEmpty, "Fraction should have delimiters to call this function")

        var innerElements = [MTDisplay]()
        let glyphHeight = self.fractionDelimiterHeight
        var position = CGPoint.zero
        if !frac.leftDelimiter.isEmpty {
            if let leftGlyph = self.findGlyphForBoundary(frac.leftDelimiter, withHeight: glyphHeight()) {
                leftGlyph.position = position
                position.x += leftGlyph.width
                innerElements.append(leftGlyph)
            }
        }

        display.position = position
        position.x += display.width
        innerElements.append(display)

        if !frac.rightDelimiter.isEmpty {
            if let rightGlyph = self.findGlyphForBoundary(frac.rightDelimiter, withHeight: glyphHeight()) {
                rightGlyph.position = position
                position.x += rightGlyph.width
                innerElements.append(rightGlyph)
            }
        }
        let innerDisplay = MTMathListDisplay(withDisplays: innerElements, range: frac.indexRange)
        innerDisplay.position = currentPosition
        return innerDisplay
    }
    
    // MARK: - Radicals
    
    func radicalVerticalGap() -> CGFloat {
        if style == .display {
            return styleFont.mathTable!.radicalDisplayStyleVerticalGap
        } else {
            return styleFont.mathTable!.radicalVerticalGap
        }
    }
    
    func getRadicalGlyphWithHeight(_ radicalHeight:CGFloat) -> MTDisplayDS? {
        var glyphAscent=CGFloat(0), glyphDescent=CGFloat(0), glyphWidth=CGFloat(0)
        
        let radicalGlyph = self.findGlyphForCharacterAtIndex("\u{221A}".startIndex, inString:"\u{221A}")
        let glyph = self.findGlyph(radicalGlyph, withHeight:radicalHeight, glyphAscent:&glyphAscent, glyphDescent:&glyphDescent, glyphWidth:&glyphWidth)
        
        var glyphDisplay:MTDisplayDS?
        if glyphAscent + glyphDescent < radicalHeight {
            // the glyphs is not as large as required. A glyph needs to be constructed using the extenders.
            glyphDisplay = self.constructGlyph(radicalGlyph, withHeight:radicalHeight)
        }
        
        if glyphDisplay == nil {
            // No constructed display so use the glyph we got.
            glyphDisplay = MTGlyphDisplay(withGlpyh: glyph, range: NSMakeRange(NSNotFound, 0), font:styleFont)
            glyphDisplay!.ascent = glyphAscent;
            glyphDisplay!.descent = glyphDescent;
            glyphDisplay!.width = glyphWidth;
        }
        return glyphDisplay;
    }
    
    func makeRadical(_ radicand:MTMathList?, range:NSRange) -> MTRadicalDisplay? {
        let innerDisplay = MTTypesetter.createLineForMathList(radicand, font:font, style:style, cramped:true)!
        var clearance = self.radicalVerticalGap()
        let radicalRuleThickness = styleFont.mathTable!.radicalRuleThickness
        let radicalHeight = innerDisplay.ascent + innerDisplay.descent + clearance + radicalRuleThickness
        
        let glyph = self.getRadicalGlyphWithHeight(radicalHeight)!
        
        // Note this is a departure from Latex. Latex assumes that glyphAscent == thickness.
        // Open type math makes no such assumption, and ascent and descent are independent of the thickness.
        // Latex computes delta as descent - (h(inner) + d(inner) + clearance)
        // but since we may not have ascent == thickness, we modify the delta calculation slightly.
        // If the font designer followes Latex conventions, it will be identical.
        let delta = (glyph.descent + glyph.ascent) - (innerDisplay.ascent + innerDisplay.descent + clearance + radicalRuleThickness)
        if delta > 0 {
            clearance += delta/2  // increase the clearance to center the radicand inside the sign.
        }
        
        // we need to shift the radical glyph up, to coincide with the baseline of inner.
        // The new ascent of the radical glyph should be thickness + adjusted clearance + h(inner)
        let radicalAscent = radicalRuleThickness + clearance + innerDisplay.ascent
        let shiftUp = radicalAscent - glyph.ascent  // Note: if the font designer followed latex conventions, this is the same as glyphAscent == thickness.
        glyph.shiftDown = -shiftUp
        
        let radical = MTRadicalDisplay(withRadicand: innerDisplay, glyph: glyph, position: currentPosition, range: range)
        radical.ascent = radicalAscent + styleFont.mathTable!.radicalExtraAscender
        radical.topKern = styleFont.mathTable!.radicalExtraAscender
        radical.lineThickness = radicalRuleThickness
        // Note: Until we have radical construction from parts, it is possible that glyphAscent+glyphDescent is less
        // than the requested height of the glyph (i.e. radicalHeight), so in the case the innerDisplay has a larger
        // descent we use the innerDisplay's descent.
        radical.descent = max(glyph.ascent + glyph.descent - radicalAscent, innerDisplay.descent)
        radical.width = glyph.width + innerDisplay.width
        return radical
    }
    
    // MARK: - Glyphs
    
    func findGlyph(_ glyph:CGGlyph, withHeight height:CGFloat, glyphAscent:inout CGFloat, glyphDescent:inout CGFloat, glyphWidth:inout CGFloat) -> CGGlyph {
        let variants = styleFont.mathTable!.getVerticalVariantsForGlyph(glyph)
        let numVariants = variants.count;
        var glyphs = [CGGlyph]()// numVariants)
        glyphs.reserveCapacity(numVariants)
        for i in 0 ..< numVariants {
            let glyph = variants[i]!.uint16Value
            glyphs.append(glyph)
        }
        
        var bboxes = [CGRect](repeating: CGRect.zero, count: numVariants)
        var advances = [CGSize](repeating: CGSize.zero, count: numVariants)
        
        // Get the bounds for these glyphs
        CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, glyphs, &bboxes, numVariants)
        CTFontGetAdvancesForGlyphs(styleFont.ctFont, .horizontal, glyphs, &advances, numVariants);
        var ascent=CGFloat(0), descent=CGFloat(0), width=CGFloat(0)
        for i in 0..<numVariants {
            let bounds = bboxes[i]
            width = advances[i].width;
            getBboxDetails(bounds, ascent: &ascent, descent: &descent);
            
            if (ascent + descent >= height) {
                glyphAscent = ascent;
                glyphDescent = descent;
                glyphWidth = width;
                return glyphs[i]
            }
        }
        glyphAscent = ascent;
        glyphDescent = descent;
        glyphWidth = width;
        return glyphs[numVariants - 1]
    }
    
    func constructGlyph(_ glyph:CGGlyph, withHeight glyphHeight:CGFloat) -> MTGlyphConstructionDisplay? {
        let parts = styleFont.mathTable!.getVerticalGlyphAssembly(forGlyph: glyph)
        if parts.count == 0 {
            return nil
        }
        var glyphs = [NSNumber](), offsets = [NSNumber]()
        var height:CGFloat=0
        self.constructGlyphWithParts(parts, glyphHeight:glyphHeight, glyphs:&glyphs, offsets:&offsets, height:&height)
        var first = glyphs[0].uint16Value
        let width = CTFontGetAdvancesForGlyphs(styleFont.ctFont, .horizontal, &first, nil, 1);
        let display = MTGlyphConstructionDisplay(withGlyphs: glyphs, offsets: offsets, font: styleFont)
        display.width = width;
        display.ascent = height;
        display.descent = 0;   // it's upto the rendering to adjust the display up or down.
        return display;
    }
    
    func constructGlyphWithParts(_ parts:[GlyphPart], glyphHeight:CGFloat, glyphs:inout [NSNumber], offsets:inout [NSNumber], height:inout CGFloat) {
        // Loop forever until the glyph height is valid
        for numExtenders in 0..<Int.max {
            var glyphsRv = [NSNumber]()
            var offsetsRv = [NSNumber]()
            
            var prev:GlyphPart? = nil;
            let minDistance = styleFont.mathTable!.minConnectorOverlap;
            var minOffset = CGFloat(0)
            var maxDelta = CGFloat.greatestFiniteMagnitude  // the maximum amount we can increase the offsets by
            
            for part in parts {
                var repeats = 1;
                if part.isExtender {
                    repeats = numExtenders;
                }
                // add the extender num extender times
                for _ in 0 ..< repeats {
                    glyphsRv.append(NSNumber(value: part.glyph)) // addObject:[NSNumber numberWithShort:part.glyph])
                    if prev != nil {
                        let maxOverlap = min(prev!.endConnectorLength, part.startConnectorLength);
                        // the minimum amount we can add to the offset
                        let minOffsetDelta = prev!.fullAdvance - maxOverlap;
                        // The maximum amount we can add to the offset.
                        let maxOffsetDelta = prev!.fullAdvance - minDistance;
                        // we can increase the offsets by at most max - min.
                        maxDelta = min(maxDelta, maxOffsetDelta - minOffsetDelta);
                        minOffset = minOffset + minOffsetDelta;
                    }
                    offsetsRv.append(NSNumber(floatLiteral: minOffset))  // addObject:[NSNumber numberWithFloat:minOffset])
                    prev = part
                }
            }
            
            assert(glyphsRv.count == offsetsRv.count, "Offsets should match the glyphs");
            if prev == nil {
                continue;   // maybe only extenders
            }
            let minHeight = minOffset + prev!.fullAdvance
            let maxHeight = minHeight + maxDelta * CGFloat(glyphsRv.count - 1)
            if (minHeight >= glyphHeight) {
                // we are done
                glyphs = glyphsRv;
                offsets = offsetsRv;
                height = minHeight;
                return;
            } else if (glyphHeight <= maxHeight) {
                // spread the delta equally between all the connectors
                let delta = glyphHeight - minHeight;
                let deltaIncrease = Float(delta) / Float(glyphsRv.count - 1)
                var lastOffset = CGFloat(0)
                for i in 0..<offsetsRv.count {
                    let offset = offsetsRv[i].floatValue + Float(i)*deltaIncrease;
                    offsetsRv[i] = NSNumber(value:offset)
                    lastOffset = CGFloat(offset)
                }
                // we are done
                glyphs = glyphsRv
                offsets = offsetsRv
                height = lastOffset + prev!.fullAdvance;
                return;
            }
        }
    }
    
    func findGlyphForCharacterAtIndex(_ index:String.Index, inString str:String) -> CGGlyph {
        // Get the character at index taking into account UTF-32 characters
        var chars = Array(str[index].utf16)

        // Get the glyph from the font
        var glyph = [CGGlyph](repeating: CGGlyph.zero, count: chars.count)
        let found = CTFontGetGlyphsForCharacters(styleFont.ctFont, &chars, &glyph, chars.count)
        if !found {
            // Try fallback font if available
            if let fallbackFont = styleFont.fallbackFont {
                let fallbackFound = CTFontGetGlyphsForCharacters(fallbackFont, &chars, &glyph, chars.count)
                if fallbackFound {
                    return glyph[0]
                }
            }
            // the font did not contain a glyph for our character, so we just return 0 (notdef)
            return 0
        }
        return glyph[0]
    }
    
    // MARK: - Large Operators
    
    func makeLargeOp(_ op:MTLargeOperator!) -> MTDisplay?  {
        // Show limits above/below in display mode
        // For inline mode, we still center limits below for operators like \lim, but with tighter spacing
        // (unless conventions is .tex, which sets them to the side like TeX)
        let limits = limitsAboveAndBelow(op)
        var delta = CGFloat(0)
        if let name = self.operatorNameList(op),
           let nameDisplay = MTTypesetter.createLineForMathList(name, font: font, style: style, cramped: cramped) {
            nameDisplay.position = currentPosition
            return self.addLimitsToDisplay(nameDisplay, forOperator: op, delta: 0)
        }
        // One glyph for a symbol (\sum); an operator's name is text (QuickMD, v1.17:
        // `MTLargeOperator.isOperatorName`).
        if op.nucleus.count == 1 && !op.isOperatorName {
            var glyph = self.findGlyphForCharacterAtIndex(op.nucleus.startIndex, inString:op.nucleus)
            if glyph != 0 {
                // Enlarge large operators to make them visually distinctive
                if style == .display {
                    // Display style: use large variant for mathematical display mode (~2.2em)
                    glyph = styleFont.mathTable!.getLargerGlyph(glyph, forDisplayStyle: true)
                } else if style == .text {
                    // Text/inline style: use moderately larger variant to ensure operator is taller than surrounding text
                    glyph = styleFont.mathTable!.getLargerGlyph(glyph, forDisplayStyle: false)
                }
                // Script and scriptOfScript styles keep base size (compact rendering)
            }
            // This is be the italic correction of the character.
            delta = styleFont.mathTable!.getItalicCorrection(glyph)

            // vertically center
            let bbox = CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &glyph, nil, 1);
            let width = CTFontGetAdvancesForGlyphs(styleFont.ctFont, .horizontal, &glyph, nil, 1);
            var ascent=CGFloat(0), descent=CGFloat(0)
            getBboxDetails(bbox, ascent: &ascent, descent: &descent)
            let shiftDown = 0.5*(ascent - descent) - styleFont.mathTable!.axisHeight;
            let glyphDisplay = MTGlyphDisplay(withGlpyh: glyph, range: op.indexRange, font: styleFont)
            glyphDisplay.ascent = ascent;
            glyphDisplay.descent = descent;
            glyphDisplay.width = width;
            if (op.subScript != nil) && !limits {
                // Remove italic correction from the width of the glyph if
                // there is a subscript and limits is not set.
                glyphDisplay.width -= delta;
            }
            glyphDisplay.shiftDown = shiftDown;
            glyphDisplay.position = currentPosition;
            return self.addLimitsToDisplay(glyphDisplay, forOperator:op, delta:delta)
        } else {
            // Create a regular node
            let line = NSMutableAttributedString(string: op.nucleus)
            // add the font
            line.addAttribute(kCTFontAttributeName as NSAttributedString.Key, value:styleFont.ctFont!, range:NSMakeRange(0, line.length))
            let displayAtom = MTCTLineDisplay(withString: line, position: currentPosition, range: op.indexRange, font: styleFont, atoms: [op])
            return self.addLimitsToDisplay(displayAtom, forOperator:op, delta:0)
        }
    }
    
    /// QuickMD (v1.17): the list an operator's name is drawn from, or nil to
    /// draw its nucleus as text: the name as typed when it holds commands
    /// (`MTLargeOperator.nameList`), or the name's characters, upright, one
    /// atom each, when the font has no glyph for one of them —
    /// `\operatorname{ż}` was a missing-glyph box in KpMath Light and Sans,
    /// Asana, Euler, Noto Sans and Lete Sans, and a longer name took the
    /// letter from Helvetica or Times. The styled-letters pass then builds
    /// the letter from the font's own base and mark
    /// (`preparingStyledLetters`); only a letter no form of the font holds is
    /// left to the system's fallback font (ł in Euler).
    func operatorNameList(_ op: MTLargeOperator) -> MTMathList? {
        if let list = op.nameList { return list }
        guard let ctFont = styleFont.ctFont else { return nil }
        let missing = op.nucleus.contains { character in
            let scalars = MTMathAtomFactory.canonicallyComposed(String(character)).unicodeScalars
            guard scalars.count == 1, let scalar = scalars.first else { return false }
            let utf16 = Array(String(scalar).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            return !CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count) || glyphs[0] == 0
        }
        guard missing else { return nil }
        let list = MTMathList()
        for character in op.nucleus {
            let atom = MTMathAtom(type: .ordinary, value: String(character))
            atom.fontStyle = .roman
            atom.indexRange = op.indexRange
            list.add(atom)
        }
        return list
    }

    func addLimitsToDisplay(_ display:MTDisplay?, forOperator op:MTLargeOperator, delta:CGFloat) -> MTDisplay? {
        // If there is no subscript or superscript, just return the current display
        if op.subScript == nil && op.superScript == nil {
            currentPosition.x += display!.width
            return display;
        }
        // Show limits above/below in both display and text (inline) modes
        if limitsAboveAndBelow(op) {
            // make limits (above/below positioning)
            var superScript:MTMathListDisplay? = nil, subScript:MTMathListDisplay? = nil

            // Scale font for script style before creating scripts
            // This matches how MTDisplayPreRenderer.renderScript() handles script sizing
            let scriptStyle = self.scriptStyle()
            let scriptFontSize = MTTypesetter.getStyleSize(scriptStyle, font: font)
            let scriptFont = font.copy(withSize: scriptFontSize)

            if op.superScript != nil {
                superScript = MTTypesetter.createLineForMathList(op.superScript, font:scriptFont, style:scriptStyle, cramped:self.superScriptCramped())
            }
            if op.subScript != nil {
                subScript = MTTypesetter.createLineForMathList(op.subScript, font:scriptFont, style:scriptStyle, cramped:self.subscriptCramped())
            }
            assert((superScript != nil) || (subScript != nil), "At least one of superscript or subscript should have been present.");
            let opsDisplay = MTLargeOpLimitsDisplay(withNucleus:display, upperLimit:superScript, lowerLimit:subScript, limitShift:delta/2, extraPadding:0)

            // Use standard OpenType MATH metrics for limit spacing
            if superScript != nil {
                let upperLimitGap = max(styleFont.mathTable!.upperLimitGapMin, styleFont.mathTable!.upperLimitBaselineRiseMin - superScript!.descent);
                opsDisplay.upperLimitGap = upperLimitGap;
            }
            if subScript != nil {
                let lowerLimitGap = max(styleFont.mathTable!.lowerLimitGapMin, styleFont.mathTable!.lowerLimitBaselineDropMin - subScript!.ascent);
                opsDisplay.lowerLimitGap = lowerLimitGap;
            }
            opsDisplay.position = currentPosition;
            opsDisplay.range = op.indexRange;
            currentPosition.x += opsDisplay.width;
            return opsDisplay;
        } else {
            currentPosition.x += display!.width;
            self.makeScripts(op, display:display, index:safeUIntFromLocation(op.indexRange.location), delta:delta)
            return display;
        }
    }
    
    // MARK: - Large delimiters
    
    // Delimiter shortfall from plain.tex
    static let kDelimiterFactor = CGFloat(901)
    static let kDelimiterShortfallPoints = CGFloat(5)
    
    func makeLeftRight(_ inner: MTInner?, maxWidth: CGFloat = 0) -> MTDisplay? {
        assert(inner!.leftBoundary != nil || inner!.rightBoundary != nil, "Inner should have a boundary to call this function");

        let glyphHeight: CGFloat

        // Typeset the inner content at most once. The resulting display is reused
        // for both the delimiter height calculation and the placement below.
        var innerListDisplay: MTMathListDisplay? = nil

        // Check if we have an explicit delimiter height (from \big, \Big, etc.)
        if let delimiterMultiplier = inner!.delimiterHeight {
            // delimiterHeight is a multiplier (e.g., 1.2, 1.8, 2.4, 3.0)
            // Multiply by font size to get actual height
            glyphHeight = styleFont.fontSize * delimiterMultiplier
        } else {
            // Calculate height based on inner content (for \left...\right)
            innerListDisplay = MTTypesetter.createLineForMathList(inner!.innerList, font:font, style:style, cramped:cramped, spaced:true, maxWidth:maxWidth)
            let axisHeight = styleFont.mathTable!.axisHeight
            // delta is the max distance from the axis
            let delta = max(innerListDisplay!.ascent - axisHeight, innerListDisplay!.descent + axisHeight);
            let d1 = (delta / 500) * MTTypesetter.kDelimiterFactor;  // This represents atleast 90% of the formula
            let d2 = 2 * delta - MTTypesetter.kDelimiterShortfallPoints;  // This represents a shortfall of 5pt
            // The size of the delimiter glyph should cover at least 90% of the formula or
            // be at most 5pt short.
            glyphHeight = max(d1, d2);
        }

        var innerElements = [MTDisplay]()
        var position = CGPoint.zero

        // Add horizontal padding between delimiters and content
        // Use 2 mu (about 1/9 em) for breathing room, matching TeX standards
        let delimiterPadding = styleFont.mathTable!.muUnit * 2

        if inner!.leftBoundary != nil && !inner!.leftBoundary!.nucleus.isEmpty {
            let leftGlyph = self.findGlyphForBoundary(inner!.leftBoundary!.nucleus, withHeight:glyphHeight)
            leftGlyph!.position = position
            position.x += leftGlyph!.width
            innerElements.append(leftGlyph!)
            // Add padding after left delimiter
            position.x += delimiterPadding
        }

        // Only include inner content if not using explicit delimiter height
        // (explicit height commands like \big produce standalone delimiters).
        // Reuse the display already typeset for the height calculation above so the
        // inner list is never typeset twice (see issue #66).
        if inner!.delimiterHeight == nil, let innerListDisplay {
            innerListDisplay.position = position;
            position.x += innerListDisplay.width;
            innerElements.append(innerListDisplay)
        }

        if inner!.rightBoundary != nil && !inner!.rightBoundary!.nucleus.isEmpty {
            // Add padding before right delimiter
            position.x += delimiterPadding
            let rightGlyph = self.findGlyphForBoundary(inner!.rightBoundary!.nucleus, withHeight:glyphHeight)
            rightGlyph!.position = position;
            position.x += rightGlyph!.width;
            innerElements.append(rightGlyph!)
        }
        let innerDisplay = MTMathListDisplay(withDisplays: innerElements, range: inner!.indexRange)
        return innerDisplay
    }
    
    func findGlyphForBoundary(_ delimiter:String, withHeight glyphHeight:CGFloat) -> MTDisplay? {
        var glyphAscent=CGFloat(0), glyphDescent=CGFloat(0), glyphWidth=CGFloat(0)
        let leftGlyph = self.findGlyphForCharacterAtIndex(delimiter.startIndex, inString:delimiter)
        let glyph = self.findGlyph(leftGlyph, withHeight:glyphHeight, glyphAscent:&glyphAscent, glyphDescent:&glyphDescent, glyphWidth:&glyphWidth)
        
        var glyphDisplay:MTDisplayDS?
        if (glyphAscent + glyphDescent < glyphHeight) {
            // we didn't find a pre-built glyph that is large enough
            glyphDisplay = self.constructGlyph(leftGlyph, withHeight:glyphHeight)
        }
        
        if glyphDisplay == nil {
            // Create a glyph display
            glyphDisplay = MTGlyphDisplay(withGlpyh: glyph, range: NSMakeRange(NSNotFound, 0), font:styleFont)
            glyphDisplay!.ascent = glyphAscent;
            glyphDisplay!.descent = glyphDescent;
            glyphDisplay!.width = glyphWidth;
        }
        // Center the glyph on the axis
        let shiftDown = 0.5*(glyphDisplay!.ascent - glyphDisplay!.descent) - styleFont.mathTable!.axisHeight;
        glyphDisplay!.shiftDown = shiftDown;
        return glyphDisplay;
    }
    
    // MARK: - Underline/Overline
    
    func makeUnderline(_ under:MTUnderLine?) -> MTDisplay? {
        let innerListDisplay = MTTypesetter.createLineForMathList(under!.innerList, font:font, style:style, cramped:cramped)
        let underDisplay = MTLineDisplay(withInner: innerListDisplay, position: currentPosition, range: under!.indexRange)
        // Move the line down by the vertical gap.
        underDisplay.lineShiftUp = -(innerListDisplay!.descent + styleFont.mathTable!.underbarVerticalGap);
        underDisplay.lineThickness = styleFont.mathTable!.underbarRuleThickness;
        underDisplay.ascent = innerListDisplay!.ascent
        underDisplay.descent = innerListDisplay!.descent + styleFont.mathTable!.underbarVerticalGap + styleFont.mathTable!.underbarRuleThickness + styleFont.mathTable!.underbarExtraDescender;
        underDisplay.width = innerListDisplay!.width;
        return underDisplay;
    }
    
    func makeOverline(_ over:MTOverLine?) -> MTDisplay? {
        let innerListDisplay = MTTypesetter.createLineForMathList(over!.innerList, font:font, style:style, cramped:true)
        let overDisplay = MTLineDisplay(withInner:innerListDisplay, position:currentPosition, range:over!.indexRange)
        overDisplay.lineShiftUp = innerListDisplay!.ascent + styleFont.mathTable!.overbarVerticalGap;
        overDisplay.lineThickness = styleFont.mathTable!.underbarRuleThickness;
        overDisplay.ascent = innerListDisplay!.ascent + styleFont.mathTable!.overbarVerticalGap + styleFont.mathTable!.overbarRuleThickness + styleFont.mathTable!.overbarExtraAscender;
        overDisplay.descent = innerListDisplay!.descent;
        overDisplay.width = innerListDisplay!.width;
        return overDisplay;
    }
    
    // MARK: - Boxed

    func makeBoxed(_ boxed: MTBoxed) -> MTDisplay? {
        // Like \fbox{$\displaystyle ...$}: the list in display style, 0.3em from a frame as thick as a fraction rule
        guard let mathTable = styleFont.mathTable,
              let inner = MTTypesetter.createLineForMathList(boxed.innerList ?? MTMathList(), font: font, style: .display, cramped: cramped) else { return nil }
        let display = MTBoxDisplay(withInner: inner, padding: styleFont.fontSize * 0.3, ruleThickness: mathTable.fractionRuleThickness, range: boxed.indexRange)
        display.position = currentPosition
        return display
    }

    // MARK: - Braces, stacks and extensible arrows

    /// `\underbrace{...}_{label}`, `\overbrace{...}^{label}`, `\overset`, `\underset`, `\stackrel` and
    /// `\xrightarrow[below]{above}`: the list with a brace as wide as itself, nothing, or an arrow as wide
    /// as its labels; the scripts are set above and below it like limits, centered.
    func makeStack(_ innerList: MTMathList?, over: Bool, decoration: MTOverUnderDecoration, atom: MTMathAtom) -> MTDisplay? {
        guard let mathTable = styleFont.mathTable,
              let inner = MTTypesetter.createLineForMathList(innerList ?? MTMathList(), font: font, style: style, cramped: over || cramped) else { return nil }
        let scriptStyle = self.scriptStyle()
        let scriptFont = font.copy(withSize: MTTypesetter.getStyleSize(scriptStyle, font: font))
        let upper = atom.superScript.flatMap { MTTypesetter.createLineForMathList($0, font: scriptFont, style: scriptStyle, cramped: self.superScriptCramped()) }
        let lower = atom.subScript.flatMap { MTTypesetter.createLineForMathList($0, font: scriptFont, style: scriptStyle, cramped: self.subscriptCramped()) }

        let nucleus: MTDisplay
        switch decoration {
        case .brace:
            nucleus = makeBraceNucleus(inner, over: over, atom: atom)
        case .arrow(let arrow):
            // As wide as the wider label with 0.5em on each side, at least 1.75em; on the baseline like a relation
            let labels = max(upper?.width ?? 0, lower?.width ?? 0)
            let width = max(labels + styleFont.fontSize, styleFont.fontSize * 1.75)
            nucleus = makeStretchedGlyph(arrow.character, bars: arrow.shafts, width: width, inner: nil, atom: atom) ?? inner
        case .nothing, .line:
            nucleus = inner
        }

        guard upper != nil || lower != nil else {
            nucleus.position = currentPosition
            return nucleus
        }
        let display = MTLargeOpLimitsDisplay(withNucleus: nucleus, upperLimit: upper, lowerLimit: lower, limitShift: 0, extraPadding: 0)
        let arrowGap = styleFont.fontSize * 0.1
        if let upper {
            switch decoration {
            case .brace where over: display.upperLimitGap = mathTable.stretchStackGapAboveMin   // the label above an overbrace
            case .arrow: display.upperLimitGap = arrowGap
            default: display.upperLimitGap = max(mathTable.upperLimitGapMin, mathTable.upperLimitBaselineRiseMin - upper.descent)
            }
        }
        if let lower {
            switch decoration {
            case .brace where !over: display.lowerLimitGap = mathTable.stretchStackGapBelowMin   // the label below an underbrace
            case .arrow: display.lowerLimitGap = arrowGap
            default: display.lowerLimitGap = max(mathTable.lowerLimitGapMin, mathTable.lowerLimitBaselineDropMin - lower.ascent)
            }
        }
        display.position = currentPosition
        display.range = atom.indexRange
        return display
    }

    /// A glyph stretched to `width`: the narrowest variant at least that wide, or the widest one
    /// lengthened at its bars. Nil if the font does not have the character.
    func makeStretchedGlyph(_ character: UniChar, bars: [CGFloat], width: CGFloat, inner: MTMathListDisplay?, atom: MTMathAtom) -> MTStretchedGlyphDisplay? {
        guard let mathTable = styleFont.mathTable else { return nil }
        var chars: [UniChar] = [character]
        var baseGlyph = CGGlyph(0)
        guard CTFontGetGlyphsForCharacters(styleFont.ctFont, &chars, &baseGlyph, 1), baseGlyph != 0 else { return nil }
        var glyphs = mathTable.getHorizontalVariantsForGlyph(baseGlyph).compactMap { $0?.uint16Value }
        if glyphs.isEmpty { glyphs = [baseGlyph] }
        var advances = [CGSize](repeating: .zero, count: glyphs.count)
        CTFontGetAdvancesForGlyphs(styleFont.ctFont, .horizontal, &glyphs, &advances, glyphs.count)
        let index = advances.firstIndex { $0.width >= width } ?? glyphs.count - 1
        var glyph = glyphs[index]
        let bounds = CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &glyph, nil, 1)
        let display = MTStretchedGlyphDisplay(withInner: inner, glyph: glyph, glyphWidth: advances[index].width, bars: bars, font: styleFont, width: width, range: atom.indexRange)
        display.ascent = max(0, bounds.maxY)
        display.descent = max(0, -bounds.minY)
        return display
    }

    /// The list with a curly brace as wide as itself under or over it (or a rule, for a font without the brace)
    private func makeBraceNucleus(_ inner: MTMathListDisplay, over: Bool, atom: MTMathAtom) -> MTDisplay {
        let mathTable = styleFont.mathTable!
        // U+23DE TOP CURLY BRACKET, U+23DF BOTTOM CURLY BRACKET; straight at a quarter and three quarters
        if let brace = makeStretchedGlyph(over ? 0x23DE : 0x23DF, bars: [0.25, 0.75], width: inner.width, inner: inner, atom: atom) {
            let inkTop = brace.ascent, inkBottom = -brace.descent   // the ink of the glyph around its origin
            if over {
                // Gap between the list and the ink of the brace above it
                brace.glyphShiftUp = inner.ascent + mathTable.stretchStackGapBelowMin - inkBottom
                brace.ascent = inner.ascent + mathTable.stretchStackGapBelowMin + (inkTop - inkBottom)
                brace.descent = inner.descent
            } else {
                brace.glyphShiftUp = -(inner.descent + mathTable.stretchStackGapAboveMin + inkTop)
                brace.ascent = inner.ascent
                brace.descent = inner.descent + mathTable.stretchStackGapAboveMin + (inkTop - inkBottom)
            }
            return brace
        }
        // A font without the brace: a line instead, the label is still set
        let line = MTLineDisplay(withInner: inner, position: CGPoint.zero, range: atom.indexRange)
        line.lineThickness = mathTable.underbarRuleThickness
        line.width = inner.width
        if over {
            line.lineShiftUp = inner.ascent + mathTable.overbarVerticalGap
            line.ascent = inner.ascent + mathTable.overbarVerticalGap + mathTable.overbarRuleThickness + mathTable.overbarExtraAscender
            line.descent = inner.descent
        } else {
            line.lineShiftUp = -(inner.descent + mathTable.underbarVerticalGap)
            line.ascent = inner.ascent
            line.descent = inner.descent + mathTable.underbarVerticalGap + mathTable.underbarRuleThickness + mathTable.underbarExtraDescender
        }
        return line
    }

    // MARK: - Accents
    
    func isSingleCharAccentee(_ accent:MTAccent?) -> Bool {
        guard let accent = accent else { return false }
        if accent.innerList!.atoms.count != 1 {
            // Not a single char list.
            return false
        }
        let innerAtom = accent.innerList!.atoms[0]
        if innerAtom.nucleus.count != 1 {
            // A complex atom, not a simple char.
            return false
        }
        if innerAtom.subScript != nil || innerAtom.superScript != nil {
            return false
        }
        return true
    }
    
    // The distance the accent must be moved from the beginning.
    // QuickMD (v1.17): the accentee's side comes from `accentAttachment(over:list:)`.
    func getSkew(_ accent: MTAccent?, accentee: MTMathListDisplay, list: MTMathList?, accentGlyph:CGGlyph) -> CGFloat {
        guard let accent = accent else { return 0 }
        if accent.nucleus.isEmpty {
            // No accent
            return 0
        }
        let accentAdjustment = styleFont.mathTable!.getTopAccentAdjustment(accentGlyph)
        // The adjustments need to aligned, so skew is just the difference.
        return accentAttachment(over: accentee, list: list) - accentAdjustment
    }

    /// QuickMD (v1.17): where an accent attaches over `accentee` (typeset
    /// from `list`), from its left edge:
    /// - one character: the top-accent attachment of the glyph it DRAWS, its
    ///   style applied (the italic or the bold letter). The inner list is
    ///   typeset from a copy (constraint 29), so its atoms keep the ASCII
    ///   nucleus; upstream read the nucleus its in-place preprocessing had
    ///   italicised, and since the copy the upright letter's attachment put
    ///   the accent over `\mathbf{x}` and every italic letter off its axis.
    /// - one accent (nested: `\dot{\hat{x}}`): where that accent attached —
    ///   the innermost nucleus's skew carries through, as amsmath does, and
    ///   the accents stack on one axis. Upstream took the inner accent's own
    ///   mark for "a character" and put the outer accent beside the letter.
    /// - anything else (a fraction, a letter with scripts, several atoms):
    ///   its centre, as TeX.
    func accentAttachment(over accentee: MTMathListDisplay, list: MTMathList?) -> CGFloat {
        if let list, list.atoms.count == 1, let atom = list.atoms.first,
           atom.subScript == nil, atom.superScript == nil {
            if atom.type == .accent {
                if accentee.subDisplays.count == 1, let inner = accentee.subDisplays[0] as? MTAccentDisplay,
                   let attachment = inner.topAccentAttachment {
                    return inner.position.x + attachment
                }
            } else if atom is MTMadeLetter, accentee.subDisplays.count == 1,
                      let made = accentee.subDisplays[0] as? MTMadeGlyphDisplay {
                // A dotless letter made bold (`dotlessMadeLetter`): its glyph's attachment,
                // moved with the outline by half the stroke. A styled letter without its dot
                // (`dotCutLetter`): the dotted letter's own attachment, the same x as a typed
                // accent over it; one drawn by the fallback font, the middle of its box.
                let glyph = self.findGlyphForCharacterAtIndex(made.letter.startIndex, inString: made.letter)
                guard glyph != 0 else { return made.position.x + made.width / 2 }
                return made.position.x + made.stroke / 2 + styleFont.mathTable!.getTopAccentAdjustment(glyph)
            } else if Self.drawsOneCharacter(atom) {
                let drawn = atom.type == .variable || atom.type == .number
                    ? changeFont(atom.nucleus, fontStyle: atom.fontStyle) : atom.nucleus
                let glyph = self.findGlyphForCharacterAtIndex(drawn.index(before: drawn.endIndex), inString: drawn)
                // A letter of a styled alphabet the font lacks as a whole is drawn by the system's
                // fallback font (`holdsAlphabet`): the font has no attachment for it, the middle
                // of the letter's box (TeX's rule for a glyph without one). The missing glyph's
                // advance put the acute of `\textsf{ć}` 0.11 em right of the c in Fira Math.
                guard glyph != 0 else { return accentee.width / 2 }
                return styleFont.mathTable!.getTopAccentAdjustment(glyph)
            }
        }
        return accentee.width / 2
    }

    /// QuickMD (v1.17): an atom whose nucleus is one character drawn as one
    /// glyph — never an accent (its nucleus is its mark), a fraction, a
    /// radical or another atom that draws a list.
    static func drawsOneCharacter(_ atom: MTMathAtom) -> Bool {
        let kinds: [MTMathAtomType] = [.ordinary, .variable, .number, .largeOperator, .binaryOperator,
                                       .unaryOperator, .relation, .open, .close, .punctuation, .placeholder]
        return kinds.contains(atom.type) && atom.nucleus.count == 1
    }

    /// QuickMD (v1.17): the list an accent is typeset over. A lone i or j —
    /// typed (`\hat{i}`), pasted (i + U+0302) or precomposed (î), all the
    /// same list — loses its dot under an accent, the use the OpenType math
    /// fonts' dotless forms (`dtls`) are made for. TeX and the release
    /// (78f4d89) keep the dot under a typed `\vec{i}` or `\hat{i}` (authors
    /// write `\hat{\imath}` there); this rule is QuickMD's since v1.17. The
    /// letter drawn: the math font's italic dotless
    /// letter (U+1D6A4, U+1D6A5) in the default and italic styles, the
    /// upright one (U+0131, U+0237) in roman, where the font has the glyph
    /// (all twelve bundled fonts have the italic two; Asana Math has no
    /// U+0237, so its roman j is its own j with the dot cut off, under a
    /// typed accent as under a pasted mark: below). Before, a typed `\hat{i}` kept
    /// the dot under the hat and a pasted one drew an upright ı. A new list
    /// with a copy of the atom: the caller's list is never changed
    /// (constraint 29).
    /// The dot accents (`\dot`, `\ddot`: U+0307, U+0308) keep the letter's
    /// dot: theirs lands where it was, and a time derivative `\dot{i}` read
    /// as a plain i (TeX, KaTeX and MathJax draw both; rev-a1). So do the
    /// stretched arrows and the wide accents (`\overrightarrow{i}`,
    /// `\widehat{i}`): they stand above the letter's ascent, not where its dot
    /// is, as in TeX and the release (the lead, 2026-12-04).
    /// A character with its mark (a pasted ï, í, ĵ: `MTAccent.isFromCharacter`)
    /// follows Unicode's soft-dotted rule instead: no own dot under any mark
    /// above, as text shows it (ï has two dots, never three), in EVERY style
    /// (rev-a3: `\textbf{naïve}` drew three dots).
    /// Which dotless letter: the font's own where the style has one — the
    /// italic ı / ȷ for the default and italic styles and for script (the
    /// letter `\mathcal` draws for a lowercase i is the italic one), the
    /// upright ı / ȷ for roman. Every other style (bold, bold italic, sans
    /// serif, typewriter, double-struck, fraktur; Unicode has no dotless
    /// letter in them) and a style whose dotless letter the font lacks
    /// (Asana Math's roman ȷ) draws ITS OWN i or j without the dot
    /// (`dotCutLetter`), so the letter keeps its style: the plain serif ı stood
    /// for four styles (the lead, 2026-12-05). Where that cut cannot be made
    /// the letter before it stays: bold the font's ı / ȷ made bold and bold
    /// italic its italic one made bold (`dotlessMadeLetter`), the other styles
    /// the upright ı / ȷ, and a font without any dotless form keeps the dot.
    /// `\imath` and `\jmath` are dotless as typed, under every accent.
    func accenteeList(of accent: MTAccent) -> MTMathList? {
        guard let list = accent.innerList, list.atoms.count == 1, let atom = list.atoms.first,
              atom.subScript == nil, atom.superScript == nil,
              atom.type == .variable || atom.type == .ordinary else { return accent.innerList }
        let keepsDot = !accent.isFromCharacter
            && (accent.nucleus == "\u{0307}" || accent.nucleus == "\u{0308}" || accent.isStretchy || accent.isWide)
        let letter: Character
        switch (atom.type, atom.nucleus) {
        case (_, "\u{0131}"): letter = "i"
        case (_, "\u{0237}"): letter = "j"
        case (.variable, "i") where !keepsDot: letter = "i"
        case (.variable, "j") where !keepsDot: letter = "j"
        default: return list
        }
        let italic = letter == "i" ? "\u{1D6A4}" : "\u{1D6A5}", upright = letter == "i" ? "\u{0131}" : "\u{0237}"
        func alone(_ atom: MTMathAtom) -> MTMathList {
            let result = MTMathList()
            result.add(atom)
            return result
        }
        let dotless: String
        switch atom.fontStyle {
        case .defaultStyle, .italic: dotless = italic
        case .roman: dotless = upright
        case .bold, .boldItalic, .sansSerif, .typewriter, .blackboard, .fraktur, .caligraphic:
            // A typed `\mathbf{\hat{i}}` keeps the styled letter with its dot, as before.
            guard accent.isFromCharacter else { return list }
            if atom.fontStyle == .caligraphic, styleCharacter(letter, fontStyle: .caligraphic) == getDefaultStyle(letter) {
                dotless = italic
                break
            }
            if let cut = dotCutLetter(atom, letter: letter) { return alone(cut) }
            switch atom.fontStyle {
            case .bold, .boldItalic:
                return dotlessMadeLetter(atom, italic: italic, upright: upright).map(alone) ?? list
            case .caligraphic: dotless = italic
            default: dotless = upright
            }
        }
        guard holdsGlyph(dotless) else {
            // The style's dotless letter is missing from the font (Asana Math's roman ȷ): its own
            // letter without the dot, else the dotted letter.
            if atom.fontStyle == .defaultStyle || atom.fontStyle == .italic || atom.fontStyle == .roman,
               let cut = dotCutLetter(atom, letter: letter) { return alone(cut) }
            return list
        }
        let copy: MTMathAtom = atom.copy()
        copy.type = .ordinary
        copy.nucleus = dotless
        return alone(copy)
    }

    /// QuickMD (v1.17): `atom`'s i or j as its style draws it (𝐢 bold, 𝗂 sans
    /// serif, 𝕚 double-struck, …) without its dot (`MTMadeLetter.withoutDot` →
    /// `MTMadeGlyphDisplay.Shape.withoutDot`), or nil when the dot cannot be cut
    /// off. The mark is placed by the dotted letter's accent attachment
    /// (`accentAttachment`), at the dotless letter's height (its box).
    func dotCutLetter(_ atom: MTMathAtom, letter: Character) -> MTMadeLetter? {
        guard let styled = UnicodeScalar(styleCharacter(letter, fontStyle: atom.fontStyle)).map(String.init),
              let ctFont = styleFont.ctFont, MTMadeGlyphDisplay.Shape.withoutDot(styled, in: ctFont) != nil else { return nil }
        let made = MTMadeLetter(atom)
        made.nucleus = styled
        made.withoutDot = true
        return made
    }

    /// QuickMD (v1.17): a dotless i or j in bold or bold italic — the font's
    /// own dotless letter made bold (`MTMadeLetter` → `MTMadeGlyphDisplay`):
    /// the upright ı / ȷ for bold, the italic one (U+1D6A4, U+1D6A5) for bold
    /// italic, whose design is the bold italic letters' (a hook, not a foot:
    /// an upright letter sheared would stand among them in another design).
    /// The bold italic falls back to the upright letter made bold italic
    /// (stroked and sheared) where the font has no italic dotless letter. nil
    /// when the font has neither: the styled letter keeps its dot (Asana Math
    /// has no U+0237) rather than a letter from another font.
    func dotlessMadeLetter(_ atom: MTMathAtom, italic: String, upright: String) -> MTMadeLetter? {
        let made = MTMadeLetter(atom)
        if atom.fontStyle == .boldItalic, holdsGlyph(italic) {
            made.nucleus = italic
            made.fontStyle = .bold
            return made
        }
        guard holdsGlyph(upright) else { return nil }
        made.nucleus = upright
        return made
    }

    /// Whether the style font draws `character` (one UTF-16 code point or a pair) itself.
    func holdsGlyph(_ character: String) -> Bool {
        var units = Array(character.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: units.count)
        return CTFontGetGlyphsForCharacters(styleFont.ctFont, &units, &glyphs, units.count) && glyphs[0] != 0
    }
    
    // Find the largest horizontal variant if exists, with width less than max width.
    func findVariantGlyph(_ glyph:CGGlyph, withMaxWidth maxWidth:CGFloat, maxWidth glyphAscent:inout CGFloat, glyphDescent:inout CGFloat, glyphWidth:inout CGFloat, glyphMinY:inout CGFloat) -> CGGlyph {
        let variants = styleFont.mathTable!.getHorizontalVariantsForGlyph(glyph)
        let numVariants = variants.count
        assert(numVariants > 0, "A glyph is always it's own variant, so number of variants should be > 0");
        var glyphs = [CGGlyph]() // [numVariants)
        glyphs.reserveCapacity(numVariants)
        for i in 0 ..< numVariants {
            let glyph = variants[i]!.uint16Value
            glyphs.append(glyph)
        }

        var curGlyph = glyphs[0]  // if no other glyph is found, we'll return the first one.
        var bboxes = [CGRect](repeating: CGRect.zero, count: numVariants) // [numVariants)
        var advances = [CGSize](repeating: CGSize.zero, count:numVariants)
        // Get the bounds for these glyphs
        CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &glyphs, &bboxes, numVariants);
        CTFontGetAdvancesForGlyphs(styleFont.ctFont, .horizontal, &glyphs, &advances, numVariants);
        for i in 0..<numVariants {
            let bounds = bboxes[i]
            var ascent=CGFloat(0), descent=CGFloat(0)
            let width = CGRectGetMaxX(bounds);
            getBboxDetails(bounds, ascent: &ascent, descent: &descent);

            if (width > maxWidth) {
                if (i == 0) {
                    // glyph dimensions are not yet set
                    glyphWidth = advances[i].width;
                    glyphAscent = ascent;
                    glyphDescent = descent;
                    glyphMinY = bounds.minY;
                }
                return curGlyph;
            } else {
                curGlyph = glyphs[i]
                glyphWidth = advances[i].width;
                glyphAscent = ascent;
                glyphDescent = descent;
                glyphMinY = bounds.minY;
            }
        }
        // We exhausted all the variants and none was larger than the width, so we return the largest
        return curGlyph;
    }
    
    /// QuickMD (v1.17): the glyph of a stretchy or wide accent — by its glyph
    /// name, else by the character of that name, else by the accent's own
    /// combining mark. A font names its glyphs as it likes: "arrowright" is
    /// glyph 0 in KpMath Light and Sans, XITS, Euler, Fira and Lete Sans, which
    /// all hold U+2192, and the engine drew a missing-glyph box stretched up to
    /// 24 times (rev-a2); `\widehat`, `\widetilde`, `\vec` the same in four or
    /// five fonts. 0 only when the font has none of them.
    func stretchyAccentGlyph(named name: String, for accent: MTAccent) -> CGGlyph {
        let named = styleFont.get(glyphWithName: name)
        if named != 0 { return named }
        let characters = (Self.accentGlyphCharacters[name] ?? []) + accent.nucleus.unicodeScalars.map(\.value)
        for character in characters {
            guard let scalar = Unicode.Scalar(character) else { continue }
            let utf16 = Array(String(scalar).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            if CTFontGetGlyphsForCharacters(styleFont.ctFont, utf16, &glyphs, utf16.count), glyphs[0] != 0 {
                return glyphs[0]
            }
        }
        return 0
    }

    /// The character each accent glyph name stands for (Adobe Glyph List names).
    static let accentGlyphCharacters: [String: [UInt32]] = [
        "arrowright": [0x2192], "arrowleft": [0x2190], "arrowboth": [0x2194],
        "uni20D6": [0x20D6], "uni20D7": [0x20D7], "uni20E1": [0x20E1],
        "circumflex": [0x02C6], "tilde": [0x02DC], "caron": [0x02C7],
    ]

    /// Gets the proper glyph name for arrow accents that have stretchy variants in the font.
    /// Returns different glyphs based on the LaTeX command used:
    /// - \vec: use combining character glyph (uni20D7) for small fixed-size arrow
    /// - \overrightarrow: use non-combining arrow (arrowright) which can be stretched
    func getArrowAccentGlyphName(_ accent: MTAccent) -> String? {
        // Check if this is a stretchy arrow accent (set by the factory based on LaTeX command)
        let useStretchy = accent.isStretchy

        // Map Unicode combining characters to appropriate glyph names
        switch accent.nucleus {
        case "\u{20D6}":  // Combining left arrow above
            return useStretchy ? "arrowleft" : "uni20D6"
        case "\u{20D7}":  // Combining right arrow above (\vec or \overrightarrow)
            return useStretchy ? "arrowright" : "uni20D7"
        case "\u{20E1}":  // Combining left right arrow above
            return useStretchy ? "arrowboth" : "uni20E1"
        default:
            return nil
        }
    }

    /// Gets the proper glyph name for wide accents that should stretch to cover content.
    /// Returns different glyphs based on the LaTeX command used:
    /// - \hat: use combining character for fixed-size accent
    /// - \widehat: use non-combining circumflex which can be stretched
    func getWideAccentGlyphName(_ accent: MTAccent) -> String? {
        // Only apply to wide accents (set by factory based on LaTeX command)
        guard accent.isWide else { return nil }

        // Map Unicode combining characters to non-combining glyph names with stretchy variants
        switch accent.nucleus {
        case "\u{0302}":  // COMBINING CIRCUMFLEX ACCENT (\hat or \widehat)
            return "circumflex"
        case "\u{0303}":  // COMBINING TILDE (\tilde or \widetilde)
            return "tilde"
        case "\u{030C}":  // COMBINING CARON (\check or \widecheck)
            return "caron"
        default:
            return nil
        }
    }

    /// QuickMD (v1.17): the centre a stretchy or wide accent takes over
    /// `accentee`: over one nested accent, that accent's axis
    /// (`accentAttachment`); else the middle of the content, as before.
    func nestedAttachment(over accentee: MTMathListDisplay, list: MTMathList?, width: CGFloat) -> CGFloat {
        guard let list, list.atoms.count == 1, list.atoms[0].type == .accent else { return width / 2 }
        return accentAttachment(over: accentee, list: list)
    }

    func makeAccent(_ accent:MTAccent?) -> MTDisplay? {
        guard let accent = accent else { return nil }

        // QuickMD (v1.17): the list as drawn (a lone i or j without its dot).
        let accenteeList = self.accenteeList(of: accent)
        let accentee = MTTypesetter.createLineForMathList(accenteeList, font:font, style:style, cramped:true)
        if accent.nucleus.isEmpty {
            // no accent!
            return accentee
        }

        // If accentee is nil (empty content), create an empty display
        guard let accentee = accentee else {
            // Return an empty display for empty content
            let emptyDisplay = MTMathListDisplay(withDisplays: [], range: accent.indexRange)
            emptyDisplay.position = currentPosition
            return emptyDisplay
        }

        var accentGlyph: CGGlyph
        let isArrowAccent = getArrowAccentGlyphName(accent) != nil
        let isWideAccent = getWideAccentGlyphName(accent) != nil

        // Check for special accent types that need non-combining glyphs
        if let wideGlyphName = getWideAccentGlyphName(accent) {
            // For wide accents, use non-combining glyphs (e.g., "circumflex", "tilde")
            // These have horizontal variants that can stretch
            accentGlyph = self.stretchyAccentGlyph(named: wideGlyphName, for: accent)
        } else if let arrowGlyphName = getArrowAccentGlyphName(accent) {
            // For arrow accents, use non-combining arrow glyphs (e.g., "arrowright")
            // These have larger horizontal variants than the combining versions
            accentGlyph = self.stretchyAccentGlyph(named: arrowGlyphName, for: accent)
        } else {
            // For regular accents, use Unicode character lookup
            let end = accent.nucleus.index(before: accent.nucleus.endIndex)
            accentGlyph = self.findGlyphForCharacterAtIndex(end, inString:accent.nucleus)
        }

        let accenteeWidth = accentee.width;
        // QuickMD (v1.17): what a stretchy arrow covers — its content's ink, in the content's
        // coordinates (`MTDisplayInk`, the walk `MathFormula.drawnBox` uses).
        let contentInk = isArrowAccent && accent.isStretchy
            ? MTDisplayInk.bounds(of: accentee, in: CGPoint(x: -accentee.position.x, y: -accentee.position.y))
            : CGRect.null
        var glyphAscent=CGFloat(0), glyphDescent=CGFloat(0), glyphWidth=CGFloat(0), glyphMinY=CGFloat(0)

        // Adjust requested width based on accent type:
        // - Wide accents (\widehat): request width based on content length (variant selection)
        // - Arrow accents (\overrightarrow): request extra width for stretching
        // - Regular accents: request exact content width
        let requestedWidth: CGFloat
        if isWideAccent {
            // QuickMD (v1.17): the longest variant within the width it is stretched to (the
            // content and its padding). Asked for 1.5 to 2.5 times the content by its letter
            // count, a font with real wide variants (KpMath, found by character since v1.17) got
            // one too wide to stretch, centred: `\widehat{ABC}` reached 9.8 pt past each end.
            requestedWidth = accenteeWidth + styleFont.fontSize / 10
        } else if isArrowAccent {
            if accent.isStretchy {
                // QuickMD (v1.17): the longest variant within the content's ink, stretched to it.
                requestedWidth = contentInk.isNull ? accenteeWidth : contentInk.width
            } else {
                requestedWidth = 1.0  // Get smallest non-zero variant (typically .h1)
            }
        } else {
            requestedWidth = accenteeWidth
        }

        accentGlyph = self.findVariantGlyph(accentGlyph, withMaxWidth:requestedWidth, maxWidth:&glyphAscent, glyphDescent:&glyphDescent, glyphWidth:&glyphWidth, glyphMinY:&glyphMinY)

        // For non-stretchy arrow accents (\vec): if we got a zero-width glyph (base combining char),
        // manually select the first variant which is the proper accent size
        if isArrowAccent && !accent.isStretchy && glyphWidth == 0 {
            guard let mathTable = styleFont.mathTable else { return nil }
            let variants = mathTable.getHorizontalVariantsForGlyph(accentGlyph)
            if variants.count > 1, let variantNum = variants[1] {
                // Use the first variant (.h1) which has proper width
                accentGlyph = CGGlyph(variantNum.uint16Value)
                var glyph = accentGlyph
                var advances = CGSize.zero
                CTFontGetAdvancesForGlyphs(styleFont.ctFont, .horizontal, &glyph, &advances, 1)
                glyphWidth = advances.width
                // Recalculate ascent and descent for the variant glyph
                var boundingRects = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &glyph, &boundingRects, 1)
                glyphMinY = boundingRects.minY
                glyphAscent = boundingRects.maxY
                glyphDescent = -boundingRects.minY
            }
        }

        // QuickMD (v1.17): the middle of the glyph's ink — a stretchy or wide accent is centred by
        // it, not by its advance: a font may set the ink off its advance (Fira Math's arrow sits
        // 0.2 em left of it), and the accent stood off the letter and off an accent over it.
        var inkCode = accentGlyph
        var glyphInk = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &inkCode, &glyphInk, 1)
        let inkMiddle = glyphInk.width > 0 ? glyphInk.midX : glyphWidth / 2

        // Special accents (arrows and wide accents) need more vertical space and different positioning
        let delta: CGFloat
        let height: CGFloat
        let skew: CGFloat

        if isWideAccent {
            // Wide accents (\widehat, \widetilde): use same vertical spacing as stretchy arrows
            delta = 0  // No compression for wide accents
            guard let mathTable = styleFont.mathTable else { return nil }
            let wideAccentSpacing = mathTable.upperLimitGapMin  // Same as stretchy arrows
            // Compensate for internal glyph whitespace (minY > 0)
            let minYCompensation = max(0, glyphMinY)
            height = accentee.ascent + wideAccentSpacing - minYCompensation

            // For wide accents: if the largest glyph variant is still smaller than content width,
            // scale it horizontally to fully cover the content
            if glyphWidth < accenteeWidth {
                // Add padding to make accent extend slightly beyond content
                // Use ~0.1em padding (less than arrows which use ~0.167em)
                let widePadding = styleFont.fontSize / 10  // Approximately 0.1em
                let targetWidth = accenteeWidth + widePadding

                // QuickMD (v1.17): the glyph's INK is stretched over the content, centred, the
                // padding shared by both ends — over a nested accent, centred on that accent's
                // axis. Scaled by its advance and set at the left edge, its side bearing — scaled
                // with it — moved the accent right: `\widehat{\bar{x}+y}` left the x̄ bare and
                // reached past the y.
                var inkGlyph = accentGlyph
                var ink = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &inkGlyph, &ink, 1)
                let scaleX = ink.width > 0 ? targetWidth / ink.width : targetWidth / glyphWidth
                let accentGlyphDisplay = MTGlyphDisplay(withGlpyh: accentGlyph, range: accent.indexRange, font: styleFont)
                accentGlyphDisplay.scaleX = scaleX  // Apply horizontal scaling
                accentGlyphDisplay.ascent = glyphAscent
                accentGlyphDisplay.descent = glyphDescent
                accentGlyphDisplay.width = targetWidth  // Set width to include padding
                let axis = nestedAttachment(over: accentee, list: accenteeList, width: accenteeWidth)
                accentGlyphDisplay.position = CGPointMake(axis - targetWidth / 2 - (ink.width > 0 ? ink.minX * scaleX : 0), height)

                var finalAccentee = accentee
                if self.isSingleCharAccentee(accent) && (accent.subScript != nil || accent.superScript != nil) {
                    // Attach the super/subscripts to the accentee instead of the accent.
                    guard let innerList = accenteeList,
                          !innerList.atoms.isEmpty else { return nil }
                    let innerAtom = innerList.atoms[0]
                    innerAtom.superScript = accent.superScript
                    innerAtom.subScript = accent.subScript
                    accent.superScript = nil
                    accent.subScript = nil
                    if let remadeAccentee = MTTypesetter.createLineForMathList(accenteeList, font:font, style:style, cramped:cramped) {
                        finalAccentee = remadeAccentee
                    }
                }

                let display = MTAccentDisplay(withAccent:accentGlyphDisplay, accentee:finalAccentee, range:accent.indexRange)
                display.width = finalAccentee.width
                display.descent = finalAccentee.descent
                let ascent = height + glyphAscent
                display.ascent = max(finalAccentee.ascent, ascent)
                display.position = currentPosition
                display.topAccentAttachment = axis
                return display
            } else {
                // Wide accent glyph is wide enough: center it over the content
                // — over a nested accent, on that accent's axis (QuickMD, v1.17).
                skew = nestedAttachment(over: accentee, list: accenteeList, width: accenteeWidth) - inkMiddle
            }
        } else if isArrowAccent {
            guard let mathTable = styleFont.mathTable else { return nil }
            delta = 0
            // A positive gap above the ascent keeps the arrow off the content — the previous
            // `ascent - delta` formula collapsed onto the letter for x-height glyphs.
            let minYCompensation = max(0, glyphMinY)  // the glyph's own blank space below its ink
            height = accentee.ascent + mathTable.upperLimitGapMin - minYCompensation
            if accent.isStretchy {
                return makeStretchyArrow(accent, glyph: accentGlyph, glyphAscent: glyphAscent, height: height,
                                         accentee: accentee, contentInk: contentInk)
            }
            // Non-stretchy arrows (\vec): centred over the content, not scaled — over a nested
            // accent, on that accent's axis (QuickMD, v1.17).
            skew = nestedAttachment(over: accentee, list: accenteeList, width: accenteeWidth) - inkMiddle
        } else {
            // For regular accents: use traditional tight positioning
            guard let mathTable = styleFont.mathTable else { return nil }
            delta = min(accentee.ascent, mathTable.accentBaseHeight)
            skew = self.getSkew(accent, accentee: accentee, list: accenteeList, accentGlyph: accentGlyph)
            height = accentee.ascent - delta  // This is always positive since delta <= height.
        }

        let accentPosition = CGPointMake(skew, height);
        let accentGlyphDisplay = MTGlyphDisplay(withGlpyh: accentGlyph, range: accent.indexRange, font: styleFont)
        accentGlyphDisplay.ascent = glyphAscent;
        accentGlyphDisplay.descent = glyphDescent;
        accentGlyphDisplay.width = glyphWidth;
        accentGlyphDisplay.position = accentPosition;

        var finalAccentee = accentee
        if self.isSingleCharAccentee(accent) && (accent.subScript != nil || accent.superScript != nil) {
            // Attach the super/subscripts to the accentee instead of the accent.
            guard let innerList = accenteeList,
                  !innerList.atoms.isEmpty else { return nil }
            let innerAtom = innerList.atoms[0]
            innerAtom.superScript = accent.superScript;
            innerAtom.subScript = accent.subScript;
            accent.superScript = nil;
            accent.subScript = nil;
            // Remake the accentee (now with sub/superscripts)
            // Note: Latex adjusts the heights in case the height of the char is different in non-cramped mode. However this shouldn't be the case since cramping
            // only affects fractions and superscripts. We skip adjusting the heights.
            if let remadeAccentee = MTTypesetter.createLineForMathList(accenteeList, font:font, style:style, cramped:cramped) {
                finalAccentee = remadeAccentee
            }
        }

        let display = MTAccentDisplay(withAccent:accentGlyphDisplay, accentee:finalAccentee, range:accent.indexRange)
        display.width = finalAccentee.width;
        display.descent = finalAccentee.descent;
        // QuickMD (v1.17): where this accent sits, for an accent over it.
        display.topAccentAttachment = isWideAccent || isArrowAccent
            ? skew + inkMiddle : skew + styleFont.mathTable!.getTopAccentAdjustment(accentGlyph)

        // Calculate total ascent based on positioning
        // For arrows: height already includes spacing, so ascent = height + glyphAscent
        // For regular accents: ascent = accentee.ascent - delta + glyphAscent (existing formula)
        let ascent = height + glyphAscent;
        display.ascent = max(finalAccentee.ascent, ascent);
        display.position = currentPosition;

        return display;
    }

    /// QuickMD (v1.17): a stretchy arrow (`\overrightarrow`, `\overleftarrow`,
    /// `\overleftrightarrow`) covers its content's INK end to end, centred on
    /// it, never shorter than its own glyph's ink, and the atom's BOX holds it
    /// (TeX's arrow spans its box): where the arrow reaches past the content's
    /// ink, the box grows by that much on that side (the content keeps its
    /// side bearings to the box), and to the arrow wherever it reaches past the
    /// box. Two arrows side by side are then as far apart as their contents'
    /// ink, and nothing is drawn outside the box. Padded by 0.083 em a side
    /// past the box, `\overrightarrow{AB}\overrightarrow{CD}` overlapped by
    /// 3.34 pt, with `\,` the arrows touched, and a formula starting with one
    /// was drawn wider than its box (rev-a2). Scripts follow the box.
    func makeStretchyArrow(_ accent: MTAccent, glyph: CGGlyph, glyphAscent: CGFloat, height: CGFloat,
                           accentee: MTMathListDisplay, contentInk: CGRect) -> MTDisplay? {
        var inkGlyph = glyph
        var glyphInk = CGRect.zero
        CTFontGetBoundingRectsForGlyphs(styleFont.ctFont, .horizontal, &inkGlyph, &glyphInk, 1)
        let width = accentee.width
        // Content that draws nothing (spaces) is covered by its box.
        let covered = contentInk.isNull || contentInk.width <= 0 ? CGRect(x: 0, y: 0, width: width, height: 0) : contentInk
        let length = max(covered.width, glyphInk.width)
        let scaleX = glyphInk.width > 0 ? length / glyphInk.width : 1
        let start = covered.midX - length / 2, end = covered.midX + length / 2

        // A script stays on the accent and attaches after this box, as for `\overrightarrow{AB}^2`.
        // Moved onto a one-letter content (TeX's rule for an accent over a character), it sat
        // under the arrow's tip, which reaches past the letter (`\overrightarrow{x}^2` in 11 of
        // the 12 fonts; rev-a3).

        // The box, in the content's coordinates.
        let left = min(0, start - max(0, covered.minX))
        let right = max(width, end + max(0, width - covered.maxX))
        let accentGlyphDisplay = MTGlyphDisplay(withGlpyh: glyph, range: accent.indexRange, font: styleFont)
        accentGlyphDisplay.scaleX = scaleX
        accentGlyphDisplay.ascent = glyphAscent
        accentGlyphDisplay.descent = max(0, -glyphInk.minY)
        accentGlyphDisplay.width = length
        accentGlyphDisplay.position = CGPoint(x: start - left - glyphInk.minX * scaleX, y: height)

        let display = MTAccentDisplay(withAccent: accentGlyphDisplay, accentee: accentee, range: accent.indexRange)
        display.accenteeShift = -left
        display.width = right - left
        display.descent = accentee.descent
        display.ascent = max(accentee.ascent, height + glyphAscent)
        display.topAccentAttachment = covered.midX - left
        display.position = currentPosition
        return display
    }

    /// Determines if an accent can use Unicode composition for inline rendering.
    /// Unicode combining characters only work correctly for single base characters.
    /// Multi-character expressions and arrow accents need font-based rendering.
    func canUseUnicodeComposition(_ accent: MTAccent) -> Bool {
        // Check if innerList has exactly one simple character
        guard let innerList = accent.innerList,
              innerList.atoms.count == 1,
              let firstAtom = innerList.atoms.first else {
            return false
        }

        // Only allow simple variable/number atoms
        guard firstAtom.type == .variable || firstAtom.type == .number else {
            return false
        }

        // Check that the atom doesn't have subscripts/superscripts
        guard firstAtom.subScript == nil && firstAtom.superScript == nil else {
            return false
        }

        // Exclude arrow accents - they need stretching from font glyphs
        // These Unicode combining characters only apply to single preceding characters
        let arrowAccents: Set<String> = [
            "\u{20D6}",  // overleftarrow
            "\u{20D7}",  // overrightarrow / vec
            "\u{20E1}"   // overleftrightarrow
        ]

        if arrowAccents.contains(accent.nucleus) {
            return false
        }

        return true
    }

    // MARK: - Table
    
    let kBaseLineSkipMultiplier = CGFloat(1.2)  // default base line stretch is 12 pt for 10pt font.
    let kLineSkipMultiplier = CGFloat(0.1)  // default is 1pt for 10pt font.
    let kLineSkipLimitMultiplier = CGFloat(0)
    let kJotMultiplier = CGFloat(0.3) // A jot is 3pt for a 10pt font.
    
    func makeTable(_ table:MTMathTable?) -> MTDisplay? {
        let numColumns = table!.numColumns;
        if numColumns == 0 || table!.numRows == 0 {
            // Empty table
            return MTMathListDisplay(withDisplays: [MTDisplay](), range: table!.indexRange)
        }

        var columnWidths = [CGFloat](repeating: 0, count: numColumns)
        let displays = self.typesetCells(table, columnWidths:&columnWidths)

        // Position all the columns in each row
        var rowDisplays = [MTDisplay]()
        for row in displays {
            if let rowDisplay = self.makeRowWithColumns(row, forTable:table, columnWidths:columnWidths) {
                rowDisplays.append(rowDisplay)
            }
        }

        // Position all the rows
        self.positionRows(rowDisplays, forTable:table)
        let tableDisplay = MTMathListDisplay(withDisplays: rowDisplays, range: table!.indexRange)
        tableDisplay.position = currentPosition;
        return tableDisplay;
    }
    
    // Typeset every cell in the table. As a side-effect calculate the max column width of each column.
    func typesetCells(_ table:MTMathTable?, columnWidths: inout [CGFloat]) -> [[MTDisplay]] {
        var displays = [[MTDisplay]]()
        for row in table!.cells {
            var colDisplays = [MTDisplay]()
            for i in 0..<row.count {
                // CRITICAL FIX: Pass maxWidth AND cramped to enable proper line breaking within table cells
                // Without maxWidth, table rows (created by \\ in LaTeX) bypass width constraints
                // causing content overflow and truncation
                // Pass cramped state to maintain consistent typesetting context with parent
                if let disp = MTTypesetter.createLineForMathList(row[i], font:font, style:style, cramped: cramped, maxWidth: maxWidth) {
                    columnWidths[i] = max(disp.width, columnWidths[i])
                    colDisplays.append(disp)
                } else {
                    // If display creation fails, create empty display to maintain table structure
                    let emptyDisplay = MTMathListDisplay(withDisplays: [], range: NSMakeRange(0, 0))
                    colDisplays.append(emptyDisplay)
                }
            }
            displays.append(colDisplays)
        }
        return displays
    }
    
    func makeRowWithColumns(_ cols:[MTDisplay], forTable table:MTMathTable?, columnWidths:[CGFloat]) -> MTMathListDisplay? {
        var columnStart = CGFloat(0)
        var rowRange = NSMakeRange(NSNotFound, 0);
        for i in 0..<cols.count {
            let col = cols[i]
            let colWidth = columnWidths[i]
            let alignment = table?.get(alignmentForColumn: i)
            var cellPos = columnStart;
            switch alignment {
                case .right:
                    cellPos += colWidth - col.width
                case .center:
                    cellPos += (colWidth - col.width) / 2;
                case .left, .none:
                    // No changes if left aligned
                    cellPos += 0  // no op
            }
            // CRITICAL FIX: Only union ranges if both have valid locations AND non-zero length
            // When table cells are typeset independently, their ranges may have NSNotFound locations
            // NSUnionRange with invalid locations can cause crashes (negative value not representable)
            // Also skip ranges with zero length as they don't contribute meaningful info
            if col.range.location != NSNotFound && col.range.length > 0 {
                if rowRange.location != NSNotFound {
                    rowRange = NSUnionRange(rowRange, col.range);
                } else {
                    rowRange = col.range;
                }
            }
            // If col.range is invalid or has zero length, skip it - don't update rowRange

            col.position = CGPointMake(cellPos, 0);
            columnStart += colWidth + table!.interColumnSpacing * styleFont.mathTable!.muUnit;
        }

        // If no valid ranges were found (all cells had zero-length ranges), use a synthetic range
        // This represents the row conceptually spanning all its columns
        if rowRange.location == NSNotFound {
            rowRange = NSMakeRange(0, cols.count);
        }

        // Create a display for the row
        let rowDisplay = MTMathListDisplay(withDisplays: cols, range:rowRange)
        return rowDisplay
    }
    
    func positionRows(_ rows:[MTDisplay], forTable table:MTMathTable?) {
        // Position the rows
        // We will first position the rows starting from 0 and then in the second pass center the whole table vertically.
        var currPos = CGFloat(0)
        let openup = table!.interRowAdditionalSpacing * kJotMultiplier * styleFont.fontSize;
        let baselineSkip = openup + kBaseLineSkipMultiplier * styleFont.fontSize;
        let lineSkip = openup + kLineSkipMultiplier * styleFont.fontSize;
        let lineSkipLimit = openup + kLineSkipLimitMultiplier * styleFont.fontSize;
        var prevRowDescent = CGFloat(0)
        var ascent = CGFloat(0)
        var first = true
        for row in rows {
            if first {
                row.position = CGPointZero;
                ascent += row.ascent;
                first = false;
            } else {
                var skip = baselineSkip;
                if (skip - (prevRowDescent + row.ascent) < lineSkipLimit) {
                    // rows are too close to each other. Space them apart further
                    skip = prevRowDescent + row.ascent + lineSkip;
                }
                // We are going down so we decrease the y value.
                currPos -= skip;
                row.position = CGPointMake(0, currPos);
            }
            prevRowDescent = row.descent;
        }

        // Vertically center the whole structure around the axis
        // The descent of the structure is the position of the last row
        // plus the descent of the last row.
        let descent =  -currPos + prevRowDescent;
        let shiftDown = 0.5*(ascent - descent) - styleFont.mathTable!.axisHeight;

        for row in rows {
            row.position = CGPointMake(row.position.x, row.position.y - shiftDown);
        }
    }
}
