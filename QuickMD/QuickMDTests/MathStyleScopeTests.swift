import XCTest
import AppKit

/// A formula's style switch ends at its closing brace (1.18, list item 30).
///
/// TeX's rule: `\displaystyle`, `\textstyle`, `\scriptstyle` and
/// `\scriptscriptstyle` are declarations that last to the end of the innermost
/// group or subformula around them. The engine's parser copies the atoms of a
/// `{…}` group, and of a font command's argument (`\mathrm{…}`, `\text{…}`),
/// into the list around it, and the typesetter kept a switch to the end of
/// the list it is in: `{\scriptstyle a + b} \: c` drew `c` at script size too.
/// Now such a group goes between two markers (`MTMathStyle.groupBoundary`,
/// `MTMathListBuilder.appendGroup`) and the typesetter returns at the closing
/// one to the style of the opening one (`MTAtomTokenizer.tokenize`); a
/// fraction's part reads only a switch the author wrote as its style
/// (`MTTypesetter.makeFraction`).
///
/// Sizes are compared by ROLE (constraint 28): the size of a letter where the
/// switch should have ended against the same letter in the same formula
/// without the switch, a script letter against a letter in `x^{a}`; never a
/// number or a font name.
///
/// Negative controls (run 2026-12-15): `appendGroup` appending every group
/// without markers fails 14 of the 18 tests (all but the roles, the switch
/// without a group and the two places to break: the drawn one fails, its
/// leaked switch fits the formula on one line); `mathListToString` writing the
/// markers as nothing fails `testAScopedSwitchSurvivesCopiesAndRepeatedTypesetting`;
/// the fraction's old first-atom rule (a marker read as a
/// switch) fails `testASwitchInAFractionStaysInItsPartAndInItsGroup`; a
/// script's base taken without skipping the markers (`lastAtom(of:)`) fails
/// `testAScriptAfterAGroupAttachesAsBefore`. The scope opened before the group's
/// first atom instead of at its first own switch (`firstOwnSwitch(in:)`) fails
/// the three line-break tests at the end (and only them).
final class MathStyleScopeTests: XCTestCase {

    override class func setUp() {
        super.setUp()
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()   // QuickMDTests
            .deletingLastPathComponent()   // the project folder
            .appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
    }

    override class func tearDown() {
        MathFontsBundle.overrideURL = nil
        super.tearDown()
    }

    // MARK: - Helpers

    private var font: MTFont { MathFont.latinModernFont.mtfont(size: 20) }

    private func build(_ latex: String, file: StaticString = #filePath, line: UInt = #line) -> MTMathList? {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        XCTAssertNil(error, "\(latex) must parse", file: file, line: line)
        return list
    }

    /// Every glyph run a display draws, in drawing order, with its font's size.
    private static func runs(of display: MTDisplay?) -> [(text: String, size: CGFloat)] {
        guard let display else { return [] }
        if let line = display as? MTCTLineDisplay, let string = line.attributedString, string.length > 0 {
            let key = NSAttributedString.Key(kCTFontAttributeName as String)
            guard let font = string.attribute(key, at: 0, effectiveRange: nil) else { return [] }
            return [(plain(string.string), CTFontGetSize(font as! CTFont))]
        }
        return MathFormula.children(of: display).flatMap { runs(of: $0) }
    }

    private func runs(_ latex: String, style: MTLineStyle = .display,
                      file: StaticString = #filePath, line: UInt = #line) -> [(text: String, size: CGFloat)] {
        guard let list = build(latex, file: file, line: line),
              let display = MTTypesetter.createLineForMathList(list, font: font, style: style) else {
            XCTFail("\(latex) must typeset", file: file, line: line)
            return []
        }
        return Self.runs(of: display)
    }

    /// The size of the run that draws `character` in `latex` (each test letter occurs once).
    private func size(of character: Character, in latex: String, style: MTLineStyle = .display,
                      file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        guard let run = runs(latex, style: style, file: file, line: line).first(where: { $0.text.contains(character) }) else {
            XCTFail("\(latex) draws no \(character)", file: file, line: line)
            return 0
        }
        return run.size
    }

