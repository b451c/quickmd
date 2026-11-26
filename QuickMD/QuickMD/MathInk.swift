import AppKit

// MARK: - Formulas that typeset to nothing

/// `MTMathListBuilder` accepts formulas that draw nothing — empty, only
/// spacing or style changes (`\,`, `\quad`, `\displaystyle`), empty groups
/// (`{}`, `\mathrm{}`, `{}^{}_{}`), an accent, a line or a brace over nothing
/// (`\hat{}`, `\overline{}`, `\overbrace{}`), `\left. \right.`, a colour or a
/// coloured box around nothing. `MTMathUILabel` and `MathImage` then draw an
/// empty row, which the display path replaces with the LaTeX source
/// (`substitutingUntypesettableMath`, screen and print) and the inline paths
/// with the italic literal.
///
/// Since the engine update to upstream dc079d8 (v1.17) the colour commands
/// draw their argument, `\boxed{}` draws its frame even around nothing and an
/// extensible arrow (`\xrightarrow{}`) draws itself with no labels; before
/// that this check did not know them and showed their source.
///
/// Decided by the atom's TYPE in a switch with no default: an atom type
/// added upstream fails to compile here until it is decided. Compiled into
/// the app and the test target (`MathEngineTests` checks every type against
/// what the engine really draws).
enum MathInk {
    /// Parses, has something to draw, and the typesetter builds a line of some
    /// size from it.
    static func typesetsToSomething(_ latex: String) -> Bool {
        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: latex, error: &error), error == nil,
              draws(list),
              let line = MTTypesetter.createLineForMathList(
                  list, font: MathFont.latinModernFont.mtfont(size: BlockLayout.Math.fontSize), style: .display)
        else { return false }
        return line.width > 0 && line.ascent + line.descent > 0
    }

    /// For a formula `MathImage` already rendered (the inline paths, which
    /// must not typeset twice): a size, and something to draw in it.
    static func drawsSomething(_ latex: String, image: NSImage) -> Bool {
        guard image.size.width > 0, image.size.height > 0 else { return false }
        var error: NSError?
        return draws(MTMathListBuilder.build(fromString: latex, error: &error))
    }

    /// Whether any atom of the list draws.
    static func draws(_ list: MTMathList?) -> Bool {
        guard let list else { return false }
        return list.atoms.contains(where: draws)
    }

    /// An atom with a visible glyph, a radical sign (drawn even over nothing),
    /// a frame or an extensible arrow (both drawn around or over nothing), or
    /// content that has one — a fraction's parts or delimiters, what an
    /// accent, line, brace, colour or table holds; scripts count on any atom
    /// (they are also the labels of `\overset`, `\overbrace`, `\xrightarrow`).
    /// A fraction bar, accent, line or brace over nothing is zero wide.
    static func draws(_ atom: MTMathAtom) -> Bool {
        if draws(atom.subScript) || draws(atom.superScript) { return true }
        switch atom.type {
        case .ordinary, .number, .variable, .largeOperator, .binaryOperator, .unaryOperator,
             .relation, .open, .close, .punctuation, .placeholder, .boundary:
            // A glyph (a boundary is a delimiter; `\left.` is an empty one).
            return hasGlyph(atom)
        case .fraction:
            guard let fraction = atom as? MTFraction else { return hasGlyph(atom) }
            return draws(fraction.numerator) || draws(fraction.denominator)
                || !fraction.leftDelimiter.isEmpty || !fraction.rightDelimiter.isEmpty
        case .radical:
            return true
        case .inner:
            guard let inner = atom as? MTInner else { return hasGlyph(atom) }
            return draws(inner.innerList)
                || inner.leftBoundary.map(draws) == true || inner.rightBoundary.map(draws) == true
        case .overline:
            guard let line = atom as? MTOverLine else { return hasGlyph(atom) }
            return draws(line.decoration, over: line.innerList)
        case .underline:
            guard let line = atom as? MTUnderLine else { return hasGlyph(atom) }
            return draws(line.decoration, over: line.innerList)
        case .accent:
            return draws((atom as? MTAccent)?.innerList)
        case .space, .style:
            return false
        case .color:
            return draws((atom as? MTMathColor)?.innerList)
        case .textcolor:
            return draws((atom as? MTMathTextColor)?.innerList)
        case .colorBox:
            // The box is as big as what it holds: around nothing it is nothing.
            return draws((atom as? MTMathColorbox)?.innerList)
        case .boxed:
            // The frame keeps its padding around an empty list (`MTBoxDisplay`).
            return true
        case .table:
            guard let table = atom as? MTMathTable else { return hasGlyph(atom) }
            return table.cells.contains { row in row.contains { draws($0) } }
        }
    }

    /// `\overline`, `\underline`, a brace, `\overset`'s base or an extensible
    /// arrow over `list`.
    private static func draws(_ decoration: MTOverUnderDecoration, over list: MTMathList?) -> Bool {
        switch decoration {
        case .line, .brace, .nothing:
            // A line or a brace is as wide as its list; the labels of a brace
            // and of `\overset` are scripts (checked first).
            return draws(list)
        case .arrow:
            // At least 1.75 em wide, labels or not (`MTTypesetter.makeStack`).
            return true
        }
    }

    private static func hasGlyph(_ atom: MTMathAtom) -> Bool {
        !atom.nucleus.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
