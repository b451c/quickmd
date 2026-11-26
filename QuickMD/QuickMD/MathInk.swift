import AppKit

// MARK: - Formulas that typeset to nothing

/// `MTMathListBuilder` accepts formulas that draw nothing — empty, only
/// spacing or style changes (`\,`, `\quad`, `\displaystyle`), empty groups
/// (`{}`, `\mathrm{}`, `{}^{}_{}`), an accent, a line or a brace over nothing
/// (`\hat{}`, `\overline{}`, `\overbrace{}`), `\left. \right.`, a colour or a
/// coloured box around nothing. The `$$` view and `MathImage` then draw an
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
    /// Parses, is not nested too deeply, has something to draw, and the
    /// typesetter builds a line of some size from it. Typeset through
    /// `MathFormula.cachedDisplay` (black on white, the `$$` size — print's
    /// own key), so the check does not typeset again what print draws.
    static func typesetsToSomething(_ latex: String) -> Bool {
        guard let typeset = MathFormula.cachedDisplay(latex, fontSize: BlockLayout.Math.fontSize,
                                                      textColor: .black, background: .white),
              draws(typeset.list)
        else { return false }
        let line = typeset.display
        return line.width > 0 && line.ascent + line.descent > 0
    }

    // MARK: Nesting

    /// The deepest nesting of lists a formula may have to be typeset (the
    /// formula itself is 1; every fraction part, root, script, group,
    /// colour, box or table cell adds one). TeX documents stay far below it.
    /// The typesetter's cost grows faster than the nesting: 1 000 nested
    /// `\sqrt` took 5.5 s per typeset on the main thread (2026-11-26), so a
    /// generated or hostile document hung its window. Deeper than this, a
    /// formula is not drawn: its source shows, as for one that does not parse.
    static let maximumNesting = 64

    /// The parser (`MTMathListBuilder`) recurses once per nesting level and
    /// overflows the main thread's stack long before the typesetter's cost
    /// matters: about 30 000 nested groups — braced (`\sqrt{\sqrt{…`) or not
    /// (`\sqrt\sqrt…`, `\frac1\frac1…`) — close a Release build, 600 a
    /// Debug one (measured 2026-11-26, upstream dc079d8 and 1.16 alike). So
    /// before parsing, a byte scan: groups (`{`, `\left`, `\begin`) nested
    /// at most `maximumSourceNesting` deep — four times `maximumNesting`, as
    /// braces need not make a list — and at most `maximumCommands` commands
    /// in all (an unbraced chain nests no deeper than it has commands).
    /// Otherwise the source shows, as for a formula nested too deeply.
    static let maximumSourceNesting = 4 * maximumNesting
    static let maximumCommands = 5_000

    /// Whether `latex` may be handed to the parser (see `maximumCommands`).
    static func parsesSafely(_ latex: String) -> Bool {
        var depth = 0, deepest = 0, commands = 0
        let bytes = Array(latex.utf8)
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            index += 1
            switch byte {
            case UInt8(ascii: "{"):
                depth += 1
                deepest = max(deepest, depth)
            case UInt8(ascii: "}"):
                depth -= 1
            case UInt8(ascii: "\\"):
                let start = index
                while index < bytes.count, (bytes[index] | 0x20) >= UInt8(ascii: "a"), (bytes[index] | 0x20) <= UInt8(ascii: "z") {
                    index += 1
                }
                guard index > start else {
                    index += 1   // `\{`, `\}`, `\\`, `\,`: an escaped character
                    continue
                }
                commands += 1
                switch bytes[start..<index] {
                case ArraySlice("left".utf8), ArraySlice("begin".utf8):
                    depth += 1
                    deepest = max(deepest, depth)
                case ArraySlice("right".utf8), ArraySlice("end".utf8):
                    depth -= 1
                default:
                    break
                }
            default:
                continue
            }
            if deepest > maximumSourceNesting || commands > maximumCommands { return false }
        }
        return true
    }

    /// Whether `list` nests no deeper than `maximumNesting`. Linear in the
    /// atoms it visits, and it never descends past the limit.
    static func nestsWithinLimit(_ list: MTMathList?) -> Bool {
        nesting(of: list, limit: maximumNesting + 1) <= maximumNesting
    }

    /// How deeply lists nest in `list` (the list itself is 1), counted no
    /// further than `limit`.
    static func nesting(of list: MTMathList?, limit: Int) -> Int {
        guard let list, limit > 0 else { return 0 }
        var deepest = 0
        for atom in list.atoms {
            for inner in lists(inside: atom) {
                deepest = max(deepest, nesting(of: inner, limit: limit - 1))
                if deepest >= limit - 1 { return limit }
            }
        }
        return 1 + deepest
    }

    /// The lists an atom holds, decided per atom type with no default (a type
    /// added upstream fails to compile here until it is decided). Scripts on
    /// any atom; they are also the labels of `\overset`, braces and arrows.
    private static func lists(inside atom: MTMathAtom) -> [MTMathList] {
        var found = [atom.subScript, atom.superScript]
        switch atom.type {
        case .ordinary, .number, .variable, .largeOperator, .binaryOperator, .unaryOperator,
             .relation, .open, .close, .punctuation, .placeholder, .boundary, .space, .style:
            break
        case .fraction:
            if let fraction = atom as? MTFraction { found += [fraction.numerator, fraction.denominator] }
        case .radical:
            if let radical = atom as? MTRadical { found += [radical.radicand, radical.degree] }
        case .inner:
            found.append((atom as? MTInner)?.innerList)
        case .overline:
            found.append((atom as? MTOverLine)?.innerList)
        case .underline:
            found.append((atom as? MTUnderLine)?.innerList)
        case .accent:
            found.append((atom as? MTAccent)?.innerList)
        case .color:
            found.append((atom as? MTMathColor)?.innerList)
        case .textcolor:
            found.append((atom as? MTMathTextColor)?.innerList)
        case .colorBox:
            found.append((atom as? MTMathColorbox)?.innerList)
        case .boxed:
            found.append((atom as? MTBoxed)?.innerList)
        case .table:
            if let table = atom as? MTMathTable { found += table.cells.flatMap { $0 } }
        }
        return found.compactMap { $0 }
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