    /// Math italics mapped back to ASCII; spaces dropped.
    private static func plain(_ string: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x1D434...0x1D44D: result.append(UnicodeScalar(scalar.value - 0x1D434 + 0x41)!)
            case 0x1D44E...0x1D467: result.append(UnicodeScalar(scalar.value - 0x1D44E + 0x61)!)
            case 0x1D41A...0x1D433: result.append(UnicodeScalar(scalar.value - 0x1D41A + 0x61)!)   // bold a…z
            case 0x210E: result.append("h")
            case 0x2212: result.append("-")
            case 0x20, 0xA0: continue
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    /// The roles: a letter at the formula's size, in a script, in a script's script.
    private var textSize: CGFloat { size(of: "b", in: "a b") }
    private var scriptSize: CGFloat { size(of: "a", in: "x^{a}") }
    /// What `\scriptscriptstyle` gives (a script's script, `x^{y^{a}}`, is drawn smaller still by the
    /// engine: its scale is applied to the script's size, 1.18 list).
    private var scriptScriptSize: CGFloat { size(of: "a", in: #"\scriptscriptstyle a"#) }

    /// Every group marker in `list`, through scripts and nested lists.
    private static func markers(in list: MTMathList?) -> [MTMathStyle.GroupBoundary] {
        guard let list else { return [] }
        var result: [MTMathStyle.GroupBoundary] = []
        for atom in list.atoms {
            if let boundary = (atom as? MTMathStyle)?.groupBoundary { result.append(boundary) }
            result += markers(in: atom.superScript) + markers(in: atom.subScript)
            switch atom {
            case let fraction as MTFraction: result += markers(in: fraction.numerator) + markers(in: fraction.denominator)
            case let radical as MTRadical: result += markers(in: radical.degree) + markers(in: radical.radicand)
            case let inner as MTInner: result += markers(in: inner.innerList)
            case let accent as MTAccent: result += markers(in: accent.innerList)
            case let over as MTOverLine: result += markers(in: over.innerList)
            case let under as MTUnderLine: result += markers(in: under.innerList)
            case let color as MTMathColor: result += markers(in: color.innerList)
            case let table as MTMathTable: for row in table.cells { for cell in row { result += markers(in: cell) } }
            default: break
            }
        }
        return result
    }

    func testTheRolesCanBeToldApart() {
        XCTAssertLessThan(scriptSize, textSize)
        XCTAssertLessThan(scriptScriptSize, scriptSize)
    }

    // MARK: - The report

    /// The item's own example: only `a + b` is set in script style.
    func testTheReportedFormulaSetsOnlyItsGroupInScriptStyle() {
        let latex = #"{\scriptstyle a + b} \: c"#
        XCTAssertEqual(size(of: "a", in: latex), scriptSize)
        XCTAssertEqual(size(of: "+", in: latex), size(of: "+", in: #"\scriptstyle a + b"#))
        XCTAssertEqual(size(of: "b", in: latex), scriptSize)
        XCTAssertEqual(size(of: "c", in: latex), textSize, "c is after the closing brace")
        XCTAssertEqual(size(of: "a", in: #"{\scriptstyle a} b"#), scriptSize)
        XCTAssertEqual(size(of: "b", in: #"{\scriptstyle a} b"#), textSize)
    }

    /// Each of the four switches, where it changes the size: the two script
    /// styles in the formula, display and text style inside a script.
    func testEveryStyleSwitchEndsAtTheEndOfItsGroup() {
        XCTAssertEqual(size(of: "a", in: #"{\scriptscriptstyle a} b"#), scriptScriptSize)
        XCTAssertEqual(size(of: "b", in: #"{\scriptscriptstyle a} b"#), textSize)
        for command in [#"\displaystyle"#, #"\textstyle"#] {
            let latex = "x^{{\(command) a} b}"
            XCTAssertEqual(size(of: "a", in: latex), size(of: "a", in: "x^{\(command) a}"), command)
            XCTAssertGreaterThan(size(of: "a", in: latex), scriptSize, "\(command) took effect")
            XCTAssertEqual(size(of: "b", in: latex), scriptSize, "\(command): b is the script's again")
        }
    }

    /// `{\scriptstyle a {\displaystyle b} c} d`: c is in script style again, d in the formula's.
    func testANestedGroupEndsItsOwnSwitchAndTheOuterOneLastsToItsBrace() {
        let latex = #"{\scriptstyle a {\displaystyle b} c} d"#
        XCTAssertEqual(size(of: "a", in: latex), scriptSize)
        XCTAssertEqual(size(of: "b", in: latex), textSize)
        XCTAssertEqual(size(of: "c", in: latex), scriptSize)
        XCTAssertEqual(size(of: "d", in: latex), textSize)
        let deeper = #"{a {{\scriptstyle b} c} d} e"#
        XCTAssertEqual(size(of: "b", in: deeper), scriptSize)
        for letter: Character in ["a", "c", "d", "e"] { XCTAssertEqual(size(of: letter, in: deeper), textSize, "\(letter)") }
    }

    /// A switch outside any group still lasts to the formula's end (TeX's rule; unchanged).
    func testASwitchWithoutAGroupStillRunsToTheEnd() {
        XCTAssertEqual(size(of: "a", in: #"a \scriptstyle b c"#), textSize)
        XCTAssertEqual(size(of: "b", in: #"a \scriptstyle b c"#), scriptSize)
        XCTAssertEqual(size(of: "c", in: #"a \scriptstyle b c"#), scriptSize)
        XCTAssertEqual(size(of: "c", in: #"{a} {b} \scriptstyle c"#), scriptSize)
    }

    // MARK: - Every kind of group

    /// A switch in a fraction's part never reaches the other part or what
    /// follows; one in a group inside the numerator ends with that group.
    func testASwitchInAFractionStaysInItsPartAndInItsGroup() {
        let plain = #"\frac{a b}{c} d"#
        let inPart = #"\frac{a \scriptstyle b}{c} d"#
        XCTAssertEqual(size(of: "b", in: inPart), size(of: "b", in: #"\frac{a}{\scriptstyle b}"#))
        XCTAssertEqual(size(of: "c", in: inPart), size(of: "c", in: plain), "not into the denominator")
        XCTAssertEqual(size(of: "d", in: inPart), size(of: "d", in: plain), "not after the fraction")
        let inGroup = #"\frac{{\scriptstyle a} b}{c} d"#
        XCTAssertEqual(size(of: "a", in: inGroup), size(of: "a", in: #"\frac{\scriptstyle a}{c}"#))
        XCTAssertEqual(size(of: "b", in: inGroup), size(of: "b", in: plain), "b is in the numerator's own style")
        XCTAssertEqual(size(of: "c", in: inGroup), size(of: "c", in: plain))
        XCTAssertEqual(size(of: "d", in: inGroup), size(of: "d", in: plain))
        // The same in a script, where a part's style is not the formula's: a part that starts with a
        // group's marker keeps its own style (`makeFraction` reads only a switch the author wrote).
        let inScript = #"x^{\frac{{\scriptstyle a} b}{c}}"#
        XCTAssertEqual(size(of: "b", in: inScript), size(of: "b", in: #"x^{\frac{a b}{c}}"#))
        XCTAssertEqual(size(of: "c", in: inScript), size(of: "c", in: #"x^{\frac{a b}{c}}"#))
        // A part that STARTS with a switch the author wrote takes it as its style (\dfrac, \tfrac): unchanged.
        XCTAssertLessThan(size(of: "b", in: #"\frac{\scriptstyle a b}{c}"#), size(of: "b", in: plain))
    }

    func testASwitchInsideDelimitersEndsWithItsGroup() {
        let latex = #"\left( {\scriptstyle a} b \right) c"#
        XCTAssertEqual(size(of: "a", in: latex), scriptSize)
        XCTAssertEqual(size(of: "b", in: latex), textSize)
        XCTAssertEqual(size(of: "c", in: latex), textSize)
        XCTAssertEqual(size(of: "c", in: #"\left( a \scriptstyle b \right) c"#), textSize, "the body is its own list")
    }

    func testASwitchInAMatrixCellEndsWithItsGroup() {
        let plain = #"\begin{matrix} a b & c \end{matrix} d"#
        let latex = #"\begin{matrix} {\scriptstyle a} b & c \end{matrix} d"#
        XCTAssertEqual(size(of: "a", in: latex), scriptSize)
        for letter: Character in ["b", "c", "d"] {
            XCTAssertEqual(size(of: letter, in: latex), size(of: letter, in: plain), "\(letter)")
        }
        let wholeCell = #"\begin{matrix} a \scriptstyle b & c \end{matrix} d"#
        XCTAssertEqual(size(of: "c", in: wholeCell), size(of: "c", in: plain), "a cell is its own list")
    }

    /// A font command's argument is copied into the list too (`\mathrm`, `\text`, `\mathbf`).
    func testASwitchInAFontCommandsArgumentEndsWithIt() {
        for command in [#"\mathrm"#, #"\text"#, #"\mathbf"#] {
            let latex = "\(command){\\scriptstyle a} b"
            XCTAssertEqual(size(of: "a", in: latex), scriptSize, command)
            XCTAssertEqual(size(of: "b", in: latex), textSize, command)
        }
    }

    func testASwitchInARadicandOrAScriptEndsWithItsGroup() {
        let root = #"\sqrt{{\scriptstyle a} b} c"#
        XCTAssertEqual(size(of: "a", in: root), scriptSize)
        XCTAssertEqual(size(of: "b", in: root), textSize)
        XCTAssertEqual(size(of: "c", in: root), textSize)
        let script = #"x^{{\scriptscriptstyle a} b} c"#
        XCTAssertEqual(size(of: "a", in: script), scriptScriptSize)
        XCTAssertEqual(size(of: "b", in: script), scriptSize, "the script's own style again")
        XCTAssertEqual(size(of: "c", in: script), textSize)
        let overline = #"\overline{{\scriptstyle a} b} c"#
        XCTAssertEqual(size(of: "b", in: overline), textSize)
        XCTAssertEqual(size(of: "c", in: overline), textSize)
    }

    /// An inline formula (text style, and `$…$` through the parser's own inline path) and a display one.
    func testInlineAndDisplayFormulasBothEndTheSwitchAtTheBrace() {
        let latex = #"{\scriptstyle a} b"#
        XCTAssertEqual(size(of: "b", in: latex, style: .text), size(of: "b", in: "a b", style: .text))
        XCTAssertLessThan(size(of: "a", in: latex, style: .text), size(of: "b", in: latex, style: .text))
        XCTAssertEqual(size(of: "b", in: "$" + latex + "$"), size(of: "b", in: "$a b$"), "the parser's inline \\textstyle")
        XCTAssertEqual(size(of: "b", in: "$$" + latex + "$$"), textSize)
    }

    /// A script after a group attaches where it always did: to the group's last atom, inside the group's style.
    func testAScriptAfterAGroupAttachesAsBefore() {
        XCTAssertEqual(size(of: "2", in: #"{\scriptstyle a}^2 b"#), size(of: "2", in: #"\scriptstyle a^2"#))
        XCTAssertEqual(size(of: "b", in: #"{\scriptstyle a}^2 b"#), textSize)
        XCTAssertEqual(size(of: "2", in: #"{a {\scriptstyle b}}^2 c"#), size(of: "2", in: #"{\scriptstyle b}^2"#))
        XCTAssertEqual(size(of: "c", in: #"{a {\scriptstyle b}}^2 c"#), textSize)
    }

    // MARK: - What the fix leaves alone (constraint 29)

    /// No marker unless a group holds a switch of its own and something can follow it in its list:
    /// a formula without a switch inside a group parses to the list it always was.
    func testOnlyAGroupThatHoldsASwitchGetsMarkers() {
        for latex in [#"{a + b} c"#, #"\frac{\displaystyle a}{b} c"#, #"x^{\scriptstyle a} b"#, #"\mathrm{ab} c"#,
                      #"\sqrt{\displaystyle a} b"#, #"\begin{matrix} \scriptstyle a & b \end{matrix}"#,
                      #"a \scriptstyle b"#, #"\dfrac{a}{b}"#, #"\left( \scriptstyle a \right)"#,
                      #"{\frac{\scriptstyle a}{b}} c"#, #"\color{red}{\scriptstyle a} b"#] {
            XCTAssertEqual(Self.markers(in: build(latex)), [], latex)
        }
        XCTAssertEqual(Self.markers(in: build(#"{\scriptstyle a} b"#)), [.opens, .closes])
        XCTAssertEqual(Self.markers(in: build(#"{a {\scriptstyle b}} c"#)), [.opens, .closes], "one pair: the inner group's")
        XCTAssertEqual(Self.markers(in: build(#"\frac{{\scriptstyle a} b}{c}"#)), [.opens, .closes])
    }

    /// A formula is typeset more than once (window, print outlines, fitting): the markers survive
    /// `finalized` and copies, typesetting leaves the list alone, and the list writes back with its braces.
    func testAScopedSwitchSurvivesCopiesAndRepeatedTypesetting() {
        let latex = #"{\scriptstyle a + b} \: c"#
        guard let list = build(latex), let copy = MTMathList(list) else { return XCTFail(latex) }
        let finalized = list.finalized
        XCTAssertEqual(Self.markers(in: finalized), [.opens, .closes])
        XCTAssertEqual(Self.markers(in: copy), [.opens, .closes])
        let before = MTMathListBuilder.mathListToString(list)
        let first = Self.runs(of: MTTypesetter.createLineForMathList(list, font: font, style: .display))
        let second = Self.runs(of: MTTypesetter.createLineForMathList(list, font: font, style: .display))
        let internalEntry = Self.runs(of: MTTypesetter.createLineForMathList(finalized, font: font, style: .display, cramped: false))
        XCTAssertEqual(MTMathListBuilder.mathListToString(list), before, "typesetting changed the list")
        XCTAssertEqual(first.map(\.text), second.map(\.text))
        XCTAssertEqual(first.map(\.size), second.map(\.size))
        XCTAssertEqual(internalEntry.map(\.size), first.map(\.size))
        XCTAssertTrue(before.hasPrefix(#"{\scriptstyle "#), before)
        XCTAssertEqual(runs(before).map(\.size), first.map(\.size), "written back, it reads the same: \(before)")
    }

    /// A `$$` too wide for its column breaks into lines (the app's line breaker counts the top-level
    /// atoms by parsing what comes before each place): every line after the group is at the formula's size,
    /// and a line never starts inside the group.
    func testABrokenDisplayFormulaEndsTheSwitchAtTheBraceOnEveryLine() {
        let rest = (Array("cdefghijklmnopqrstuvwxy").map(String.init)).joined(separator: " + ")
        let latex = #"{\scriptstyle ab} = "# + rest
        let twin = #"{ab} = "# + rest
        guard let list = MathFormula.breakableList(latex), let twinList = MathFormula.breakableList(twin) else {
            return XCTFail("both break")
        }
        XCTAssertEqual(list.breaks.map { list.atoms[$0].nucleus }, twinList.breaks.map { twinList.atoms[$0].nucleus },
                       "the same places to break, none inside the group")
        let fontSize = BlockLayout.Math.fontSize
        guard let layout = MathFormula.displayLayout(latex, fontSize: fontSize, textColor: .black, background: .white,
                                                     columnWidth: 270),
              let twinLayout = MathFormula.displayLayout(twin, fontSize: fontSize, textColor: .black, background: .white,
                                                         columnWidth: 270) else { return XCTFail("both lay out") }
        XCTAssertGreaterThan(layout.lineCount, 1, "it breaks")
        let plainSize = Self.runs(of: twinLayout.display).map(\.size).max() ?? 0
        let drawn = Self.runs(of: layout.display)
        let group = drawn.filter { $0.text.contains("a") || $0.text.contains("b") }
        XCTAssertFalse(group.isEmpty)
        XCTAssertTrue(group.allSatisfy { $0.size < plainSize }, "the group is in script style")
        let after = drawn.filter { !$0.text.contains("a") && !$0.text.contains("b") }
        XCTAssertTrue(after.contains { $0.text.contains("y") }, "the last line is drawn")
        XCTAssertTrue(after.allSatisfy { $0.size == plainSize }, "after the brace, every line: \(after)")
    }

    // MARK: - A group that opens with an operator (the line breaker)

    /// The operators the app's line breaker may break before, in order.
    private func breakOperators(_ latex: String, file: StaticString = #filePath, line: UInt = #line) -> [String] {
        guard let list = MathFormula.breakableList(latex) else {
            XCTFail("\(latex) must be breakable", file: file, line: line)
            return []
        }
        return list.breaks.map { list.atoms[$0].nucleus }
    }

    /// The line breaker lets a group break only before its first atom
    /// (`MathLineBreaking.groupedAtoms`): the scope opens at the group's first
    /// switch, so the `=` that opens the group is still its first atom and a
    /// place to break, as in the twin without the switch.
    func testARelationThatOpensASwitchedGroupIsStillAPlaceToBreak() {
        let twin = breakOperators("a {= b} + c + d")
        XCTAssertEqual(twin.first, "=", "the twin breaks before the group's relation: \(twin)")
        XCTAssertEqual(breakOperators(#"a {= \scriptstyle b} + c + d"#), twin)
    }

    /// The same for a binary operator that opens the group.
    func testABinaryOperatorThatOpensASwitchedGroupIsStillAPlaceToBreak() {
        let twin = breakOperators("a {+ b} = c + d")
        XCTAssertEqual(twin.first, "+", "the twin breaks before the group's operator: \(twin)")
        XCTAssertEqual(breakOperators(#"a {+ \scriptstyle b} = c + d"#), twin)
    }

    /// Drawn: in a 200 pt column the twin breaks before the `=` that opens the
    /// group; the formula with the switch breaks there too, so its lines are no
    /// wider than the twin's (its second line is narrower: `a` is small). With
    /// the break lost its first line ran on to `= a` and out of the column.
    func testABrokenFormulaWithASwitchedGroupIsNoWiderThanItsTwin() {
        let latex = #"f(x_1, x_2, x_3, x_4, x_5, x_6) {= \scriptstyle a} + b + c + d"#
        let twin = #"f(x_1, x_2, x_3, x_4, x_5, x_6) {= a} + b + c + d"#
        let fontSize = BlockLayout.Math.fontSize
        guard let layout = MathFormula.displayLayout(latex, fontSize: fontSize, textColor: .black, background: .white,
                                                     columnWidth: 200),
              let twinLayout = MathFormula.displayLayout(twin, fontSize: fontSize, textColor: .black,
                                                         background: .white, columnWidth: 200) else {
            return XCTFail("both lay out")
        }
        XCTAssertGreaterThan(twinLayout.lineCount, 1, "the twin breaks in the column")
        XCTAssertEqual(layout.lineCount, twinLayout.lineCount)
        XCTAssertLessThanOrEqual(layout.size.width, twinLayout.size.width,
                                 "\(layout.size.width) wide, the twin \(twinLayout.size.width)")
    }
}
