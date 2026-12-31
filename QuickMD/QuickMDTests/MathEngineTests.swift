import XCTest
import AppKit
import SwiftUI

/// The vendored SwiftMath engine, typeset for real (#59).
///
/// Every other test stands a stub in for the engine; these compile its sources
/// into the test target and read what a formula DRAWS: the text of every glyph
/// run in the display tree. They never read sizes or font names, only which
/// characters come out and in which order, so they do not depend on the OS.
///
/// The rule under test: TYPESETTING NEVER CHANGES ITS INPUT. Until 1.15.0 the
/// step that merges neighbouring characters ("2", "x" → "2x") rewrote the
/// caller's atoms, and `\left…\right` typeset its content twice (once to size
/// the delimiters, once to place it), so the second pass merged again:
/// "2x", "x" → "2xx". Every environment that draws delimiters (`cases`,
/// `pmatrix`, `bmatrix`, …) and every `\left…\right` repeated characters; the
/// measuring pass also used up the limits of a `\sum` inside delimiters.
///
/// Negative control: with the two engine changes reverted
/// (`MTTypesetter+Tokenization.swift` copies before preprocessing,
/// `makeLeftRight` typesets once) seven of the first nine tests fail. The two
/// that pass guard what already held: the inline source path (fixed in 1.15.0)
/// and the public entry, which always typeset a copy. The "Signs and spaces"
/// tests have their own control: without the previous-atom rule and the
/// per-command space width the sign test and the space test fail.
///
/// v1.17 (engine updated to upstream dc079d8): one test per thing the update
/// brought that a reader can see, the app's own checks around the engine
/// (`MathInk`, the colour rule `MathColorRule`, the one renderer
/// `MathFormula`) and the invariants of constraint 29 that the update had to
/// keep. Negative controls: against the engine of 1.16 (the few
/// lines of `MathInk` / `MathFormula` naming the new atom and display kinds
/// taken out so it compiles) every "what the engine update draws" test, the
/// `MathInk` test and the colour-rule path tests fail. The rest have
/// mutation controls, each failing its test: no colour rule; upstream's
/// `preprocessMathList` (immediate neighbour) instead of ours (the older sign
/// tests stay green then: upstream's `finalized` covers the public entry);
/// upstream's `backgroundColor` on every NSView; `MathInk` without `\boxed`'s
/// frame; a display class missing from `MathFormula.displayClasses`.
///
/// Local edits vs upstream dc079d8 — FOUR, each marked "QuickMD" in the
/// engine's source: 1. `MathFontsBundle` (MathFont.swift, MTFont.swift);
/// 2. `backgroundColor` on `MTMathUILabel`, not every NSView
/// (MTBezierPath.swift: `testBackgroundColorBelongsToTheLabelAlone`);
/// 3. `prevNoad` in `preprocessMathList` (MTTypesetter.swift:
/// `testASignIsSetTightThroughTheInternalEntryToo`); 4. the parser's depth
/// limit, `MTMathListBuilder.maximumDepth` (MTMathListBuilder.swift:
/// `testADeeplyNestedFormulaIsShownAsItsSourceAtLinearCost`).
/// Since v1.17 also, each marked "QuickMD": a letter's combining marks
/// (`MTMathListBuilder` reads each character canonically composed,
/// `MTMathAtomFactory.atom(forMarkedCharacter:inTextMode:)`; pins
/// `testALetterWithACombiningMarkKeepsTheLetterAndItsMark` and the
/// joiner tests) and accents (`MTTypesetter.accentAttachment`,
/// `accenteeList`, `nestedAttachment`, stretchy accents centred by ink,
/// `MTAccentDisplay.topAccentAttachment`, the builder's style through
/// nested accents; pins under "Accents over accents"); and, each with a
/// mutation control that fails its pin: `\operatorname`'s name as text
/// (`MTMathListBuilder.operatorName(of:)`; control: the nuclei put together),
/// a marked letter read whole in text first (control: the accent first),
/// no mark stripped in text (`normalized(_:inText:)`; control: stripped), a
/// mark after a syntax character detached (`detachingMarksFromSyntax`;
/// control: not detached), `mathListToString` of an `\operatorname` (control:
/// written as nothing), the dot accents keep i / j's dot (`accenteeList`;
/// control: dotless) but a pasted character's do not (`MTAccent.isFromCharacter`;
/// control: the flag ignored), stretched arrows by ink, centred (control: by
/// advance, at the left edge). Stretched arrows and
/// wide accents keep i / j's dot (control: arrows dotless); a character's mark
/// leaves i / j dotless in every style (`accenteeList`, `dotlessMadeLetter`;
/// control: styled letters keep the dot); a made letter's ink box holds what
/// it draws (`MTMadeGlyphDisplay.Shape.inkBox`; controls: miter limit 4, the
/// outline's box without the stroke); a script follows a stretched arrow's
/// box (`makeStretchyArrow`; control: the script moved onto the arrow); a
/// made italic letter stands as the real italic l (`Shape.air`; controls: no
/// air, the advance as the width); the font's own ASCII fills holes only
/// (`holdsAlphabet`; control: whole alphabets filled); a fallback letter's
/// mark on the box middle (`accentAttachment`; control: the missing glyph's
/// advance); `\operatorname{\,}` an error (control: spaces count as a name);
/// glyph names kept per font (`GlyphNames`; control: one table for all fonts).
/// A letter with more than eight marks is one atom drawn whole
/// (`MTMathAtomFactory.maximumMarks`; control: no limit); a character's mark
/// over a styled i / j stands over the style's own letter without its dot
/// (`MTTypesetter.dotCutLetter`, `MTMadeGlyphDisplay.Shape.withoutDot`;
/// control: no cut); an operator name that draws nothing is an error
/// (`MTMathListBuilder.drawsNothing`; control: only spaces and style changes
/// count); a typed accent over a letter the font lacks sits on the letter's
/// middle (`accentAttachment`'s `glyph != 0` guard; control: no guard).
/// A typed accent draws i / j as typed, a character's mark alone
/// leaves them dotless (`accenteeList` under `isFromCharacter`; control:
/// typed accents dotless); a character with more marks than a letter
/// carries is read whole before any comparison, and the delimiters are
/// compared by scalars (`buildInternal`, `delimits`; control: neither).
/// v1.18: a style switch ends with its group (`MTMathStyle.groupBoundary`,
/// `MTMathListBuilder.appendGroup`, the stack in `MTAtomTokenizer.tokenize`,
/// `makeFraction` reading only a switch the author wrote); pins in
/// `MathStyleScopeTests` (controls: no markers fails 14 of its 18 tests; the old
/// first-atom rule fails the fraction test; a script's base not skipping the
/// markers fails the script test). The builder looks into a group only when a
/// switch was read while it was (`switchesParsed`), opens the scope at the
/// group's first own switch (`firstOwnSwitch(in:)`; control: opened before the
/// group's first atom fails the three line-break pins), and a `^` / `_` after
/// the group attaches to its last real atom (`lastAtom(of:)`; control: the
/// script test). `mathListToString` writes the markers as braces (control:
/// written as nothing fails the copies test's round trip).
/// v1.19: a formula has three letter sizes (`MTTypesetter.font(_:from:to:)`
/// alone changes a size, from `MTFont.formulaSize`; `styleFont` is the list's
/// font; upstream's `getStyleSize` is gone, its six callers scaled a scaled
/// font; `\boxed` in a script takes the formula's size, `makeBoxed`), and a root's degree is set in the third (`MTAtomTokenizer.tokenizeRadical`;
/// controls: the list's own font, `.script`); pins and their controls in
/// `MathScriptSizeTests`.
final class MathEngineTests: XCTestCase {

    // MARK: - Fixtures

    /// No host app: the test runner's main bundle has no fonts, so the engine
    /// reads them from the source tree. Restored afterwards (process-wide state).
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

    private var font: MTFont { MathFont.latinModernFont.mtfont(size: 20) }

    private func build(_ latex: String, file: StaticString = #filePath, line: UInt = #line) -> MTMathList? {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        XCTAssertNil(error, "\(latex) must parse", file: file, line: line)
        XCTAssertNotNil(list, "\(latex) must parse", file: file, line: line)
        return list
    }

    /// What the formula draws, as the app typesets it (`MathImage` uses this
    /// public entry): every glyph run, in drawing-tree order, as plain text.
    private func drawn(_ latex: String, style: MTLineStyle = .display,
                       file: StaticString = #filePath, line: UInt = #line) -> String {
        guard let list = build(latex, file: file, line: line),
              let display = MTTypesetter.createLineForMathList(list, font: font, style: style) else {
            XCTFail("\(latex) must typeset", file: file, line: line)
            return ""
        }
        return Self.text(of: display)
    }

    /// Whether two layouts of a `$$` formula are the same lines: the same
    /// size, count and text of each line. By value, never by identity — a
    /// cache dropped wholesale gives a new object for the same layout
    /// (constraint 28: no test depends on a cache hit).
    private static func sameLines(_ a: MathFormula.Typeset?, _ b: MathFormula.Typeset?) -> Bool {
        guard let a, let b else { return false }
        func lines(_ layout: MathFormula.Typeset) -> [String] {
            layout.lineCount > 1 ? layout.display.subDisplays.map { text(of: $0) } : [text(of: layout.display)]
        }
        return a.lineCount == b.lineCount && a.size == b.size && lines(a) == lines(b)
    }

    private static func text(of display: MTDisplay?) -> String {
        guard let display else { return "" }
        if let line = display as? MTCTLineDisplay { return plain(line.attributedString?.string ?? "") }
        if let list = display as? MTMathListDisplay { return list.subDisplays.map { text(of: $0) }.joined() }
        if let fraction = display as? MTFractionDisplay { return text(of: fraction.numerator) + text(of: fraction.denominator) }
        if let radical = display as? MTRadicalDisplay { return text(of: radical.degree) + text(of: radical.radicand) }
        if let accent = display as? MTAccentDisplay { return text(of: accent.accentee) }
        if let made = display as? MTMadeGlyphDisplay { return made.letter }
        if let line = display as? MTLineDisplay { return text(of: line.inner) }
        if let limits = display as? MTLargeOpLimitsDisplay {
            return text(of: limits.nucleus) + text(of: limits.upperLimit) + text(of: limits.lowerLimit)
        }
        // The frame of `\boxed`, the brace or arrow of `\overbrace` and
        // `\xrightarrow` (v1.17) draw their list inside; a single glyph (a
        // delimiter, a big operator, a radical sign) has none.
        return MathFormula.children(of: display).map { text(of: $0) }.joined()
    }

    /// The engine draws variables with the mathematical italic letters; map
    /// them back so expectations read as the source does. Spaces are dropped:
    /// only the characters matter.
    private static func plain(_ string: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x1D434...0x1D44D: result.append(UnicodeScalar(scalar.value - 0x1D434 + 0x41)!)   // 𝐴…𝑍
            case 0x1D44E...0x1D467: result.append(UnicodeScalar(scalar.value - 0x1D44E + 0x61)!)   // 𝑎…𝑧
            case 0x1D6FC...0x1D714: result.append(UnicodeScalar(scalar.value - 0x1D6FC + 0x3B1)!)  // 𝛼…𝜔
            case 0x210E: result.append("h")                                                         // ℎ
            case 0x2212: result.append("-")                                                         // −
            case 0x20, 0xA0: continue
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    /// Every nucleus in the list, through scripts and nested lists.
    private static func nuclei(of list: MTMathList?) -> [String] {
        guard let list else { return [] }
        var result: [String] = []
        for atom in list.atoms {
            result.append(atom.nucleus)
            result += nuclei(of: atom.superScript) + nuclei(of: atom.subScript)
            if let inner = atom as? MTInner { result += nuclei(of: inner.innerList) }
            if let fraction = atom as? MTFraction { result += nuclei(of: fraction.numerator) + nuclei(of: fraction.denominator) }
            if let radical = atom as? MTRadical { result += nuclei(of: radical.degree) + nuclei(of: radical.radicand) }
            if let accent = atom as? MTAccent { result += nuclei(of: accent.innerList) }
            if let over = atom as? MTOverLine { result += nuclei(of: over.innerList) }
            if let under = atom as? MTUnderLine { result += nuclei(of: under.innerList) }
            if let table = atom as? MTMathTable {
                for row in table.cells { for cell in row { result += nuclei(of: cell) } }
            }
        }
        return result
    }

    // MARK: - The report (#59)

    /// The reporter's file, case by case. Before the fix: `200`, `122`,
    /// `80x0x`, `15x²5x²`.
    func testTheReportedFormulasDrawEachCharacterOnce() {
        // A. cases, display
        XCTAssertEqual(drawn(#"\begin{cases} \frac{20}{x + y} = 12 \\ 80x = 15x^2 \end{cases}"#),
                       "20x+y=1280x=15x2")
        // C. aligned inside \left\{ … \right.
        XCTAssertEqual(drawn(#"\left\{\begin{aligned} \frac{20}{x + y} &= 12 \\ 80x &= 15x^2 \end{aligned}\right."#),
                       "20x+y=1280x=15x2")
        // D. matrix (was right: it draws no delimiters)
        XCTAssertEqual(drawn(#"\begin{matrix} 20 & 12 \\ 80x & 15x^2 \end{matrix}"#), "201280x15x2")
        // E. cases in a line of text (text style)
        XCTAssertEqual(drawn(#"\begin{cases} 20 = 12 \\ 80x = 15 \end{cases}"#, style: .text), "20=1280x=15")
        // The tokens quoted from the reporter's longer document.
        XCTAssertEqual(drawn(#"\begin{cases} x + 2y = 7{,}5 \\ 40(x - y) = 48y^2 \end{cases}"#),
                       "x+2y=7,540(x-y)=48y2")
    }

    /// Case E of the report also ran its two rows together: its picture is
    /// exactly what the engine draws when `\ ` arrives in place of the source's
    /// `\\`. A formula is an atom decided on the source line (constraints.md
    /// "Inline math"), so the row break must reach the engine as written, in
    /// every text kind that typesets inline formulas.
    @MainActor
    func testAnInlineFormulaReachesTheEngineWithItsRowBreak() {
        let formula = #"\begin{cases} 20 = 12 \\ 80x = 15 \end{cases}"#
        let theme = MarkdownTheme.cached(for: .light)
        for markdown in ["E. Inline cases: $\(formula)$", "> quoted $\(formula)$", "# Heading $\(formula)$",
                         "| a |\n|---|\n| $\(formula)$ |"] {
            var asked: [String] = []
            let engine = MathRendering(inlineImage: { latex, _, _ in
                asked.append(latex)
                return NSImage(size: NSSize(width: 40, height: 30))
            }, displayHeight: { _, _, _ in 40 })
            let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
            let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                  contentWidth: 600, math: nil)
            _ = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks, theme: theme,
                                                    fontScale: 1, contentWidth: 600, math: engine)
            XCTAssertFalse(asked.isEmpty, markdown)
            XCTAssertTrue(asked.allSatisfy { $0 == formula }, "\(markdown): \(asked)")
        }
    }

    // MARK: - Delimiters never change what is inside

    private static let bodies = [
        "80x", "2x+1", "ab", "12ab", #"\frac{12ab}{cd}"#, #"\sqrt{2xy}"#, "x^{2ab}", #"3y - 40z"#,
        #"\text{clip}(x)"#, #"\sin 2x"#, #"\hat{ab} + \vec{cd}"#, #"a_{12n}b"#
    ]

    func testLeftRightDrawsItsContentAsWithoutDelimiters() {
        let pairs = [(#"\left("#, #"\right)"#), (#"\left["#, #"\right]"#), (#"\left|"#, #"\right|"#),
                     (#"\left\{"#, #"\right."#), (#"\left."#, #"\right\}"#), (#"\left\langle "#, #"\right\rangle"#)]
        for style in [MTLineStyle.display, .text] {
            for body in Self.bodies {
                let expected = drawn(body, style: style)
                XCTAssertFalse(expected.isEmpty, body)
                for (open, close) in pairs {
                    XCTAssertEqual(drawn(open + body + close, style: style), expected, "\(open) \(body) \(close)")
                }
            }
        }
    }

    /// Each level used to double the damage: two levels drew `12abababab`.
    func testNestedDelimitersDrawTheirContentOnce() {
        for body in Self.bodies {
            let expected = drawn(body)
            XCTAssertEqual(drawn(#"\left(\left("# + body + #"\right)\right)"#), expected, body)
            XCTAssertEqual(drawn(#"\left(\left[\left\{"# + body + #"\right\}\right]\right)"#), expected, body)
        }
        XCTAssertEqual(drawn(#"\left(\left(12ab\right)\right)"#), "12ab")
    }

    /// Delimiters in every place a list is typeset from: scripts, fractions,
    /// radicals, the rows of an environment.
    func testDelimitersInsideOtherStructuresDrawTheirContentOnce() {
        XCTAssertEqual(drawn(#"\sqrt{\left(2x\right)^2 + \left(3y\right)^2}"#), "2x2+3y2")
        XCTAssertEqual(drawn(#"\frac{\left(2ab\right)}{\left(3cd\right)}"#), "2ab3cd")
        XCTAssertEqual(drawn(#"x_{\left(2ab\right)}^{\left[3cd\right]}"#), drawn(#"x_{2ab}^{3cd}"#))
        XCTAssertEqual(drawn(#"\lim_{n \to \infty} \left(1 + \frac{1}{2n}\right)^{2n}"#),
                       drawn(#"\lim_{n \to \infty} 1 + \frac{1}{2n}^{2n}"#))
        XCTAssertEqual(drawn(#"f(x) = \begin{cases} 2x & \text{if } x > 10 \\ 15x^2 & \text{otherwise} \end{cases}"#),
                       "f(x)=2xifx>1015x2otherwise")
    }

    /// The measuring pass used up a big operator's limits, so the placed pass
    /// drew `∑` bare: the bounds vanished inside `\left…\right`.
    func testLimitsOfABigOperatorSurviveDelimiters() {
        for body in [#"\sum_{i=1}^{n} x_i"#, #"\prod_{k=1}^{12} ab"#, #"\int_{0}^{2\pi} f(x)"#, #"\lim_{n \to 0} 2n"#] {
            let expected = drawn(body)
            XCTAssertEqual(drawn(#"\left("# + body + #"\right)"#), expected, body)
        }
        XCTAssertEqual(drawn(#"\left(\sum_{i=1}^{n} x_i\right)"#), "ni=1xi", "the bounds are drawn")
    }

    // MARK: - Environments

    /// Every environment that draws delimiters went through the same double
    /// pass; a cell draws what the same source draws on its own.
    func testEnvironmentCellsDrawTheirSourceOnce() {
        let cells = [["20", "12ab"], ["80x", "15x^2"], [#"\frac{2ab}{3cd}"#, "x + 2y"]]
        let expected = cells.flatMap { $0 }.map { drawn($0) }.joined()
        let rows = cells.map { $0.joined(separator: " & ") }.joined(separator: #" \\ "#)
        for environment in ["matrix", "pmatrix", "bmatrix", "Bmatrix", "vmatrix", "Vmatrix", "cases"] {
            XCTAssertEqual(drawn("\\begin{\(environment)} \(rows) \\end{\(environment)}"), expected, environment)
            XCTAssertEqual(drawn("\\begin{\(environment)} \(rows) \\end{\(environment)}", style: .text), expected,
                           "\(environment), text style")
        }
        // Alignment environments, bare and inside delimiters.
        for environment in ["aligned", "split"] {
            let table = "\\begin{\(environment)} 80x &= 15x^2 \\\\ 12y &= 7ab \\end{\(environment)}"
            XCTAssertEqual(drawn(table), "80x=15x212y=7ab", environment)
            XCTAssertEqual(drawn(#"\left\{"# + table + #"\right."#), "80x=15x212y=7ab", environment)
            XCTAssertEqual(drawn(#"\left("# + table + #"\right)"#), "80x=15x212y=7ab", environment)
        }
    }

    // MARK: - Signs and spaces (found while fixing #59)

    private func width(_ latex: String, file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        guard let list = build(latex, file: file, line: line),
              let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else {
            XCTFail("\(latex) must typeset", file: file, line: line)
            return 0
        }
        return display.width
    }

    /// TeX rule 5: a `-` or `+` with no atom before it is a sign, set tight
    /// against what follows. A style change or a space is not an atom, and a
    /// matrix or cases cell starts with a style change — so `\displaystyle -x`
    /// and every negative matrix entry were spaced like a subtraction (`− 1`).
    /// Widths are compared with each other, never with a number.
    func testASignAfterAStyleChangeOrASpaceIsSetTight() {
        let sign = width("-x")
        XCTAssertEqual(width(#"\displaystyle -x"#), sign, accuracy: 0.01)
        XCTAssertEqual(width(#"\textstyle -x"#), sign, accuracy: 0.01)
        XCTAssertEqual(width(#"\begin{matrix} -x \end{matrix}"#), sign, accuracy: 0.01)
        XCTAssertEqual(width(#"\begin{matrix} +x \end{matrix}"#), width("+x"), accuracy: 0.01)
        XCTAssertEqual(width(#"\begin{matrix} -1 & 2 \\ 3 & -4 \end{matrix}"#),
                       width(#"\begin{matrix} {-1} & 2 \\ 3 & {-4} \end{matrix}"#), accuracy: 0.01)
        XCTAssertEqual(drawn(#"\begin{cases} -x & x < 0 \\ x & x \ge 0 \end{cases}"#), "-xx<0xx≥0")
        // After a space the sign is as tight as a letter would be.
        XCTAssertEqual(width(#"\quad -x"#) - sign, width(#"\quad x"#) - width("x"), accuracy: 0.01)
        XCTAssertEqual(width(#"x = \, -1"#) - width("x = -1"), width(#"a \, b"#) - width("ab"), accuracy: 0.01)
        XCTAssertEqual(width(#"\left( \, -x \right)"#) - width(#"\left( -x \right)"#),
                       width(#"a \, b"#) - width("ab"), accuracy: 0.01)
    }

    /// The other half of the rule: with an atom before it, the operator is a
    /// subtraction and keeps its space on both sides — also across a space or
    /// a style change, and inside a cell.
    func testASubtractionKeepsItsSpacing() {
        let operatorSpace = width("a - b") - width("a") - width("-b")
        XCTAssertGreaterThan(operatorSpace, 1, "a subtraction is wider than its parts set tight")
        XCTAssertEqual(width(#"\displaystyle a - b"#), width("a - b"), accuracy: 0.01)
        XCTAssertEqual(width(#"a \, - b"#) - width("a - b"), width(#"a \, b"#) - width("ab"), accuracy: 0.01)
        XCTAssertEqual(width(#"a \displaystyle - b"#), width("a - b"), accuracy: 0.01)
        XCTAssertEqual(width(#"\begin{matrix} a - b \end{matrix}"#), width("a - b"), accuracy: 0.01)
    }

    /// Every space command was drawn as a thin space: `\quad` and `\qquad`
    /// separated nothing and `\!` pushed apart. Each is the number of mu it
    /// names (`\,` 3, `\>` 4, `\;` 5, `\quad` 18, `\qquad` 36, `\!` −3).
    func testSpaceCommandsHaveTheirOwnWidths() {
        let tight = width("ab")
        func gap(_ command: String) -> CGFloat { width("a \(command) b") - tight }
        let thin = gap(#"\,"#)
        XCTAssertGreaterThan(thin, 0.5)
        XCTAssertEqual(gap(#"\>"#), thin * 4 / 3, accuracy: 0.01)
        XCTAssertEqual(gap(#"\;"#), thin * 5 / 3, accuracy: 0.01)
        XCTAssertEqual(gap(#"\quad"#), thin * 6, accuracy: 0.01)
        XCTAssertEqual(gap(#"\qquad"#), thin * 12, accuracy: 0.01)
        XCTAssertEqual(gap(#"\!"#), -thin, accuracy: 0.01)
        XCTAssertEqual(gap(#"\quad\quad"#), gap(#"\qquad"#), accuracy: 0.01)
        // The same inside a script, a fraction and delimiters: wider than a thin space.
        XCTAssertGreaterThan(width(#"x^{a \quad b}"#), width(#"x^{a \, b}"#) + thin)
        XCTAssertGreaterThan(width(#"\frac{a \quad b}{c}"#), width(#"\frac{a \, b}{c}"#) + thin)
        XCTAssertEqual(width(#"\left(a \quad b\right)"#) - width(#"\left(a \, b\right)"#), thin * 5, accuracy: 0.01)
        // Spaces draw nothing.
        XCTAssertEqual(drawn(#"a \quad b \qquad c \! d"#), "abcd")
    }

    // MARK: - Malformed input must not crash

    /// A dropped exponent right before a row break (`b^\\`) takes the break as
    /// its argument; the table parser then indexed a row it never made and
    /// trapped, taking the whole app down with the document. Whatever such
    /// input parses to, parsing and typesetting it return.
    func testARowBreakTakenAsAnArgumentDoesNotCrash() {
        let inputs = [
            #"\begin{aligned} a &= b^\\ \\ c &= d \end{aligned}"#,
            #"\begin{matrix} a_\\ \\ c \end{matrix}"#,
            #"\begin{cases} \overline\\ \\ c \end{cases}"#,
            #"\begin{pmatrix} a^\\ \\ b^\\ \\ c \end{pmatrix}"#,
            #"\begin{matrix} a^\cr b \end{matrix}"#
        ]
        for latex in inputs {
            var error: NSError?
            guard let list = MTMathListBuilder.build(fromString: latex, error: &error) else { continue }
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .text)
        }
        // The well-formed neighbour still has its two rows.
        XCTAssertEqual(drawn(#"\begin{aligned} a &= b^2 \\ c &= d \end{aligned}"#), "a=b2c=d")
    }

    /// A list that draws nothing (a colour with an empty or missing argument,
    /// a lone style switch) inside a structure: the typesetter gave nil for
    /// it and every structure that unwraps its inner line trapped, taking the
    /// app down with the document (in 1.16 too; side by side typesets at each
    /// keystroke). Each is drawn as its twin with `{}` inside, through the
    /// engine's entry and the app's (the colour pass rewrites `\color` first),
    /// and typesetting twice leaves the list as it was (constraint 29).
    func testAListThatDrawsNothingInsideAStructureIsDrawnAsItsEmptyTwin() {
        let cases = [
            (#"\left(\color{red}{}\right)"#, #"\left(\right)"#),
            (#"\left(\color{red}\right)"#, #"\left(\right)"#),
            (#"\left[\color{blue}\right]"#, #"\left[\right]"#),
            (#"\sqrt{\color{red}{}}"#, #"\sqrt{}"#),
            (#"\overline{\color{red}{}}"#, #"\overline{}"#),
            (#"\left(\displaystyle\right)"#, #"\left(\right)"#)
        ]
        for (latex, twin) in cases {
            // The app's entry first: without the fix this is where it trapped.
            let app = MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white)
            let appTwin = MathFormula.typeset(twin, fontSize: 20, textColor: .black, background: .white)
            XCTAssertNotNil(app, latex)
            XCTAssertEqual(app?.size, appTwin?.size, latex)
            guard let list = build(latex), let expected = display(twin) else { continue }
            let source = MTMathListBuilder.mathListToString(build(latex))
            let first = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            let second = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            XCTAssertNotNil(first, latex)
            for drawn in [first, second] {
                XCTAssertEqual(drawn?.width ?? -1, expected.width, accuracy: 0.01, latex)
                XCTAssertEqual(drawn?.ascent ?? -1, expected.ascent, accuracy: 0.01, latex)
                XCTAssertEqual(drawn?.descent ?? -1, expected.descent, accuracy: 0.01, latex)
            }
            XCTAssertEqual(MTMathListBuilder.mathListToString(list), source, "the list changed: \(latex)")
        }
    }

    /// The same missing argument in a root's degree takes its `]`; a `}`
    /// met while the degree still waits for it is the input's mismatched
    /// brace. A Release build reported it (the source shown as an error);
    /// a Debug build trapped on an assert.
    func testAMissingArgumentInARootsDegreeIsAnError() {
        XCTAssertNil(MathFormula.parse(#"{\sqrt[\textcolor{green}]{y}}"#), "shown as its source")
        for latex in [#"\overbrace{\sqrt[\color{green}]{y}}"#, #"{\sqrt[\textcolor{green}]{y}}"#,
                      #"\lim_{\sqrt[\scriptstyle\color{red}]{y}}"#] {
            var error: NSError?
            XCTAssertNil(MTMathListBuilder.build(fromString: latex, error: &error), latex)
            XCTAssertNotNil(error, latex)
        }
        XCTAssertNotNil(display(#"\sqrt[\color{green}{}]{y}"#), "the argument given: a root")
    }

    // MARK: - The invariant

    private static let invariantCases = [
        #"\left(80x\right)"#, #"\left(\left(12ab\right)\right)"#, #"\left(\sum_{i=1}^{n} x_i\right)"#,
        #"\begin{cases} \frac{20}{x + y} = 12 \\ 80x = 15x^2 \end{cases}"#,
        #"\begin{pmatrix} 20 & 12ab \\ 80x & 15x^2 \end{pmatrix}"#,
        #"\begin{aligned} 80x &= 15x^2 \\ 12y &= 7ab \end{aligned}"#,
        #"\widehat{abc} + \overrightarrow{AB} + \vec{ab}"#, #"\sqrt[3]{80x} + \frac{80x}{12y}"#,
        #"\overline{80x} + \underline{12ab}"#, #"x^{12ab}_{34cd}"#, #"\text{clip}(2xy)"#
    ]

    /// The internal entry is the one nested lists go through, and it takes the
    /// caller's list as it is. Typesetting it must leave every atom alone, so a
    /// second pass over the same list draws the same thing.
    func testTypesettingLeavesTheListUnchangedAndCanBeRepeated() {
        for latex in Self.invariantCases {
            guard let list = build(latex)?.finalized else { continue }
            let before = Self.nuclei(of: list)
            let first = MTTypesetter.createLineForMathList(list, font: font, style: .display, cramped: false)
            XCTAssertEqual(Self.nuclei(of: list), before, "the first pass changed the list: \(latex)")
            let second = MTTypesetter.createLineForMathList(list, font: font, style: .display, cramped: false)
            XCTAssertEqual(Self.nuclei(of: list), before, "the second pass changed the list: \(latex)")
            XCTAssertFalse(Self.text(of: first).isEmpty, latex)
            XCTAssertEqual(Self.text(of: second), Self.text(of: first), latex)
            XCTAssertEqual(second?.width, first?.width, latex)
            XCTAssertEqual(second?.ascent, first?.ascent, latex)
            XCTAssertEqual(second?.descent, first?.descent, latex)
        }
    }

    /// The same through the entry the app uses: one parsed list, typeset for
    /// the measurer and again for the view.
    func testAParsedListCanBeTypesetAgain() {
        for latex in Self.invariantCases {
            guard let list = build(latex) else { continue }
            let before = Self.nuclei(of: list)
            let first = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            let second = MTTypesetter.createLineForMathList(list, font: font, style: .text)
            XCTAssertEqual(Self.nuclei(of: list), before, latex)
            XCTAssertEqual(Self.text(of: second), Self.text(of: first), latex)
        }
    }

    // MARK: - v1.17 helpers

    private func display(_ latex: String, style: MTLineStyle = .display, maxWidth: CGFloat = 0,
                         file: StaticString = #filePath, line: UInt = #line) -> MTMathListDisplay? {
        guard let list = build(latex, file: file, line: line) else { return nil }
        let display = maxWidth > 0
            ? MTTypesetter.createLineForMathList(list, font: font, style: style, maxWidth: maxWidth)
            : MTTypesetter.createLineForMathList(list, font: font, style: style)
        XCTAssertNotNil(display, "\(latex) must typeset", file: file, line: line)
        return display
    }

    private func height(_ latex: String, style: MTLineStyle = .display,
                        file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        guard let display = display(latex, style: style, file: file, line: line) else { return 0 }
        return display.ascent + display.descent
    }

    /// Every display of class `T` in the tree, in drawing order.
    private static func all<T: MTDisplay>(_ type: T.Type, in display: MTDisplay?) -> [T] {
        guard let display else { return [] }
        let own: [T] = (display as? T).map { [$0] } ?? []
        return own + MathFormula.children(of: display).flatMap { all(type, in: $0) }
    }

    /// The glyph runs a formula draws, each with the colour it is drawn in.
    private static func runs(of display: MTDisplay?) -> [(text: String, color: NSColor?)] {
        guard let display else { return [] }
        if let line = display as? MTCTLineDisplay {
            let text = plain(line.attributedString?.string ?? "")
            return text.isEmpty ? [] : [(text, line.textColor)]
        }
        return MathFormula.children(of: display).flatMap { runs(of: $0) }
    }

    private static func same(_ color: NSColor?, _ expected: NSColor) -> Bool {
        guard let a = color?.usingColorSpace(.sRGB), let b = expected.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.002 && abs(a.greenComponent - b.greenComponent) < 0.002
            && abs(a.blueComponent - b.blueComponent) < 0.002 && abs(a.alphaComponent - b.alphaComponent) < 0.002
    }

    /// The width a space command adds between two letters.
    private func gap(_ command: String) -> CGFloat { width("a \(command) b") - width("ab") }

    /// A 2× bitmap of `size` points on `background`, `draw` called with it current.
    ///
    /// Memory (a unit test stays under 1 GB): a test method drains no
    /// autorelease pool until it ends, so the drawing here and every pixel
    /// reader of this class (one `{ autoreleasepool {` per row) drain their
    /// own: `colorAt` and `usingColorSpace` autorelease two `NSColor`s per
    /// pixel, and six tests that read a few hundred bitmaps passed 2 GB that
    /// way (1.6 GB after 21 rows of the list-item test; 45 MB in all now).
    private static func bitmap(_ size: CGSize, background: NSColor = .white, draw: () -> Void) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: max(1, Int(ceil(size.width * 2))),
                                   pixelsHigh: max(1, Int(ceil(size.height * 2))), bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = size
        // The context is autoreleased and keeps `rep`'s pixels; a test that
        // draws hundreds of bitmaps would hold every one until it ends.
        autoreleasepool {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
            background.setFill()
            NSRect(origin: .zero, size: size).fill()
            draw()
            NSGraphicsContext.restoreGraphicsState()
        }
        return rep
    }

    /// Pixels of `image` drawn on `background` that read against it
    /// (`MathColorRule.contrast` ≥ 3 : 1): what a reader can see.
    /// A display formula in text drawn on one line at its natural size (`DisplayMathAttachment`'s drawing).
    private static func picture(_ formula: MathRendering.DisplayInText?) -> NSImage? {
        guard let formula else { return nil }
        let size = formula.naturalSize
        return NSImage(size: size, flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            formula.draw(size.width, rect, context)
            return true
        }
    }

    private static func visiblePixels(_ image: NSImage?, on background: NSColor, above: CGFloat = 3) -> Int {
        guard let image, image.size.width > 0, image.size.height > 0 else { return 0 }
        let rep = bitmap(image.size, background: background) { image.draw(in: NSRect(origin: .zero, size: image.size)) }
        var count = 0
        for y in 0..<rep.pixelsHigh { autoreleasepool {
            for x in 0..<rep.pixelsWide {
                if let pixel = rep.colorAt(x: x, y: y),
                   (MathColorRule.contrast(pixel, on: background) ?? 0) >= above { count += 1 }
            }
        } }
        return count
    }

    /// Pixels of `image` on white that are not white (anything drawn).
    private static func ink(_ image: NSImage?) -> Int {
        guard let image, image.size.width > 0, image.size.height > 0 else { return 0 }
        let rep = bitmap(image.size) { image.draw(in: NSRect(origin: .zero, size: image.size)) }
        var count = 0
        for y in 0..<rep.pixelsHigh { autoreleasepool {
            for x in 0..<rep.pixelsWide {
                if let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) < 0.95 { count += 1 }
            }
        } }
        return count
    }

    private static var darkTheme: MarkdownTheme { MarkdownTheme.cached(for: .dark) }
    private static var lightTheme: MarkdownTheme { MarkdownTheme.cached(for: .light) }

    // MARK: - v1.17: what the engine update draws

    /// Upstream f4d8270: a character typed in a formula is drawn — and the
    /// same as its command. Until 1.16 every non-ASCII character outside
    /// `\text` was dropped: `12×4=48` drew `124=48`.
    func testUnicodeTypedInAFormulaIsDrawnInOrder() {
        XCTAssertEqual(drawn("12×4=48"), "12×4=48")
        XCTAssertEqual(drawn("x≤3 ≥ y ≠ z"), "x≤3≥y≠z")
        XCTAssertEqual(drawn("α+β=γ"), "α+β=γ")
        XCTAssertEqual(drawn("x→0"), "x→0")
        XCTAssertEqual(drawn("a−b"), "a-b", "U+2212 is the minus sign")
        XCTAssertEqual(drawn("x∈ℝ"), "x∈ℝ")
        let typedAndCommand = [("12×4=48", #"12\times4=48"#), ("36÷5", #"36\div5"#), ("x≤3", #"x\le3"#),
                               ("x≥3", #"x\ge3"#), ("a≠b", #"a\ne b"#), ("x→0", #"x\to0"#),
                               ("α+β=γ", #"\alpha+\beta=\gamma"#), ("a−b", "a-b"), ("∑_{i} x_i", #"\sum_{i} x_i"#),
                               ("x∈A", #"x\in A"#)]
        for (typed, command) in typedAndCommand {
            XCTAssertEqual(width(typed), width(command), accuracy: 0.01, "\(typed) is spaced as \(command)")
            XCTAssertEqual(drawn(typed), drawn(command), typed)
        }
        // Other scripts: kept as written, in order, in text and in math.
        XCTAssertEqual(drawn(#"\text{数学 и математика}"#), "数学иматематика")
        XCTAssertEqual(drawn(#"\text{привет} = x"#), "привет=x")
        XCTAssertEqual(drawn("中文 + x"), "中文+x")
    }

    /// Upstream #69 (503cc64): the degree of an nth root sits on its radical
    /// wherever the radical ends up — after spacing moved it, after a script,
    /// on a wrapped line. It stayed where the radical was first made.
    func testTheRootDegreeStaysOnItsRadical() {
        func offsets(_ display: MTDisplay?) -> [CGPoint] {
            Self.all(MTRadicalDisplay.self, in: display).compactMap { radical in
                radical.degree.map { CGPoint(x: $0.position.x - radical.position.x, y: $0.position.y - radical.position.y) }
            }
        }
        guard let alone = offsets(display(#"\sqrt[3]{x}"#)).first,
              let aloneN = offsets(display(#"\sqrt[n]{y}"#)).first else { return XCTFail("no degree") }
        for (latex, expected) in [(#"a + \sqrt[3]{x}"#, alone), (#"x^2\sqrt[n]{y}"#, aloneN),
                                  (#"\left( a + \sqrt[3]{x} \right)"#, alone)] {
            let found = offsets(display(latex))
            XCTAssertEqual(found.count, 1, latex)
            XCTAssertEqual(found.first?.x ?? .nan, expected.x, accuracy: 0.01, latex)
            XCTAssertEqual(found.first?.y ?? .nan, expected.y, accuracy: 0.01, latex)
        }
        // Wrapped: the radical lands on a later line, its degree with it.
        let wrapped = display(#"a + b + c + d + e + \sqrt[3]{x}"#, maxWidth: 60)
        let lines = Set((wrapped?.subDisplays ?? []).map { $0.position.y.rounded() })
        XCTAssertGreaterThan(lines.count, 1, "the formula wraps at 60 pt")
        XCTAssertEqual(offsets(wrapped).first?.x ?? .nan, alone.x, accuracy: 0.01)
        XCTAssertEqual(offsets(wrapped).first?.y ?? .nan, alone.y, accuracy: 0.01)
    }

    /// Upstream #69 (280c0e7): `\vec` sits clear above its letter, the same
    /// distance above a short letter as above a tall one. It collapsed onto
    /// x-height letters.
    func testAVectorArrowClearsItsLetter() {
        var gaps: [CGFloat] = []
        for latex in [#"\vec{x}"#, #"\vec{a}"#, #"\vec{b}"#, #"\vec{A}"#] {
            guard let accent = Self.all(MTAccentDisplay.self, in: display(latex)).first,
                  let arrow = accent.accent, let letter = accent.accentee else { XCTFail(latex); continue }
            let gap = (arrow.position.y - arrow.descent) - letter.ascent
            XCTAssertGreaterThan(gap, 0, "\(latex): the arrow is above the letter")
            gaps.append(gap)
        }
        for gap in gaps.dropFirst() { XCTAssertEqual(gap, gaps[0], accuracy: 0.01, "one distance for every letter") }
        XCTAssertGreaterThan(height(#"\vec{b}"#), height(#"\vec{x}"#), "the arrow follows the letter's height")
    }

    /// Upstream #69 (b82ec3c): an inline (text style) fraction keeps the
    /// display style's distance between its parts and the bar; they hugged it.
    func testAnInlineFractionKeepsItsPartsClearOfTheBar() {
        guard let table = font.mathTable else { return XCTFail("no math table") }
        for latex in [#"\frac{a}{b}"#, #"\frac{x}{y}"#, #"\frac{1}{2}"#, #"\frac{20}{x + y}"#] {
            for style in [MTLineStyle.display, .text] {
                guard let fraction = Self.all(MTFractionDisplay.self, in: display(latex, style: style)).first,
                      let numerator = fraction.numerator, let denominator = fraction.denominator
                else { XCTFail(latex); continue }
                let above = fraction.numeratorUp - numerator.descent - (fraction.linePosition + fraction.lineThickness / 2)
                let below = (fraction.linePosition - fraction.lineThickness / 2)
                    - (denominator.ascent - fraction.denominatorDown)
                XCTAssertGreaterThanOrEqual(above, table.fractionNumeratorDisplayStyleGapMin - 0.01, "\(latex) \(style)")
                XCTAssertGreaterThanOrEqual(below, table.fractionDenominatorDisplayStyleGapMin - 0.01, "\(latex) \(style)")
            }
        }
    }

    /// Upstream #77 (f4c9732): TeX's spaces between atoms, by both atoms'
    /// types and the style. Every relation compares widths with each other or
    /// with a space command's own width.
    func testAtomsAreSpacedAsInTeX() {
        let thin = gap(#"\,"#), medium = gap(#"\:"#), thick = gap(#"\;"#)
        XCTAssertGreaterThan(thin, 0.5)
        // A thin space after a comma, none before it.
        XCTAssertEqual(width("x,y") - width("x") - width(",") - width("y"), thin, accuracy: 0.01)
        XCTAssertEqual(width("f(x,y)") - width("f(x") - width(",") - width("y)"), thin, accuracy: 0.01)
        // An operator name and what it applies to: a thin space, also after its script.
        XCTAssertEqual(width(#"\sin x"#) - width(#"\sin"#) - width("x"), thin, accuracy: 0.01)
        XCTAssertGreaterThanOrEqual(width(#"\sin^2 x"#) - width(#"\sin^2"#) - width("x"), thin - 0.01)
        // A subtraction has a medium space on each side, a sign none.
        XCTAssertEqual(width("a-b") - width("a") - width("-") - width("b"), 2 * medium, accuracy: 0.01)
        XCTAssertEqual(width("-b") - width("-") - width("b"), 0, accuracy: 0.01)
        XCTAssertEqual(width("x=y") - width("x") - width("=") - width("y"), 2 * thick, accuracy: 0.01)
        // In a script the medium and thick spaces are left out: `a_{i+1}`, `x \to 0` under `\lim`.
        func script(_ latex: String) -> CGFloat {
            Self.all(MTMathListDisplay.self, in: display(latex)).first { $0.type == .ssubscript }?.width
                ?? Self.all(MTLargeOpLimitsDisplay.self, in: display(latex)).first?.lowerLimit?.width ?? .nan
        }
        XCTAssertEqual(script("a_{i+1}") - script("a_{i}") - script("a_{+}") - script("a_{1}"), 0, accuracy: 0.01)
        XCTAssertEqual(script(#"\lim_{x \to 0} f"#) - script(#"\lim_{x} f"#) - script(#"\lim_{\to} f"#)
                       - script(#"\lim_{0} f"#), 0, accuracy: 0.01)
        XCTAssertGreaterThan(width("i+1") - width("i") - width("+") - width("1"), thin, "but not in display style")
    }

    /// Upstream #77 (4c57d4b): the alignment environments of real documents
    /// draw; until 1.16 each was an "Unknown environment" shown as source.
    func testTheAlignmentEnvironmentsDraw() {
        for environment in ["align", "align*", "gathered", "multline", "multline*"] {
            let latex = environment.hasPrefix("multline")
                ? "\\begin{\(environment)} a + b + c \\\\ = d \\end{\(environment)}"
                : environment == "gathered"
                    ? "\\begin{gathered} a = b \\\\ c = d \\end{gathered}"
                    : "\\begin{\(environment)} a &= b \\\\ c &= d \\end{\(environment)}"
            XCTAssertEqual(drawn(latex), environment.hasPrefix("multline") ? "a+b+c=d" : "a=bc=d", environment)
            XCTAssertTrue(MathInk.typesetsToSomething(latex), environment)
            XCTAssertGreaterThan(height(latex), height("a = b") * 1.5, "\(environment): two rows")
        }
        for environment in ["equation", "equation*"] {
            let latex = "\\begin{\(environment)} E = mc^2 \\end{\(environment)}"
            XCTAssertEqual(drawn(latex), "E=mc2", environment)
            XCTAssertEqual(width(latex), width("E = mc^2"), accuracy: 0.01, "\(environment) is its content")
        }
        // dcases: display-style parts; rcases: the brace on the right.
        let cases = #"\begin{cases} \frac{1}{2} & x > 0 \\ 0 & x \le 0 \end{cases}"#
        let dcases = #"\begin{dcases} \frac{1}{2} & x > 0 \\ 0 & x \le 0 \end{dcases}"#
        XCTAssertEqual(drawn(dcases), "12x>00x≤0")
        XCTAssertGreaterThan(height(dcases), height(cases), "dcases sets its fractions in display style")
        guard let rcases = display(#"\begin{rcases} a & x > 0 \\ b & x \le 0 \end{rcases}"#) else { return }
        XCTAssertEqual(Self.text(of: rcases), "ax>0bx≤0")
        let flat = rcases.subDisplays.count == 1 ? (rcases.subDisplays[0] as? MTMathListDisplay)?.subDisplays ?? [] : rcases.subDisplays
        XCTAssertTrue(flat.last.map { !($0 is MTMathListDisplay) } ?? false, "rcases ends with its brace: \(flat)")
        XCTAssertTrue(flat.first.map { $0 is MTMathListDisplay } ?? false, "and starts with its rows")
    }

    /// Upstream #77 (09ff65e, 572e637, 399691c, a10fa8f): the commands that
    /// showed as source until 1.16, as they draw now.
    func testTheNewCommandsDraw() {
        // \boxed: the content inside a frame larger than it.
        XCTAssertEqual(drawn(#"\boxed{x = 2}"#), "x=2")
        XCTAssertGreaterThan(width(#"\boxed{x = 2}"#), width("x = 2"))
        XCTAssertGreaterThan(height(#"\boxed{x = 2}"#), height("x = 2"))
        // \overset, \underset, \stackrel: the label over or under its base, spaced as the base's class.
        XCTAssertEqual(drawn(#"\overset{a}{=}"#), "=a")
        XCTAssertEqual(drawn(#"\underset{n}{\max}"#), "maxn")
        XCTAssertEqual(drawn(#"\stackrel{def}{=}"#), "=def")
        XCTAssertGreaterThan(height(#"\overset{a}{=}"#), height("="))
        XCTAssertEqual(width(#"x \overset{a}{=} y"#) - width(#"\overset{a}{=}"#), width("x = y") - width("="),
                       accuracy: 0.01, "\\overset{a}{=} is a relation")
        XCTAssertEqual(width(#"x \stackrel{d}{=} y"#) - width(#"\stackrel{d}{=}"#), width("x = y") - width("="),
                       accuracy: 0.01, "\\stackrel is a relation")
        // Extensible arrows: as wide as their labels, at least 1.75 em, a relation.
        XCTAssertEqual(drawn(#"\xrightarrow{f}"#), "f")
        XCTAssertEqual(drawn(#"\xleftarrow[b]{a}"#), "ab")
        XCTAssertGreaterThanOrEqual(width(#"\xrightarrow{f}"#), 1.75 * font.fontSize - 0.01)
        XCTAssertGreaterThan(width(#"\xrightarrow{a long label}"#), width(#"\xrightarrow{f}"#))
        XCTAssertEqual(width(#"A \xrightarrow{f} B"#) - width(#"\xrightarrow{f}"#), width("A = B") - width("="),
                       accuracy: 0.01, "an arrow is a relation")
        XCTAssertGreaterThan(width(#"\xrightarrow{}"#), 0, "an arrow with no label")
        // \therefore, \because.
        XCTAssertEqual(drawn(#"\therefore x \because y"#), "∴x∵y")
        // \dfrac, \tfrac, \dbinom, \tbinom force their parts' style: in a script
        // they are larger than \frac and \binom.
        XCTAssertGreaterThan(height(#"x^{\dfrac{a}{b}}"#), height(#"x^{\frac{a}{b}}"#))
        XCTAssertGreaterThan(height(#"x^{\tfrac{a}{b}}"#), height(#"x^{\frac{a}{b}}"#))
        XCTAssertGreaterThan(height(#"x^{\dbinom{a}{b}}"#), height(#"x^{\binom{a}{b}}"#))
        XCTAssertGreaterThan(height(#"x^{\tbinom{a}{b}}"#), height(#"x^{\binom{a}{b}}"#))
        XCTAssertEqual(drawn(#"\dfrac{a}{b} + \tbinom{n}{k}"#), "ab+nk")
        // \scriptstyle and \scriptscriptstyle make what follows smaller.
        XCTAssertLessThan(width(#"\scriptstyle x"#), width("x"))
        XCTAssertLessThan(width(#"\scriptscriptstyle x"#), width(#"\scriptstyle x"#))
        XCTAssertEqual(height(#"\displaystyle \frac{a}{b}"#, style: .text), height(#"\frac{a}{b}"#), accuracy: 0.01)
        XCTAssertEqual(height(#"\textstyle \frac{a}{b}"#), height(#"\frac{a}{b}"#, style: .text), accuracy: 0.01)
        // \: is the medium space (4 mu), as \>.
        XCTAssertEqual(gap(#"\:"#), gap(#"\>"#), accuracy: 0.01)
        XCTAssertEqual(gap(#"\:"#), gap(#"\,"#) * 4 / 3, accuracy: 0.01)
    }

    /// Upstream #77 (1afd7e4): `\color`, `\textcolor` and `\colorbox` draw
    /// their argument; `\textcolor{red}{12ab}` drew nothing until 1.16.
    func testColourCommandsDrawTheirArgumentInTheirColour() {
        let theme = Self.lightTheme
        let text = NSColor(theme.textColor), background = NSColor(theme.backgroundColor)
        let red = MathColorRule.drawnColor(NSColor(red: 1, green: 0, blue: 0, alpha: 1), on: background, textColor: text)
        func runs(_ latex: String) -> [(text: String, color: NSColor?)] {
            Self.runs(of: MathFormula.typeset(latex, fontSize: 20, textColor: text, background: background)?.display)
        }
        let coloured = runs(#"\textcolor{#FF0000}{12ab} + y"#)
        XCTAssertEqual(coloured.map(\.text).joined(), "12ab+y")
        XCTAssertTrue(coloured.filter { "12ab".contains($0.text) }.allSatisfy { Self.same($0.color, red) }, "\(coloured)")
        XCTAssertTrue(coloured.filter { "+y".contains($0.text) }.allSatisfy { Self.same($0.color, text) }, "\(coloured)")
        XCTAssertTrue(runs(#"\color{#FF0000}{x}"#).allSatisfy { Self.same($0.color, red) })
        // \colorbox: the argument on a box of the colour.
        guard let boxed = MathFormula.typeset(#"\colorbox{#FFFF00}{x}"#, fontSize: 20, textColor: text,
                                              background: background)?.display else { return XCTFail("colorbox") }
        let boxes = Self.all(MTDisplay.self, in: boxed).filter { $0.localBackgroundColor != nil }
        XCTAssertEqual(boxes.count, 1)
        XCTAssertTrue(Self.same(boxes.first?.localBackgroundColor, NSColor(red: 1, green: 1, blue: 0, alpha: 1)))
        XCTAssertEqual(Self.text(of: boxed), "x")
        // A name the engine alone reads as no colour: the argument is still
        // drawn (v1.17: the app reads names, `MathColorNames`; an unknown
        // one is drawn in the text colour).
        let named = runs(#"\textcolor{notacolour}{12ab}"#)
        XCTAssertEqual(named.map(\.text).joined(), "12ab")
        XCTAssertTrue(named.allSatisfy { Self.same($0.color, text) })
        XCTAssertTrue(MathInk.typesetsToSomething(#"\textcolor{notacolour}{12ab}"#))
    }

    // MARK: - v1.17: invariants the update keeps (constraint 29)

    /// Rule 5 also on the internal entry, which nested lists take without
    /// `finalized` (our `prevNoad` in `preprocessMathList`, kept on top of
    /// upstream): a sign after a style change or a space is set tight.
    func testASignIsSetTightThroughTheInternalEntryToo() {
        func internalWidth(_ latex: String) -> CGFloat {
            guard let list = build(latex),
                  let display = MTTypesetter.createLineForMathList(list, font: font, style: .display, cramped: false)
            else { XCTFail(latex); return 0 }
            return display.width
        }
        let sign = internalWidth("-x")
        XCTAssertEqual(internalWidth(#"\displaystyle -x"#), sign, accuracy: 0.01)
        XCTAssertEqual(internalWidth(#"\quad -x"#) - sign, internalWidth(#"\quad x"#) - internalWidth("x"), accuracy: 0.01)
        XCTAssertGreaterThan(internalWidth("a - x") - internalWidth("a") - sign, 1, "a subtraction keeps its space")
    }

    /// `backgroundColor` is the label's alone (our edit of `MTBezierPath.swift`):
    /// upstream declares it on every NSView, where a read of a text view's
    /// colour as an optional then bound to the layer property.
    func testBackgroundColorBelongsToTheLabelAlone() {
        let textView = NSTextView()
        textView.backgroundColor = .systemRed
        let read: NSColor? = textView.backgroundColor
        XCTAssertEqual(read, .systemRed, "an NSTextView's own property")
        let label = MTMathUILabel()
        label.backgroundColor = .systemRed
        XCTAssertNotNil(label.backgroundColor)
    }

    /// Upstream's switch for KaTeX-like inline layout (`.tex`) stays at its
    /// default: the look chosen for QuickMD.
    func testTheLayoutConventionsStayReadable() {
        XCTAssertEqual(MTLayoutConventions.current, .readable)
    }

    // MARK: - v1.17: what the app decides around the engine

    /// One formula per atom type; `nil` = the builder makes no such top-level
    /// atom, an atom is made by hand. A switch with no default: a type added
    /// upstream fails to compile here, as in `MathInk.draws`.
    private static func samples(_ type: MTMathAtomType) -> [(latex: String?, atom: MTMathAtom?, draws: Bool)] {
        func atom(_ value: String) -> MTMathAtom { MTMathAtom(type: type, value: value) }
        switch type {
        case .ordinary: return [(#"\infty"#, nil, true), (#"\text{ }"#, nil, false)]
        case .number: return [("1", nil, true)]
        case .variable: return [("x", nil, true)]
        case .largeOperator: return [(#"\sum"#, nil, true), (#"\lim"#, nil, true)]
        case .binaryOperator: return [("+", nil, true)]
        case .unaryOperator: return [(nil, atom("-"), true), (nil, atom(""), false)]
        case .relation: return [("=", nil, true)]
        case .open: return [("(", nil, true)]
        case .close: return [(")", nil, true)]
        case .fraction: return [(#"\frac{a}{b}"#, nil, true), (#"\frac{}{}"#, nil, false), (#"\binom{}{}"#, nil, true)]
        case .radical: return [(#"\sqrt{x}"#, nil, true), (#"\sqrt{}"#, nil, true)]
        case .punctuation: return [(",", nil, true)]
        case .placeholder: return [(nil, atom("\u{25A1}"), true), (nil, atom(""), false)]
        case .inner: return [(#"\left( x \right)"#, nil, true), (#"\left. \right."#, nil, false)]
        case .underline:
            return [(#"\underline{x}"#, nil, true), (#"\underline{}"#, nil, false), (#"\underbrace{x}"#, nil, true),
                    (#"\underbrace{}"#, nil, false), (#"\underset{a}{}"#, nil, true), (#"\underset{}{}"#, nil, false)]
        case .overline:
            return [(#"\overline{x}"#, nil, true), (#"\overline{}"#, nil, false), (#"\overbrace{}"#, nil, false),
                    (#"\overbrace{}^{a}"#, nil, true), (#"\overset{}{}"#, nil, false), (#"\overset{a}{x}"#, nil, true),
                    (#"\xrightarrow{}"#, nil, true), (#"\xleftarrow{}"#, nil, true), (#"\xrightarrow[b]{a}"#, nil, true)]
        case .accent: return [(#"\hat{x}"#, nil, true), (#"\hat{}"#, nil, false), (#"\vec{}"#, nil, false)]
        case .boundary: return [(nil, atom("("), true), (nil, atom(""), false)]
        case .space: return [(#"\quad"#, nil, false), (#"\,"#, nil, false)]
        case .style: return [(#"\displaystyle"#, nil, false)]
        case .color: return [(#"\color{#FF0000}{x}"#, nil, true), (#"\color{#FF0000}{}"#, nil, false)]
        case .textcolor: return [(#"\textcolor{#FF0000}{x}"#, nil, true), (#"\textcolor{red}{x}"#, nil, true),
                                 (#"\textcolor{#FF0000}{}"#, nil, false)]
        case .colorBox: return [(#"\colorbox{#FFFF00}{x}"#, nil, true), (#"\colorbox{#FFFF00}{}"#, nil, false)]
        case .boxed: return [(#"\boxed{x}"#, nil, true), (#"\boxed{}"#, nil, true)]
        case .table: return [(#"\begin{matrix} a & b \end{matrix}"#, nil, true),
                             (#"\begin{matrix} {} & {} \end{matrix}"#, nil, false)]
        }
    }

    /// `MathInk` (what shows its source instead of an empty row) decides every
    /// atom type of the engine, and agrees with what the engine really draws:
    /// ink in the image, display and text style. Until 1.16 it did not know
    /// `\boxed` and the extensible arrows, so `$$\boxed{x}$$` showed its LaTeX.
    func testMathInkDecidesEveryAtomTypeAsTheEngineDraws() {
        let types = (0...2000).compactMap { MTMathAtomType(rawValue: $0) }
        XCTAssertGreaterThanOrEqual(types.count, 25, "every case of the enum")
        let theme = Self.lightTheme
        for type in types {
            let samples = Self.samples(type)
            XCTAssertFalse(samples.isEmpty, "\(type)")
            for sample in samples {
                if let atom = sample.atom {
                    XCTAssertEqual(MathInk.draws(atom), sample.draws, "\(type) atom \(atom.nucleus)")
                    continue
                }
                guard let latex = sample.latex, let list = build(latex) else { continue }
                XCTAssertEqual(list.atoms.count, 1, "\(latex): one atom")
                XCTAssertEqual(list.atoms.first?.type, type, "\(latex) is a \(type)")
                XCTAssertEqual(MathInk.draws(list), sample.draws, "MathInk on \(latex)")
                XCTAssertEqual(MathInk.typesetsToSomething(latex), sample.draws, "\(latex) as a $$ block")
                // The engine's own image (its box; an accent over nothing is
                // zero wide there, its lone mark is never shown).
                var engineImage = MathImage(latex: latex, fontSize: 20, textColor: .black)
                XCTAssertEqual(Self.ink(engineImage.asImage().1) > 0, sample.draws, "\(latex): ink of the engine's image")
                let inline = MathRendering.swiftMath.inlineImage(latex, theme, 14)
                XCTAssertEqual(inline != nil, sample.draws, "\(latex): inline formula or its literal")
            }
        }
    }

    /// The one renderer is `MathImage.asImage()` line for line: a formula
    /// without colours, drawn inside the engine's box and at least half its
    /// font size tall, is the same image, pixel for pixel, in both styles.
    /// Where the engine draws outside its box (a root's tall degree), the image
    /// is larger by that (MathImage cuts it off); a stretchy arrow lies in
    /// its box since v1.17 (testAStretchedArrowCoversItsContent), so it is
    /// the same image; a shorter formula (`x` alone at 20 pt) is
    /// centred in its image instead of pushed below it
    /// (`testAFormulaShorterThanHalfItsFontSizeDrawsInsideItsImage`).
    func testTheRendererDrawsWhatMathImageDraws() {
        for latex in [Self.tallDegree, "a + " + Self.tallDegree] {
            var reference = MathImage(latex: latex, fontSize: 20, textColor: .black)
            guard let cut = reference.asImage().1?.size,
                  let whole = MathFormula.render(latex, fontSize: 20, textColor: .black, background: .white)?.image.size
            else { XCTFail(latex); continue }
            XCTAssertTrue(whole.width >= cut.width && whole.height >= cut.height && whole != cut, "\(latex): \(cut) → \(whole)")
        }
        let formulas = [#"\frac{20}{x + y} = 12"#, #"\sqrt{x} + \hat{a}"#, #"\sum_{i=1}^{n} x_i^2"#,
                        #"\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#, #"\int_0^1 f(x)\,dx"#, "12×4=48", "xy^2",
                        #"\overrightarrow{AB}"#, #"\overrightarrow{x}"#]
        for latex in formulas {
            for (mode, alignment) in [(MTMathUILabelMode.display, MTTextAlignment.center), (.text, .left)] {
                var reference = MathImage(latex: latex, fontSize: 20, textColor: .black, labelMode: mode,
                                          textAlignment: alignment)
                let (_, expected, info) = reference.asImage()
                guard let expected, let ours = MathFormula.render(latex, fontSize: 20, textColor: .black,
                                                                  background: .white, labelMode: mode,
                                                                  textAlignment: alignment)
                else { XCTFail(latex); continue }
                XCTAssertEqual(ours.image.size, expected.size, latex)
                XCTAssertEqual(ours.descent, info?.descent ?? .nan, accuracy: 0.0001, latex)
                let a = Self.bitmap(expected.size) { expected.draw(in: NSRect(origin: .zero, size: expected.size)) }
                let b = Self.bitmap(ours.image.size) { ours.image.draw(in: NSRect(origin: .zero, size: ours.image.size)) }
                XCTAssertEqual(a.tiffRepresentation, b.tiffRepresentation, "\(latex) \(mode)")
            }
        }
    }

    /// The colour rule walks the display tree by class; the engine has no
    /// list of its display kinds, so the run time does: a display class
    /// upstream adds fails here until `MathFormula.children(of:)` decides it.
    func testEveryDisplayClassIsKnownToTheColourRule() {
        let capacity = objc_getClassList(nil, 0)
        let classes = UnsafeMutablePointer<AnyClass>.allocate(capacity: Int(capacity))
        defer { classes.deallocate() }
        let count = objc_getClassList(AutoreleasingUnsafeMutablePointer(classes), capacity)
        let base: AnyClass = MTDisplay.self
        var found: [String] = []
        for index in 0..<Int(min(count, capacity)) {
            var current: AnyClass? = class_getSuperclass(classes[index])
            while let parent = current, parent !== base { current = class_getSuperclass(parent) }
            if current != nil { found.append(NSStringFromClass(classes[index])) }
        }
        found.append(NSStringFromClass(base))
        let known = MathFormula.displayClasses.map { NSStringFromClass($0) }
        XCTAssertGreaterThanOrEqual(found.count, 12, "the engine's display classes are in the class list: \(found)")
        XCTAssertEqual(Set(found), Set(known), "a display class the colour rule does not know")
    }

    // MARK: - v1.17: the colour rule

    /// Every built-in theme (Auto light and dark included) with each ground
    /// a formula is drawn on: the page, the table's header band, every
    /// alert's tint.
    private static var everyGround: [(theme: MarkdownTheme, name: String, ground: NSColor)] {
        let themes = MarkdownTheme.allBuiltInThemes + [MarkdownTheme.cached(for: .dark)]
        return themes.flatMap { theme -> [(theme: MarkdownTheme, name: String, ground: NSColor)] in
            let page = MathGround.page(theme)
            let label = "\(theme.name)\(theme.isDark ? " dark" : "")"
            return [(theme, "\(label) page", page), (theme, "\(label) header", MathGround.tableHeader(theme, page: page))]
                + AlertKind.allCases.map { (theme, "\(label) \($0.rawValue)", MathGround.alert($0, theme: theme, page: page)) }
        }
    }

    private static func srgb(_ hex: Int) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    /// An author's colour below 4.5 : 1 against what it
    /// is drawn on keeps its hue and only moves in lightness (OKLCH), exactly
    /// to 4.5 : 1, lighter on a dark ground and darker on a light one; one at
    /// 4.5 or more is drawn as written. A grid of 6 × 6 × 6 sRGB colours on
    /// every ground of every theme. Roles and relations only: the contrast
    /// reached, the identity, the direction, the hue (where the colour has
    /// one and sRGB can hold it). Control: the round-7 rule (3 : 1 for greys,
    /// 1.75 : 1 for colours, the text colour below) leaves blue at 1.93 on
    /// Auto dark's page.
    func testAColourBelowTheContrastMovesInLightnessOnly() {
        let levels = [0x00, 0x33, 0x66, 0x99, 0xCC, 0xFF]
        let grid = levels.flatMap { r in levels.flatMap { g in levels.map { b in Self.srgb(r << 16 | g << 8 | b) } } }
        for (theme, name, ground) in Self.everyGround {
            let text = NSColor(theme.textColor)
            let dark = (MathColorRule.contrast(.white, on: ground) ?? 0) > (MathColorRule.contrast(.black, on: ground) ?? 0)
            for written in grid {
                let drawn = MathColorRule.drawnColor(written, on: ground, textColor: text)
                let before = MathColorRule.contrast(written, on: ground) ?? 0
                let label = "\(name): \(written)"
                if before >= MathColorRule.minimumContrast {
                    XCTAssertTrue(drawn === written, "\(label): as written")
                    continue
                }
                if drawn === text { continue }   // the pure cases (their own test)
                XCTAssertEqual(MathColorRule.contrast(drawn, on: ground) ?? 0, MathColorRule.minimumContrast,
                               accuracy: 0.01, "\(label): exactly 4.5")
                let from = MathColorRule.OKLCH(written), to = MathColorRule.OKLCH(drawn)
                XCTAssertEqual(to.lightness > from.lightness, dark, "\(label): lighter on a dark ground, darker on a light one")
                if from.chroma > 0.03, to.chroma > 0.03 {
                    let turn = abs(remainder(to.hue - from.hue, 2 * .pi))
                    XCTAssertLessThan(turn, 0.02, "\(label): the hue kept")
                    XCTAssertLessThanOrEqual(to.chroma, from.chroma + 0.002, "\(label): no chroma added")
                }
                if from.chroma <= 0.0001 { XCTAssertLessThan(to.chroma, 0.0001, "\(label): a grey stays grey") }
            }
        }
        // The direction is the GROUND's, also where both ends would reach 4.5 (a mid-grey box, which
        // white reads on a little better than black): a colour darker than that box still goes lighter.
        let greys = (0...255).map { Self.srgb($0 << 16 | $0 << 8 | $0) }
        guard let box = greys.first(where: {
            let white = MathColorRule.contrast(.white, on: $0) ?? 0, black = MathColorRule.contrast(.black, on: $0) ?? 0
            return white >= MathColorRule.minimumContrast && black >= MathColorRule.minimumContrast && white > black
        }) else { return XCTFail("a grey both ends read on") }
        let darker = greys.filter { MathColorRule.OKLCH($0).lightness < MathColorRule.OKLCH(box).lightness - 0.05 }.last!
        let fromDarker = MathColorRule.drawnColor(darker, on: box, textColor: .white)
        XCTAssertGreaterThan(MathColorRule.OKLCH(fromDarker).lightness, MathColorRule.OKLCH(box).lightness,
                             "on a box white reads on better: lighter, even from below")
        XCTAssertEqual(MathColorRule.contrast(fromDarker, on: box) ?? 0, 4.5, accuracy: 0.01)
        // A sample case: pure blue on Auto dark's page.
        let page = MathGround.page(Self.darkTheme), blue = Self.srgb(0x0000FF)
        XCTAssertLessThan(MathColorRule.contrast(blue, on: page) ?? 9, 2)
        let lighter = MathColorRule.drawnColor(blue, on: page, textColor: NSColor(Self.darkTheme.textColor))
        XCTAssertEqual(MathColorRule.contrast(lighter, on: page) ?? 0, 4.5, accuracy: 0.01)
        XCTAssertGreaterThan(MathColorRule.OKLCH(lighter).lightness, MathColorRule.OKLCH(blue).lightness)
    }

    /// PURE black on a dark ground and PURE white on a light one are the
    /// formula's own colour (the author's ink on the other theme), on every
    /// ground; a near-black or near-white is a colour like the others (moved
    /// to 4.5 : 1, still a grey); black on a light ground and white on a dark
    /// one are drawn as written. The formula's own colour on a box it does
    /// not read on is black or white, whichever reads.
    func testPureBlackOnDarkAndPureWhiteOnLightAreTheFormulasColour() {
        let black = Self.srgb(0x000000), white = Self.srgb(0xFFFFFF)
        for (theme, name, ground) in Self.everyGround {
            let text = NSColor(theme.textColor)
            XCTAssertGreaterThanOrEqual(MathColorRule.contrast(text, on: ground) ?? 0, MathColorRule.formulaInkMinimumContrast,
                                        "\(name): its own text reads")
            let (gone, kept) = theme.isDark ? (black, white) : (white, black)
            XCTAssertTrue(MathColorRule.drawnColor(gone, on: ground, textColor: text) === text, "\(name): the text colour")
            XCTAssertTrue(MathColorRule.drawnColor(kept, on: ground, textColor: text) === kept, "\(name): as written")
            let near = theme.isDark ? Self.srgb(0x1A1A1A) : Self.srgb(0xF0F0F0)
            let moved = MathColorRule.drawnColor(near, on: ground, textColor: text)
            XCTAssertFalse(moved === text, "\(name): a near one is not the pure one")
            XCTAssertEqual(MathColorRule.contrast(moved, on: ground) ?? 0, 4.5, accuracy: 0.01, name)
            XCTAssertLessThan(MathColorRule.OKLCH(moved).chroma, 0.0001, "\(name): still a grey")
        }
        // The formula's own colour on an author's box.
        let yellow = Self.srgb(0xFFFF00), navy = Self.srgb(0x000066)
        XCTAssertTrue(Self.same(MathColorRule.formulaInk(.white, on: yellow), .black))
        XCTAssertTrue(Self.same(MathColorRule.formulaInk(black, on: navy), .white))
        XCTAssertTrue(MathColorRule.formulaInk(black, on: yellow) === black)
        // Pure black on a dark box in a light theme: the text colour does not read there either.
        XCTAssertTrue(Self.same(MathColorRule.drawnColor(black, on: navy, textColor: black), .white))
    }

    /// The drawn colour is monotone and continuous in the written
    /// lightness — for a hue and chroma on a ground, every lightness below
    /// the one that reads is drawn AT it, every one above as written — so
    /// two shades an author tells apart never swap, and no step of the
    /// written colour makes a jump. One step of written lightness (1/400)
    /// moves the drawn one by at most that.
    func testTheDrawnColourIsMonotoneAndContinuousInTheWrittenLightness() {
        let grounds = [("Auto dark page", MathGround.page(Self.darkTheme), true),
                       ("Auto light page", MathGround.page(Self.lightTheme), false)]
        for (name, ground, dark) in grounds {
            for (hue, chroma) in [(0.5, 0.10), (2.0, 0.08), (4.2, 0.12), (5.5, 0.05), (1.0, 0.0)] {
                var previous: Double?
                for step in 1..<400 {
                    let lightness = Double(step) / 400
                    let written = MathColorRule.OKLCH(lightness: lightness, chroma: chroma, hue: hue).color(lightness: lightness)
                    // Only the shades sRGB holds at this chroma (one family).
                    guard abs(MathColorRule.OKLCH(written).chroma - chroma) < 0.002 else { previous = nil; continue }
                    let drawn = MathColorRule.OKLCH(MathColorRule.drawnColor(written, on: ground, textColor: .gray)).lightness
                    let shown = MathColorRule.OKLCH(written).lightness
                    if let previous {
                        XCTAssertGreaterThanOrEqual(drawn, previous - 0.0005, "\(name) h \(hue) c \(chroma): monotone")
                        XCTAssertLessThanOrEqual(drawn - previous, 1.0 / 400 + 0.003, "\(name) h \(hue): continuous")
                    }
                    if dark { XCTAssertGreaterThanOrEqual(drawn, shown - 0.0005) } else { XCTAssertLessThanOrEqual(drawn, shown + 0.0005) }
                    previous = drawn
                }
            }
        }
    }

    /// The rule runs once per (written colour, ground, formula colour)
    /// and is kept: the key carries the ground (the same colour on the page
    /// and on a header band is two decisions with two results), and a
    /// document of 5 000 formulas in two colours on one ground pays two
    /// decisions, not one per formula (work counter).
    func testTheColourRuleRunsOncePerColourAndGround() {
        // Start from a clean cache, whatever ran before: the worst
        // start first — the cache this test reads emptied, then filled to its
        // limit, every further decision pushing out the oldest — then the
        // seam. (Earlier the fill aimed at one short of the limit; an
        // LRU that ran full before never comes back below it.)
        MathColorRule.resetCacheForTesting()
        for index in 0..<MathColorRule.drawnCacheLimit {
            _ = MathColorRule.drawnColor(NSColor(srgbRed: CGFloat(index % 256) / 255, green: CGFloat(index / 256) / 255,
                                                 blue: 0.5, alpha: 1), on: .white, textColor: .black)
        }
        XCTAssertEqual(MathColorRule.drawnCacheCountForTesting, MathColorRule.drawnCacheLimit, "the worst start: full")
        MathColorRule.resetCacheForTesting()
        let theme = Self.darkTheme
        let text = NSColor(theme.textColor), page = MathGround.page(theme), header = MathGround.tableHeader(theme)
        let purple = Self.srgb(0x800080)
        let before = MathColorRule.evaluationsForTesting
        let onPage = MathColorRule.drawnColor(purple, on: page, textColor: text)
        let onHeader = MathColorRule.drawnColor(purple, on: header, textColor: text)
        _ = MathColorRule.drawnColor(purple, on: page, textColor: text)
        XCTAssertLessThanOrEqual(MathColorRule.evaluationsForTesting - before, 2, "kept per colour and ground")
        XCTAssertFalse(Self.same(onPage, onHeader), "the ground is in the key")
        XCTAssertEqual(MathColorRule.contrast(onHeader, on: header) ?? 0, 4.5, accuracy: 0.01)
        // 5 000 formulas: two decisions at most, whatever the cache held before.
        let start = MathColorRule.evaluationsForTesting
        for index in 0..<5000 {
            let latex = index.isMultiple(of: 2) ? #"\textcolor{purple}{x_{\#(index)}}"# : #"\color{blue} y_{\#(index)}"#
            _ = MathFormula.render(latex, fontSize: 14, textColor: text, background: page, labelMode: .text,
                                   textAlignment: .left)
        }
        XCTAssertLessThanOrEqual(MathColorRule.evaluationsForTesting - start, 2, "not one per formula")
        XCTAssertLessThanOrEqual(MathColorRule.drawnCacheCountForTesting, MathColorRule.drawnCacheLimit)
    }

    /// The rule on every path that typesets: the renderer every path calls,
    /// and the engine seam's inline, display (quote) and link-text closures.
    /// An author's black on a dark page is SEEN; their red stays red.
    func testTheColourRuleHoldsOnEveryPathThatTypesets() {
        let dark = Self.darkTheme, light = Self.lightTheme
        let darkBackground = NSColor(dark.backgroundColor), lightBackground = NSColor(light.backgroundColor)
        let blackX = #"\textcolor{#000000}{x}"#, whiteX = #"\textcolor{#FFFFFF}{x}"#
        // The renderer: the run's colour.
        let darkText = NSColor(dark.textColor)
        let runs = Self.runs(of: MathFormula.typeset(#"{\color{#000000} x} + \textcolor{#FF0000}{y}"#, fontSize: 20,
                                                     textColor: darkText, background: darkBackground)?.display)
        XCTAssertTrue(Self.same(runs.first { $0.text == "x" }?.color, darkText), "\(runs)")
        let red = MathColorRule.drawnColor(NSColor(red: 1, green: 0, blue: 0, alpha: 1), on: darkBackground,
                                           textColor: darkText)
        XCTAssertTrue(Self.same(runs.first { $0.text == "y" }?.color, red))
        // Each closure of the seam: what is drawn reads on the theme's page.
        let engine = MathRendering.swiftMath
        XCTAssertGreaterThan(Self.visiblePixels(engine.inlineImage(blackX, dark, 14), on: darkBackground), 0, "inline")
        XCTAssertGreaterThan(Self.visiblePixels(Self.picture(engine.displayInText?(blackX, dark, 20, nil, darkBackground)),
                                                on: darkBackground), 0, "quote")
        XCTAssertGreaterThan(Self.visiblePixels(engine.inlineImageInColor?(blackX, dark, 14, NSColor(dark.linkColor),
                                                                           darkBackground),
                                                on: darkBackground), 0, "link text")
        XCTAssertGreaterThan(Self.visiblePixels(MathRendering.displayFormula(blackX, fontSize: 20, theme: dark)?.image,
                                                on: darkBackground), 0, "$$ block")
        XCTAssertGreaterThan(Self.visiblePixels(engine.inlineImage(whiteX, light, 14), on: lightBackground), 0, "light")
        // Print / PDF: black on white paper (`PrintableMath` calls the renderer so).
        XCTAssertGreaterThan(Self.visiblePixels(MathFormula.render(whiteX, fontSize: 14, textColor: .black,
                                                                   background: .white)?.image, on: .white), 0, "print")
        // The control: with no rule the author's black is all but invisible there.
        var unruled = MathImage(latex: blackX, fontSize: 14, textColor: darkText, labelMode: .text, textAlignment: .left)
        XCTAssertEqual(Self.visiblePixels(unruled.asImage().1, on: darkBackground), 0)
    }

    /// The rule judges against what a formula is REALLY drawn on
    /// (`MathGround`): on Auto light the lightest grey that reads on the
    /// page (`minimumContrast`) stays as written there — in a paragraph, a
    /// quote, a table's body — but on a table's header band or an alert's
    /// tint (both darker) it is drawn darker, at exactly 4.5 : 1 against
    /// THAT ground. Through the measurer, as the app builds the rows; read
    /// from the pixels (the strongest contrast a glyph reaches).
    @MainActor
    func testTheColourRuleJudgesAgainstTheGroundOfEachTextKind() {
        let theme = Self.lightTheme
        let page = MathGround.page(theme), header = MathGround.tableHeader(theme)
        func greyLevel(_ level: Int) -> NSColor {
            NSColor(srgbRed: CGFloat(level) / 255, green: CGFloat(level) / 255, blue: CGFloat(level) / 255, alpha: 1)
        }
        guard let level = (0...255).last(where: {
            (MathColorRule.contrast(greyLevel($0), on: page) ?? 0) >= MathColorRule.minimumContrast
        }) else { return XCTFail("no grey reads on the page") }
        let grey = greyLevel(level), hex = String(format: "#%02X%02X%02X", level, level, level)
        let asWritten = MathColorRule.contrast(grey, on: page) ?? 0
        XCTAssertLessThan(MathColorRule.contrast(grey, on: header) ?? 9, MathColorRule.minimumContrast)
        /// The strongest contrast any pixel of `image` has on `ground`.
        func strongest(_ image: NSImage, on ground: NSColor) -> CGFloat {
            let rep = Self.bitmap(image.size, background: ground) { image.draw(in: NSRect(origin: .zero, size: image.size)) }
            var most: CGFloat = 1
            for y in 0..<rep.pixelsHigh { autoreleasepool {
                for x in 0..<rep.pixelsWide {
                    if let pixel = rep.colorAt(x: x, y: y) { most = max(most, MathColorRule.contrast(pixel, on: ground) ?? 1) }
                }
            } }
            return most
        }
        let formula = "$\\textcolor{\(hex)}{x}$"
        let markdown = [
            "Text \(formula) here.", "",
            "> Quote \(formula) here.", "",
            "> [!CAUTION]", "> Alert \(formula) here.", ">", "> $$\\textcolor{\(hex)}{y}$$", "",
            "| A \(formula) | B |", "|---|---|", "| \(formula) | c |",
        ].joined(separator: "\n")
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                   math: .swiftMath)
        /// Every formula image of a row, in order.
        func images(_ string: NSAttributedString?) -> [NSImage] {
            guard let string else { return [] }
            var found: [NSImage] = []
            string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
                if let display = value as? DisplayMathAttachment {
                    // A display formula draws itself for its line (v1.17): here on one line, natural size.
                    let box = CGRect(origin: .zero, size: display.box(onLine: 0).size)
                    if let image = display.image(forBounds: box, textContainer: nil, characterIndex: 0) {
                        found.append(image)
                    }
                } else if let image = (value as? NSTextAttachment)?.image {
                    found.append(image)
                }
            }
            return found
        }
        var checked = 0
        for block in blocks {
            switch block.content {
            case .text, .blockquote:
                for image in images(measured.converted[block.id]) {
                    XCTAssertEqual(strongest(image, on: page), asWritten, accuracy: 0.05, "\(block.content): as written")
                    checked += 1
                }
            case .alert(let kind, _):
                let ground = MathGround.alert(kind, theme: theme)
                XCTAssertLessThan(MathColorRule.contrast(grey, on: ground) ?? 9, MathColorRule.minimumContrast)
                let found = images(measured.converted[block.id])
                XCTAssertEqual(found.count, 2, "inline and display")
                for image in found {
                    XCTAssertEqual(strongest(image, on: ground), 4.5, accuracy: 0.05, "alert: 4.5 against the tint")
                    checked += 1
                }
            case .table:
                guard let table = measured.tables[block.id] else { XCTFail("table"); continue }
                let found = images(table.string)
                XCTAssertEqual(found.count, 2)
                if found.count == 2 {
                    XCTAssertEqual(strongest(found[0], on: header), 4.5, accuracy: 0.05, "header band: 4.5 against it")
                    XCTAssertEqual(strongest(found[1], on: page), asWritten, accuracy: 0.05, "body cell: as written")
                    checked += 2
                }
            default:
                continue
            }
        }
        XCTAssertEqual(checked, 6)
    }

    /// A colour named the way authors write it is drawn as that colour —
    /// exactly as its `#RRGGBB` is, with the value GitHub's MathJax draws:
    /// CSS's names in any case (`green` = #008000, not xcolor's #00FF00), the
    /// capitalised `dvipsnames` exactly (`Green` = #00A64F), `#RGB`; in
    /// `\color`, `\textcolor` and `\colorbox`, in scripts and cells too. An
    /// unknown name draws its argument in the text colour; the colour rule
    /// still holds for a named colour.
    func testANamedColourIsDrawnAsItsHexValue() {
        let theme = Self.lightTheme
        let text = NSColor(theme.textColor)
        func runs(_ latex: String) -> [(text: String, color: NSColor?)] {
            Self.runs(of: MathFormula.typeset(latex, fontSize: 20, textColor: text,
                                              background: NSColor(theme.backgroundColor))?.display)
        }
        func box(_ latex: String) -> NSColor? {
            Self.all(MTDisplay.self, in: MathFormula.typeset(latex, fontSize: 20, textColor: text,
                                                             background: NSColor(theme.backgroundColor))?.display)
                .first { $0.localBackgroundColor != nil }?.localBackgroundColor
        }
        let pairs: [(String, String)] = [
            ("red", "#FF0000"), ("green", "#008000"), ("orange", "#FFA500"), ("purple", "#800080"),
            ("gray", "#808080"), ("teal", "#008080"), ("GREEN", "#008000"), ("DarkRed", "#8B0000"),
            ("Red", "#ED1B23"), ("Green", "#00A64F"), ("ForestGreen", "#009B55"), ("navy", "#000080"),
            ("#F00", "#FF0000"), ("#c06", "#CC0066"), ("#1a5fb4", "#1A5FB4"),
        ]
        for (name, hex) in pairs {
            XCTAssertEqual(MathColorNames.hex(for: name), hex, name)
            for command in [#"\textcolor"#, #"\color"#] {
                let named = runs("a + \(command){\(name)}{x}^{\(command){\(name)}{y}}")
                let written = runs("a + \(command){\(hex)}{x}^{\(command){\(hex)}{y}}")
                XCTAssertEqual(named.count, written.count, "\(command){\(name)}")
                for (n, w) in zip(named, written) {
                    XCTAssertEqual(n.text, w.text)
                    XCTAssertTrue(Self.same(n.color, w.color ?? .clear), "\(command){\(name)}: \(n) vs \(w)")
                }
                XCTAssertFalse(named.contains { $0.text == "x" && Self.same($0.color, text) }, "\(name): not the text colour")
            }
            guard let written = box(#"\colorbox{\#(hex)}{x}"#) else { XCTFail(hex); continue }
            XCTAssertTrue(Self.same(box(#"\colorbox{\#(name)}{x}"#), written), "colorbox \(name)")
        }
        // In a table cell.
        let cell = runs(#"\begin{matrix} \textcolor{red}{x} & y \end{matrix}"#)
        let red = MathColorRule.drawnColor(NSColor(red: 1, green: 0, blue: 0, alpha: 1),
                                           on: NSColor(theme.backgroundColor), textColor: text)
        XCTAssertTrue(Self.same(cell.first { $0.text == "x" }?.color, red))
        // Unknown: the content in the text colour.
        XCTAssertNil(MathColorNames.hex(for: "notacolour"))
        let unknown = runs(#"\textcolor{notacolour}{x}"#)
        XCTAssertEqual(unknown.map(\.text).joined(), "x")
        XCTAssertTrue(unknown.allSatisfy { Self.same($0.color, text) })
        // The rule holds: white on a light page is drawn in the text colour.
        XCTAssertTrue(runs(#"\textcolor{white}{x}"#).allSatisfy { Self.same($0.color, text) })
    }

    /// A colour written with a model (`\color[rgb]{…}`, also `RGB`, `gray`,
    /// `HTML`, `named`) or defined in the formula (`\definecolor`) is drawn
    /// as that colour; one we do not read (another model, a value out of
    /// range, an xcolor expression) never costs the formula: its argument is
    /// drawn in the text colour. Earlier the parser refused all of them
    /// and the whole formula showed its source.
    func testAColourModelIsReadOrItsArgumentIsKept() {
        let theme = Self.lightTheme
        let text = NSColor(theme.textColor), background = NSColor(theme.backgroundColor)
        func runs(_ latex: String) -> [(text: String, color: NSColor?)] {
            Self.runs(of: MathFormula.typeset(latex, fontSize: 20, textColor: text, background: background)?.display)
        }
        func box(_ latex: String) -> NSColor? {
            Self.all(MTDisplay.self, in: MathFormula.typeset(latex, fontSize: 20, textColor: text,
                                                             background: background)?.display)
                .first { $0.localBackgroundColor != nil }?.localBackgroundColor
        }
        func colour(of latex: String) -> NSColor? { runs(latex).first { $0.text == "x" }?.color }
        let read: [(String, String)] = [
            (#"\textcolor[rgb]{1,0,0}{x}"#, "#FF0000"), (#"\textcolor[rgb]{ 0, .5 ,1 }{x}"#, "#007FFF"),
            (#"\textcolor[RGB]{0,128,0}{x}"#, "#008000"), (#"\textcolor[HTML]{1a5fb4}{x}"#, "#1A5FB4"),
            (#"\textcolor[gray]{0.25}{x}"#, "#3F3F3F"), (#"\textcolor[named]{navy}{x}"#, "#000080"),
            (#"\color[rgb]{0,0,1}{x}"#, "#0000FF"), (#"a + \textcolor { #c06 } {x}"#, "#CC0066"),
            (#"\definecolor{brand}{RGB}{26,95,180} a + \textcolor{brand}{x}"#, "#1A5FB4"),
            (#"\definecolor{my-red}{rgb}{0.8,0,0} \textcolor{my-red}{x}"#, "#CC0000"),
        ]
        for (latex, hex) in read {
            guard let written = colour(of: #"\textcolor{\#(hex)}{x}"#) else { XCTFail(hex); continue }
            XCTAssertTrue(Self.same(colour(of: latex), written), "\(latex): \(String(describing: colour(of: latex)))")
            XCTAssertFalse(Self.same(colour(of: latex), text), "\(latex): not the text colour")
        }
        guard let yellow = box(#"\colorbox{#FFFF00}{x}"#) else { return XCTFail("colorbox") }
        XCTAssertTrue(Self.same(box(#"\colorbox[rgb]{1,1,0}{x}"#), yellow))
        // Not read: the argument is drawn, in the text colour; the formula
        // typesets and draws (never its source).
        for latex in [#"a + \textcolor[cmyk]{0,1,1,0}{x}"#, #"a + \textcolor[rgb]{2,0,0}{x}"#,
                      #"a + \textcolor[RGB]{1,2}{x}"#, #"a + \textcolor{red!50}{x}"#,
                      #"\definecolor{c}{cmyk}{0,1,1,0} a + \textcolor{c}{x}"#, #"a + \color[HTML]{12345}{x}"#] {
            XCTAssertEqual(runs(latex).map(\.text).joined(), "a+x", latex)
            XCTAssertTrue(Self.same(colour(of: latex), text), latex)
            XCTAssertTrue(MathInk.typesetsToSomething(latex), latex)
            XCTAssertNotNil(MathFormula.parse(latex), latex)
        }
        // What is not a colour command is left alone: a row break before the
        // letters "color", a command that only starts with them.
        XCTAssertEqual(MathColorNames.prepare("x^2").latex, "x^2")
        XCTAssertFalse(MathColorNames.prepare("x^2").mentionsColor)
        XCTAssertEqual(MathColorNames.prepare(#"a \\color b"#).latex, #"a \\color b"#)
        XCTAssertEqual(MathColorNames.prepare(#"\colorful{x} \textcolor{red}{y}"#).latex, #"\colorful{x} \textcolor{red}{y}"#)
        XCTAssertEqual(MathColorNames.prepare(#"\textcolor[rgb]{1,0,0}{x} ü"#).latex, #"\textcolor{#FF0000}{x} ü"#)
    }

    /// Text on an author's box follows the rule against the BOX: a white box
    /// on a dark theme carries black text, not the theme's white.
    func testTextOnAColourBoxReadsOnTheBox() {
        func colours(_ latex: String, _ theme: MarkdownTheme) -> (box: NSColor?, text: [NSColor?]) {
            let typeset = MathFormula.typeset(latex, fontSize: 20, textColor: NSColor(theme.textColor),
                                              background: NSColor(theme.backgroundColor))?.display
            let box = Self.all(MTDisplay.self, in: typeset).first { $0.localBackgroundColor != nil }
            return (box?.localBackgroundColor, Self.runs(of: typeset).map(\.color))
        }
        let white = NSColor(red: 1, green: 1, blue: 1, alpha: 1), yellow = NSColor(red: 1, green: 1, blue: 0, alpha: 1)
        let onDark = colours(#"\colorbox{#FFFFFF}{x}"#, Self.darkTheme)
        XCTAssertTrue(Self.same(onDark.box, white), "the box as written")
        XCTAssertTrue(onDark.text.allSatisfy { Self.same($0, .black) }, "\(onDark.text)")
        XCTAssertTrue(colours(#"\colorbox{#FFFF00}{x}"#, Self.darkTheme).text.allSatisfy { Self.same($0, .black) })
        let onLight = colours(#"\colorbox{#FFFF00}{x}"#, Self.lightTheme)
        XCTAssertTrue(Self.same(onLight.box, yellow))
        XCTAssertTrue(onLight.text.allSatisfy { Self.same($0, NSColor(Self.lightTheme.textColor)) }, "the text colour reads")
        // An author's colour inside the box is judged against the box.
        XCTAssertTrue(colours(#"\colorbox{#FFFF00}{\textcolor{#FFFFFF}{x}}"#, Self.lightTheme).text
            .allSatisfy { Self.same($0, NSColor(Self.lightTheme.textColor)) })
        XCTAssertTrue(colours(#"\colorbox{#000000}{\textcolor{#FFFFFF}{x}}"#, Self.lightTheme).text
            .allSatisfy { Self.same($0, white) }, "white on a black box stays")
    }

    // MARK: - v1.17: colour commands

    /// `colour` as the colour rule draws it on the light theme's page (red,
    /// at 3.8 : 1 there, a darker red; blue as written).
    private static func drawnOnTheLightPage(_ colour: NSColor) -> NSColor {
        MathColorRule.drawnColor(colour, on: NSColor(lightTheme.backgroundColor), textColor: NSColor(lightTheme.textColor))
    }

    /// `latex` typeset on one line at 20 pt, black on white (its engine box).
    private static func typesetForComparison(_ latex: String) -> MTMathListDisplay? {
        guard let list = MathFormula.parse(latex) else { return nil }
        return MTTypesetter.createLineForMathList(list, font: MathFont.latinModernFont.mtfont(size: 20), style: .display)
    }

    /// The picture cache filled to within 1 MB of its budget, whatever it
    /// held: the worst start for a test that counts typesets (every formula
    /// it then keeps pushes out the least recently used).
    private static func fillPictureCache() {
        MathFormula.resetCachesForTesting()
        let full = MathFormula.pictureBudget - (1 << 20)
        var index = 0
        while MathFormula.pictureCostForTesting < full, index < 10_000 {
            _ = MathFormula.cachedDisplay((1...40).map { "y_{\(index),\($0)}" }.joined(separator: " + "), fontSize: 7.5,
                                          textColor: .black, background: .white)
            index += 1
        }
        XCTAssertGreaterThanOrEqual(MathFormula.pictureCostForTesting, full, "the worst start")
    }

    /// The glyph runs of `latex` typeset in the light theme, each with its colour.
    private func colouredRuns(_ latex: String, file: StaticString = #filePath,
                              line: UInt = #line) -> [(text: String, color: NSColor?)] {
        let theme = Self.lightTheme
        guard let display = MathFormula.typeset(latex, fontSize: 20, textColor: NSColor(theme.textColor),
                                                background: NSColor(theme.backgroundColor))?.display else {
            XCTFail("\(latex) must typeset", file: file, line: line)
            return []
        }
        return Self.runs(of: display)
    }

    /// The characters of `latex` drawn in `colour`, and those drawn in the
    /// text colour, in drawing order.
    private func split(_ latex: String, _ colour: NSColor,
                       file: StaticString = #filePath, line: UInt = #line) -> (coloured: String, text: String) {
        let text = NSColor(Self.lightTheme.textColor)
        var coloured = "", plain = ""
        for run in colouredRuns(latex, file: file, line: line) {
            if Self.same(run.color, colour) { coloured += run.text }
            else if Self.same(run.color, text) { plain += run.text }
            else { XCTFail("\(latex): \(run.text) in \(String(describing: run.color))", file: file, line: line) }
        }
        return (coloured, plain)
    }

    /// P2: `\color{c}` is a switch (LaTeX, MathJax 3 on GitHub): it colours
    /// the rest of its group, up to the group's `}`, a cell's `&` / `\\`,
    /// `\right`, `\end`, a `\over`, or the formula's end. Earlier the
    /// engine took one argument: `{\color{red}Red}` drew only the R red,
    /// `{\color{blue} a+b=c}` only the a, `\text{\color{red} word}` only the
    /// space. Each case below is (formula, drawn in the colour, drawn in the
    /// text colour); the control at the end shows the one-argument reading.
    func testAColourSwitchColoursTheRestOfItsGroup() {
        let red = Self.drawnOnTheLightPage(NSColor(red: 1, green: 0, blue: 0, alpha: 1))
        let blue = Self.drawnOnTheLightPage(NSColor(red: 0, green: 0, blue: 1, alpha: 1))
        let cases: [(String, String, String)] = [
            (#"{\color{red}Red}"#, "Red", ""),
            (#"{\color{red} a+b=c} + d"#, "a+b=c", "+d"),
            (#"\text{\color{red} word} + x"#, "word", "+x"),
            // At the top level: to the end of the formula.
            (#"x + \color{red} a + b"#, "a+b", "x+"),
            (#"\color{red} a + b = c"#, "a+b=c", ""),
            // The author's old-style argument is part of the run, as on GitHub.
            (#"\color{red}{a} + b"#, "a+b", ""),
            // Inside a fraction's argument, a script, a \text.
            (#"\frac{\color{red} a + b}{c} + d"#, "a+b", "c+d"),
            (#"x^{\color{red}2 y} + z"#, "2y", "x+z"),
            // Where MathJax ends it: a cell, a row, \right, \end, \over.
            (#"\begin{matrix} \color{red} a & b \\ c & d \end{matrix}"#, "a", "bcd"),
            (#"\begin{matrix} a & \color{red} b \\ c & d \end{matrix}"#, "b", "acd"),
            (#"\left( \color{red} a + b \right) + c"#, "a+b", "+c"),
            (#"{\color{red} a \over b} + c"#, "a", "b+c"),
            (#"\begin{aligned} \color{red} x &= y \\ z &= w \end{aligned}"#, "x", "=yz=w"),
            // Before \left it takes the whole \left…\right.
            (#"a + \color{red} \left( b \right) c"#, "bc", "a+"),
            // A colour model; an unread colour draws in the text colour.
            (#"a + \color[rgb]{1,0,0} b + c"#, "b+c", "a+"),
            (#"a + \color{nocolour} b + c"#, "", "a+b+c"),
        ]
        for (latex, coloured, plain) in cases {
            let drawn = split(latex, red)
            XCTAssertEqual(drawn.coloured, coloured, "\(latex): in the colour")
            XCTAssertEqual(drawn.text, plain, "\(latex): in the text colour")
        }
        // A second switch takes over for the rest; one in a nested group ends with it.
        let text = NSColor(Self.lightTheme.textColor)
        func colours(_ latex: String) -> String {
            colouredRuns(latex).map { run in
                String(repeating: Self.same(run.color, red) ? "r" : Self.same(run.color, blue) ? "b"
                       : Self.same(run.color, text) ? "t" : "?", count: run.text.count)
            }.joined()
        }
        XCTAssertEqual(colours(#"\color{red} a + \color{blue} b + c"#), "rrbbb")
        XCTAssertEqual(colours(#"\color{red} a + {\color{blue} b + c} + d"#), "rrbbbrr")
        XCTAssertEqual(colours(#"x \color{red}\color{blue} y"#), "tb")
        XCTAssertEqual(colours(#"\color{red} a + \textcolor{blue}{b} + c"#), "rrbrr")
        // The delimiters of \left…\right: in the colour when the switch is
        // before \left, in the text colour when it is inside.
        func delimiters(_ latex: String) -> [NSColor?] {
            let theme = Self.lightTheme
            let display = MathFormula.typeset(latex, fontSize: 20, textColor: NSColor(theme.textColor),
                                              background: NSColor(theme.backgroundColor))?.display
            return Self.all(MTGlyphDisplay.self, in: display).map(\.textColor)
        }
        XCTAssertEqual(delimiters(#"a + \color{red} \left( b \right) c"#).count, 2)
        XCTAssertTrue(delimiters(#"a + \color{red} \left( b \right) c"#).allSatisfy { Self.same($0, red) })
        XCTAssertTrue(delimiters(#"\left( \color{red} b \right) c"#).allSatisfy { Self.same($0, text) })
        // What the pass writes for the parser.
        XCTAssertEqual(MathColorNames.prepare(#"{\color{red}Red}"#).latex, #"{\color{red}{Red}}"#)
        XCTAssertEqual(MathColorNames.prepare(#"a \color{red} + b"#).latex, #"a \color{red}{ + b}"#)
        XCTAssertEqual(MathColorNames.prepare(#"\begin{matrix} \color{red} a & b \end{matrix}"#).latex,
                       #"\begin{matrix} \color{red}{ a }& b \end{matrix}"#)
        XCTAssertEqual(MathColorNames.prepare(#"\color{red} a + \color{blue} b"#).latex,
                       #"\color{red}{ a + \color{blue}{ b}}"#)
        // Unchanged: \textcolor, \colorbox, a \color with no argument, an escaped brace.
        for latex in [#"\textcolor{red}{x} + y"#, #"\colorbox{red}{x} + y"#, #"a \color b"#, #"\color{red"#,
                      #"\{ \textcolor {red} {x} \}"#] {
            XCTAssertEqual(MathColorNames.prepare(latex).latex, latex)
        }
        // Control: the engine's own reading (one argument) colours one atom.
        var error: NSError?
        let oneArgument = MTMathListBuilder.build(fromString: #"{\color{#FF0000}Red}"#, error: &error)
        let engineOnly = MTTypesetter.createLineForMathList(oneArgument, font: font, style: .display)
        engineOnly?.textColor = .black
        let runs = Self.runs(of: engineOnly)
        // (the engine alone applies no colour rule: the colour as written)
        XCTAssertEqual(runs.filter { Self.same($0.color, NSColor(red: 1, green: 0, blue: 0, alpha: 1)) }.map(\.text).joined(), "R")
    }

    /// P2: the switch must not change the spacing of what follows it. The
    /// engine sets a colour's list on its own, where a first `+` turns unary
    /// (drawn tight, as a sign); after an ordinary atom it stays binary here
    /// (`keepOperatorsBinary`), as in MathJax, so `a \color{red}+ b` is as
    /// wide as `a + b` — and a sign stays a sign (`a = \color{red}- b`). The
    /// control: the same formula without `keepOperatorsBinary` is narrower.
    func testAColourSwitchKeepsTheSpacingOfWhatFollows() {
        func width(_ latex: String) -> CGFloat {
            MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white)?.display.width ?? -1
        }
        let pairs: [(String, String)] = [
            (#"a \color{red}+ b"#, "a + b"), (#"a \color{red} \times b"#, #"a \times b"#),
            (#"(a) \color{red} - b"#, "(a) - b"), (#"a = \color{red} - b"#, "a = -b"),
            (#"\color{red} - b"#, "-b"), (#"a + \color{red} b"#, "a + b"), (#"a \color{red} = b"#, "a = b"),
            (#"x \color{red} + \color{blue} + y"#, "x + + y"),
            (#"\begin{matrix} \color{red} - a & b \end{matrix}"#, #"\begin{matrix} -a & b \end{matrix}"#),
            (#"a {\color{red} + b}"#, "a {+ b}"), (#"\frac{\color{red} - a}{b}"#, #"\frac{-a}{b}"#),
        ]
        for (coloured, plain) in pairs {
            XCTAssertGreaterThan(width(plain), 0, plain)
            XCTAssertEqual(width(coloured), width(plain), accuracy: 0.01, "\(coloured) is spaced as \(plain)")
        }
        // Control: without the empty atom the `+` is set as a sign.
        var error: NSError?
        let unkept = MTMathListBuilder.build(fromString: MathColorNames.prepare(#"a \color{red}+ b"#).latex, error: &error)
        let tight = MTTypesetter.createLineForMathList(unkept, font: MathFont.latinModernFont.mtfont(size: 20),
                                                       style: .display)?.width ?? 0
        XCTAssertLessThan(tight, width("a + b") - 5, "a sign: no spaces")
    }

    /// P3: `\fcolorbox{f}{b}{x}` draws its content on the box colour (the
    /// frame is left out: the engine strokes a frame in the colour it hands
    /// its content); earlier the formula showed its source.
    func testAFramedColourBoxDrawsItsContent() {
        let yellow = NSColor(red: 1, green: 1, blue: 0, alpha: 1)
        for latex in [#"\fcolorbox{red}{yellow}{x}"#, #"a + \fcolorbox{#F00}{#FFFF00}{x}"#,
                      #"\fcolorbox[rgb]{1,0,0}[named]{yellow}{x}"#, #"\fcolorbox[HTML]{FF0000}{FFFF00}{x}"#,
                      #"\fcolorbox { red } { yellow } {x}"#] {
            XCTAssertTrue(MathInk.typesetsToSomething(latex), "\(latex): drawn, not its source")
            guard let display = MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white)?.display
            else { XCTFail(latex); continue }
            XCTAssertTrue(Self.text(of: display).hasSuffix("x"), latex)
            let boxes = Self.all(MTDisplay.self, in: display).filter { $0.localBackgroundColor != nil }
            XCTAssertEqual(boxes.count, 1, latex)
            XCTAssertTrue(Self.same(boxes.first?.localBackgroundColor, yellow), latex)
        }
        XCTAssertEqual(MathColorNames.prepare(#"\fcolorbox{red}{yellow}{x}"#).latex, #"\colorbox{yellow}{x}"#)
        // A box colour not read: the content, on no box.
        XCTAssertEqual(MathColorNames.prepare(#"\fcolorbox[rgb]{1,0,0}{yellow}{x}"#).latex, #"\colorbox{}{x}"#)
        XCTAssertTrue(MathInk.typesetsToSomething(#"\fcolorbox[rgb]{1,0,0}{yellow}{x}"#))
        // Incomplete: left to the parser (its source is shown).
        XCTAssertEqual(MathColorNames.prepare(#"\fcolorbox{red}"#).latex, #"\fcolorbox{red}"#)
        // Control: the engine alone does not know the command.
        var error: NSError?
        XCTAssertNil(MTMathListBuilder.build(fromString: #"\fcolorbox{red}{yellow}{x}"#, error: &error))
    }

    /// The colour pass finds every argument in constant time — braces
    /// and brackets are matched once, before it. Before, each colour command
    /// whose brace or bracket never closed looked for it to the end of the
    /// formula: `\color{` × 20 000 cost 2.5 s, × 80 000 40 s, on the main
    /// thread. Cost RATIOS (`CostScaling`, CPU time of this thread): 8× the
    /// input costs about 8×, not 64×. A formula of unclosed commands comes
    /// back as written (the parser decides).
    func testTheColourPassIsLinearInTheFormula() {
        let chains = [#"\color{"#, #"\color["#, #"\textcolor{"#, #"\colorbox[rgb]{"#, #"\definecolor{"#,
                      #"\fcolorbox{"#, #"\color{red} a + {"#]
        for chain in chains {
            let sample = String(repeating: chain, count: 50) + "x"
            if !chain.hasSuffix("+ {") { XCTAssertEqual(MathColorNames.prepare(sample).latex, sample, chain) }
            let result = CostScaling.compare(small: 2000, limit: 24) { n in
                let latex = String(repeating: chain, count: n) + "x"
                return { _ = MathColorNames.prepare(latex) }
            }
            XCTAssertLessThan(result.ratio, 24, "\(chain): \(result)")
        }
    }

    // MARK: - v1.17: measured is drawn (taller inline fractions, new spacing)

    /// Formulas of every kind the update changed or added, for the box checks.
    private static let boxCases = [
        #"\frac{20}{x + y} = 12"#, #"\frac{1}{2} + \frac{a}{b}"#, #"x^{\frac{a}{b}}"#, #"\tfrac{a}{b} + \dfrac{c}{d}"#,
        #"\vec{x} + \vec{b} + \vec{A}"#, #"\overrightarrow{AB}"#, #"\hat{a} \tilde{n} \bar{x}"#,
        #"a + \sqrt[3]{x}"#, #"x^2\sqrt[n]{y}"#, #"\sqrt{\frac{a}{b}}"#, #"\sqrt[3]{80x}"#, #"\sqrt[16]{x}"#,
        #"\overrightarrow{x}"#, #"\vec{F} = m\vec{a}"#,
        #"\sum_{i=1}^{n} x_i"#, #"\int_0^1 f(x)\,dx"#, #"\lim_{x \to 0} \frac{\sin x}{x}"#, #"\prod_{k=1}^{12} k"#,
        #"\begin{pmatrix} 1 & 2 \\ 3 & 4 \end{pmatrix}"#, #"\begin{cases} -x & x < 0 \\ x & x \ge 0 \end{cases}"#,
        #"\begin{dcases} \frac{1}{2} & x > 0 \\ 0 & x \le 0 \end{dcases}"#,
        #"\begin{aligned} a &= b + c \\ d &= e \end{aligned}"#, #"\begin{align*} a &= b \\ c &= d \end{align*}"#,
        #"\boxed{E = mc^2}"#, #"\boxed{}"#, #"\xrightarrow[below]{above}"#, #"A \xleftarrow{g} B"#,
        #"\overset{\text{def}}{=}"#, #"\underset{n \to \infty}{\lim}"#, #"\underbrace{a + b}_{n}"#, #"\overbrace{x + y}^{k}"#,
        #"\colorbox{#FFFF00}{x + y}"#, #"\textcolor{#FF0000}{\frac{a}{b}}"#, #"\left( \frac{a}{b} \right)^2"#,
        "12×4=48", "α+β=γ", #"\text{数学 и математика}"#, #"f(x,y) = \sin^2 x"#, #"a_{i+1} - b"#, #"\therefore x"#,
        #"\binom{n}{k}"#, #"\tbinom{n}{k}"#, #"\scriptstyle x + \displaystyle y"#, tallDegree,
    ]

    /// A root whose degree rises above the engine's box: a fraction, since a
    /// plain 3 has TeX's small size (v1.19) and stays inside.
    private static let tallDegree = #"\sqrt[\frac{1}{2}]{x}"#

    /// Nothing a formula draws lies outside the image it is measured as:
    /// what is outside is clipped in the app. Drawn on a larger canvas, the
    /// ink stays inside the image's box, to the pixel, in both styles. With
    /// the engine's box alone (MathImage, 1.16 and dc079d8 alike) a root's
    /// degree over a short radicand rose 4 pt above it (`\sqrt[3]{x}`: the
    /// 3 cut off; since v1.19 only a tall degree does) and a stretchy arrow over narrow content stuck out on both
    /// sides (`\overrightarrow{x}`) — `MathFormula.drawnBox`.
    func testEveryFormulaDrawsInsideTheBoxItIsMeasuredBy() {
        for latex in Self.boxCases {
            for (mode, alignment) in [(MTMathUILabelMode.display, MTTextAlignment.center), (.text, .left)] {
                guard let typeset = MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white,
                                                        labelMode: mode, textAlignment: alignment)
                else { XCTFail(latex); continue }
                if let outside = Self.inkOutsideImage(typeset) { XCTFail("\(latex) \(mode): \(outside)") }
            }
        }
    }

    /// Print draws a formula's glyphs as outlines (`drawUpright` `asPaths`,
    /// v1.17: no math glyph in a PDF's text, no math font embedded). Every
    /// glyph-drawing site of the engine — a run of text, a glyph, a glyph
    /// construction, a stretched glyph — draws the same picture as outlines
    /// as it draws as text, in its colours, and the screen's drawing is text
    /// again after. Unsmoothed glyphs at their exact places, so a glyph's
    /// text and its outline are the same pixels.
    func testOutlinesDrawTheSamePictureAsText() {
        for (latex, kind, has) in Self.glyphKinds {
            guard let typeset = MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white)
            else { XCTFail(latex); continue }
            XCTAssertTrue(has(typeset.display), "\(kind): the formula has one")
            func drawn(asPaths: Bool) -> NSBitmapImageRep {
                Self.bitmap(typeset.size) {
                    guard let context = NSGraphicsContext.current?.cgContext else { return }
                    context.setAllowsFontSmoothing(false)
                    context.setAllowsFontSubpixelQuantization(false)
                    MathFormula.drawUpright(typeset.display, in: context, asPaths: asPaths)
                }
            }
            let text = drawn(asPaths: false), outlines = drawn(asPaths: true)
            XCTAssertFalse(MTDisplay.drawsGlyphsAsPaths, "\(kind): the screen draws text again")
            XCTAssertNotNil(Self.inkBox(text), "\(kind): drawn")
            let difference = Self.difference(text, outlines)
            XCTAssertLessThan(difference.largest, 0.25, "\(kind): the same picture (\(difference.pixels) pixels differ)")
        }
    }

    /// Formulas with each of the engine's glyph-drawing sites, and colours.
    private static let glyphKinds: [(latex: String, kind: String, has: (MTDisplay) -> Bool)] = [
        ("x + 2y = 3", "a run of text", { !MathEngineTests.all(MTCTLineDisplay.self, in: $0).isEmpty }),
        (#"\sum_{k=0}^{n} k"#, "a glyph", { !MathEngineTests.all(MTGlyphDisplay.self, in: $0).isEmpty }),
        (#"\left( \begin{matrix} a \\ b \\ c \\ d \\ e \end{matrix} \right)"#, "a glyph construction",
         { !MathEngineTests.all(MTGlyphConstructionDisplay.self, in: $0).isEmpty }),
        (#"\overbrace{a+b+c}^{n}"#, "a stretched glyph", { !MathEngineTests.all(MTStretchedGlyphDisplay.self, in: $0).isEmpty }),
        (#"\color{#C00000}{x} + \sqrt[3]{y} = \frac{1}{2}"#, "colours, a root and a fraction", { _ in true }),
        (#"\textbf{łąka}\,\textit{ł}\,\color{#C00000}{\bm{ł}}"#, "a letter made bold or italic",
         { !MathEngineTests.all(MTMadeGlyphDisplay.self, in: $0).isEmpty }),
    ]

    /// `typeset` drawn as outlines `copies` times side by side into a PDF —
    /// in a print job's glyph forms (`MTDisplay.GlyphForms`) when `forms` —
    /// and how many forms were made.
    private static func printed(_ typeset: MathFormula.Typeset, copies: Int = 1,
                                forms: Bool) throws -> (data: Data, forms: Int) {
        let data = NSMutableData()
        var box = CGRect(origin: .zero, size: CGSize(width: typeset.size.width * CGFloat(copies),
                                                      height: typeset.size.height))
        let consumer = try XCTUnwrap(CGDataConsumer(data: data))
        let context = try XCTUnwrap(CGContext(consumer: consumer, mediaBox: &box, nil))
        MTDisplay.glyphOutlineCache = [:]
        if forms { MTDisplay.glyphForms = MTDisplay.GlyphForms(context: context) }
        defer {
            MTDisplay.glyphOutlineCache = nil
            MTDisplay.glyphForms = nil
        }
        context.beginPDFPage(nil)
        for copy in 0..<copies {
            context.saveGState()
            context.translateBy(x: typeset.size.width * CGFloat(copy), y: 0)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
            MathFormula.drawUpright(typeset.display, in: context, asPaths: true)
            NSGraphicsContext.restoreGraphicsState()
            context.restoreGState()
        }
        context.endPDFPage()
        let made = MTDisplay.glyphForms?.count ?? 0
        context.closePDF()
        return (data as Data, made)
    }

    /// In a print job drawing into a PDF (`MTDisplay.GlyphForms`, v1.17), a
    /// glyph of a colour drawn AGAIN is written once, as a form, and placed
    /// at every later use; its first use is a path (a form costs more until
    /// it repeats): a formula drawn once makes forms of the glyphs it repeats
    /// only, drawn twice makes its glyphs forms, a third time no form more,
    /// each written once; a colour of its own makes its own forms; the page
    /// rasterizes to the outlines' own picture and holds no text. Without
    /// forms, glyphs are paths, as before.
    func testGlyphFormsDrawTheOutlinesPictureOncePerGlyph() throws {
        for (latex, kind, _) in Self.glyphKinds {
            let typeset = try XCTUnwrap(MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white))
            let once = try Self.printed(typeset, forms: true)
            let twice = try Self.printed(typeset, copies: 2, forms: true)
            let thrice = try Self.printed(typeset, copies: 3, forms: true)
            XCTAssertGreaterThan(twice.forms, 0, "\(kind): a glyph drawn again is a form")
            XCTAssertLessThan(once.forms, twice.forms, "\(kind): a glyph's first use is a path")
            XCTAssertEqual(thrice.forms, twice.forms, "\(kind): drawn a third time, no form more")
            let written = PDFObjects.forms(in: twice.data)
            XCTAssertGreaterThan(written, 0, "\(kind): forms in the PDF")
            XCTAssertLessThanOrEqual(written, twice.forms, "\(kind): each form written once")
            XCTAssertEqual(PDFObjects.forms(in: thrice.data), written, "\(kind): drawn a third time, written once")
            XCTAssertEqual(PDFObjects.fontNames(in: twice.data), [], "\(kind): no font, no text")
            // Each form's box is marked by fills of no area, painted with
            // nothing: never ink a reader may paint as a dot (Ghostscript does).
            let marks = PDFObjects.fillsOfNoArea(in: twice.data)
            XCTAssertFalse(marks.isEmpty, "\(kind): the forms' boxes are marked")
            XCTAssertEqual(marks.filter { $0 != 0 }.count, 0, "\(kind): every mark at alpha 0")
            let paths = try Self.printed(typeset, copies: 2, forms: false)
            XCTAssertEqual(paths.forms, 0, "\(kind): no forms unless asked")
            XCTAssertEqual(PDFObjects.forms(in: paths.data), 0, "\(kind): paths, no form")
            // Both PDFs rasterized alike: only the forms differ.
            let size = CGSize(width: typeset.size.width * 2, height: typeset.size.height)
            func raster(_ data: Data) throws -> NSBitmapImageRep {
                let page = try XCTUnwrap(CGDataProvider(data: data as CFData).flatMap { CGPDFDocument($0) }?.page(at: 1))
                return Self.bitmap(size) { NSGraphicsContext.current?.cgContext.drawPDFPage(page) }
            }
            let viaForms = try raster(twice.data), viaPaths = try raster(paths.data)
            XCTAssertNotNil(Self.inkBox(viaPaths), "\(kind): drawn")
            let difference = Self.difference(viaForms, viaPaths)
            XCTAssertLessThan(difference.largest, 0.25, "\(kind): the same picture (\(difference.pixels) pixels differ)")
        }
        // A colour of its own: the same glyph in two colours is two forms —
        // two colours of ONE colour space too (a theme's ink and a link's),
        // each drawn in its own colour.
        let ink = NSColor(srgbRed: 0.1, green: 0.2, blue: 0.3, alpha: 1)
        let one = try XCTUnwrap(MathFormula.typeset("x", fontSize: 20, textColor: ink, background: .white))
        let two = try XCTUnwrap(MathFormula.typeset(#"x \color{#C00000}{x}"#, fontSize: 20, textColor: ink,
                                                    background: .white))
        XCTAssertEqual(try Self.printed(one, forms: true).forms, 0, "x once: a path")
        XCTAssertEqual(try Self.printed(one, copies: 2, forms: true).forms, 1, "x again: one form")
        XCTAssertEqual(try Self.printed(two, forms: true).forms, 0, "each x once in its colour: paths")
        let twoColours = try Self.printed(two, copies: 2, forms: true)
        XCTAssertEqual(twoColours.forms, 2, "x in the ink and x in red, again")
        let size = CGSize(width: two.size.width * 2, height: two.size.height)
        let page = try XCTUnwrap(CGDataProvider(data: twoColours.data as CFData).flatMap { CGPDFDocument($0) }?
            .page(at: 1))
        let drawn = Self.bitmap(size) { NSGraphicsContext.current?.cgContext.drawPDFPage(page) }
        let paths = try XCTUnwrap(CGDataProvider(data: try Self.printed(two, copies: 2, forms: false).data as CFData)
            .flatMap { CGPDFDocument($0) }?.page(at: 1))
        let expected = Self.bitmap(size) { NSGraphicsContext.current?.cgContext.drawPDFPage(paths) }
        let difference = Self.difference(drawn, expected)
        XCTAssertLessThan(difference.largest, 0.25, "each x in its colour (\(difference.pixels) pixels differ)")
    }

    /// A glyph with no outline — a colour emoji in `\text{}` (Apple Color
    /// Emoji's glyphs are pictures) — prints as its picture where the text
    /// draws it: as outlines it vanished from a printed formula ("a  b").
    /// Its colours (pixels that are not grey) are there, inside the
    /// emoji's own box and nowhere else, as many as the text draws, with and
    /// without the print job's forms, and the PDF holds no text.
    func testAColourGlyphPrintsAsItsPicture() throws {
        let typeset = try XCTUnwrap(MathFormula.typeset(#"\text{a😀b}"#, fontSize: 20, textColor: .black,
                                                        background: .white, labelMode: .text, textAlignment: .left))
        let span = try XCTUnwrap(TypesetLines.span(of: "😀", in: typeset), "the emoji's line")
        // Coloured pixels of a 2x bitmap of `copies` formulas side by side:
        // inside an emoji's box (a point of air around its advance), outside.
        func coloured(_ bitmap: NSBitmapImageRep, copies: Int = 1) -> (inside: Int, outside: Int) {
            var inside = 0, outside = 0
            for y in 0..<bitmap.pixelsHigh { autoreleasepool {
                for x in 0..<bitmap.pixelsWide {
                    guard let colour = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    let channels = [colour.redComponent, colour.greenComponent, colour.blueComponent]
                    guard channels.max()! - channels.min()! > 0.25 else { continue }
                    let point = CGFloat(x) / 2
                    let inBox = (0..<copies).contains { copy in
                        let offset = typeset.size.width * CGFloat(copy)
                        return point >= offset + span.lowerBound - 1 && point <= offset + span.upperBound + 1
                    }
                    if inBox { inside += 1 } else { outside += 1 }
                }
            } }
            return (inside, outside)
        }
        func drawn(asPaths: Bool) -> NSBitmapImageRep {
            Self.bitmap(typeset.size) {
                guard let context = NSGraphicsContext.current?.cgContext else { return }
                MathFormula.drawUpright(typeset.display, in: context, asPaths: asPaths)
            }
        }
        let text = coloured(drawn(asPaths: false)), outlines = coloured(drawn(asPaths: true))
        let box = Double((span.upperBound - span.lowerBound) * 2 * typeset.size.height * 2)
        XCTAssertGreaterThan(Double(text.inside), box * 0.2, "the text draws the emoji's colours")
        XCTAssertEqual(text.outside, 0, "the text: no colour where the letters are")
        XCTAssertEqual(Double(outlines.inside), Double(text.inside), accuracy: Double(text.inside) * 0.2,
                       "the outlines draw it too")
        XCTAssertEqual(outlines.outside, 0, "the outlines: no colour where the letters are")
        for forms in [false, true] {
            let printed = try Self.printed(typeset, copies: 2, forms: forms)
            let page = try XCTUnwrap(CGDataProvider(data: printed.data as CFData).flatMap { CGPDFDocument($0) }?
                .page(at: 1))
            let size = CGSize(width: typeset.size.width * 2, height: typeset.size.height)
            let raster = coloured(Self.bitmap(size) { NSGraphicsContext.current?.cgContext.drawPDFPage(page) },
                                  copies: 2)
            XCTAssertEqual(Double(raster.inside), Double(text.inside * 2), accuracy: Double(text.inside) * 0.4,
                           "in a PDF (forms: \(forms)): both emoji")
            XCTAssertEqual(raster.outside, 0, "in a PDF (forms: \(forms)): no colour where the letters are")
            XCTAssertEqual(PDFObjects.fontNames(in: printed.data), [], "no text (forms: \(forms))")
        }
    }

    /// An invisible format character after an ASCII character (a
    /// zero-width joiner, a word joiner, a zero-width non-joiner) is ONE
    /// Swift `Character` with it, which no mapping knew: the letter was
    /// dropped with the joiner, in the window and on paper
    /// (`\text{a<ZWJ>b<ZWSP>c}` drew "bc"). The letter stays; the joiner
    /// draws nothing; an emoji's joined sequence stays one character.
    func testAFormatCharacterAfterALetterKeepsTheLetter() {
        XCTAssertEqual(drawn("\\text{a\u{200D}b\u{200B}c}"), "abc")
        XCTAssertEqual(drawn("a\u{200D}b"), "ab")
        XCTAssertEqual(drawn("\\text{x\u{2060}y\u{200C}z}"), "xyz")
        XCTAssertEqual(drawn("x^{a\u{200D}}"), "xa")
        XCTAssertEqual(drawn("\\text{(\u{200D}1)}"), "(1)")
        XCTAssertEqual(Self.nuclei(of: build("\\text{\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}}")),
                       ["\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}"], "an emoji's joined sequence stays whole")
    }

    /// A letter followed by a combining mark with no precomposed form (x +
    /// U+0302) was ONE character no mapping knew: dropped with its mark, in
    /// the window and on paper (`x̂+1` drew "+1", `v⃗=w` "=w"); "=" + U+0338
    /// lost the relation ("a b"), a variation selector or U+034F after a
    /// letter lost the letter, a keycap vanished. Read canonically composed
    /// (NFC) first, in math one mark the engine has an accent for is that
    /// accent — the same list as the command typed — for all thirteen it
    /// has, precomposed or not (ẋ); i and j are the letters as typed (drawn
    /// dotless under the character's mark, as `\vec{\imath}`; a typed
    /// `\vec{i}` keeps the dot); two or more such marks nest in mark order
    /// (x + U+0302 + U+0307 is `\dot{\hat{x}}`, ǖ is `\bar{\ddot{u}}`), in
    /// bold to the letter under `\mathbf`; any other mark among them keeps
    /// the letter and every mark as one character; a script's cluster (ệ,
    /// कि) stays whole as before; `\text{}` hands the cluster whole to the
    /// font; typesetting never changes the list (constraint 29).
    func testALetterWithACombiningMarkKeepsTheLetterAndItsMark() {
        // Each atom's type and its nucleus scalar by scalar (Swift compares
        // strings by canonical equivalence: "=" + U+0338 equals "≠"), into
        // accents.
        func shape(_ list: MTMathList?) -> [String] {
            (list?.atoms ?? []).flatMap { atom -> [String] in
                ["\(atom.type) " + atom.nucleus.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: "+")]
                    + ((atom as? MTAccent).map { shape($0.innerList) } ?? [])
            }
        }
        func same(_ typed: String, as command: String, file: StaticString = #filePath, line: UInt = #line) {
            guard let list = build(typed, file: file, line: line), let expected = build(command, file: file, line: line)
            else { return }
            XCTAssertEqual(shape(list), shape(expected),
                           "\(typed.unicodeScalars.map { String($0.value, radix: 16) }) as \(command)", file: file, line: line)
            XCTAssertEqual(drawn(typed, file: file, line: line), drawn(command, file: file, line: line),
                           "drawn as \(command)", file: file, line: line)
        }
        same("x\u{0302}+1", as: "\\hat{x}+1")
        same("v\u{20D7}=w", as: "\\vec{v}=w")
        same("x\u{0307}=1", as: "\\dot{x}=1")
        same("\u{1E8B}=1", as: "\\dot{x}=1")
        for (mark, name) in [(0x0300, "grave"), (0x0301, "acute"), (0x0302, "hat"), (0x0303, "tilde"), (0x0304, "bar"),
                             (0x0306, "breve"), (0x0307, "dot"), (0x0308, "ddot"), (0x030A, "mathring"),
                             (0x030C, "check"), (0x20D7, "vec"), (0x20D6, "overleftarrow"),
                             (0x20E1, "overleftrightarrow")] {
            same("y" + String(UnicodeScalar(mark)!), as: "\\\(name){y}")
        }
        same("\u{03B1}\u{0302}", as: "\\hat{\\alpha}")
        same("a=\u{0338}b", as: "a\\neq b")
        same("a\u{2260}b", as: "a\\neq b")
        same("a\u{2209}b", as: "a\\notin b")
        same("e\u{0301}+1", as: "\u{00E9}+1")
        // The list of the typed accent; drawn without the dot, as `\vec{\imath}` (a typed `\vec{i}` keeps it).
        XCTAssertEqual(shape(build("i\u{20D7}")), shape(build("\\vec{i}")), "i + U+20D7 as \\vec{i}")
        XCTAssertEqual(drawn("i\u{20D7}"), drawn("\\vec{\\imath}"), "drawn as \\vec{\\imath}")
        same("x\u{0302}\u{0307}", as: "\\dot{\\hat{x}}")
        same("v\u{20D7}\u{0304}", as: "\\bar{\\vec{v}}")
        same("\u{01D6}", as: "\\bar{\\ddot{u}}")
        XCTAssertEqual(drawn("\\mathbf{x\u{0302}\u{0307}}"), "\u{1D431}", "bold to the letter")
        XCTAssertEqual(drawn("\\mathbf{x\u{0302}\u{0307}}"), drawn("\\mathbf{\\dot{\\hat{x}}}"))
        for ignorable in ["\u{FE0E}", "\u{FE0F}", "\u{034F}"] {
            same("a\(ignorable)b", as: "ab")
        }
        // Kept whole: another mark, alone or among accents, a keycap, a script's cluster.
        XCTAssertEqual(Self.nuclei(of: build("x\u{0330}+1")), ["x\u{0330}", "+", "1"])
        XCTAssertEqual(Self.nuclei(of: build("x\u{0330}\u{0302}")), ["x\u{0330}\u{0302}"])
        XCTAssertEqual(Self.nuclei(of: build("1\u{FE0F}\u{20E3}+1")), ["1\u{FE0F}\u{20E3}", "+", "1"])
        XCTAssertEqual(Self.nuclei(of: build("\u{1EC7}")), ["\u{1EC7}"])
        XCTAssertEqual(Self.nuclei(of: build("\\text{x\u{0302}y}")), ["x\u{0302}", "y"])
        XCTAssertEqual(Self.nuclei(of: build("\\text{\u{0915}\u{093F}}")), ["\u{0915}\u{093F}"])
        XCTAssertTrue(drawn("\\text{x\u{0302}y}").contains("x\u{0302}y"), "the text font draws x̂ whole")
        // Typesetting leaves the list as it was.
        for latex in ["x\u{0302}+1", "i\u{20D7}", "x\u{0302}\u{0307}", "\\text{x\u{0302}y}"] {
            guard let list = build(latex) else { continue }
            let before = MTMathListBuilder.mathListToString(list)
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .text)
            XCTAssertEqual(MTMathListBuilder.mathListToString(list), before, "\(latex): the list unchanged")
        }
    }

    // MARK: - Accents over accents (v1.17)

    /// A display's ink in the formula's coordinates, each class as its
    /// `draw` places itself: every accent glyph (outer first) and every
    /// glyph run, with the accents' depth in the nesting.
    private struct AccentInk {
        var accents: [CGRect] = []
        /// Per accent: the box of what it accents (its advance, as TeX centres on it).
        var accentees: [ClosedRange<CGFloat>] = []
        var text: [CGRect] = []
        /// Per accent: its attachment point (x) and the drawn glyph's own.
        var attachments: [(accent: CGFloat, letter: CGFloat?)] = []
    }

    private static func accentInk(of display: MTDisplay, at origin: CGPoint = .zero, into ink: inout AccentInk) {
        if let accent = display as? MTAccentDisplay {
            if let glyph = accent.accent, let font = glyph.font, var code = glyph.glyph {
                var box = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(font.ctFont, .horizontal, &code, &box, 1)
                let at = CGPoint(x: origin.x + accent.position.x + glyph.position.x,
                                 y: origin.y + accent.position.y + glyph.position.y - glyph.shiftDown)
                ink.accents.append(CGRect(x: at.x + box.minX * glyph.scaleX, y: at.y + box.minY,
                                          width: box.width * glyph.scaleX, height: box.height))
                ink.accentees.append((origin.x + accent.position.x)...(origin.x + accent.position.x + accent.width))
                // The letter right under it (one run with one glyph): its own attachment.
                var letter: CGFloat?
                if let list = accent.accentee, list.subDisplays.count == 1,
                   let run = list.subDisplays[0] as? MTCTLineDisplay,
                   let runs = CTLineGetGlyphRuns(run.line) as? [CTRun], runs.count == 1,
                   CTRunGetGlyphCount(runs[0]) == 1 {
                    var letterGlyph = CGGlyph(0)
                    CTRunGetGlyphs(runs[0], CFRange(location: 0, length: 1), &letterGlyph)
                    letter = origin.x + list.position.x + run.position.x
                        + font.mathTable!.getTopAccentAdjustment(letterGlyph)
                }
                ink.attachments.append((at.x + font.mathTable!.getTopAccentAdjustment(code), letter))
            }
            if let accentee = accent.accentee { accentInk(of: accentee, at: origin, into: &ink) }
        } else if let list = display as? MTMathListDisplay {
            let inner = CGPoint(x: origin.x + list.position.x, y: origin.y + list.position.y)
            for part in list.subDisplays { accentInk(of: part, at: inner, into: &ink) }
        } else if let run = display as? MTCTLineDisplay {
            let bounds = CTLineGetBoundsWithOptions(run.line, .useGlyphPathBounds)
            if !bounds.isEmpty {
                ink.text.append(bounds.offsetBy(dx: origin.x + run.position.x, dy: origin.y + run.position.y))
            }
        }
    }

    private func accentInk(_ latex: String, font: MTFont) -> AccentInk? {
        guard let list = build(latex),
              let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else {
            XCTFail("\(latex) typesets"); return nil
        }
        var ink = AccentInk()
        Self.accentInk(of: display, into: &ink)
        return ink
    }

    /// An accent over an accent (`\dot{\hat{x}}`, `\dot{\vec{r}}`: physics
    /// and statistics notation) stacks on ONE axis: the outer accent's ink is
    /// centred on the inner one's (within 0.03 em) and lies wholly above it,
    /// in all twelve math fonts — typed, with scripts after it, in bold,
    /// over a stretchy or wide accent, under one, three deep, and pasted
    /// (x + U+0302 + U+0307 nests in mark order). The engine took the inner
    /// accent's mark for the accented character and put the outer accent
    /// beside the letter (about 0.6 em to its left).
    func testAnAccentOverAnAccentStacksOnOneAxis() {
        let nested = [#"\dot{\hat{x}}"#, #"\hat{\dot{x}}"#, #"\bar{\vec{v}}"#, #"\dot{\vec{r}}"#, #"\ddot{\vec{x}}"#,
                      #"\hat{\bar{x}}"#, #"\tilde{\hat{\theta}}"#, #"\hat{\hat{\hat{x}}}"#, #"\vec{\hat{x}}"#,
                      #"\widetilde{\hat{x}}"#, #"\hat{\widehat{xy}}"#, #"\mathbf{\dot{\hat{x}}}"#,
                      #"\dot{\hat{x}}_i^2+1"#, "x\u{0302}\u{0307}", "v\u{20D7}\u{0304}", "\u{01D6}"]
        var pairs = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for latex in nested {
                guard let ink = accentInk(latex, font: font) else { continue }
                let label = "\(mathFont.rawValue) \(latex.unicodeScalars.map { $0.isASCII ? String($0) : String(format: "U+%04X", $0.value) }.joined())"
                XCTAssertGreaterThanOrEqual(ink.accents.count, 2, "\(label): two accents")
                for (outer, inner) in zip(ink.accents, ink.accents.dropFirst()) {
                    pairs += 1
                    XCTAssertLessThanOrEqual(abs(outer.midX - inner.midX), 0.03 * 20,
                                             "\(label): centred on the accent under it (\(outer.midX) vs \(inner.midX))")
                    XCTAssertGreaterThan(outer.minY, inner.maxY, "\(label): wholly above it")
                }
            }
        }
        XCTAssertGreaterThan(pairs, 12 * nested.count, "every pair checked")
    }

    /// An accent over one letter sits at the top-accent attachment of the
    /// glyph the letter DRAWS (the font's MATH table): the italic x, the
    /// bold x of `\mathbf{x}` — not the ASCII letter's, which put the hat
    /// over `\mathbf{x}` and every italic letter off its axis since the
    /// inner list is typeset from a copy (constraint 29). All twelve fonts.
    func testAnAccentSitsAtTheAttachmentOfTheLetterItDraws() {
        var checked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for latex in [#"\hat{x}"#, #"\hat{\mathbf{x}}"#, #"\mathbf{\hat{x}}"#, #"\dot{\mathbf{a}}"#, #"\tilde{A}"#,
                          #"\bar{\alpha}"#, #"\hat{i}"#, "x\u{0302}"] {
                guard let ink = accentInk(latex, font: font), let attachment = ink.attachments.first else { continue }
                guard let letter = attachment.letter else { XCTFail("\(mathFont.rawValue) \(latex): one letter"); continue }
                checked += 1
                XCTAssertEqual(attachment.accent, letter, accuracy: 0.01,
                               "\(mathFont.rawValue) \(latex): at the drawn letter's attachment")
            }
        }
        XCTAssertEqual(checked, 12 * 8)
    }

    /// A wide accent stretched over its content (`\widehat{\bar{x}+y}`)
    /// covers it: its ink reaches both ends of the content's ink (within
    /// 0.1 em) and is centred on the content's box, as TeX centres (within
    /// 0.01 em), in all twelve fonts.
    /// Scaled by its advance and set at the left edge, the glyph's side
    /// bearing moved it right: the x̄ was left bare and the hat reached past
    /// the y.
    func testAStretchedWideAccentCoversItsContent() {
        var checked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for latex in [#"\widehat{\bar{x}+y}"#, #"\widetilde{x+y+z}"#, #"\widehat{a+b+c+d}"#] {
                guard let ink = accentInk(latex, font: font), let accent = ink.accents.first,
                      let box = ink.accentees.first else { continue }
                let content = ink.text.reduce(CGRect.null) { $0.union($1) }
                let label = "\(mathFont.rawValue) \(latex)"
                guard accent.width > content.width * 0.9 else { continue }   // a variant wide enough: not stretched
                checked += 1
                XCTAssertLessThanOrEqual(accent.minX, content.minX + 0.1 * 20, "\(label): reaches the start")
                XCTAssertGreaterThanOrEqual(accent.maxX, content.maxX - 0.1 * 20, "\(label): reaches the end")
                XCTAssertEqual(accent.midX, (box.lowerBound + box.upperBound) / 2, accuracy: 0.01 * 20,
                               "\(label): centred on its box")
            }
        }
        XCTAssertGreaterThan(checked, 12, "stretched accents checked")
    }

    /// Every accent is a glyph of the formula's font, in all twelve fonts.
    /// Before the fix the engine found the stretchy ones by glyph NAME, and where
    /// a font names them otherwise ("arrowright" in none of KpMath Light and
    /// Sans, XITS, Euler, Fira, Lete Sans; "circumflex", "tilde" in some) it
    /// drew glyph 0, a missing-glyph box stretched up to 24×, although every
    /// font holds the character. Now: the name, else the character (U+2192,
    /// U+02C6...). A wide accent over a word covers it, within 0.1 em past
    /// either end.
    func testEveryAccentIsAGlyphOfTheFormulasFont() {
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for latex in [#"\overrightarrow{AB}"#, #"\overleftarrow{AB}"#, #"\overleftrightarrow{AB}"#, #"\vec{v}"#,
                          #"\widehat{ABC}"#, #"\widetilde{ABC}"#, #"\widehat{x}"#, #"\hat{x}"#, #"\tilde{x}"#,
                          #"\check{x}"#, #"\bar{x}"#, #"\dot{x}"#, #"\ddot{x}"#, #"\acute{x}"#, #"\grave{x}"#,
                          #"\breve{x}"#] {
                let label = "\(mathFont.rawValue) \(latex)"
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else {
                    XCTFail(label); continue
                }
                let accents = Self.all(MTAccentDisplay.self, in: display)
                XCTAssertEqual(accents.count, 1, label)
                for accent in accents {
                    XCTAssertNotEqual(accent.accent?.glyph ?? 0, 0, "\(label): a glyph of the font, never glyph 0")
                }
                guard latex.hasPrefix(#"\wide"#), latex.hasSuffix("{ABC}"),
                      let ink = accentInk(latex, font: font), let accent = ink.accents.first else { continue }
                let content = ink.text.reduce(CGRect.null) { $0.union($1) }
                XCTAssertLessThanOrEqual(accent.minX, content.minX + 0.1 * 20, "\(label): reaches the start")
                XCTAssertGreaterThanOrEqual(accent.maxX, content.maxX - 0.1 * 20, "\(label): reaches the end")
                XCTAssertGreaterThanOrEqual(accent.minX, content.minX - 0.1 * 20, "\(label): not far past the start")
                XCTAssertLessThanOrEqual(accent.maxX, content.maxX + 0.1 * 20, "\(label): not far past the end")
            }
        }
    }

    /// A lone i or j under a CHARACTER'S mark — pasted (i + U+0302) or
    /// precomposed (î, ĵ), one list with the typed accent — has no dot of
    /// its own (Unicode's soft-dotted rule) and keeps its style: the math
    /// font's italic dotless letter (U+1D6A4, U+1D6A5; all twelve fonts
    /// have them), the upright one in `\mathrm` (Asana Math has no upright
    /// ȷ: its own j with the dot cut off), the bold i itself without its
    /// dot in bold (`testACharactersMarkLeavesNoDotInAnyStyle`). Before: a
    /// pasted î drew an upright ı. A TYPED accent keeps the dot, as typed
    /// (`testATypedAccentDrawsIAndJAsTyped`); `\imath` and `\jmath` are the
    /// dotless letters wherever they are typed. The lists are never changed
    /// (constraint 29).
    func testALoneIOrJUnderACharactersMarkIsDotlessInItsStyle() {
        for (latex, dotless) in [("i\u{0302}", "\u{1D6A4}"), ("\u{00EE}", "\u{1D6A4}"), ("j\u{030C}", "\u{1D6A5}"),
                                 ("\u{0135}", "\u{1D6A5}"), ("i\u{0307}", "\u{1D6A4}"), ("\u{00EF}", "\u{1D6A4}"),
                                 ("j\u{0308}", "\u{1D6A5}"), (#"\hat{\imath}"#, "\u{1D6A4}"), (#"\vec{\jmath}"#, "\u{1D6A5}"),
                                 ("\\mathrm{\u{00EE}}", "\u{0131}"), ("\\mathbf{i\u{0302}}", "\u{1D422}"),
                                 ("\\mathbf{\u{00EE}}", "\u{1D422}")] {
            for mathFont in MathFont.allCases {
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: mathFont.mtfont(size: 20),
                                                                       style: .display) else { XCTFail(latex); continue }
                XCTAssertEqual(Self.text(of: display), dotless, "\(mathFont.rawValue) \(latex)")
                if latex.hasPrefix("\\mathbf") {
                    // The bold i itself without its dot (no bold dotless letter exists).
                    XCTAssertEqual(Self.all(MTMadeGlyphDisplay.self, in: display).map(\.withoutDot), [true],
                                   "\(mathFont.rawValue) \(latex): the dot")
                }
            }
        }
        // A font without the upright ȷ (Asana Math) draws its own roman j with the dot cut off under a
        // character's mark (`dotCutLetter`); under a typed accent the roman j keeps its dot, as typed.
        var cut = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            guard let ctFont = font.ctFont, let list = build("\\mathrm{\u{0135}}"), let typed = build(#"\mathrm{\hat{j}}"#),
                  let display = MTTypesetter.createLineForMathList(list, font: font, style: .display),
                  let typedDisplay = MTTypesetter.createLineForMathList(typed, font: font, style: .display)
            else { XCTFail(mathFont.rawValue); continue }
            var unit: UniChar = 0x0237, glyph: CGGlyph = 0
            if CTFontGetGlyphsForCharacters(ctFont, &unit, &glyph, 1), glyph != 0 {
                XCTAssertEqual(Self.text(of: display), "\u{0237}", "\(mathFont.rawValue): the font's own ȷ")
            } else {
                cut += 1
                XCTAssertEqual(Self.all(MTMadeGlyphDisplay.self, in: display).map(\.withoutDot), [true],
                               "\(mathFont.rawValue): its own j without the dot")
            }
            XCTAssertEqual(Self.text(of: typedDisplay), "j", "\(mathFont.rawValue): a typed accent keeps the j's dot")
            XCTAssertTrue(Self.all(MTMadeGlyphDisplay.self, in: typedDisplay).isEmpty, "\(mathFont.rawValue): no cut")
        }
        XCTAssertGreaterThan(cut, 0, "a font without the upright ȷ is among the twelve")
        XCTAssertEqual(MTMathListBuilder.mathListToString(build("i\u{0302}")!), "\u{00EE}", "the letter as typed (composed)")
        XCTAssertEqual(MTMathListBuilder.mathListToString(build("\u{00EE}")!), "\u{00EE}", "the letter as typed")
        for latex in ["i\u{0302}", "\u{00EE}", "\\mathrm{\u{0135}}"] {
            guard let list = build(latex) else { continue }
            let before = MTMathListBuilder.mathListToString(list)
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            XCTAssertEqual(MTMathListBuilder.mathListToString(list), before, "\(latex): the list unchanged")
            XCTAssertEqual(list.atoms.first.flatMap { ($0 as? MTAccent)?.innerList?.atoms.first?.nucleus },
                           latex.contains("\u{0135}") ? "j" : "i")
        }
    }

    /// A TYPED accent draws its letter as typed: i and j keep their dot, as
    /// TeX draws them and as v1.16 did (dotless
    /// letters under typed accents were a change of look nobody had asked
    /// for). Every accent command the engine has × i, j × the
    /// fourteen styles, Latin Modern: the letter under the accent is the
    /// bare letter in that style, pixel for pixel at 8× (the marks left
    /// out) — never a dotless letter (ı ȷ 𝚤 𝚥), never a cut one
    /// (`MTMadeGlyphDisplay`). `\hat{i}` and `\vec{j}` in every style of
    /// all twelve fonts. The author writes `\imath` / `\jmath` for the
    /// dotless letter: the math italic ones, in every style and font, as
    /// before. Only a character's own mark (í, ï, ĵ, i +
    /// U+0307) leaves the letter without its dot
    /// (`testALoneIOrJUnderACharactersMarkIsDotlessInItsStyle`). The lists
    /// are never changed (constraint 29).
    func testATypedAccentDrawsIAndJAsTyped() {
        let accents = [#"\grave"#, #"\acute"#, #"\hat"#, #"\tilde"#, #"\bar"#, #"\breve"#, #"\dot"#, #"\ddot"#, #"\check"#,
                       #"\mathring"#, #"\vec"#, #"\widehat"#, #"\widetilde"#, #"\overleftarrow"#, #"\overrightarrow"#,
                       #"\overleftrightarrow"#]
        let styles = [#"\mathbf{%@}"#, #"\textbf{%@}"#, #"\bm{%@}"#, #"\mathsf{%@}"#, #"\textsf{%@}"#, #"\mathtt{%@}"#,
                      #"\texttt{%@}"#, #"\mathbb{%@}"#, #"\mathfrak{%@}"#, "%@", #"\textit{%@}"#, #"\mathit{%@}"#,
                      #"\mathcal{%@}"#, #"\mathrm{%@}"#]
        let dotless: Set<UInt32> = [0x0131, 0x0237, 0x1D6A4, 0x1D6A5]
        let size: CGFloat = 20, scale: CGFloat = 8
        func typeset(_ latex: String, _ font: MTFont) -> MTMathListDisplay? {
            build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: font, style: .display) }
        }
        /// The accentee is the bare letter in its style: the same text, nothing cut, nothing dotless; with
        /// `pixels`, the same raster at 8× around the letter's origin.
        func check(_ accent: String, _ letter: String, _ style: String, _ mathFont: MathFont, pixels: Bool) {
            let font = mathFont.mtfont(size: size)
            let latex = String(format: style, "\(accent){\(letter)}"), bareLatex = String(format: style, letter)
            guard let display = typeset(latex, font), let bare = typeset(bareLatex, font),
                  let accentee = Self.all(MTAccentDisplay.self, in: display).first?.accentee
            else { return XCTFail("\(mathFont.rawValue) \(latex)") }
            let label = "\(mathFont.rawValue) \(latex)"
            XCTAssertEqual(Self.text(of: accentee), Self.text(of: bare), "\(label): the letter as typed")
            XCTAssertFalse(Self.text(of: accentee).unicodeScalars.contains { dotless.contains($0.value) }, "\(label): dotless")
            XCTAssertTrue(Self.all(MTMadeGlyphDisplay.self, in: display).isEmpty, "\(label): cut")
            guard pixels else { return }
            guard let letter = Self.drawnLetter(under: display), let leaf = Self.all(MTCTLineDisplay.self, in: bare).first,
                  let entry = Self.placed(bare).first(where: { $0.display === leaf })
            else { return XCTFail("\(label): the letters") }
            let bareOrigin = CGPoint(x: entry.origin.x + leaf.position.x, y: entry.origin.y + leaf.position.y)
            let drawn = Self.raster(display, aroundLetterAt: letter.origin, size: size, scale: scale, marks: false)
            let alone = Self.raster(bare, aroundLetterAt: bareOrigin, size: size, scale: scale, marks: false)
            XCTAssertTrue(drawn.alpha.contains { $0 > 0 }, "\(label): drawn")
            XCTAssertEqual(drawn.alpha.count, alone.alpha.count, label)
            XCTAssertEqual(zip(drawn.alpha, alone.alpha).filter { $0 != $1 }.count, 0, "\(label): pixel for pixel the bare letter")
        }
        var checked = 0
        for accent in accents {
            for letter in ["i", "j"] {
                for style in styles {
                    check(accent, letter, style, .latinModernFont, pixels: true)
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 16 * 2 * 14)
        for mathFont in MathFont.allCases {
            for style in styles {
                check(#"\hat"#, "i", style, mathFont, pixels: false)
                check(#"\vec"#, "j", style, mathFont, pixels: false)
                // \imath / \jmath: the math italic dotless letters, under an accent or alone, in every style.
                for (typed, drawn) in [(#"\hat{\imath}"#, "\u{1D6A4}"), (#"\vec{\jmath}"#, "\u{1D6A5}"),
                                       (#"\imath"#, "\u{1D6A4}"), (#"\jmath"#, "\u{1D6A5}")] {
                    let latex = String(format: style, typed)
                    guard let display = typeset(latex, mathFont.mtfont(size: size)) else { XCTFail(latex); continue }
                    XCTAssertEqual(Self.text(of: display), drawn, "\(mathFont.rawValue) \(latex)")
                    XCTAssertTrue(Self.all(MTMadeGlyphDisplay.self, in: display).isEmpty, "\(mathFont.rawValue) \(latex)")
                }
            }
        }
        for latex in [#"\hat{i}"#, #"\mathbf{\vec{j}}"#, #"\mathrm{\dot{i}}"#] {
            guard let list = build(latex) else { continue }
            let before = MTMathListBuilder.mathListToString(list)
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            XCTAssertEqual(MTMathListBuilder.mathListToString(list), before, "\(latex): the list unchanged")
        }
    }

    /// `\operatorname{…}` draws its name as TEXT, the letters as typed:
    /// a Polish name keeps every letter with its mark — precomposed or
    /// typed as a letter and a mark — upright. Its argument is parsed as
    /// math, where a marked letter is an accent whose nucleus is the mark
    /// alone, and the nuclei put together drew "́rednia" for "średnia"
    /// (é, ó, î already in v1.16). Every other place that reads a word:
    /// `\mathrm`, `\mathbf`, `\text`, `\textbf`, a colour's argument keep
    /// every letter (in math with its accent over it, in text whole: é, ó
    /// and î too, which were accents there); an environment's NAME is
    /// ASCII and a Polish one is an error (the app shows the source), a
    /// colour's name is read in ASCII and a Polish one is an unknown colour
    /// (its content drawn) — never a lost letter. The engine
    /// has no `\mathop` or `\tag`, and its `\lim`-like operators are a
    /// fixed table of ASCII names.
    func testAnOperatorNameIsItsTextAsTyped() {
        for name in ["średnia", "długość", "źdźbło", "żółć", "gęś", "Łódź", "café", "naïve", "îlot"] {
            XCTAssertEqual(drawn("\\operatorname{\(name)}(x)"), "\(name)(x)", name)
            XCTAssertEqual(drawn("\\operatorname*{\(name)}_{x}"), "\(name)x", "\(name) with limits")
            let typed = name.decomposedStringWithCanonicalMapping
            XCTAssertEqual(drawn("\\operatorname{\(typed)}"), name, "\(name) typed as letters and marks")
        }
        // Drawn upright: the name is one run, never math italics.
        XCTAssertFalse(drawn("\\operatorname{średnia}").unicodeScalars.contains { $0.value >= 0x1D400 }, "upright")
        // In math a marked letter is the letter under its accent; in text the cluster whole.
        func accents(_ latex: String) -> [String] {
            guard let list = build(latex),
                  let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { return [] }
            return Self.all(MTAccentDisplay.self, in: display).map { Self.text(of: $0.accentee) }
        }
        XCTAssertEqual(drawn(#"\mathrm{średnia}"#), "srednia")
        XCTAssertEqual(accents(#"\mathrm{średnia}"#), ["s"], "the acute over the s")
        XCTAssertEqual(accents(#"\mathbf{żółć}"#).count, 3, "ż, ó, ć under their accents (ł has none)")
        XCTAssertEqual(drawn(#"\text{średnia długość}"#), "średniadługość")
        XCTAssertEqual(drawn(#"\text{café naïve îlot}"#), "cafénaïveîlot", "é, ï, î whole in text, as ś")
        // In styled text a marked letter is the styled letter under its accent, or made
        // (testAStyledWordIsOneDesign): every letter of the word is drawn.
        let bold = drawn(#"\textbf{źdźbło}"#)
        XCTAssertEqual(bold.count, 6, "every letter of źdźbło in bold text: \(bold)")
        XCTAssertEqual(accents(#"\textbf{źdźbło}"#).count, 2, "ź, ź under their accents: \(bold)")
        XCTAssertTrue(bold.contains("ł"), "ł made bold: \(bold)")
        XCTAssertEqual(drawn(#"\color{red}{\text{żółć}}"#), "żółć")
        XCTAssertEqual(drawn(#"\textcolor{blue}{\text{gęś}}"#), "gęś")
        var error: NSError?
        XCTAssertNil(MTMathListBuilder.build(fromString: #"\begin{średnia} x \end{średnia}"#, error: &error))
        XCTAssertNotNil(error, "an unknown environment: an error, the source shown")
        XCTAssertEqual(drawn(#"\color{żółty}{x}"#), drawn("x"), "an unknown colour: its content drawn")
        // The round trip names the operator and keeps its scripts; it closed the app before.
        for latex in [#"\operatorname{średnia}(x)"#, #"\operatorname*{arg\,max}_{x} f"#, #"\operatorname{lcm}(a,b)"#] {
            guard let list = build(latex) else { continue }
            let written = MTMathListBuilder.mathListToString(list)
            XCTAssertTrue(written.contains("\\operatorname"), "\(latex) -> \(written)")
            XCTAssertEqual(drawn(written), drawn(latex), "\(latex): the round trip draws the same")
        }
    }

    /// An operator's name keeps what its commands mean: a name is
    /// typed text only where it IS plain characters. `\operatorname{\hat{x}}`
    /// and `\operatorname{\dot{i}}` draw the upright letter under its accent
    /// (they drew a bare letter), `a^2` keeps its script, `\,` its space,
    /// `\mathbf` its weight. A name of one letter is text on the baseline
    /// (TeX's `\kern0pt` in `\qopname`), never a symbol centred on the axis
    /// as `\sum` is; typed x + U+0302 keeps its mark. Never a missing glyph,
    /// in all twelve fonts: `\operatorname{ż}` was a .notdef box in KpMath
    /// Light and Sans, Asana, Euler, Noto Sans and Lete Sans — the font's
    /// own base and mark now (no other font's: testAFontThatHoldsALetterDrawsIt).
    /// The list is never changed, its copy is its own, the app's list walks
    /// see the name, and the round trip draws the same.
    func testAnOperatorNameKeepsWhatItsCommandsMean() {
        func typeset(_ latex: String, _ mathFont: MathFont = .latinModernFont) -> MTMathListDisplay? {
            build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: mathFont.mtfont(size: 20), style: .display) }
        }
        func raw(_ display: MTDisplay?) -> String {
            Self.all(MTCTLineDisplay.self, in: display).compactMap { $0.attributedString?.string }.joined()
        }
        for (latex, letter) in [(#"\operatorname{\hat{x}}"#, "x"), (#"\operatorname{\dot{i}}"#, "i"),
                                (#"\operatorname*{\hat{x}}_{n}"#, "x"), (#"\operatorname{\hat{x}}(t)"#, "x")] {
            let accents = Self.all(MTAccentDisplay.self, in: typeset(latex))
            XCTAssertEqual(accents.count, 1, "\(latex): the accent kept")
            XCTAssertEqual(raw(accents.first?.accentee), letter, "\(latex): the upright letter under it")
        }
        XCTAssertEqual(drawn(#"\operatorname{a^2}"#), "a2", "the script kept")
        XCTAssertEqual(width(#"\operatorname{arg\,max}"#) - width(#"\operatorname{argmax}"#), 20 * 3 / 18, accuracy: 0.01,
                       "the thin space kept")
        XCTAssertEqual(raw(typeset(#"\operatorname{\mathbf{x}}"#)), "\u{1D431}", "bold kept")
        for name in ["x", "d", "f", "x\u{0302}"] {
            let display = typeset("\\operatorname{\(name)}")
            XCTAssertEqual(raw(display), name, "\(name): the name as text")
            XCTAssertTrue(Self.all(MTGlyphDisplay.self, in: display).isEmpty, "\(name): never one glyph")
            XCTAssertTrue(Self.all(MTCTLineDisplay.self, in: display).allSatisfy { $0.position.y == 0 }, "\(name): on the baseline")
        }
        XCTAssertFalse(Self.all(MTGlyphDisplay.self, in: typeset(#"\sum"#)).isEmpty, "the control: a symbol is one glyph")
        func bases(_ string: String) -> String {
            // The letters without their marks; an i under a mark is drawn dotless.
            String(String.UnicodeScalarView(string.decomposedStringWithCanonicalMapping.unicodeScalars.filter {
                $0.properties.generalCategory != .nonspacingMark }))
                .replacingOccurrences(of: "\u{0131}", with: "i").replacingOccurrences(of: "\u{1D6A4}", with: "i")
        }
        for mathFont in MathFont.allCases {
            for name in ["ż", "średnia", "długość", "Źdźbło", "x\u{0302}", "naïve"] {
                let label = "\(mathFont.rawValue) \\operatorname{\(name)}"
                guard let display = typeset("\\operatorname{\(name)}", mathFont) else { XCTFail(label); continue }
                XCTAssertFalse(Self.all(MTGlyphDisplay.self, in: display).contains { $0.glyph == 0 }, "\(label): no missing glyph")
                XCTAssertEqual(bases(Self.text(of: display)), bases(name), "\(label): every letter drawn")
            }
        }
        for latex in [#"\operatorname{\hat{x}}"#, #"\operatorname*{\hat{x}}_{n}"#, #"\operatorname{a^2}"#,
                      #"\operatorname{arg\,max}"#, #"\operatorname{ż}"#, #"\operatorname{\frac{a}{b}}"#] {
            guard let list = build(latex) else { continue }
            let written = MTMathListBuilder.mathListToString(list)
            let first = drawn(latex)
            for mathFont in [MathFont.latinModernFont, .eulerFont] {
                _ = MTTypesetter.createLineForMathList(list, font: mathFont.mtfont(size: 20), style: .display)
                _ = MTTypesetter.createLineForMathList(list, font: mathFont.mtfont(size: 20), style: .text)
            }
            XCTAssertEqual(MTMathListBuilder.mathListToString(list), written, "\(latex): the list unchanged")
            XCTAssertEqual(drawn(written), first, "\(latex): the round trip draws the same (\(written))")
            XCTAssertTrue(MathInk.draws(list), "\(latex): draws")
            if let op = list.atoms.first as? MTLargeOperator, let name = op.nameList {
                let copy: MTLargeOperator? = MTLargeOperator(op)
                XCTAssertNotNil(copy?.nameList, "\(latex): copied with its name")
                XCTAssertFalse(copy?.nameList === name, "\(latex): a copy of its own")
                XCTAssertTrue(copy?.nameList?.atoms.first !== name.atoms.first, "\(latex): its atoms copied too")
            }
        }
        XCTAssertGreaterThan(MathInk.nesting(of: build(#"\operatorname{\frac{\frac{a}{b}}{c}}"#), limit: 10), 2,
                             "the list walks see the name")
        // A name that draws nothing is no name: an error (`MTMathListBuilder.drawsNothing`; else
        // `\operatorname{\,}` typeset at width 0, and `{\ }` and `{\color{red}{}}` were accepted).
        // Before v1.17 `{\,}`, `{\color{red}{}}` and `{\colorbox{red}{\ }}` were errors too, and `{\ }` a blank
        // operator 6.64 pt wide. A space beside a letter, and a colour around one, are kept.
        for latex in [#"\operatorname{}"#, #"\operatorname{\,}"#, #"\operatorname{\quad}"#, #"\operatorname*{\;}_{n}"#,
                      #"\operatorname{\ }"#, #"\operatorname{\color{red}{}}"#, #"\operatorname{\colorbox{red}{\ }}"#,
                      #"\operatorname{\color{red}{\,\ }}"#] {
            var error: NSError?
            XCTAssertNil(MTMathListBuilder.build(fromString: latex, error: &error), "\(latex): no name")
            XCTAssertNotNil(error, "\(latex): an error")
        }
        XCTAssertEqual(drawn(#"\operatorname{\,x}"#), "x", "the control: a space beside a letter")
        XCTAssertEqual(drawn(#"\operatorname{\color{red}{a}}"#), "a", "the control: a colour around a letter")
        XCTAssertEqual(drawn(#"\operatorname{\colorbox{red}{a}}"#), "a", "the control: a box around a letter")
    }

    /// A letter that came as a character is written back as that character:
    /// a pasted ï stays ï. Written as `\ddot{i}` it read back as a
    /// time derivative that keeps the i's dot (testATypedAccentDrawsIAndJAsTyped):
    /// drawn differently. Composed (NFC) where Unicode has the letter; a
    /// letter with marks of no precomposed form stays the letter and its
    /// marks; an accent typed as a command stays the command.
    func testALetterThatCameAsACharacterIsWrittenBackAsIt() {
        for (latex, written) in [("\u{00EF}", "\u{00EF}"), ("i\u{0308}", "\u{00EF}"), ("\u{00E9}^{2}", "\u{00E9}^{2}"),
                                 ("\\mathbf{\u{00E9}}", "\\mathbf{\u{00E9}}"), ("x\u{0302}", "x\u{0302}"),
                                 ("x\u{0302}\u{0307}", "x\u{0302}\u{0307}"), ("\u{017C}", "\u{017C}"),
                                 (#"\ddot{i}"#, #"\ddot{i}"#), (#"\hat{x}"#, #"\hat{x}"#), ("\\hat{\u{00E9}}", "\\hat{\u{00E9}}")] {
            guard let list = build(latex) else { continue }
            let string = MTMathListBuilder.mathListToString(list)
            XCTAssertEqual(string, written, "\(latex)")
            guard let again = build(string),
                  let a = MTTypesetter.createLineForMathList(list, font: font, style: .display),
                  let b = MTTypesetter.createLineForMathList(again, font: font, style: .display) else { continue }
            XCTAssertEqual(Self.text(of: b), Self.text(of: a), "\(latex): the round trip draws the same letter")
            XCTAssertEqual(Self.all(MTAccentDisplay.self, in: b).count, Self.all(MTAccentDisplay.self, in: a).count,
                           "\(latex): and the same accents")
            XCTAssertEqual(MTMathListBuilder.mathListToString(again), string, "\(latex): stable")
        }
    }

    /// In styled text a marked letter is the STYLED letter under its mark
    /// (earlier `\textbf{café}` drew a regular upright é among
    /// bold letters, and `\textit{Größe}`, `\textsf`, `\texttt`,
    /// `\text{\textbf{é}}` the same); the cluster whole only in roman text.
    /// The ß of Größe, which no mark builds, is made italic
    /// (testAMadeLetterIsTheFontsBoldAndItalic).
    func testAMarkedLetterInStyledTextIsTheStyledLetterUnderItsMark() {
        func typeset(_ latex: String) -> MTMathListDisplay? {
            build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: font, style: .display) }
        }
        func raw(_ display: MTDisplay?) -> String {
            Self.all(MTCTLineDisplay.self, in: display).compactMap { $0.attributedString?.string }.joined()
        }
        for (latex, letter) in [(#"\textbf{café}"#, "\u{1D41E}"), (#"\textit{Größe}"#, "\u{1D45C}"),
                                (#"\textsf{café}"#, "\u{1D5BE}"), (#"\texttt{café}"#, "\u{1D68E}"),
                                (#"\text{\textbf{é}}"#, "\u{1D41E}"), (#"\textit{\textbf{é}}"#, "\u{1D41E}")] {
            let accents = Self.all(MTAccentDisplay.self, in: typeset(latex))
            XCTAssertEqual(accents.map { raw($0.accentee) }, [letter], "\(latex): the styled letter under the mark")
        }
        XCTAssertEqual(Self.all(MTMadeGlyphDisplay.self, in: typeset(#"\textit{Größe}"#)).map(\.letter), ["ß"], "ß made italic")
        for latex in [#"\text{café}"#, #"\textrm{café}"#] {
            XCTAssertEqual(raw(typeset(latex)), "café", "\(latex): roman text keeps the font's é (the control)")
            XCTAssertTrue(Self.all(MTAccentDisplay.self, in: typeset(latex)).isEmpty, latex)
        }
    }

    /// A styled word is ONE design (in `\textbf{źdźbło}`
    /// the ź and ł read as another font beside the bold letters; both were
    /// the font's regular upright letters). A letter the style has under
    /// accents above it is the STYLED letter under the font's accents (rule
    /// 1); one it has not (ł ą ę ø ß æ) is the font's own letter made to the
    /// style (rule 2, `testAMadeLetterIsTheFontsBoldAndItalic`); upright text
    /// keeps the font's own letters (the control).
    func testAStyledWordIsOneDesign() {
        func styled(_ letter: Character, _ style: MTFontStyle) -> String {
            String(UnicodeScalar(styleCharacter(letter, fontStyle: style))!)
        }
        func raw(_ display: MTDisplay?) -> String {
            Self.all(MTCTLineDisplay.self, in: display).compactMap { $0.attributedString?.string }.joined()
        }
        func typeset(_ latex: String, _ mathFont: MathFont = .latinModernFont, size: CGFloat = 20) -> MTMathListDisplay? {
            build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: mathFont.mtfont(size: size), style: .display) }
        }
        // Rule 1: the styled z under the acute, in every style that has a z.
        for (latex, style) in [(#"\textbf{ź}"#, MTFontStyle.bold), (#"\mathbf{ź}"#, .bold), (#"\textit{ź}"#, .italic),
                               (#"\bm{ź}"#, .boldItalic), ("ź", .defaultStyle), (#"\textsf{ź}"#, .sansSerif),
                               (#"\texttt{ź}"#, .typewriter), (#"\textbf{Ź}"#, .bold)] {
            let accents = Self.all(MTAccentDisplay.self, in: typeset(latex))
            XCTAssertEqual(accents.count, 1, "\(latex): one accent")
            let base: Character = latex.contains("Ź") ? "Z" : "z"
            XCTAssertEqual(accents.first.map { raw($0.accentee) }, styled(base, style), "\(latex): the styled \(base)")
        }
        let word = typeset(#"\textbf{źdźbło}"#)
        XCTAssertEqual(raw(word), [styled("z", .bold), styled("d", .bold), styled("z", .bold), styled("b", .bold),
                                   styled("o", .bold)].joined(), "every letter of the word bold")
        XCTAssertEqual(Self.all(MTMadeGlyphDisplay.self, in: word).map(\.letter), ["ł"], "ł made bold")
        // A capital's accent clears it: blank rows between the mark and the letter (0.01 em each).
        for mathFont in [MathFont.latinModernFont, .termesFont, .xitsFont] {
            for latex in [#"\textbf{Ź}"#, #"\textbf{Ó}"#, #"\textit{Ź}"#, #"\bm{Ś}"#, #"\mathbf{Ż}"#, #"\textsf{Ń}"#, "Ć"] {
                guard let display = typeset(latex, mathFont, size: 50) else { XCTFail(latex); continue }
                XCTAssertGreaterThanOrEqual(Self.blankRowsUnderTheMark(display), 3, "\(mathFont.rawValue) \(latex)")
            }
        }
        // The control: upright text is the font's own letters, whole, unchanged.
        for mathFont in [MathFont.latinModernFont, .termesFont] {
            let text = typeset(#"\text{żółć}"#, mathFont)
            XCTAssertEqual(raw(text), "żółć", mathFont.rawValue)
            XCTAssertTrue(Self.all(MTAccentDisplay.self, in: text).isEmpty && Self.all(MTMadeGlyphDisplay.self, in: text).isEmpty,
                          "\(mathFont.rawValue): drawn whole")
        }
        // A style the font has no letter of: Latin Modern has no script o (U+2134), the math o as
        // every other lowercase \mathcal letter, never another font's.
        XCTAssertEqual(raw(typeset(#"\mathcal{o}"#)), styled("o", .defaultStyle))
        XCTAssertEqual(raw(typeset(#"\mathcal{e}\mathcal{g}"#)), styled("e", .defaultStyle) + styled("g", .defaultStyle))
        // The input list is never changed and the round trip draws the same (constraint 29).
        for latex in [#"\textbf{źdźbło}"#, #"\textit{źdźbło łąka}"#, "zażółć", #"\mathcal{o}"#, #"\textsf{żółć}"#,
                      #"\mathbf{ł}+\hat{ł}^{2}"#] {
            guard let list = build(latex) else { continue }
            let written = MTMathListBuilder.mathListToString(list)
            let first = typeset(latex).map { Self.text(of: $0) }
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .display)
            _ = MTTypesetter.createLineForMathList(list, font: font, style: .text)
            XCTAssertEqual(MTMathListBuilder.mathListToString(list), written, "\(latex): the list as typed")
            XCTAssertEqual(drawn(written), first, "\(latex): the round trip draws the same")
        }
    }

    /// Rule 3: never a glyph of another font while the formula's font holds
    /// the letter in any form (its own letter, or its base and every mark)
    /// — in every style, in an operator's name and all twelve fonts. Before: in a styled word the
    /// font's regular letter, or Helvetica's / Times New Roman's where the
    /// font has no precomposed letter (KpMath, Euler, Noto Sans, Lete Sans,
    /// Asana). What no form of a font holds (đ in Latin Modern, ł in KpMath)
    /// is the system's fallback; so is a styled alphabet the font lacks as a
    /// whole (`testAStyledAlphabetTheFontLacksIsLeftToTheFallback`).
    func testAFontThatHoldsALetterDrawsIt() {
        let letters = "ąćęłńóśźżĄĆĘŁŃÓŚŹŻéüöñčřğøßæđ"
        let styles = [#"\textbf{%@}"#, #"\textit{%@}"#, #"\text{%@}"#, #"\mathbf{%@}"#, #"\bm{%@}"#, "%@",
                      #"\textsf{%@}"#, #"\texttt{%@}"#, #"\mathrm{%@}"#,
                      #"\operatorname{%@}"#, #"\operatorname{a%@b}"#, #"\operatorname*{%@}_{n}"#]
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            guard let ctFont = font.ctFont else { XCTFail(mathFont.rawValue); continue }
            let own = CTFontCopyPostScriptName(ctFont) as String
            func holds(_ scalars: String.UnicodeScalarView) -> Bool {
                scalars.allSatisfy { scalar in
                    let utf16 = Array(String(scalar).utf16)
                    var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
                    return CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count) && glyphs[0] != 0
                }
            }
            func otherFonts(_ latex: String) -> Set<String> {
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { return ["none"] }
                var names = Set<String>()
                for line in Self.all(MTCTLineDisplay.self, in: display) {
                    for run in (line.line.map { CTLineGetGlyphRuns($0) as? [CTRun] ?? [] } ?? []) {
                        let attributes = CTRunGetAttributes(run) as NSDictionary
                        if let runFont = attributes[kCTFontAttributeName] {
                            names.insert(CTFontCopyPostScriptName(runFont as! CTFont) as String)
                        }
                    }
                }
                for glyph in Self.all(MTGlyphDisplay.self, in: display) {
                    if let glyphFont = glyph.font?.ctFont { names.insert(CTFontCopyPostScriptName(glyphFont) as String) }
                }
                names.remove(own)
                return names
            }
            func holdsStyled(_ base: Unicode.Scalar, _ kind: MTFontStyle) -> Bool {
                holds(String(UnicodeScalar(styleCharacter(Character(base), fontStyle: kind))!).unicodeScalars)
            }
            for letter in letters {
                let whole = String(letter).precomposedStringWithCanonicalMapping.unicodeScalars
                let parts = String(letter).decomposedStringWithCanonicalMapping.unicodeScalars
                guard holds(whole) || (parts.count > 1 && holds(parts)) else { continue }  // no form: the fallback's
                for style in styles {
                    // A base letter of a styled alphabet the font lacks as a whole is the fallback's
                    // (testAStyledAlphabetTheFontLacksIsLeftToTheFallback).
                    let kind: MTFontStyle? = style.hasPrefix(#"\textsf"#) ? .sansSerif : style.hasPrefix(#"\texttt"#) ? .typewriter : nil
                    if let kind, let base = parts.first, base.isASCII, !holdsStyled(base, kind) { continue }
                    let latex = String(format: style, String(letter))
                    XCTAssertEqual(otherFonts(latex), [], "\(mathFont.rawValue) \(latex)")
                }
            }
        }
    }

    /// Rule 2: a letter its style has no form of and cannot build from one
    /// with accents above (ł ą ę ø ß æ) is the font's own letter MADE to the
    /// style, one outline filled and stroked (window and paper alike, vector
    /// on paper): bold as heavy as the font's bold — its stem the bold l's,
    /// on the baseline and as tall as the regular letter, its advance the
    /// regular one widened by the stroke; italic leaning as the font's
    /// italic l; bold italic both. Its box is its ink. Every font that holds ł.
    func testAMadeLetterIsTheFontsBoldAndItalic() throws {
        // Where a path (filled, and stroked when bold) has ink along the row at y: the first run.
        func firstRun(_ fill: CGPath, _ stroke: CGPath?, atY y: CGFloat) -> (start: CGFloat, width: CGFloat)? {
            let box = fill.boundingBoxOfPath.union(stroke?.boundingBoxOfPath ?? .null)
            var start: CGFloat?
            var x = box.minX.rounded(.down)
            while x <= box.maxX + 1 {
                let point = CGPoint(x: x, y: y)
                let inside = fill.contains(point) || (stroke?.contains(point) ?? false)
                if inside, start == nil { start = x }
                if !inside, let begun = start { return (begun, x - begun) }
                x += 0.25
            }
            return nil
        }
        func outline(_ scalar: UInt32, _ ctFont: CTFont) -> CGPath? {
            let utf16 = Array(String(UnicodeScalar(scalar)!).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return nil }
            return CTFontCreatePathForGlyph(ctFont, glyphs[0], nil)
        }
        func advance(_ scalar: UInt32, _ ctFont: CTFont) -> CGFloat {
            let utf16 = Array(String(UnicodeScalar(scalar)!).utf16)
            var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
            guard CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count) else { return 0 }
            var size = CGSize.zero
            CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &size, 1)
            return size.width
        }
        /// The tangent of the lean of a stem's left edge between 25 % and 60 % of its height.
        func lean(_ fill: CGPath, _ stroke: CGPath?) -> CGFloat? {
            let height = fill.boundingBoxOfPath.maxY
            guard let low = firstRun(fill, stroke, atY: height * 0.25), let high = firstRun(fill, stroke, atY: height * 0.6)
            else { return nil }
            return (high.start - low.start) / (height * 0.35)
        }
        let size: CGFloat = 100
        var fontsWithŁ = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: size)
            let ctFont = try XCTUnwrap(font.ctFont)
            guard let regularŁ = outline(0x142, ctFont), let regularL = outline(0x6C, ctFont),
                  let boldL = outline(0x1D425, ctFont), let italicL = outline(0x1D459, ctFont) else { continue }
            fontsWithŁ += 1
            func made(_ latex: String) -> MTMadeGlyphDisplay? {
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { return nil }
                let made = Self.all(MTMadeGlyphDisplay.self, in: display)
                XCTAssertEqual(made.count, 1, "\(mathFont.rawValue) \(latex): one made letter")
                return made.first
            }
            let name = mathFont.rawValue
            // Bold: the stem of the bold l, above the bar (80 % of the height), as tall, as wide.
            let row = regularŁ.boundingBoxOfPath.maxY * 0.8
            for latex in [#"\textbf{ł}"#, #"\mathbf{ł}"#] {
                let bold = try XCTUnwrap(made(latex), "\(name) \(latex)")
                XCTAssertEqual(bold.letter, "ł")
                let stroke = bold.outline.copy(strokingWithWidth: bold.stroke, lineCap: .butt, lineJoin: MTMadeGlyphDisplay.lineJoin,
                                               miterLimit: MTMadeGlyphDisplay.miterLimit)
                let stem = try XCTUnwrap(firstRun(bold.outline, stroke, atY: row)?.width, "\(name) \(latex) stem")
                let boldStem = try XCTUnwrap(firstRun(boldL, nil, atY: boldL.boundingBoxOfPath.maxY * 0.8)?.width)
                let regularStem = try XCTUnwrap(firstRun(regularL, nil, atY: regularL.boundingBoxOfPath.maxY * 0.8)?.width)
                XCTAssertGreaterThan(boldStem - regularStem, size * 0.02, "\(name): the font's bold is heavier")
                XCTAssertEqual(stem, boldStem, accuracy: size * 0.008, "\(name) \(latex): the bold l's stem")
                // The stroke's flat edge on the baseline and at the regular top; a sharp corner of the
                // stroke may stand past it by at most half the stroke (the box: testAMadeLettersInkBoxHoldsWhatItDraws).
                let outline = bold.outline.boundingBoxOfPath
                XCTAssertEqual(outline.minY - bold.stroke / 2, regularŁ.boundingBoxOfPath.minY, accuracy: size * 0.002,
                               "\(name): on the baseline")
                XCTAssertEqual(outline.maxY + bold.stroke / 2, regularŁ.boundingBoxOfPath.maxY, accuracy: size * 0.002,
                               "\(name): as tall")
                XCTAssertGreaterThanOrEqual(bold.inkBox.minY, outline.minY - bold.stroke, "\(name): no corner far below")
                XCTAssertLessThanOrEqual(bold.inkBox.maxY, outline.maxY + bold.stroke, "\(name): no corner far above")
                // Widened by the stroke, or to its ink where a corner of the stroke reaches past (the rule
                // of the engine's text runs: the box holds the ink).
                XCTAssertEqual(bold.width, max(advance(0x142, ctFont) + bold.stroke, bold.inkBox.maxX), accuracy: 0.001,
                               "\(name): widened by the stroke")
                XCTAssertLessThan(bold.width - advance(0x142, ctFont) - bold.stroke, bold.stroke, "\(name): by a corner at most")
                XCTAssertEqual(bold.stroke, boldStem - regularStem, accuracy: size * 0.008, "\(name): the stroke is the stem difference")
            }
            // Italic: leaning as the font's italic l, not heavier; bold italic: both.
            let italicLean = try XCTUnwrap(lean(italicL, nil))
            for (latex, isBold) in [(#"\textit{ł}"#, false), ("ł", false), (#"\bm{ł}"#, true)] {
                let italic = try XCTUnwrap(made(latex), "\(name) \(latex)")
                XCTAssertEqual(italic.stroke > 0, isBold, "\(name) \(latex)")
                let stroke = isBold ? italic.outline.copy(strokingWithWidth: italic.stroke, lineCap: .butt,
                                                          lineJoin: MTMadeGlyphDisplay.lineJoin,
                                                          miterLimit: MTMadeGlyphDisplay.miterLimit) : nil
                let leaning = try XCTUnwrap(lean(italic.outline, stroke), "\(name) \(latex)")
                XCTAssertEqual(atan(leaning) * 180 / .pi, atan(italicLean) * 180 / .pi, accuracy: 1.5,
                               "\(name) \(latex): the italic l's slant")
                // As wide as the regular advance, or as its ink and the air the real italic l keeps after
                // its ink (testAMadeItalicLetterStandsAsTheRealItalicL).
                if !isBold {
                    XCTAssertEqual(italic.width, max(advance(0x142, ctFont), italic.inkBox.maxX + Self.italicAir(0x1D459, ctFont)),
                                   accuracy: 0.001, "\(name): the advance, or the ink and the italic l's air")
                }
            }
            if mathFont == .latinModernFont {
                XCTAssertGreaterThan(atan(italicLean) * 180 / .pi, 10, "Latin Modern's italic leans")
            }
        }
        XCTAssertGreaterThanOrEqual(fontsWithŁ, 6, "Latin Modern, XITS, Termes, Fira, Libertinus, Garamond hold ł")
        // Its box is its ink: the engine's box holds the drawing, and reaches its top.
        for latex in [#"\textbf{łąka}"#, #"\textit{ł}"#, #"\bm{Ł}"#, "ł^{2}", #"\textbf{ß}"#, #"\textit{ę}"#] {
            let typeset = try XCTUnwrap(MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white), latex)
            XCTAssertNil(Self.inkOutsideImage(typeset), latex)
            let made = Self.all(MTMadeGlyphDisplay.self, in: typeset.display)
            XCTAssertFalse(made.isEmpty, "\(latex): made")
        }
        let single = try XCTUnwrap(build(#"\textbf{ł}"#).flatMap {
            MTTypesetter.createLineForMathList($0, font: font, style: .display) })
        let letter = try XCTUnwrap(Self.all(MTMadeGlyphDisplay.self, in: single).first)
        XCTAssertEqual(single.ascent, letter.inkBox.maxY, accuracy: 0.01, "the box's top is the ink's")
        XCTAssertEqual(MathFormula.drawnBox(of: single).height, single.ascent + single.descent, accuracy: 0.01,
                       "nothing drawn outside the box")
        // Upright styles have no made form: the font's own letter.
        for latex in [#"\text{ł}"#, #"\mathrm{ł}"#, #"\textsf{ł}"#, #"\texttt{ł}"#] {
            XCTAssertEqual(drawn(latex), "ł", latex)
            let display = build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: font, style: .display) }
            XCTAssertTrue(Self.all(MTMadeGlyphDisplay.self, in: display).isEmpty, "\(latex): the font's own ł")
        }
    }

    /// A letter with its mark that came as a CHARACTER (a pasted í ï î ì ĩ ĵ,
    /// precomposed or decomposed) follows Unicode's soft-dotted rule in
    /// EVERY style: its i or j has no dot of its own under the mark, as text
    /// shows it (`\textbf{naïve}` drew three dots). The default,
    /// italic and script styles draw the font's italic ı / ȷ, roman its
    /// upright one (roman text keeps the font's own precomposed letter where
    /// it has one). Every other style — bold, bold italic, sans serif,
    /// typewriter, double-struck, fraktur: Unicode has no dotless letter in
    /// them — draws ITS OWN i or j without the dot (`MTMadeGlyphDisplay`
    /// `withoutDot`, never stroked) wherever the dot stands apart from the
    /// stem (`dotApart`, read from pixels: every letter of the twelve fonts and
    /// of the fallback font), else what it drew before (bold the ı made bold,
    /// the others the upright ı). Before: the plain
    /// serif ı stood for sans serif, typewriter, double-struck and fraktur, a
    /// stroked ı for bold. So does a style whose dotless letter the font
    /// lacks (Asana Math's roman ȷ): its own j cut. Never a missing glyph; a
    /// capital İ keeps its I. Typed accents draw the letter as typed:
    /// `testATypedAccentDrawsIAndJAsTyped`; the cut's ink and mark:
    /// `testACharactersMarkOverAStyledIOrJLeavesTheStylesOwnLetterWithoutItsDot`.
    /// All twelve fonts.
    func testACharactersMarkLeavesNoDotInAnyStyle() {
        let italic: [Character: UInt32] = ["i": 0x1D6A4, "j": 0x1D6A5]
        let upright: [Character: UInt32] = ["i": 0x131, "j": 0x237]
        // The style's command, its own dotless letters (nil: the style's letter cut), its style.
        let styles: [(String, [Character: UInt32]?, MTFontStyle)] = [
            ("%@", italic, .defaultStyle), (#"\textit{%@}"#, italic, .italic), (#"\mathit{%@}"#, italic, .italic),
            (#"\textbf{%@}"#, nil, .bold), (#"\mathbf{%@}"#, nil, .bold), (#"\bm{%@}"#, nil, .boldItalic),
            (#"\textsf{%@}"#, nil, .sansSerif), (#"\texttt{%@}"#, nil, .typewriter), (#"\mathsf{%@}"#, nil, .sansSerif),
            (#"\mathtt{%@}"#, nil, .typewriter), (#"\mathbb{%@}"#, nil, .blackboard), (#"\mathfrak{%@}"#, nil, .fraktur),
            (#"\mathcal{%@}"#, italic, .caligraphic), (#"\mathrm{%@}"#, upright, .roman), (#"\text{%@}"#, upright, .roman)]
        let letters = ["\u{00ED}", "\u{00EF}", "\u{00EE}", "\u{00EC}", "\u{0129}", "\u{0135}", "i\u{0308}", "j\u{030C}"]
        var dotless = 0, cut = 0
        var apart: [String: Bool] = [:]
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            guard let ctFont = font.ctFont else { XCTFail(mathFont.rawValue); continue }
            /// Whether the style's letter has its dot apart, read once per font and letter.
            func hasDotApart(_ letter: String) -> Bool {
                let key = "\(mathFont.rawValue) \(letter)"
                if let known = apart[key] { return known }
                let found = Self.dotApart(letter, ctFont) != nil
                apart[key] = found
                return found
            }
            for (style, forms, kind) in styles {
                for letter in letters {
                    let latex = String(format: style, letter)
                    let label = "\(mathFont.rawValue) \(latex)"
                    guard let list = build(latex),
                          let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { continue }
                    XCTAssertFalse(Self.all(MTGlyphDisplay.self, in: display).contains { $0.glyph == 0 }, "\(label): no missing glyph")
                    let accents = Self.all(MTAccentDisplay.self, in: display)
                    let base: Character = letter.decomposedStringWithCanonicalMapping.unicodeScalars.first == "j" ? "j" : "i"
                    if accents.isEmpty {
                        // Roman text drew the font's own letter whole (it has no dot of its own).
                        XCTAssertTrue(style == #"\mathrm{%@}"# || style == #"\text{%@}"#, "\(label): an accent")
                        XCTAssertEqual(Self.text(of: display), letter.precomposedStringWithCanonicalMapping, label)
                        continue
                    }
                    let madeLetters = Self.all(MTMadeGlyphDisplay.self, in: accents.first?.accentee)
                    let styled = String(UnicodeScalar(styleCharacter(base, fontStyle: kind))!)
                    if let form = forms?[base], Self.holds(form, ctFont) {
                        XCTAssertTrue(madeLetters.isEmpty, label)
                        XCTAssertEqual(Self.text(of: accents.first?.accentee), String(UnicodeScalar(form)!),
                                       "\(label): the font's dotless letter")
                    } else if hasDotApart(styled) {
                        XCTAssertEqual(madeLetters.map(\.letter), [styled], "\(label): the style's own letter")
                        XCTAssertEqual(madeLetters.map(\.withoutDot), [true], "\(label): without its dot")
                        XCTAssertEqual(madeLetters.first?.stroke, 0, "\(label): its own weight, never stroked")
                        cut += 1
                    } else {
                        XCTAssertFalse(madeLetters.contains(where: \.withoutDot), "\(label): no cut where the dot is not apart")
                    }
                    dotless += 1
                }
            }
            // A capital İ keeps its I under the dot, in every style.
            for (style, styleKind) in [("%@", MTFontStyle.defaultStyle), (#"\textbf{%@}"#, .bold), (#"\textsf{%@}"#, .sansSerif),
                                       (#"\bm{%@}"#, .boldItalic)] {
                let latex = String(format: style, "\u{0130}")
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display),
                      let accent = Self.all(MTAccentDisplay.self, in: display).first else { continue }
                let capital = Self.plain(String(UnicodeScalar(styleCharacter("I", fontStyle: styleKind))!))
                XCTAssertEqual(Self.text(of: accent.accentee), capital, "\(mathFont.rawValue) \(latex): the I kept")
            }
        }
        XCTAssertGreaterThan(dotless, 12 * 12 * letters.count / 2, "dotless letters checked")
        XCTAssertGreaterThan(cut, 12 * 9 * letters.count / 2, "styled letters cut checked")
    }

    /// A character's mark over a styled i or j (`\mathbf{í}`, `\textsf{naïve}`,
    /// `\mathbb{ĵ}`) stands over the style's OWN letter without its dot
    /// (`MTTypesetter.dotCutLetter` → `MTMadeGlyphDisplay.Shape.withoutDot`).
    /// The letter has no ink where the dotted letter's
    /// dot is, and none above the x-height but its stem's own overshoot
    /// (fraktur's stem rises 0.044 em above it in Latin Modern, in the dotted
    /// letter too); from the dot down its ink IS the dotted letter's, pixel
    /// for pixel at 8× (the stem, the serifs, the double-struck stroke). The
    /// mark is centred where a typed accent over the dotted letter is (within
    /// 0.1 pt) and stands at the dotless letter's height, as over the roman ı,
    /// never on the removed dot. The default, italic, script and roman styles
    /// draw the font's own dotless letters: no ink where the dot was either.
    /// Latin Modern 20 pt, every style, í ï ĵ, the text commands too.
    func testACharactersMarkOverAStyledIOrJLeavesTheStylesOwnLetterWithoutItsDot() {
        let size: CGFloat = 20, scale: CGFloat = 8
        let font = MathFont.latinModernFont.mtfont(size: size)
        guard let ctFont = font.ctFont else { return XCTFail("Latin Modern") }
        func typeset(_ latex: String) -> MTMathListDisplay? {
            build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: font, style: .display) }
        }
        // The command, its style, and for a style cut: the math command a typed accent is compared in.
        let styles: [(String, MTFontStyle, String?)] = [
            (#"\mathbf{%@}"#, .bold, #"\mathbf{%@}"#), (#"\textbf{%@}"#, .bold, #"\mathbf{%@}"#),
            (#"\bm{%@}"#, .boldItalic, #"\bm{%@}"#), (#"\mathsf{%@}"#, .sansSerif, #"\mathsf{%@}"#),
            (#"\textsf{%@}"#, .sansSerif, #"\mathsf{%@}"#), (#"\mathtt{%@}"#, .typewriter, #"\mathtt{%@}"#),
            (#"\texttt{%@}"#, .typewriter, #"\mathtt{%@}"#), (#"\mathbb{%@}"#, .blackboard, #"\mathbb{%@}"#),
            (#"\mathfrak{%@}"#, .fraktur, #"\mathfrak{%@}"#),
            ("%@", .defaultStyle, nil), (#"\textit{%@}"#, .italic, nil), (#"\mathit{%@}"#, .italic, nil),
            (#"\mathcal{%@}"#, .caligraphic, nil), (#"\mathrm{%@}"#, .roman, nil)]
        // The character, its letter, the accent its mark is.
        let letters: [(String, Character, String)] = [("\u{00ED}", "i", #"\acute"#), ("\u{00EF}", "i", #"\ddot"#),
                                                      ("\u{0135}", "j", #"\hat"#)]
        var cut = 0
        for (style, kind, typedIn) in styles {
            for (character, base, accent) in letters {
                let latex = String(format: style, character)
                let styled = String(UnicodeScalar(styleCharacter(base, fontStyle: kind))!)
                guard let display = typeset(latex), let dotted = Self.dotApart(styled, ctFont),
                      let letter = Self.drawnLetter(under: display) else { XCTFail(latex); continue }
                let drawn = Self.raster(display, aroundLetterAt: letter.origin, size: size, scale: scale, marks: false)
                // No ink where the dot is.
                let onDot = dotted.dotRows.reduce(0) { $0 + drawn.row($1).filter { $0 > 0 }.count }
                XCTAssertEqual(onDot, 0, "\(latex): no ink where \(styled)'s dot is")
                // Nothing above the x-height but the stem's own overshoot.
                if let top = (0..<drawn.height).first(where: drawn.inked) {
                    XCTAssertLessThanOrEqual(drawn.top(of: top) - letter.origin.y, CTFontGetXHeight(ctFont) + 0.05 * size,
                                             "\(latex): nothing above the x-height")
                }
                guard let typedIn else { continue }
                // The style's own letter: from the dot down, the dotted letter's ink pixel for pixel.
                XCTAssertEqual((letter.display as? MTMadeGlyphDisplay)?.withoutDot, true, "\(latex): cut")
                let reference = GlyphRaster(area: drawn.area, scale: scale) { context in
                    context.translateBy(x: letter.origin.x, y: letter.origin.y)
                    context.addPath(dotted.path)
                    context.fillPath()
                }
                var differing = 0
                for row in (dotted.dotRows.upperBound + 1)..<drawn.height where drawn.row(row) != reference.row(row) {
                    differing += zip(drawn.row(row), reference.row(row)).filter { $0 != $1 }.count
                }
                XCTAssertEqual(differing, 0, "\(latex): the stem is \(styled)'s, pixel for pixel")
                // The mark: on the dotted letter's axis, at the dotless letter's height.
                let typed = String(format: typedIn, "\(accent){\(base)}")
                guard let mark = Self.markPoint(in: display), let typedMark = typeset(typed).flatMap(Self.markPoint(in:)),
                      let romanMark = typeset("\\mathrm{\(character)}").flatMap(Self.markPoint(in:)) else {
                    XCTFail("\(latex): a mark"); continue
                }
                XCTAssertEqual(mark.x, typedMark.x, accuracy: 0.1, "\(latex): the mark centred as over \(typed)")
                XCTAssertEqual(mark.y, romanMark.y, accuracy: 0.05 * size, "\(latex): the mark at the dotless letter's height")
                XCTAssertGreaterThan(typedMark.y - mark.y, 0.1 * size, "\(latex): not on the removed dot")
                cut += 1
            }
        }
        XCTAssertEqual(cut, 9 * 3, "every style cut")
    }

    /// Which styled i / j lose their dot by the cut, in all twelve fonts
    /// (bold, bold italic, sans serif, typewriter, double-struck, fraktur ×
    /// í, ĵ): wherever the dot stands apart in the letter as text draws it
    /// (`dotApart`: the font's own glyph, else the fallback font's, which
    /// draws KpMath's double-struck and Fira's sans serif and fraktur), the
    /// style's letter is drawn without it — no ink where the dot was, the
    /// rest the dotted letter's ink pixel for pixel (within one level of
    /// coverage), the mark where a typed accent over the dotted letter is
    /// (0.1 pt); elsewhere the letter drawn
    /// before (the ı made bold, the upright ı). Every letter of the fonts'
    /// own alphabets has its dot apart (208 glyphs measured).
    func testAStyledIOrJIsCutWhereItsDotStandsApartInEveryFont() {
        let size: CGFloat = 20, scale: CGFloat = 8
        let styles: [(String, MTFontStyle)] = [(#"\mathbf{%@}"#, .bold), (#"\bm{%@}"#, .boldItalic), (#"\mathsf{%@}"#, .sansSerif),
                                               (#"\mathtt{%@}"#, .typewriter), (#"\mathbb{%@}"#, .blackboard),
                                               (#"\mathfrak{%@}"#, .fraktur)]
        var cut = 0, byFallback = 0, kept = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: size)
            guard let ctFont = font.ctFont else { XCTFail(mathFont.rawValue); continue }
            let fontName = CTFontCopyPostScriptName(ctFont) as String
            func typeset(_ latex: String) -> MTMathListDisplay? {
                build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: font, style: .display) }
            }
            for (style, kind) in styles {
                for (character, base, accent) in [("\u{00ED}", Character("i"), #"\acute"#), ("\u{0135}", "j", #"\hat"#)] {
                    let latex = String(format: style, character), label = "\(mathFont.rawValue) \(String(format: style, character))"
                    let styled = String(UnicodeScalar(styleCharacter(base, fontStyle: kind))!)
                    guard let display = typeset(latex), let letter = Self.drawnLetter(under: display) else { XCTFail(label); continue }
                    let made = letter.display as? MTMadeGlyphDisplay
                    guard let dotted = Self.dotApart(styled, ctFont) else {
                        XCTAssertNotEqual(made?.withoutDot, true, "\(label): no cut where the dot is not apart")
                        kept += 1
                        continue
                    }
                    let ownGlyph = CTFontCopyPostScriptName(dotted.font) as String == fontName
                    XCTAssertEqual(made?.letter, styled, "\(label): the style's own letter")
                    XCTAssertEqual(made?.withoutDot, true, "\(label): cut")
                    let drawn = Self.raster(display, aroundLetterAt: letter.origin, size: size, scale: scale, marks: false)
                    let reference = GlyphRaster(area: drawn.area, scale: scale) { context in
                        context.translateBy(x: letter.origin.x, y: letter.origin.y)
                        context.addPath(dotted.path)
                        context.fillPath()
                    }
                    let onDot = dotted.dotRows.reduce(0) { $0 + drawn.row($1).filter { $0 > 0 }.count }
                    XCTAssertEqual(onDot, 0, "\(label): no ink where the dot is")
                    let stem = (dotted.dotRows.upperBound + 1)..<drawn.height
                    // Within one level of coverage: the rasterizer sums a row's coverage over every contour
                    // of the path, so the stem's top row may round one level apart (1-2 pixels in 5 cells;
                    // Latin Modern exact, above).
                    let apart = stem.flatMap { zip(drawn.row($0), reference.row($0)) }.map { abs(Int($0) - Int($1)) }
                    XCTAssertLessThanOrEqual(apart.max() ?? 0, 1, "\(label): the rest pixel for pixel")
                    let typed = String(format: style, "\(accent){\(base)}")
                    if let mark = Self.markPoint(in: display), let typedMark = typeset(typed).flatMap(Self.markPoint(in:)) {
                        XCTAssertEqual(mark.x, typedMark.x, accuracy: 0.1, "\(label): the mark centred as over \(typed)")
                    } else {
                        XCTFail("\(label): a mark")
                    }
                    if ownGlyph { cut += 1 } else { byFallback += 1 }
                }
            }
            // Every letter of the font's own alphabets has its dot apart.
            for kind in styles.map(\.1) {
                for base: Character in ["i", "j"] {
                    let styled = String(UnicodeScalar(styleCharacter(base, fontStyle: kind))!)
                    guard Self.holds(UnicodeScalar(styled)!.value, ctFont) else { continue }
                    XCTAssertNotNil(Self.dotApart(styled, ctFont), "\(mathFont.rawValue) \(styled): the dot apart")
                }
            }
        }
        XCTAssertEqual(cut + byFallback + kept, 12 * 6 * 2, "every cell")
        XCTAssertGreaterThan(cut, 12 * 6 * 2 * 3 / 4, "the fonts' own letters cut")
    }

    /// A typed accent over a letter the font lacks — drawn by the fallback
    /// font — is centred on the letter's box (`accentAttachment`'s
    /// `glyph != 0` guard): the font has no attachment for a glyph it does
    /// not hold, and the missing glyph's own put Latin Modern's `\hat{đ}` at
    /// 2.80 pt on its 11.12 pt box (5.56 now). The control: a letter
    /// the font holds keeps its own glyph's attachment, off the middle.
    func testATypedAccentOverALetterTheFontLacksIsCentredOnItsBox() {
        var checked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            guard let ctFont = font.ctFont else { XCTFail(mathFont.rawValue); continue }
            for (latex, scalar) in [(#"\hat{đ}"#, UInt32(0x111)), (#"\bar{ħ}"#, 0x127), (#"\tilde{ŧ}"#, 0x167)] {
                guard !Self.holds(scalar, ctFont) else { continue }
                guard let ink = accentInk(latex, font: font), let attachment = ink.attachments.first?.accent,
                      let box = ink.accentees.first else { XCTFail("\(mathFont.rawValue) \(latex)"); continue }
                XCTAssertEqual(attachment, (box.lowerBound + box.upperBound) / 2, accuracy: 0.001,
                               "\(mathFont.rawValue) \(latex): on the letter's middle")
                checked += 1
            }
        }
        let lm = MathFont.latinModernFont.mtfont(size: 20)
        XCTAssertFalse(Self.holds(0x111, lm.ctFont!), "Latin Modern lacks đ")
        XCTAssertGreaterThan(checked, 0, "letters the fonts lack checked")
        guard let ink = accentInk(#"\hat{d}"#, font: lm), let attachment = ink.attachments.first?.accent,
              let own = ink.attachments.first?.letter, let box = ink.accentees.first else { return XCTFail("\\hat{d}") }
        XCTAssertEqual(attachment, own, accuracy: 0.001, "the control: d's own attachment")
        XCTAssertGreaterThan(abs(attachment - (box.lowerBound + box.upperBound) / 2), 0.3, "the control: off the middle")
    }

    /// A letter with more marks than any language puts on one (more than
    /// `MTMathAtomFactory.maximumMarks`, 8) is never taken apart: one ordinary
    /// atom, the cluster drawn whole as text, in math and in `\textbf`,
    /// `\textit`, `\textsf` (there the typesetter built one nested
    /// accent per mark after the parser's depth limit had passed the letter
    /// — 1000 marks 0.28 s a typeset, growing with the square; 4000 a crash).
    /// Exactly 8 marks are still 8 accents, 9 are one atom. The typeset costs
    /// in proportion to the marks (`CostScaling` 100 → 800, the parse not
    /// measured), marks of one class and of mixed classes, whose canonical
    /// reordering costs the square of the run (never done on such a letter:
    /// `exceedsMarkLimit`). The letter and every mark are drawn; an ASCII
    /// letter with marks was dropped before v1.17.
    func testALetterWithMoreMarksThanALanguageUsesIsDrawnWholeAtLinearCost() {
        let lm = font
        func marks(_ count: Int, mixed: Bool) -> String {
            String(String.UnicodeScalarView((0..<count).map { mixed && $0 % 2 == 1 ? "\u{0316}" : "\u{0301}" }))
        }
        func accentDepth(_ display: MTDisplay?) -> Int {
            if let accent = display as? MTAccentDisplay { return 1 + accentDepth(accent.accentee) }
            return (display as? MTMathListDisplay)?.subDisplays.map(accentDepth).max() ?? 0
        }
        let commands = [#"\textbf{%@}"#, #"\textit{%@}"#, #"\textsf{%@}"#, "{%@}"]
        for command in commands {
            for count in [100, 200, 300, 400, 800] {
                for mixed in [false, true] {
                    let label = "\(command) x + \(count)\(mixed ? " mixed" : "") marks"
                    guard let list = build(String(format: command, "x" + marks(count, mixed: mixed))),
                          let display = MTTypesetter.createLineForMathList(list, font: lm, style: .display) else {
                        XCTFail(label); continue
                    }
                    XCTAssertLessThanOrEqual(accentDepth(display), MTMathAtomFactory.maximumMarks, "\(label): accent depth")
                    let drawn = Self.all(MTCTLineDisplay.self, in: display)
                        .flatMap { Array(($0.attributedString?.string ?? "").unicodeScalars) }
                    XCTAssertEqual(drawn.first, "x", "\(label): the letter drawn")
                    XCTAssertEqual(drawn.filter { $0.properties.generalCategory == .nonspacingMark }.count, count,
                                   "\(label): every mark drawn")
                }
            }
            for (count, depth) in [(8, 8), (9, 0)] {
                let latex = String(format: command, "x" + marks(count, mixed: false))
                let display = build(latex).flatMap { MTTypesetter.createLineForMathList($0, font: lm, style: .display) }
                XCTAssertEqual(accentDepth(display), depth, "\(command) x + \(count) marks: \(depth) accents")
            }
        }
        for command in [#"\textbf{%@}"#, "{%@}"] {
            for mixed in [false, true] {
                let result = CostScaling.compare(small: 100, limit: 24) { n in
                    let list = MTMathListBuilder.build(fromString: String(format: command, "x" + marks(n, mixed: mixed)))
                    return { _ = MTTypesetter.createLineForMathList(list, font: lm, style: .display) }
                }
                XCTAssertLessThanOrEqual(result.ratio, 24, "\(command)\(mixed ? " mixed" : ""): the typeset grows linearly: \(result)")
            }
        }
    }

    /// A long run of marks of mixed kinds on one letter is parsed in
    /// proportion to its length (`CostScaling` 1000 → 8000 marks; before:
    /// 170 ms for 8000, growing with the square). Swift
    /// compares characters by canonical equivalence, which reorders such a
    /// run at the square of its length: the parser compared every character
    /// with the syntax characters, the delimiter detection compared the
    /// formula's first and last. A character with more marks than a letter
    /// carries is read whole before any comparison
    /// (`MTMathListBuilder.buildInternal`), the delimiters are compared by
    /// scalars (`delimits`). What is drawn is what those comparisons led to:
    /// one ordinary atom, the cluster as typed, the letter drawn whole with
    /// every mark. At the start of a formula, inside one, in `\textbf`, after
    /// an unclosed `\[` or `$` (the closing delimiter is looked for at the end).
    func testALongRunOfMixedMarksIsParsedInLinearTime() {
        // Canonical combining classes 240, 230, 220, 1: falling, so canonical order moves almost every mark.
        let kinds: [Unicode.Scalar] = ["\u{0345}", "\u{0301}", "\u{0316}", "\u{0334}"]
        func cluster(_ count: Int) -> String {
            "x" + String(String.UnicodeScalarView((0..<count).map { kinds[$0 % kinds.count] }))
        }
        for command in ["%@", "a%@b", #"\textbf{%@}"#, #"\[%@"#, "$%@"] {
            let result = CostScaling.compare(small: 1000, limit: 24) { n in
                let latex = String(format: command, cluster(n))
                return { _ = MTMathListBuilder.build(fromString: latex) }
            }
            XCTAssertLessThanOrEqual(result.ratio, 24, "\(command): the parse grows linearly: \(result)")
        }
        let typed = cluster(1000)
        for (command, expected) in [("%@", [typed]), ("a%@b", ["a", typed, "b"]), (#"\textbf{%@}"#, [typed])] {
            let latex = String(format: command, typed)
            let nuclei = Self.nuclei(of: build(latex))
            // Scalar for scalar: `==` on such strings is the canonical comparison this test is about.
            XCTAssertEqual(nuclei.map { Array($0.unicodeScalars) }, expected.map { Array($0.unicodeScalars) },
                           "\(command): one atom, the cluster as typed")
            guard let display = build(latex).flatMap({ MTTypesetter.createLineForMathList($0, font: font, style: .display) })
            else { XCTFail(command); continue }
            let drawn = Self.all(MTCTLineDisplay.self, in: display).flatMap { Array(($0.attributedString?.string ?? "").unicodeScalars) }
            XCTAssertEqual(drawn.filter { kinds.contains($0) }.count, 1000, "\(command): every mark drawn")
            XCTAssertTrue(drawn.contains("x"), "\(command): the letter drawn")
        }
    }

    /// A made bold letter's box (`MTMadeGlyphDisplay.inkBox`) holds every
    /// pixel it draws (at 8×, within the one pixel antialiasing adds): the
    /// box is the outline and its stroke with the corners as drawn, and the
    /// corners are mitred only up to `miterLimit`. At the limit of 4 the
    /// acute ends of ł's bar and ø's slash drew spikes up to 0.16 em past a
    /// box padded by half the stroke (Termes `\bm{Ø}`), cut off by the image
    /// the formula is placed in. Every font, 20 and 40 pt, bold,
    /// bold italic and italic.
    func testAMadeLettersInkBoxHoldsWhatItDraws() {
        let scale: CGFloat = 8
        var checked = 0
        for mathFont in MathFont.allCases {
            for size: CGFloat in [20, 40] {
                let font = mathFont.mtfont(size: size)
                for letter in ["ł", "Ł", "ą", "ę", "ø", "ß", "æ"] {
                    for style in [#"\textbf{%@}"#, #"\bm{%@}"#, #"\textit{%@}"#] {
                        let latex = String(format: style, letter)
                        guard let list = build(latex),
                              let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { continue }
                        for made in Self.all(MTMadeGlyphDisplay.self, in: display) {
                            let label = "\(mathFont.rawValue) \(size) \(latex)"
                            let drawn = Self.drawnBox(of: made, scale: scale)
                            guard !drawn.isNull else { XCTFail("\(label): draws"); continue }
                            let slack = 1.01 / scale
                            XCTAssertGreaterThanOrEqual(drawn.minX, made.inkBox.minX - slack, "\(label): left")
                            XCTAssertLessThanOrEqual(drawn.maxX, made.inkBox.maxX + slack, "\(label): right")
                            XCTAssertGreaterThanOrEqual(drawn.minY, made.inkBox.minY - slack, "\(label): bottom")
                            XCTAssertLessThanOrEqual(drawn.maxY, made.inkBox.maxY + slack, "\(label): top")
                            checked += 1
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(checked, 6 * 2 * 7 * 3 / 2, "made letters checked")
    }

    /// An alpha raster of `area` (points, y up) at `scale`: row 0 is the top.
    private struct GlyphRaster {
        let area: CGRect
        let scale: CGFloat
        let width: Int
        let height: Int
        let alpha: [UInt8]

        init(area: CGRect, scale: CGFloat, draw: (CGContext) -> Void) {
            let width = Int((area.width * scale).rounded(.up)), height = Int((area.height * scale).rounded(.up))
            var pixels = [UInt8](repeating: 0, count: width * height)
            pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: -area.minX, y: -area.minY)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                draw(context)
                NSGraphicsContext.restoreGraphicsState()
            }
            self.area = area
            self.scale = scale
            self.width = width
            self.height = height
            self.alpha = pixels
        }

        func row(_ row: Int) -> ArraySlice<UInt8> { alpha[row * width..<(row + 1) * width] }
        func inked(_ row: Int) -> Bool { self.row(row).contains { $0 > 0 } }
        /// The y of a row's top / bottom edge, in points.
        func top(of row: Int) -> CGFloat { area.maxY - CGFloat(row) / scale }
        func bottom(of row: Int) -> CGFloat { area.maxY - CGFloat(row + 1) / scale }
    }

    /// A styled i or j as text draws it, with its dot standing apart.
    private struct DotApart {
        /// The dotted letter's outline, its origin on the baseline.
        let path: CGPath
        /// The font that draws it: the formula's, else CoreText's fallback for it.
        let font: CTFont
        /// The rows of the outline filled at the origin (`letterArea`) that hold the dot.
        let dotRows: ClosedRange<Int>
    }

    /// The area a letter of `size` is rastered in, around its origin.
    private static func letterArea(_ size: CGFloat) -> CGRect {
        CGRect(x: -0.3 * size, y: -0.5 * size, width: 1.6 * size, height: 1.6 * size)
    }

    /// Where `letter`'s dot stands apart, read from pixels and independent of
    /// how the engine cuts an outline: the letter set as text in `ctFont`
    /// (CoreText's fallback where the font lacks it, as the engine draws it),
    /// its glyph's outline filled at `scale`; from the top, an inked band, at
    /// least one empty row, then the rest, the band wholly above the drawing
    /// font's x-height. nil when the letter is one piece or not drawn.
    private static func dotApart(_ letter: String, _ ctFont: CTFont, scale: CGFloat = 8) -> DotApart? {
        let attributes = [NSAttributedString.Key(kCTFontAttributeName as String): ctFont]
        let line = CTLineCreateWithAttributedString(NSAttributedString(string: letter, attributes: attributes))
        guard let runs = CTLineGetGlyphRuns(line) as? [CTRun], runs.count == 1, CTRunGetGlyphCount(runs[0]) == 1,
              let fontValue = (CTRunGetAttributes(runs[0]) as NSDictionary)[kCTFontAttributeName as String] else { return nil }
        let drawing = fontValue as! CTFont
        var glyph = CGGlyph(0)
        CTRunGetGlyphs(runs[0], CFRange(location: 0, length: 1), &glyph)
        guard glyph != 0, let path = CTFontCreatePathForGlyph(drawing, glyph, nil) else { return nil }
        let raster = GlyphRaster(area: letterArea(CTFontGetSize(ctFont)), scale: scale) { context in
            context.addPath(path)
            context.fillPath()
        }
        let rows = (0..<raster.height).map(raster.inked)
        guard let dotTop = rows.firstIndex(of: true), let gap = rows[dotTop...].firstIndex(of: false),
              rows[gap...].contains(true) else { return nil }
        // The band's lowest row may hold the dot's antialiased edge: its bottom within a pixel.
        guard raster.bottom(of: gap - 1) + 1 / scale > CTFontGetXHeight(drawing) else { return nil }
        return DotApart(path: path, font: drawing, dotRows: dotTop...(gap - 1))
    }

    /// The letter drawn under the formula's first accent (a made letter or a
    /// text run) and its glyph origin in the formula's coordinates.
    private static func drawnLetter(under display: MTMathListDisplay) -> (display: MTDisplay?, origin: CGPoint)? {
        guard let accentee = all(MTAccentDisplay.self, in: display).first?.accentee,
              let leaf = all(MTMadeGlyphDisplay.self, in: accentee).first ?? all(MTCTLineDisplay.self, in: accentee).first,
              let entry = placed(display).first(where: { $0.display === leaf }) else { return nil }
        return (leaf, CGPoint(x: entry.origin.x + leaf.position.x, y: entry.origin.y + leaf.position.y))
    }

    /// The formula's first accent mark: its glyph origin in the formula's coordinates.
    private static func markPoint(in display: MTMathListDisplay) -> CGPoint? {
        guard let mark = all(MTAccentDisplay.self, in: display).first?.accent,
              let entry = placed(display).first(where: { $0.display === mark }) else { return nil }
        return CGPoint(x: entry.origin.x + mark.position.x, y: entry.origin.y + mark.position.y)
    }

    /// The formula rastered around a letter's origin (`letterArea`), its accents' marks left out unless `marks`.
    private static func raster(_ display: MTMathListDisplay, aroundLetterAt origin: CGPoint, size: CGFloat, scale: CGFloat,
                               marks: Bool) -> GlyphRaster {
        let area = letterArea(size).offsetBy(dx: origin.x, dy: origin.y)
        return GlyphRaster(area: area, scale: scale) { context in
            display.textColor = .black
            if !marks { for accent in all(MTAccentDisplay.self, in: display) { accent.accent?.textColor = .clear } }
            display.draw(context)
        }
    }

    /// Where a made letter draws at `scale`, in its own coordinates (alpha
    /// above zero: every pixel the antialiasing touches).
    private static func drawnBox(of made: MTMadeGlyphDisplay, scale: CGFloat) -> CGRect {
        let pad: CGFloat = 4
        let area = made.inkBox.insetBy(dx: -pad, dy: -pad)
        let width = Int((area.width * scale).rounded(.up)), height = Int((area.height * scale).rounded(.up))
        var pixels = [UInt8](repeating: 0, count: width * height)
        pixels.withUnsafeMutableBytes { bytes in
            guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
            context.scaleBy(x: scale, y: scale)
            context.translateBy(x: -area.minX - made.position.x, y: -area.minY - made.position.y)
            made.textColor = .black
            made.draw(context)
        }
        var box = CGRect.null
        for y in 0..<height {
            for x in 0..<width where pixels[y * width + x] > 0 {
                // Row 0 is the top of the bitmap.
                let pixel = CGRect(x: area.minX + CGFloat(x) / scale, y: area.maxY - CGFloat(y + 1) / scale,
                                   width: 1 / scale, height: 1 / scale)
                box = box.union(pixel)
            }
        }
        return box
    }

    /// A stretched arrow's scripts follow its BOX: the box holds
    /// the arrow, so a superscript or subscript set after it meets none of
    /// its ink. TeX moves the scripts of a one-letter accentee under the
    /// accent, onto the letter, which suits a mark the letter's width; an
    /// arrow over x reaches past it, and the 2 of `\overrightarrow{x}^2` sat
    /// under the arrow's head in ten fonts. Display, text and script style,
    /// all twelve fonts. A small accent keeps TeX's rule (the control).
    func testAScriptFollowsAStretchedArrowsBox() {
        var checked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for latex in [#"\overrightarrow{x}^2"#, #"\overrightarrow{x}_1"#, #"\overleftarrow{x}^{2}_{1}"#,
                          #"\overleftrightarrow{y}^{2}"#, #"\overrightarrow{AB}^2"#] {
                for style in [MTLineStyle.display, .text, .script] {
                    let label = "\(mathFont.rawValue) \(latex) \(style)"
                    guard let list = build(latex),
                          let display = MTTypesetter.createLineForMathList(list, font: font, style: style) else { continue }
                    let placed = Self.placed(display)
                    var ink = AccentInk()
                    Self.accentInk(of: display, into: &ink)
                    // The box holds the arrow (testAStretchedArrowCoversItsContent), and a base's box is
                    // widened by its scripts once they are set: the arrow's ink is where the box ended.
                    guard let arrowEnd = ink.accents.first?.maxX else { XCTFail(label); continue }
                    let scripts = placed.filter {
                        guard let list = $0.display as? MTMathListDisplay else { return false }
                        return list.type == .superscript || list.type == .ssubscript
                    }
                    XCTAssertEqual(scripts.count, latex.contains("^") && latex.contains("_") ? 2 : 1, "\(label): its scripts")
                    for script in scripts {
                        XCTAssertGreaterThanOrEqual(script.origin.x + script.display.position.x, arrowEnd - 0.001,
                                                    "\(label): the script after the arrow's box")
                    }
                    XCTAssertEqual(Self.arrowPixelsOnOtherInk(display), 0, "\(label): the arrow meets no script")
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 12 * 5 * 3, "every arrow in every font and style")
        // The control: a small accent over one letter carries the letter's script.
        guard let list = build(#"\hat{x}^2"#),
              let display = MTTypesetter.createLineForMathList(list, font: font, style: .display),
              let accent = Self.all(MTAccentDisplay.self, in: display).first else { return XCTFail("\\hat{x}^2") }
        XCTAssertTrue(Self.all(MTMathListDisplay.self, in: accent.accentee).contains { $0.type == .superscript },
                      "\\hat{x}^2: the 2 belongs to the x (TeX)")
    }

    /// Every display of the tree with the point its coordinates start at (its
    /// parent's), as `MTDisplayInk` places them.
    private static func placed(_ display: MTDisplay, in offset: CGPoint = .zero) -> [(display: MTDisplay, origin: CGPoint)] {
        let at = CGPoint(x: offset.x + display.position.x, y: offset.y + display.position.y)
        var result: [(display: MTDisplay, origin: CGPoint)] = [(display, offset)]
        if let list = display as? MTMathListDisplay {
            for part in list.subDisplays { result += placed(part, in: at) }
        } else if let accent = display as? MTAccentDisplay {
            if let accentee = accent.accentee { result += placed(accentee, in: offset) }
            if let mark = accent.accent { result += placed(mark, in: at) }
        }
        return result
    }

    /// A made italic letter stands as the font's real italic l does:
    /// as wide as its ink where a sheared top reaches past its advance (the
    /// rule of the engine's text runs), with the air the real italic l keeps
    /// after its ink, so a script or the next letter is at least as far from
    /// its ink as from the real l's (the engine adds no italic correction to
    /// a letter: the script is set at the width). Before: as wide as its
    /// advance, `ł^{2}` in Garamond drew the 2 into the ł at 40 pt and
    /// `\textit{łk}` the k touching it. Every font that makes ł, 40 pt.
    func testAMadeItalicLetterStandsAsTheRealItalicL() {
        /// Ink gap between the base (its first leaf) and its first script.
        func gap(_ latex: String, _ font: MTFont) -> (gap: CGFloat, made: Bool)? {
            guard let list = build(latex),
                  let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { return nil }
            let placed = Self.placed(display)
            guard let base = placed.first(where: { $0.display is MTMadeGlyphDisplay || $0.display is MTCTLineDisplay }),
                  let script = placed.first(where: { ($0.display as? MTMathListDisplay).map {
                      $0.type == .superscript || $0.type == .ssubscript } ?? false }) else { return nil }
            let baseInk = MTDisplayInk.bounds(of: base.display, in: base.origin)
            let scriptInk = MTDisplayInk.bounds(of: script.display, in: script.origin)
            return (scriptInk.minX - baseInk.maxX, base.display is MTMadeGlyphDisplay)
        }
        var fontsChecked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 40)
            guard let ctFont = font.ctFont, gap("ł^{2}", font)?.made == true else { continue }
            fontsChecked += 1
            for (madeLatex, realLatex) in [("ł^{2}", "l^{2}"), ("ł_{2}", "l_{2}"), (#"\textit{ł}^{2}"#, #"\textit{l}^{2}"#),
                                           (#"\bm{ł}^{2}"#, #"\bm{l}^{2}"#), (#"\bm{ł}_{2}"#, #"\bm{l}_{2}"#)] {
                let label = "\(mathFont.rawValue) \(madeLatex)"
                guard let made = gap(madeLatex, font), let real = gap(realLatex, font) else { XCTFail(label); continue }
                XCTAssertTrue(made.made, "\(label): made")
                XCTAssertGreaterThan(made.gap, 0, "\(label): the script clears the letter")
                XCTAssertGreaterThanOrEqual(made.gap, real.gap - 0.01, "\(label): as far as from the real l (\(real.gap))")
            }
            // The next letter: every made italic letter keeps the real italic l's air after its ink.
            for (style, realL) in [(#"\textit{%@}"#, UInt32(0x1D459)), (#"\bm{%@}"#, 0x1D48D), ("%@", 0x1D459)] {
                for letter in ["ł", "Ł", "ą", "ę", "ø", "ß", "æ"] {
                    let latex = String(format: style, letter) + "k"
                    guard let list = build(latex),
                          let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { continue }
                    for made in Self.all(MTMadeGlyphDisplay.self, in: display) {
                        XCTAssertGreaterThanOrEqual(made.width - made.inkBox.maxX, Self.italicAir(realL, ctFont) - 0.001,
                                                    "\(mathFont.rawValue) \(latex): the italic l's air after the ink")
                    }
                }
            }
        }
        XCTAssertGreaterThanOrEqual(fontsChecked, 6, "Latin Modern, XITS, Termes, Fira, Libertinus, Garamond make ł")
    }

    /// The air a real letter keeps after its ink: its advance less its ink's right edge, never below zero.
    private static func italicAir(_ scalar: UInt32, _ ctFont: CTFont) -> CGFloat {
        let utf16 = Array(String(UnicodeScalar(scalar)!).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        guard CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count), glyphs[0] != 0 else { return 0 }
        var advance = CGSize.zero
        CTFontGetAdvancesForGlyphs(ctFont, .horizontal, glyphs, &advance, 1)
        let ink = CTFontGetBoundingRectsForGlyphs(ctFont, .horizontal, glyphs, nil, 1)
        return max(0, advance.width - ink.maxX)
    }

    private static func holds(_ scalar: UInt32, _ ctFont: CTFont) -> Bool {
        guard let unicode = UnicodeScalar(scalar) else { return false }
        let utf16 = Array(String(unicode).utf16)
        var glyphs = [CGGlyph](repeating: 0, count: utf16.count)
        return CTFontGetGlyphsForCharacters(ctFont, utf16, &glyphs, utf16.count) && glyphs[0] != 0
    }

    /// A styled alphabet (`\mathcal`, `\mathfrak`, `\mathbb`, `\mathsf`,
    /// `\mathtt`, `\mathbf`, `\mathit`, `\bm`: A–Z, a–z, 0–9) is the font's
    /// where the font has it, and a letter missing from it (a HOLE: Latin
    /// Modern's script e, g, o, which Unicode keeps apart) is the font's own
    /// letter. Where the font lacks the WHOLE alphabet, the styled letter is
    /// drawn as it is, by the system's fallback font, as before v1.17: a
    /// script L must stay a script L (the
    /// ASCII rule had drawn an italic L for `\mathcal{L}` in a font with no
    /// script capitals). Every font, every letter; the twelve fonts hold an
    /// alphabet they have all but at most three letters, and at most one
    /// letter of an alphabet they lack.
    func testAStyledAlphabetTheFontLacksIsLeftToTheFallback() {
        let commands: [(String, MTFontStyle)] = [("mathcal", .caligraphic), ("mathfrak", .fraktur), ("mathbb", .blackboard),
                                                 ("mathsf", .sansSerif), ("mathtt", .typewriter), ("mathbf", .bold),
                                                 ("mathit", .italic), ("bm", .boldItalic)]
        let alphabets = ["ABCDEFGHIJKLMNOPQRSTUVWXYZ", "abcdefghijklmnopqrstuvwxyz", "0123456789"]
        var holes = 0, lacking = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            guard let ctFont = font.ctFont else { XCTFail(mathFont.rawValue); continue }
            let own = CTFontCopyPostScriptName(ctFont) as String
            func drawn(_ latex: String) -> (text: String, fonts: Set<String>) {
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { return ("", []) }
                var names = Set<String>(), text = ""
                for line in Self.all(MTCTLineDisplay.self, in: display) {
                    text += line.attributedString?.string ?? ""
                    for run in (line.line.map { CTLineGetGlyphRuns($0) as? [CTRun] ?? [] } ?? []) {
                        if let runFont = (CTRunGetAttributes(run) as NSDictionary)[kCTFontAttributeName] {
                            names.insert(CTFontCopyPostScriptName(runFont as! CTFont) as String)
                        }
                    }
                }
                return (text, names)
            }
            for (command, style) in commands {
                for alphabet in alphabets {
                    let held = alphabet.filter { Self.holds(styleCharacter($0, fontStyle: style), ctFont) }.count
                    let label = "\(mathFont.rawValue) \\\(command) \(alphabet.prefix(3))"
                    XCTAssertTrue(held >= alphabet.count - 3 || held <= 1, "\(label): \(held) held, no alphabet half there")
                    let hasAlphabet = held >= alphabet.count - 3
                    for character in alphabet {
                        let latex = "\\\(command){\(character)}"
                        let styled = String(UnicodeScalar(styleCharacter(character, fontStyle: style))!)
                        let result = drawn(latex)
                        if Self.holds(styleCharacter(character, fontStyle: style), ctFont) {
                            XCTAssertEqual(result.text, styled, "\(mathFont.rawValue) \(latex): the font's styled letter")
                            XCTAssertEqual(result.fonts, [own], "\(mathFont.rawValue) \(latex)")
                        } else if hasAlphabet {
                            XCTAssertEqual(result.fonts, [own], "\(mathFont.rawValue) \(latex): a hole is the font's own letter")
                            holes += 1
                        } else {
                            XCTAssertEqual(result.text, styled, "\(mathFont.rawValue) \(latex): the styled letter, as before")
                            XCTAssertFalse(result.fonts.contains(own), "\(mathFont.rawValue) \(latex): the fallback's")
                            lacking += 1
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(holes, 0, "holes checked")
        XCTAssertGreaterThan(lacking, 0, "missing alphabets checked")
        // A marked letter of such an alphabet is the fallback's styled letter, as its neighbours are, under
        // the font's mark, centred on the letter's box: the font has no attachment for a letter it lacks
        // (the missing glyph's put the acute of `\textsf{ć}` 0.11 em right of the c).
        var marked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            guard let ctFont = font.ctFont else { continue }
            for (command, style) in commands where style != .bold && style != .italic && style != .boldItalic {
                for (letter, base) in [("ć", Character("c")), ("Ś", "S"), ("ä", "a"), ("É", "E")] {
                    let styledBase = styleCharacter(base, fontStyle: style)
                    guard !Self.holds(styledBase, ctFont), Self.holds(0x301, ctFont), Self.holds(0x308, ctFont) else { continue }
                    let latex = "\\\(command){\(letter)}"
                    let label = "\(mathFont.rawValue) \(latex)"
                    guard let list = build(latex),
                          let display = MTTypesetter.createLineForMathList(list, font: font, style: .display),
                          let accent = Self.all(MTAccentDisplay.self, in: display).first else { XCTFail(label); continue }
                    XCTAssertEqual(Self.all(MTCTLineDisplay.self, in: accent.accentee).compactMap { $0.attributedString?.string }.joined(),
                                   String(UnicodeScalar(styledBase)!), "\(label): the styled letter")
                    var ink = AccentInk()
                    Self.accentInk(of: display, into: &ink)
                    guard let attachment = ink.attachments.first?.accent, let box = ink.accentees.first else { continue }
                    XCTAssertEqual(attachment, (box.lowerBound + box.upperBound) / 2, accuracy: 0.01 * 20,
                                   "\(label): the mark on the letter's middle")
                    marked += 1
                }
            }
        }
        XCTAssertGreaterThan(marked, 0, "marked letters of missing alphabets checked")
    }

    /// A glyph's name and a name's glyph (the math table is keyed by glyph
    /// name) are read from CoreGraphics once per font (`GlyphNames`) and are
    /// always CoreGraphics' answer, for each font its own: picking an
    /// accent's variant spent 30 µs of its 57 building name strings.
    func testAGlyphsNameIsTheFontsOwn() {
        var checked = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            let cgFont = mathFont.cgFont()
            for glyph in stride(from: CGGlyph(1), to: CGGlyph(min(cgFont.numberOfGlyphs, 4000)), by: 37) {
                let expected = (cgFont.name(for: glyph) as? String) ?? ""
                for _ in 0..<2 {
                    XCTAssertEqual(font.get(nameForGlyph: glyph), expected, "\(mathFont.rawValue) glyph \(glyph)")
                    if !expected.isEmpty {
                        XCTAssertEqual(font.get(glyphWithName: expected), cgFont.getGlyphWithGlyphName(name: expected as CFString),
                                       "\(mathFont.rawValue) \(expected)")
                    }
                }
                checked += 1
            }
        }
        XCTAssertGreaterThan(checked, 12 * 20, "names checked")
        // Two fonts, one glyph number: each its own name.
        let latin = MathFont.latinModernFont, fira = MathFont.firaFont
        for glyph in [CGGlyph(100), 200, 300] {
            XCTAssertEqual(latin.mtfont(size: 20).get(nameForGlyph: glyph), (latin.cgFont().name(for: glyph) as? String) ?? "")
            XCTAssertEqual(fira.mtfont(size: 20).get(nameForGlyph: glyph), (fira.cgFont().name(for: glyph) as? String) ?? "")
        }
    }

    /// Blank pixel rows (at 2×) between the topmost ink — a mark — and the ink under it.
    private static func blankRowsUnderTheMark(_ display: MTDisplay) -> Int {
        let size = CGSize(width: display.width + 8, height: display.ascent + display.descent + 8)
        let rep = bitmap(size) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.translateBy(x: 4, y: 4 + display.descent)
            display.textColor = .black
            display.draw(context)
        }
        let rows = (0..<rep.pixelsHigh).map { y in
            (0..<rep.pixelsWide).contains { x in
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
                return min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) < 0.5
            }
        }
        guard let mark = rows.firstIndex(of: true), let blank = rows[mark...].firstIndex(of: false),
              let letter = rows[blank...].firstIndex(of: true) else { return 0 }
        return letter - blank
    }

    /// A combining mark with no letter before it — after `{`, `^`, `_`,
    /// at the start, inside `\text{}` — stays its own character and the
    /// formula typesets: Swift read "{" + U+0301 as one character that was
    /// no brace ("mismatched braces"), and `x^` + U+0301 drew a "^".
    func testAMarkWithNoLetterStaysItsOwnCharacter() {
        let mark = "\u{0301}"
        for latex in ["{\(mark)x}", "x^\(mark)", "x_\(mark)", "x^{\(mark)}", "\(mark)x", "\\frac{\(mark)}{2}",
                      "\\text{\(mark)a}", "\\sqrt[\(mark)]{x}", "a&b"] {
            guard let list = build(latex) else { continue }
            XCTAssertNotNil(MTTypesetter.createLineForMathList(list, font: font, style: .display), "\(latex) typesets")
            guard latex.contains(mark) else { continue }
            XCTAssertTrue(Self.nuclei(of: list).contains { $0.unicodeScalars.contains("\u{0301}") }, "\(latex): the mark kept")
        }
        XCTAssertEqual(build("x^\(mark)").map { Self.nuclei(of: $0.atoms.first?.superScript) }?.count, 1,
                       "the mark is the superscript")
        XCTAssertEqual(drawn("{\(mark)x}"), drawn("\(mark)x"))
    }

    /// Inside text nothing is taken from a character: an ideographic
    /// variation selector after a CJK letter picks the letter's form and
    /// the text font draws it whole; in math the ignorable marks still go
    /// (they change no letter's look, and a letter with one was dropped).
    func testTextKeepsItsVariationSelectors() {
        XCTAssertEqual(Self.nuclei(of: build("\\text{\u{845B}\u{E0100}}")), ["\u{845B}\u{E0100}"])
        XCTAssertEqual(Self.nuclei(of: build("\\text{a\u{FE0E}b}")), ["a\u{FE0E}", "b"])
        XCTAssertTrue(drawn("\\text{\u{845B}\u{E0100}}").unicodeScalars.contains("\u{E0100}"), "drawn whole")
        XCTAssertEqual(Self.nuclei(of: build("\u{845B}\u{E0100}")), ["\u{845B}"], "math: as before")
        XCTAssertEqual(drawn("a\u{FE0E}b"), "ab", "math: as before")
    }

    /// A stretchy arrow (`\overrightarrow`, `\overleftarrow`,
    /// `\overleftrightarrow`) covers its content's INK end to end and is
    /// centred on it (within 0.01 em); over content narrower than its glyph
    /// it is the glyph, centred; and the atom's BOX holds it: nothing is drawn
    /// outside the box (`MathFormula.drawnBox` is the engine's box across).
    /// All twelve fonts draw their own arrow — the glyph found by its
    /// character where its name ("arrowright") is not the font's: KpMath
    /// Light and Sans, XITS, Euler, Fira and Lete Sans drew a missing-glyph
    /// box stretched up to 24 times. Before: scaled by its advance
    /// and set at the left edge, `\overrightarrow{ABCDEFGH}` started 4.9 pt
    /// inside the content in Latin Modern; padded past the box, it reached
    /// 0.083 em beyond it on each side.
    func testAStretchedArrowCoversItsContent() {
        var checked = 0, stretched = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            let em: CGFloat = 20
            for latex in [#"\overrightarrow{ABCDEFGH}"#, #"\overleftarrow{ABCDEFGH}"#, #"\overleftrightarrow{ABCDEFGH}"#,
                          #"\overrightarrow{x+y+z}"#, #"\overleftarrow{\hat{x}+y}"#, #"\overrightarrow{AB}"#,
                          #"\overrightarrow{x}"#, #"\overleftrightarrow{i}"#] {
                let label = "\(mathFont.rawValue) \(latex)"
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display),
                      let arrowDisplay = Self.all(MTAccentDisplay.self, in: display).first,
                      let glyph = arrowDisplay.accent?.glyph else { XCTFail("\(label) typesets"); continue }
                XCTAssertNotEqual(glyph, 0, "\(label): the font's arrow, never a missing glyph")
                var ink = AccentInk()
                Self.accentInk(of: display, into: &ink)
                guard let arrow = ink.accents.first, let box = ink.accentees.first,
                      let content = arrowDisplay.accentee.map({ MTDisplayInk.bounds(of: $0, in: display.position) }) else { continue }
                checked += 1
                XCTAssertEqual(arrow.midX, content.midX, accuracy: 0.01 * em, "\(label): centred on its content's ink")
                XCTAssertLessThanOrEqual(arrow.minX, content.minX + 0.01 * em, "\(label): reaches the start")
                XCTAssertGreaterThanOrEqual(arrow.maxX, content.maxX - 0.01 * em, "\(label): reaches the end")
                if arrowDisplay.accent?.scaleX ?? 1 > 1.0001 {
                    stretched += 1
                    XCTAssertEqual(arrow.width, content.width, accuracy: 0.01 * em, "\(label): stretched to the ink, end to end")
                }
                XCTAssertGreaterThanOrEqual(arrow.minX, box.lowerBound - 0.001, "\(label): inside its box")
                XCTAssertLessThanOrEqual(arrow.maxX, box.upperBound + 0.001, "\(label): inside its box")
                let drawnBox = MathFormula.drawnBox(of: display)
                XCTAssertEqual(drawnBox.minX, 0, accuracy: 0.001, "\(label): nothing left of the box")
                XCTAssertEqual(drawnBox.maxX, display.width, accuracy: 0.001, "\(label): nothing right of the box")
            }
        }
        XCTAssertEqual(checked, 12 * 8, "every arrow in every font")
        XCTAssertGreaterThan(stretched, 12 * 4, "stretched arrows checked")
    }

    /// Two arrows side by side never overlap, and are never closer than
    /// their contents set side by side (the contents' side bearings and what
    /// lies between the atoms; the box holds each arrow): they touch only
    /// where the contents' own ink reaches past their boxes (an italic f), as
    /// those letters do. With a thin space too. An arrow beside a radical, an
    /// integral, a parenthesis or a script meets none of its ink (pixels at
    /// 4×, all twelve fonts). A formula that starts or ends with one is drawn inside
    /// its box: not clipped, not indented. Before, padded past its box,
    /// `\overrightarrow{AB}\overrightarrow{CD}` overlapped by 3.34 pt in
    /// Latin Modern and with `\,` the arrows touched.
    func testArrowsSideBySideKeepTheirContentsGap() {
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for pair in [#"\overrightarrow{AB}\overrightarrow{CD}"#, #"\overrightarrow{AB}\,\overrightarrow{CD}"#,
                         #"\overrightarrow{x}\overrightarrow{y}"#, #"\overleftarrow{AB}\overleftrightarrow{CD}"#,
                         #"\overrightarrow{f}\overrightarrow{f}"#] {
                let label = "\(mathFont.rawValue) \(pair)"
                guard let list = build(pair),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { continue }
                let arrows = Self.all(MTAccentDisplay.self, in: display)
                guard arrows.count == 2 else { XCTFail("\(label): two arrows"); continue }
                var ink = AccentInk()
                Self.accentInk(of: display, into: &ink)
                guard ink.accents.count == 2, let a = arrows[0].accentee, let b = arrows[1].accentee else { continue }
                let inkA = MTDisplayInk.bounds(of: a, in: CGPoint(x: -a.position.x, y: -a.position.y))
                let inkB = MTDisplayInk.bounds(of: b, in: CGPoint(x: -b.position.x, y: -b.position.y))
                let between = arrows[1].position.x - (arrows[0].position.x + arrows[0].width)
                let contentGap = (a.width - inkA.maxX) + inkB.minX + between
                let arrowGap = ink.accents[1].minX - ink.accents[0].maxX
                XCTAssertGreaterThanOrEqual(arrowGap, contentGap - 0.001, "\(label): the arrows as far apart as their contents")
                XCTAssertGreaterThanOrEqual(arrowGap, -0.001, "\(label): the arrows never overlap")
                if contentGap > 0.001 { XCTAssertGreaterThan(arrowGap, 0.001, "\(label): the arrows never touch") }
                XCTAssertEqual(Self.arrowPixelsOnOtherInk(display), 0, "\(label): no arrow on other ink")
            }
            for latex in [#"\overrightarrow{AB}\sqrt{x}"#, #"\sqrt{x}\overrightarrow{AB}"#, #"\int\overrightarrow{AB}"#,
                          #"\overrightarrow{AB}\int x"#, #"(\overrightarrow{AB})"#, #"\overrightarrow{AB}^{2}"#,
                          #"x^{2}\overrightarrow{AB}"#, #"\overrightarrow{AB}"#, #"\overleftarrow{f}"#] {
                let label = "\(mathFont.rawValue) \(latex)"
                guard let list = build(latex),
                      let display = MTTypesetter.createLineForMathList(list, font: font, style: .display) else { continue }
                XCTAssertEqual(Self.arrowPixelsOnOtherInk(display), 0, "\(label): the arrow meets no other ink")
                // An arrow at the formula's start or end: the formula's ink ends where its box does
                // (`drawnBox`), so a formula starting a paragraph is neither clipped nor indented.
                let drawnBox = MathFormula.drawnBox(of: display)
                if latex.hasPrefix(#"\over"#) {
                    XCTAssertEqual(drawnBox.minX, 0, accuracy: 0.001, "\(label): not indented by the arrow")
                }
                if latex.hasSuffix("{AB}") || latex.hasSuffix("{f}") {
                    XCTAssertEqual(drawnBox.maxX, display.width, accuracy: 0.001, "\(label): nothing past the box")
                }
            }
        }
    }

    /// Pixels (at 4×) where an accent's glyph lies on the formula's other ink.
    private static func arrowPixelsOnOtherInk(_ display: MTMathListDisplay) -> Int {
        let scale: CGFloat = 4, pad: CGFloat = 6
        let box = MathFormula.drawnBox(of: display)
        let width = Int(((box.width + 2 * pad) * scale).rounded(.up)), height = Int(((box.height + 2 * pad) * scale).rounded(.up))
        func render(accents: Bool) -> [UInt8] {
            var pixels = [UInt8](repeating: 0, count: width * height)
            pixels.withUnsafeMutableBytes { bytes in
                guard let context = CGContext(data: bytes.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(),
                                              bitmapInfo: CGImageAlphaInfo.alphaOnly.rawValue) else { return }
                context.scaleBy(x: scale, y: scale)
                context.translateBy(x: pad - box.minX - display.position.x, y: pad - box.minY - display.position.y)
                display.textColor = accents ? .clear : .black
                for accent in all(MTAccentDisplay.self, in: display) { accent.accent?.textColor = accents ? .black : .clear }
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
                display.draw(context)
                NSGraphicsContext.restoreGraphicsState()
            }
            return pixels
        }
        let rest = render(accents: false), marks = render(accents: true)
        return zip(rest, marks).filter { $0 > 64 && $1 > 64 }.count
    }

    /// An accent over an accent stands on the inner accent's axis, so it
    /// may reach right of the letter's advance (`\widehat` over `\hat{x}`,
    /// `\dot` over `\hat{A}`), as TeX's does: the advance stays the letter's
    /// (the next atom is placed as before) and the overhang lies ABOVE the
    /// next atom — the outer accent's ink box meets none of the next atom's
    /// (a letter, a tall one, an accented one, a parenthesis), in all twelve
    /// fonts. The inner accent is a single accent at its letter's attachment
    /// (TeX's spot, v1.15.0's): where a font's own hat is wider than its
    /// letter (Euler) or a letter leans far right (an italic f), its box may
    /// meet the next letter's, as in that font in TeX.
    func testANestedAccentsOverhangLeavesTheNextAtomClear() {
        var overhanging = 0
        for mathFont in MathFont.allCases {
            let font = mathFont.mtfont(size: 20)
            for first in [#"\widehat{\hat{x}}"#, #"\dot{\hat{A}}"#, #"\hat{\hat{f}}"#] {
                for next in ["y", "l", "f", #"\hat{y}"#, #"\dot{l}"#, "("] {
                    let label = "\(mathFont.rawValue) \(first)\(next)"
                    guard let ink = accentInk(first + next, font: font), ink.accents.count >= 2, ink.text.count >= 2,
                          ink.accentees.count >= 2 else { XCTFail("\(label) typesets"); continue }
                    XCTAssertEqual(ink.accentees[0], ink.accentees[1], "\(label): the advance is the letter's")
                    let outer = ink.accents[0]
                    if outer.maxX > ink.accentees[0].upperBound { overhanging += 1 }
                    for other in Array(ink.text.dropFirst()) + Array(ink.accents.dropFirst(2)) {
                        XCTAssertFalse(outer.intersects(other), "\(label): \(outer) meets \(other)")
                    }
                }
            }
        }
        XCTAssertGreaterThan(overhanging, 12, "overhanging accents checked")
    }

    /// Formulas shorter than half their font size: MathImage centred them as
    /// if they were that tall, which put them below their own image — at
    /// 14 pt `$\ldots$`, `$.$` and `$\_$` drew nothing, `$,$` lost its tail.
    /// Every one draws inside its image at every size, and an inline formula
    /// or a `$$` block of one draws something.
    func testAFormulaShorterThanHalfItsFontSizeDrawsInsideItsImage() {
        let tiny = [".", #"\ldots"#, ",", #"\_"#, #"\cdots"#, "-", #"\cdot"#, #"\infty"#, "x", "x.", "a,b"]
        for latex in tiny {
            for size: CGFloat in [10, 14, 17.5, 21, 28] {
                for (mode, alignment) in [(MTMathUILabelMode.display, MTTextAlignment.center), (.text, .left)] {
                    guard let typeset = MathFormula.typeset(latex, fontSize: size, textColor: .black,
                                                            background: .white, labelMode: mode,
                                                            textAlignment: alignment)
                    else { XCTFail(latex); continue }
                    if let outside = Self.inkOutsideImage(typeset) { XCTFail("\(latex) at \(size) \(mode): \(outside)") }
                }
            }
            let theme = Self.lightTheme
            XCTAssertGreaterThan(Self.ink(MathRendering.swiftMath.inlineImage(latex, theme, 14)), 0, "$\(latex)$")
            XCTAssertGreaterThan(Self.ink(MathRendering.displayFormula(latex, fontSize: 20, theme: theme)?.image), 0,
                                 "$$\(latex)$$")
        }
    }

    /// An inline formula's baseline does not move because its image grew:
    /// a root's tall degree (`tallDegree`) grows its image upwards, and the formula
    /// sits on the line exactly where `\sqrt{x}` sits — and where 1.16 put
    /// every formula (its engine box, at least half the font size tall,
    /// centred on the text's cap height), at its natural size and scaled to
    /// a narrow line. The same attachment rule in a paragraph, a heading, a
    /// quote and link text (whose underline finds the baseline by it), and
    /// print's depth below the baseline is not changed by growth above.
    @MainActor
    func testAnInlineFormulaKeepsItsBaselineWhenItsImageGrows() {
        let theme = Self.lightTheme
        for fontSize: CGFloat in [14, 21, 30] {
            let cap = theme.fonts.appKit(size: fontSize).capHeight
            /// The formula's baseline above the text's, laid out at
            /// `available` points, and the attachment that did it.
            func baseline(_ latex: String, available: CGFloat = 2000) -> (CGFloat, FittingMathAttachment, CGRect)? {
                guard let typeset = MathFormula.typeset(latex, fontSize: fontSize, textColor: .black, background: .white,
                                                        labelMode: .text, textAlignment: .left),
                      let rendered = MathFormula.render(latex, fontSize: fontSize, textColor: .black,
                                                        background: .white, labelMode: .text, textAlignment: .left)
                else { return nil }
                let attachment = FittingMathAttachment(image: rendered.image, capHeight: cap,
                                                       source: NSAttributedString(string: latex))
                let bounds = attachment.attachmentBounds(for: nil, proposedLineFragment: CGRect(x: 0, y: 0, width: available,
                                                                                               height: 40),
                                                         glyphPosition: .zero, characterIndex: 0)
                return (bounds.minY + typeset.display.position.y * bounds.width / rendered.image.size.width,
                        attachment, bounds)
            }
            guard let plain = baseline(#"\sqrt{x}"#), let grown = baseline(Self.tallDegree),
                  let plainSum = baseline(#"a + \sqrt{x}"#), let grownSum = baseline("a + " + Self.tallDegree)
            else { return XCTFail("typeset") }
            XCTAssertGreaterThan(grown.2.height, plain.2.height, "\(fontSize): the degree grows the image")
            XCTAssertEqual(grown.0, plain.0, accuracy: 0.001, "\(fontSize): same baseline")
            XCTAssertEqual(grownSum.0, plainSum.0, accuracy: 0.001, "\(fontSize): same baseline")
            // 1.16's place: the engine's box centred on the cap height.
            for latex in [Self.tallDegree, #"\sqrt[3]{x}"#, "x", #"\frac{a}{b}"#, #"\sum_{i=1}^{n} x_i"#, #"\ldots"#, #"\vec{F}"#] {
                var reference = MathImage(latex: latex, fontSize: fontSize, textColor: .black, labelMode: .text,
                                          textAlignment: .left)
                guard let info = reference.asImage().2, let ours = baseline(latex) else { XCTFail(latex); continue }
                let expected = (cap - max(info.ascent + info.descent, fontSize / 2)) / 2 + info.descent
                XCTAssertEqual(ours.0, expected, accuracy: 0.001, "\(latex) at \(fontSize)")
                // The underline finds that baseline from the laid-out box.
                XCTAssertEqual(ours.1.bottomAboveBaseline(laidOut: ours.2.size), ours.2.minY, accuracy: 0.001, latex)
            }
            // Scaled to a narrow line: the baseline scales with the formula.
            if let narrow = baseline("a + " + Self.tallDegree, available: grownSum.2.width / 1.5),
               let narrowPlain = baseline(#"a + \sqrt{x}"#, available: plainSum.2.width / 1.5) {
                XCTAssertLessThan(narrow.2.width, grownSum.2.width)
                XCTAssertEqual(narrow.1.bottomAboveBaseline(laidOut: narrow.2.size), narrow.2.minY, accuracy: 0.001)
                XCTAssertEqual(narrow.0 - narrowPlain.0, 0, accuracy: 0.6, "\(fontSize): scaled alike")
            } else { XCTFail("narrow") }
            // Print: the depth below the baseline is the same.
            XCTAssertEqual(MathFormula.render(Self.tallDegree, fontSize: fontSize, textColor: .black, background: .white,
                                              labelMode: .text, textAlignment: .left)?.descent ?? -1,
                           MathFormula.render(#"\sqrt{x}"#, fontSize: fontSize, textColor: .black, background: .white,
                                              labelMode: .text, textAlignment: .left)?.descent ?? -2, accuracy: 0.001)
        }
        // Every text kind attaches by that rule: in a paragraph, a heading, a
        // quote and link text, `tallDegree`'s engine box sits where
        // `\sqrt{x}`'s does (same depth, so the same baseline).
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        func kinds(_ latex: String) -> [NSAttributedString] {
            [BlockTextConverter.makeNSAttributedString(from: renderer.renderInline("a $\(latex)$ b"),
                                                       hasInlineMath: true, theme: theme, fontScale: 1,
                                                       math: .swiftMath),
             BlockTextConverter.headingTitle(renderer.renderHeader("A $\(latex)$ b", level: 2), level: 2,
                                             renderer: renderer, math: .swiftMath),
             BlockTextConverter.quotedBody(renderer.renderQuotedBody("a $\(latex)$ b"), renderer: renderer,
                                           math: .swiftMath),
             BlockTextConverter.makeNSAttributedString(from: renderer.renderInline("[a $\(latex)$](https://e.org)"),
                                                       hasInlineMath: true, theme: theme, fontScale: 1,
                                                       math: .swiftMath)]
        }
        /// Each kind's formula: its engine box's bottom above the baseline.
        func engineBottoms(_ latex: String) -> [CGFloat?] {
            kinds(latex).map { string in
                var bottom: CGFloat?
                string.enumerateAttribute(.attachment, in: NSRange(location: 0, length: string.length)) { value, _, _ in
                    guard let attachment = value as? FittingMathAttachment, let image = attachment.image else { return }
                    let bounds = attachment.attachmentBounds(for: nil, proposedLineFragment: CGRect(x: 0, y: 0, width: 2000,
                                                                                                   height: 40),
                                                             glyphPosition: .zero, characterIndex: 0)
                    bottom = bounds.minY + image.alignmentRect.minY
                }
                return bottom
            }
        }
        let grownBottoms = engineBottoms(Self.tallDegree), plainBottoms = engineBottoms(#"\sqrt{x}"#)
        for kind in 0..<4 {
            guard let grown = grownBottoms[kind], let plain = plainBottoms[kind] else { XCTFail("kind \(kind)"); continue }
            XCTAssertEqual(grown, plain, accuracy: 0.001, "kind \(kind)")
        }
    }

    /// Where a typeset formula draws outside its image, drawn on a larger
    /// canvas at 2× (one pixel of anti-aliasing allowed), or nil.
    private static func inkOutsideImage(_ typeset: MathFormula.Typeset) -> String? {
        let margin: CGFloat = 16
        let display = typeset.display, size = typeset.size
        let canvas = CGSize(width: size.width + 2 * margin, height: size.height + 2 * margin)
        let rep = bitmap(canvas) {
            guard let context = NSGraphicsContext.current?.cgContext else { return }
            context.translateBy(x: margin, y: margin)
            display.draw(context)
        }
        var inkRows = (Int.max, Int.min), inkColumns = (Int.max, Int.min)
        for y in 0..<rep.pixelsHigh { autoreleasepool {
            for x in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) < 0.9 else { continue }
                inkRows = (min(inkRows.0, y), max(inkRows.1, y))
                inkColumns = (min(inkColumns.0, x), max(inkColumns.1, x))
            }
        } }
        guard inkRows.0 <= inkRows.1 else { return "draws nothing" }
        // The box in pixels (2×; the bitmap's rows run from the top).
        let box = (left: Int(margin * 2) - 1, right: Int((margin + size.width) * 2),
                   top: Int(margin * 2) - 1, bottom: Int((margin + size.height) * 2))
        if inkColumns.0 < box.left { return "ink left of its box" }
        if inkColumns.1 > box.right { return "ink right of its box" }
        if inkRows.0 < box.top { return "ink above its box (\(inkRows.0) < \(box.top))" }
        if inkRows.1 > box.bottom { return "ink below its box (\(inkRows.1) > \(box.bottom))" }
        return nil
    }

    /// The engine through the measurer, as the app runs it: in a paragraph
    /// and a quote with display formulas, the row is as tall as its laid-out
    /// text, every inline formula is drawn at its own image's size (the
    /// column holds them) and a display formula in its `$$` box on its line
    /// (`DisplayMathAttachment`, v1.17), and each lies inside its own line —
    /// taller formulas push lines apart, they never overlap the next one.
    @MainActor
    func testFormulasInTextAreMeasuredAsDrawnAndNeverOverlapALine() {
        let theme = Self.lightTheme
        let markdown = """
            Words $\\frac{20}{x + y}$ and $\\vec{a}$ then $\\sqrt[3]{x}$ and $\\sum_{i=1}^{n} x_i$, also \
            $\\boxed{E = mc^2}$ and $x^{\\frac{a}{b}}$ and $\\overset{a}{=}$ and $\\xrightarrow{f}$ with \
            enough words between them to wrap this paragraph onto several lines.

            > Quoted $\\frac{1}{2}$ text and more words to wrap the line here.
            >
            > $$\\begin{dcases} \\frac{1}{2} & x > 0 \\\\ 0 & x \\le 0 \\end{dcases}$$
            """
        let width: CGFloat = 320
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        XCTAssertEqual(blocks.count, 2)
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                   contentWidth: width, math: .swiftMath)
        for (index, block) in blocks.enumerated() {
            guard let string = measured.converted[block.id] else { XCTFail("row \(index)"); continue }
            let textWidth = index == 0 ? width : BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
            let storage = NSTextStorage(attributedString: string)
            let layoutManager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: textWidth, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            layoutManager.addTextContainer(container)
            storage.addLayoutManager(layoutManager)
            layoutManager.ensureLayout(for: container)
            XCTAssertEqual(ceil(layoutManager.usedRect(for: container).height),
                           BlockHeightMeasurer.exactHeight(text: string, width: textWidth), "row \(index)")
            var formulas = 0
            storage.enumerateAttribute(.attachment, in: NSRange(location: 0, length: storage.length)) { value, range, _ in
                let expected: CGSize
                if let attachment = value as? FittingMathAttachment, let image = attachment.image {
                    expected = image.size
                } else if let display = value as? DisplayMathAttachment,
                          let line = DisplayMathAttachment.lineWidth(textContainer: container,
                                                                     characterIndex: range.location) {
                    expected = display.box(onLine: line).size
                } else { return }
                formulas += 1
                let glyph = layoutManager.glyphIndexForCharacter(at: range.location)
                let fragment = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                let size = layoutManager.attachmentSize(forGlyphAt: glyph)
                XCTAssertEqual(size.width, expected.width, accuracy: 0.01, "row \(index): its own size")
                XCTAssertEqual(size.height, expected.height, accuracy: 0.01, "row \(index): its own size")
                let bottom = fragment.minY + layoutManager.location(forGlyphAt: glyph).y
                XCTAssertGreaterThanOrEqual(bottom - size.height, fragment.minY - 0.01, "row \(index): above its line")
                XCTAssertLessThanOrEqual(bottom, fragment.maxY + 0.01, "row \(index): below its line")
            }
            XCTAssertEqual(formulas, index == 0 ? 8 : 2, "row \(index): every formula typeset")
            var previous: CGRect?
            layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
                fragment, _, _, _, _ in
                if let previous { XCTAssertLessThanOrEqual(previous.maxY, fragment.minY + 0.01, "lines never overlap") }
                previous = fragment
            }
        }
    }

    // MARK: - v1.17: a `$$` formula wider than its column

    /// Too wide for a 300 pt column (sample fixtures: test-math-delimiters.md
    /// F, I, J and upstream's two multiline cases), and two that fit.
    private static let tooWide = [
        #"\left(2x+1\right)^2 + \left[ab\right] + \left|12ab\right| + \left(\left(12ab\right)\right)"#,
        #"\begin{pmatrix} -1 & 2 \\ 3 & -4 \end{pmatrix} \qquad |x| = \begin{cases} -x & x < 0 \\ x & x \ge 0 \end{cases}"#,
        #"x = 1 \quad \text{and} \quad y = 2 \qquad a - b \qquad \int\!\!\!\int f(x,y)\,dx\,dy"#,
        #"\(\text{What would you like to do with the expression }\sum_{-1/x}^{+1/x} \int_{-\infty}^{+\infty} \sqrt[16]{x}\,dx\text{?}\)"#,
        #"\(\text{Note that }x^{1/16}\text{ is not real for negative }x\text{, so the integral over any interval containing negative values is not defined in the real numbers.}\)"#,
        #"\frac{20}{x + y} = 12"#, #"\sum_{i=1}^{n} x_i^2"#,
    ]

    /// What `view` draws at its size, on white, at 2×.
    @MainActor
    private static func drawn(_ view: MathFormulaView) -> NSBitmapImageRep {
        bitmap(view.bounds.size) { view.draw(view.bounds) }
    }

    /// How many pixels of two same-size bitmaps differ, and by how much at
    /// most (one channel, 0…1).
    private static func difference(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep) -> (pixels: Int, largest: CGFloat) {
        guard a.pixelsWide == b.pixelsWide, a.pixelsHigh == b.pixelsHigh else { return (Int.max, 1) }
        var pixels = 0
        var largest: CGFloat = 0
        for y in 0..<a.pixelsHigh { autoreleasepool {
            for x in 0..<a.pixelsWide {
                guard let p = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      let q = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let d = max(abs(p.redComponent - q.redComponent), abs(p.greenComponent - q.greenComponent),
                            abs(p.blueComponent - q.blueComponent), abs(p.alphaComponent - q.alphaComponent))
                if d > 0 { pixels += 1; largest = max(largest, d) }
            }
        } }
        return (pixels, largest)
    }

    /// The rows and columns of `rep` holding anything not white, in points
    /// from the bottom left (nil: nothing drawn).
    private static func inkBox(_ rep: NSBitmapImageRep) -> CGRect? {
        var minX = Int.max, minY = Int.max, maxX = Int.min, maxY = Int.min
        for y in 0..<rep.pixelsHigh { autoreleasepool {
            for x in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      min(pixel.redComponent, pixel.greenComponent, pixel.blueComponent) < 0.95 else { continue }
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        } }
        guard minX <= maxX else { return nil }
        let unit = rep.size.width / CGFloat(rep.pixelsWide)
        // colorAt counts rows from the top.
        return CGRect(x: CGFloat(minX) * unit, y: rep.size.height - CGFloat(maxY + 1) * unit,
                      width: CGFloat(maxX - minX + 1) * unit, height: CGFloat(maxY - minY + 1) * unit)
    }

    /// The rule alone: a layout on one line that fits is not scaled; a wider
    /// one is scaled to the column — never wider than it
    /// (nothing is cut); the box is centred and as tall as the scaled layout,
    /// rounded up to a whole point. A formula breaks only when even 0.7
    /// would not fit (`needsBreaking`), at a wrap width that stays the same
    /// within a 32 pt bucket of column; a BROKEN layout is drawn at 0.7
    /// whatever room the column leaves, less only if a line would not fit
    /// (continuous).
    func testADisplayFormulaIsScaledToItsColumnAndNeverWiderThanIt() {
        let formula = CGSize(width: 401, height: 37)
        var previous: CGFloat = 0
        for column: CGFloat in [100, 150, 200, 200.5, 201, 250, 300, 380, 400, 400.5, 401, 402, 600, 2000] {
            let scale = BlockLayout.Math.displayScale(formulaWidth: formula.width, isBroken: false, columnWidth: column)
            let box = BlockLayout.Math.displayFrame(formula: formula, isBroken: false, columnWidth: column)
            XCTAssertLessThanOrEqual(scale, 1, "\(column)")
            XCTAssertGreaterThanOrEqual(scale, previous, "\(column): a wider column never shrinks it")
            previous = scale
            XCTAssertLessThanOrEqual(box.width, column, "\(column): never wider than the column")
            if column >= formula.width {
                XCTAssertEqual(scale, 1, "\(column): fits")
                XCTAssertEqual(box.size, formula, "\(column): untouched")
            } else {
                XCTAssertEqual(box.width, column, "\(column): exactly the column")
            }
            XCTAssertEqual(BlockLayout.Math.needsBreaking(formulaWidth: formula.width, columnWidth: column),
                           column < formula.width * BlockLayout.Math.minimumDisplayScale, "\(column)")
            XCTAssertEqual(box.midX, column / 2, accuracy: 0.0001, "\(column): centred")
            XCTAssertGreaterThanOrEqual(box.height, formula.height * scale - 0.001, "\(column)")
            XCTAssertLessThan(box.height, formula.height * scale + 1, "\(column)")
            XCTAssertEqual(box.height, box.height.rounded(.up), "\(column): whole points")
        }
        XCTAssertEqual(BlockLayout.Math.displayScale(formulaWidth: 401, isBroken: false, columnWidth: 0), 1, "no column yet")
        XCTAssertEqual(BlockLayout.Math.displayScale(formulaWidth: 401, isBroken: true, columnWidth: 0), 1, "no column yet")
        // Broken: the floor's scale, whatever room is left; less only when a line would not fit.
        let floor = BlockLayout.Math.minimumDisplayScale
        for column: CGFloat in [200, 280.7, 300, 401, 600, 2000] {
            let scale = BlockLayout.Math.displayScale(formulaWidth: formula.width, isBroken: true, columnWidth: column)
            let box = BlockLayout.Math.displayFrame(formula: formula, isBroken: true, columnWidth: column)
            XCTAssertEqual(scale, min(floor, column / formula.width), accuracy: 0.0001, "\(column): broken")
            XCTAssertLessThanOrEqual(box.width, column, "\(column): broken, never wider")
            XCTAssertEqual(box.width, formula.width * scale, accuracy: 0.0001, "\(column): broken box")
            XCTAssertEqual(box.midX, column / 2, accuracy: 0.0001, "\(column): centred")
        }
        XCTAssertFalse(BlockLayout.Math.needsBreaking(formulaWidth: 4000, columnWidth: 0), "no column yet")
        // The wrap width: whole buckets of column at half size, at least one.
        let bucket = BlockLayout.Math.wrapBucket
        for column: CGFloat in [10, 31, 32, 33, 300, 319.5, 320, 610, 836] {
            let wrap = BlockLayout.Math.wrapWidth(columnWidth: column)
            let bucketed = max(bucket, (column / bucket).rounded(.down) * bucket)
            XCTAssertEqual(wrap, bucketed / BlockLayout.Math.minimumDisplayScale, accuracy: 0.0001, "\(column)")
            XCTAssertEqual(wrap, BlockLayout.Math.wrapWidth(columnWidth: bucketed + bucket - 0.5), "\(column): one bucket")
        }
    }

    /// ONE rule for a `$$` formula (`BlockLayout.Math.displayFrame`): the
    /// measurer's row and the view's box agree at every column width around
    /// the formula's natural width and below the floor, at two zooms; the
    /// view draws the formula scaled into that box, whole and filling it
    /// (its ink is the natural ink times the scale). Until 1.17 the view
    /// (`MTMathUILabel`) typeset again at its frame's width: three of these
    /// broke onto a second line below the measured row at 300 pt (the control
    /// at the end shows the old view still would).
    @MainActor
    func testADisplayFormulaIsDrawnAsMeasuredAtEveryWidth() {
        let theme = Self.lightTheme
        let chrome = 2 * BlockLayout.Math.verticalPadding + 2 * BlockLayout.Document.mathOuterVerticalPadding
        for latex in Self.tooWide {
            for fontScale: CGFloat in [1, 1.5] {
                let view = MathFormulaView()
                view.show(latex, fontSize: BlockLayout.Math.fontSize * fontScale, textColor: NSColor(theme.textColor),
                          background: NSColor(theme.backgroundColor), columnWidth: 0)
                let natural = view.naturalSize
                XCTAssertGreaterThan(natural.width, 0, latex)
                view.frame = CGRect(origin: .zero, size: natural)
                guard let naturalInk = Self.inkBox(Self.drawn(view)) else { XCTFail(latex); continue }
                let typeset = view.typeset?.display
                let w = natural.width
                for column in [w * 1.5, w + 1, w, w - 0.5, w - 1, w * 0.9, w * 0.75, w * 0.6, w * 0.5 + 1, w * 0.5,
                               w * 0.4, w * 0.25] {
                    let block = MarkdownBlock(id: "m", content: .mathBlock(latex: latex), sourceLine: 0)
                    let row = BlockHeightMeasurer.measure(blocks: [block], theme: theme, fontScale: fontScale,
                                                          contentWidth: column, math: .swiftMath).table.heights[0]
                    // The row hands the view its column.
                    view.show(latex, fontSize: BlockLayout.Math.fontSize * fontScale,
                              textColor: NSColor(theme.textColor), background: NSColor(theme.backgroundColor),
                              columnWidth: column)
                    let box = view.boxSize
                    let label = "\(latex) ×\(fontScale) in \(column) of \(w)"
                    XCTAssertEqual(box, view.size(inColumn: column), label)
                    XCTAssertEqual(row - chrome, box.height, accuracy: 0.0001, "\(label): measured = drawn")
                    XCTAssertLessThanOrEqual(box.width, column, "\(label): never wider than the column")
                    guard let layout = view.layout(inColumn: column) else { XCTFail(label); continue }
                    let scale = BlockLayout.Math.displayScale(formulaWidth: layout.size.width,
                                                              isBroken: layout.lineCount > 1, columnWidth: column)
                    XCTAssertEqual(box.width, layout.size.width * scale, accuracy: 0.0001, label)
                    view.frame = CGRect(origin: .zero, size: box)
                    // The view draws the measured layout at the measured scale.
                    XCTAssertTrue(Self.sameLines(view.drawn?.layout, layout), "\(label): one layout")
                    XCTAssertEqual(view.drawn?.scale ?? 0, scale, accuracy: 0.0001, label)
                    guard let ink = Self.inkBox(Self.drawn(view)) else { XCTFail(label); continue }
                    XCTAssertTrue(CGRect(origin: .zero, size: box).insetBy(dx: -0.01, dy: -0.01).contains(ink),
                                  "\(label): \(ink) inside \(box)")
                    // The layout's own ink (one line: the natural ink), scaled.
                    let layoutInk = layout.display === typeset ? naturalInk : Self.inkBox(Self.bitmap(layout.size) {
                        MathFormula.rendered(layout).image.draw(in: NSRect(origin: .zero, size: layout.size))
                    })
                    XCTAssertEqual(ink.width, (layoutInk?.width ?? 0) * scale, accuracy: 1.01, "\(label): scaled ink width")
                    XCTAssertEqual(ink.height, (layoutInk?.height ?? 0) * scale, accuracy: 1.01,
                                   "\(label): scaled ink height")
                    // A new width never typesets again.
                    view.show(latex, fontSize: BlockLayout.Math.fontSize * fontScale,
                              textColor: NSColor(theme.textColor), background: NSColor(theme.backgroundColor),
                              columnWidth: column)
                    XCTAssertTrue(view.typeset?.display === typeset, "\(label): typeset once")
                }
            }
        }
        // Control: the 1.16 view, framed at a 300 pt column and the height
        // the measurer gave it, typesets some of these onto more lines.
        var wrapped = 0
        for latex in Self.tooWide {
            let label = MTMathUILabel()
            label.fontSize = 20
            label.textAlignment = .center
            label.latex = latex
            let measured = label.intrinsicContentSize.height
            label.frame = CGRect(x: 0, y: 0, width: 300, height: measured)
            label.layout()
            if let laidOut = label.displayList, laidOut.ascent + laidOut.descent > measured + 0.5 { wrapped += 1 }
        }
        XCTAssertGreaterThan(wrapped, 0, "the fixtures exercise the old view's second line")
    }

    /// A formula narrower than its column is untouched: scale exactly 1, the
    /// row as tall as its image, and the view draws the image the inline and
    /// print paths get (`MathFormula.render`), pixel for pixel.
    @MainActor
    func testADisplayFormulaThatFitsIsUntouched() {
        let theme = Self.lightTheme
        for latex in [#"\frac{20}{x + y} = 12"#, #"\sum_{i=1}^{n} x_i^2"#, #"\sqrt[3]{x} + \vec{a}"#,
                      #"\begin{dcases} x & x > 0 \\ -x & x \le 0 \end{dcases}"#] {
            guard let image = MathRendering.displayFormula(latex, fontSize: 20, theme: theme)?.image else {
                XCTFail(latex); continue
            }
            for column in [image.size.width, image.size.width + 0.5, 600, 1400] {
                XCTAssertEqual(BlockLayout.Math.displayScale(formulaWidth: image.size.width, isBroken: false,
                                                             columnWidth: column), 1)
                XCTAssertEqual(MathRendering.swiftMath.displayFormulaHeight(latex, theme: theme, fontScale: 1,
                                                                            columnWidth: column),
                               image.size.height, "\(latex) in \(column)")
            }
            let view = MathFormulaView()
            view.show(latex, fontSize: 20, textColor: NSColor(theme.textColor),
                      background: NSColor(theme.backgroundColor), columnWidth: 600)
            let box = view.boxSize
            XCTAssertEqual(box, image.size, latex)
            view.frame = CGRect(origin: .zero, size: box)
            let fromView = Self.drawn(view)
            let fromImage = Self.bitmap(image.size) { image.draw(in: NSRect(origin: .zero, size: image.size)) }
            let difference = Self.difference(fromView, fromImage)
            // Drawn straight vs through the image's drawing handler: the
            // same pixels, but for an antialiasing rounding of one level in
            // 255 on a few edge pixels.
            XCTAssertLessThanOrEqual(difference.largest, 1.0 / 255 + 0.0001,
                                     "\(latex): the same pixels (\(difference.pixels) differ)")
        }
    }

    // MARK: - v1.17: a `$$` too wide even at half size breaks into lines

    /// The top-level atoms of `latex` as the line breaker reads them (its
    /// top-level colour switches taken out) with a "|" before every break
    /// point (`MathLineBreaking`): a nucleus, or "□" for an atom that holds
    /// lists.
    private static func breaks(_ latex: String) -> String {
        guard let list = MathFormula.breakableList(latex) else { return "no break list" }
        let points = Set(list.breaks)
        return list.atoms.indices.map { index in
            let atom = list.atoms[index]
            let shown = atom.type == .space || atom.type == .style ? ""
                : (atom.nucleus.isEmpty ? "□" : atom.nucleus.trimmingCharacters(in: .whitespaces))
            return (points.contains(index) ? "|" : "") + shown
        }.joined()
    }

    /// A line starts only at a relation or a binary operator of the
    /// formula's own top level (BEFORE it, so the line starts with
    /// it), by the engine's types after TeX's rules 5 and 6 — each place the
    /// rule forbids is checked here.
    func testABreakFallsOnlyBeforeATopLevelRelationOrBinaryOperator() {
        let cases: [(String, String)] = [
            (#"a + b = c"#, "a|+b|=c"),
            // Never inside a fraction, a radical, scripts, \left…\right, a
            // cell, a colour or \boxed group, an accent.
            (#"\frac{a+b}{c+d} + e"#, "□|+e"),
            (#"\sqrt{a+b} = e"#, "□|=e"),
            (#"x^{a+b} + e_{c=d}"#, "x|+e"),
            (#"\left( a + b \right) + e"#, "□|+e"),
            (#"\begin{matrix} a+b & c = d \end{matrix} + e"#, "□|+e"),
            (#"\begin{aligned} a &= b + c \\ d &= e \end{aligned}"#, "□"),
            (#"\begin{cases} a + b & x = 0 \\ c & x \ne 0 \end{cases}"#, "□"),
            (#"\textcolor{red}{a+b} + \boxed{c = d} + \hat{e}"#, "□|+□|+\u{0302}"),
            // Never inside a bare group or a \text / \mathrm run (the parser
            // flattens both into the list); a line may start before one.
            (#"{a+b} + e = {c = d}"#, "a+b|+e|=c=d"),
            (#"x \alpha {a+b} = e"#, "xαa+b|=e"),
            (#"\text{a + b} + \mathrm{c = d} = e"#, "a+b|+c=d|=e"),
            // Never between juxtaposed factors; a unary minus is no break.
            (#"6a^2b^2 + c"#, "6ab|+c"),
            (#"a = -b - c"#, "a|=−b|−c"),
            // Never between a large operator and its limits or operand.
            (#"\sum_{i=1}^{n} a_i + \int_0^1 f = g"#, "∑a|+∫f|=g"),
            // Never before the first atom or the last, between two
            // relations, before an operator a closing delimiter or
            // punctuation follows.
            (#"= a + b ="#, "=a|+b="),
            (#"a \le = b"#, "a|≤=b"),
            (#"(a =) , b =, c"#, "(a=),b=,c"),
            // Spaces and style changes are not atoms (TeX's).
            (#"a \quad + \, b"#, "a|+b"),
            // A colour switch of the top level: its run breaks like the rest;
            // one in a group, and \textcolor, stay one atom.
            (#"\color{red} a + b = c"#, "a|+b|=c"),
            (#"x + \color{red} a + b"#, "x|+a|+b"),
            (#"\color{red} a + {\color{blue} b + c} + d"#, "a|+□|+d"),
            (#"\color{red} a + \textcolor{blue}{b + c} + d"#, "a|+□|+d"),
            (#"\color{red} a + \color{blue} b + c"#, "a|+b|+c"),
        ]
        for (latex, expected) in cases {
            XCTAssertEqual(Self.breaks(latex), expected, latex)
        }
        // Digits fused into one number keep their group: `12 + {3 + 4}`.
        XCTAssertEqual(Self.breaks(#"12 + {3 + 4} = 7"#), "12|+3+4|=7")
        // A switch inside a number cannot be told apart: no breaking.
        XCTAssertEqual(Self.breaks(#"1\color{red}2 + 3"#), "no break list")
        // Past `maximumGroups` bare groups that could hold a break a formula
        // does not break; groups that cannot (`{a}`) are not counted.
        XCTAssertNil(MathLineBreaking.groupedAtoms(
            in: (0...MathLineBreaking.maximumGroups).map { _ in "{a+b}+" }.joined() + "c"))
        XCTAssertNotNil(MathLineBreaking.groupedAtoms(
            in: (0...MathLineBreaking.maximumGroups).map { _ in "{a}+" }.joined() + "b"))
    }

    /// The lines, as a pure rule over the pieces' widths: as many as filling
    /// each to the wrap width gives (the fewest), and for that many the
    /// breaks that make the widest line narrowest; within 15 % of that, a
    /// choice with fewer breaks inside parentheses, then fewer before binary
    /// operators (more before relations) wins. Linear: a work counter, no
    /// clock.
    func testLinesAreBalancedAtTheFewestLines() {
        typealias Rank = MathLineBreaking.Rank
        func lines(_ widths: [CGFloat], _ ranks: [Rank]? = nil, wrap: CGFloat, indent: CGFloat = 0,
                   leads: [CGFloat]? = nil, joins: [CGFloat]? = nil) -> [ClosedRange<Int>]? {
            MathLineBreaking.lines(widths: widths, leads: leads ?? widths.map { _ in 0 },
                                   joins: joins ?? widths.map { _ in 0 },
                                   ranks: ranks ?? widths.map { _ in .binary }, wrapWidth: wrap, indent: indent)
        }
        /// The reference: lines filled one after the other.
        func filled(_ widths: [CGFloat], wrap: CGFloat, indent: CGFloat = 0) -> [ClosedRange<Int>] {
            var result: [ClosedRange<Int>] = []
            var first = 0
            while first < widths.count {
                var last = first
                let limit = result.isEmpty ? wrap : wrap - indent
                while last + 1 < widths.count, widths[first...(last + 1)].reduce(0, +) <= limit { last += 1 }
                result.append(first...last)
                first = last + 1
            }
            return result
        }
        func widest(_ lines: [ClosedRange<Int>]?, _ widths: [CGFloat], indent: CGFloat = 0) -> CGFloat {
            (lines ?? []).enumerated().map { widths[$0.element].reduce(0, +) + ($0.offset > 0 ? indent : 0) }.max() ?? 0
        }
        // The 26-term sum's shape: filling gives a full line and a short
        // tail; balanced, the same two lines are halves.
        let sum = [CGFloat](repeating: 10, count: 9) + [5]
        XCTAssertEqual(filled(sum, wrap: 90), [0...8, 9...9])
        XCTAssertEqual(lines(sum, wrap: 90), [0...4, 5...9])
        // Never more lines than filling, never a wider widest line, nothing past the wrap.
        for count in [5, 13, 30, 61] {
            let widths = (0..<count).map { CGFloat(($0 * 7) % 13 + 3) }
            for wrap: CGFloat in [16, 25, 40, 77] {
                for indent: CGFloat in [0, 2] {
                    let reference = filled(widths, wrap: wrap, indent: indent)
                    let made = lines(widths, wrap: wrap, indent: indent)
                    let label = "\(count) pieces, wrap \(wrap), indent \(indent)"
                    if reference.count == 1 || widths.contains(where: { $0 > wrap - indent }) {
                        continue
                    }
                    XCTAssertEqual(made?.count, reference.count, label)
                    XCTAssertLessThanOrEqual(widest(made, widths, indent: indent),
                                             widest(reference, widths, indent: indent) + 0.001, label)
                    XCTAssertLessThanOrEqual(widest(made, widths, indent: indent), wrap + 0.001, label)
                    XCTAssertEqual(made?.flatMap { Array($0) }, Array(0..<count), "\(label): every piece once, in order")
                }
            }
        }
        // A line's own lead (the space before its operator) is not drawn;
        // a join (after a script) is drawn only between pieces of a line.
        XCTAssertEqual(lines([10, 12, 12, 12], wrap: 22, leads: [0, 2, 2, 2]), [0...1, 2...3])
        XCTAssertEqual(lines([10, 12, 12, 12], wrap: 22), [0...1, 2...2, 3...3], "control: leads drawn")
        XCTAssertEqual(lines([10, 10, 10, 10], wrap: 21, joins: [0, 1, 1, 1]), [0...1, 2...3])
        XCTAssertEqual(lines([10, 10, 10, 10], wrap: 20.5, joins: [0, 1, 1, 1]), [0...0, 1...1, 2...2, 3...3])
        // Relations within 15 % of the narrowest: the narrowest is a 10 | 10
        // split of twenty pieces (50 wide); a relation before piece 11 gives
        // 55 (10 % wider) and wins; one before piece 12 gives 60 (20 %) and does not.
        let twenty = [CGFloat](repeating: 5, count: 20)
        var ranks = [Rank](repeating: .binary, count: 20)
        XCTAssertEqual(lines(twenty, ranks, wrap: 90), [0...9, 10...19])
        ranks[11] = .relation
        XCTAssertEqual(lines(twenty, ranks, wrap: 90), [0...10, 11...19])
        ranks[11] = .binary
        ranks[12] = .relation
        XCTAssertEqual(lines(twenty, ranks, wrap: 90), [0...9, 10...19])
        // A break inside parentheses only where the lines cannot do without
        // it — even when avoiding it costs more than the slack.
        ranks = [Rank](repeating: .binary, count: 20)
        ranks[10] = .insideParentheses
        XCTAssertNotEqual(lines(twenty, ranks, wrap: 90)?.first, 0...9)
        ranks = [Rank](repeating: .insideParentheses, count: 20)
        ranks[14] = .binary
        XCTAssertEqual(lines(twenty, ranks, wrap: 90), [0...13, 14...19], "70 wide, 40 % past the narrowest")
        XCTAssertEqual(lines(twenty, [Rank](repeating: .insideParentheses, count: 20), wrap: 90), [0...9, 10...19])
        // A piece wider than a line widens the lines to it (no
        // threshold), and a break must save at least the indent it costs:
        // what stands before the widest piece, or comes after it, stays on
        // its line when breaking it off would save less.
        XCTAssertEqual(lines([10, 40, 10], wrap: 35), [0...0, 1...1, 2...2])
        XCTAssertEqual(lines([40, 10, 10, 10], wrap: 35, indent: 5), [0...0, 1...3])
        XCTAssertNil(lines([20, 40], wrap: 35, indent: 15), "the head saves 60 − 55 < 15: one line")
        XCTAssertEqual(lines([22, 50, 10, 10, 10], wrap: 30, indent: 20), [0...1, 2...4], "the head stays: 72 − 70")
        XCTAssertNil(lines([50, 5], wrap: 30, indent: 20), "the tail saves 5 < 20: one line")
        XCTAssertEqual(lines([50, 30], wrap: 30, indent: 20), [0...0, 1...1], "the tail saves 30: its own line")
        XCTAssertEqual(MathLineBreaking.narrowestLine(widths: [22, 50, 10, 10, 10], leads: [0, 0, 0, 0, 0],
                                                      joins: [0, 0, 0, 0, 0], indent: 20), 72)
        XCTAssertEqual(MathLineBreaking.narrowestLine(widths: [22, 50, 5], leads: [0, 0, 0], joins: [0, 0, 0],
                                                      indent: 20), 77, "head and tail both stay")
        // No breaking: a single piece, or all of it on one line (10 + 40 is
        // narrower than the indented 55).
        XCTAssertNil(lines([10], wrap: 35))
        XCTAssertNil(lines([10, 10], wrap: 35))
        XCTAssertNil(lines([10, 40], wrap: 35, indent: 15))
        // Past `maximumBalancedPieces`: the filled lines.
        let many = [CGFloat](repeating: 1, count: MathLineBreaking.maximumBalancedPieces + 1) + [0.5]
        XCTAssertEqual(lines(many, wrap: 100), filled(many, wrap: 100))
        // Linear in the pieces for a count of lines: the search's steps per
        // piece and line stay the same as the pieces double (each pass is one
        // sweep over the pieces per count of lines).
        var perPiece: [Double] = []
        for count in [32, 64, 128] {
            let widths = (0..<count).map { CGFloat(($0 * 5) % 11 + 4) }
            let before = MathLineBreaking.partitionStepsForTesting
            let made = lines(widths, wrap: CGFloat(count) * 2.5)
            XCTAssertNotNil(made)
            perPiece.append(Double(MathLineBreaking.partitionStepsForTesting - before)
                            / Double(count * max(1, made?.count ?? 1)))
        }
        XCTAssertLessThan(perPiece.max() ?? 0, 4 * Double(MathLineBreaking.bisections + 2), "\(perPiece)")
        XCTAssertLessThan((perPiece.last ?? 0) / (perPiece.first ?? 1), 1.3, "steps grow with the pieces: \(perPiece)")
    }

    /// The pieces' widths add up to the lines the engine typesets, exactly: a
    /// line of pieces i…j is as wide as their widths, the joins between them
    /// (the space after a script, the spaces a piece ends with, a glyph's
    /// ink past its advance), less the space a continuation
    /// line's empty first atom leaves — so choosing lines needs no typeset
    /// per choice.
    func testThePiecesAddUpToTheLinesTheEngineTypesets() {
        let formulas = [
            Self.wideBoard[0], Self.wideBoard[1],
            (1...12).map { "(a_{\($0)} + b)^{2}" }.joined(separator: " + "),
            (1...12).map { #"\frac{\#($0)}{x} + \sqrt{y_{\#($0)}}"# }.joined(separator: " = "),
            #"\color{red} "# + Self.wideBoard[0],
            "x = " + (1...10).map { #"\color{blue} a_{\#($0)}^{2} + \color{red} b"# }.joined(separator: " - "),
        ] + Self.spacedFormulas
        let font = MathFont.latinModernFont.mtfont(size: 20)
        for latex in formulas {
            guard let analysis = MathFormula.breakAnalysis(latex, fontSize: 20) else { XCTFail(latex); continue }
            let count = analysis.widths.count
            XCTAssertGreaterThan(count, 3, latex)
            for range in [0...1, 0...(count / 2), 1...(count - 1), (count / 3)...(count / 3 + 2), (count - 2)...(count - 1)] {
                guard let display = MathFormula.line(analysis.list.lineList(range), font: font) else {
                    XCTFail(latex); continue
                }
                let first = range.lowerBound
                let actual = display.width - (first > 0 ? MathFormula.lead(of: display) : 0)
                let model = analysis.widths[range].reduce(0, +) + analysis.joins[(first + 1)...range.upperBound].reduce(0, +)
                    - (first > 0 ? analysis.leads[first] : 0)
                XCTAssertEqual(actual, model, accuracy: 0.0001, "\(latex.prefix(30)) pieces \(range)")
            }
        }
    }

    /// Five wide formulas (a 26-term sum, a
    /// chain of `=`, a 3 × 16 matrix, an `aligned` of two long lines, a
    /// fraction of 30 terms over 30).
    private static var wideBoard: [String] {
        let sum = (1...26).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{26} a_i"#
        let chain = #"(a+b)^4 = (a+b)^2 (a+b)^2 = (a^2 + 2ab + b^2)(a^2 + 2ab + b^2) = a^4 + 2a^3 b + a^2 b^2 + 2a^3 b + 4a^2 b^2 + 2ab^3 + a^2 b^2 + 2ab^3 + b^4 = a^4 + 4a^3 b + 6a^2 b^2 + 4ab^3 + b^4"#
        let row = { (i: Int) in (1...16).map { "a_{\(i),\($0)} x_{\($0)}" }.joined(separator: " & ") }
        let matrix = #"A = \begin{pmatrix} "# + (1...3).map(row).joined(separator: #" \\ "#) + #" \end{pmatrix}"#
        let line = { (f: String, c: String) in
            "\(f)(x) &= " + (1...20).map { "\(c)_{\($0)} x^{\($0)}" }.joined(separator: " + ")
        }
        let aligned = #"\begin{aligned} "# + [line("f", "a"), line("g", "b")].joined(separator: #" \\ "#)
            + #" \end{aligned}"#
        let fraction = #"\frac{"# + (1...30).map { "a_{\($0)}" }.joined(separator: " + ") + "}{"
            + (1...30).map { "b_{\($0)}" }.joined(separator: " + ") + "}"
        return [sum, chain, matrix, aligned, fraction]
    }

    /// Past the floor a formula that can break is broken: every line within
    /// the wrap width, the block drawn at the floor's scale (0.7) and never
    /// wider than the column, the first line at the left, every
    /// other one starting with its operator, the operator a quad in, a
    /// leading `+` spaced as inside the formula, the ink of each line clear
    /// of the next (the limits of a sum), nothing lost or repeated, the
    /// widest line as narrow as the line count allows (the 26-term sum at
    /// 610 pt: two halves, not a full line and a tail).
    @MainActor
    func testAFormulaTooWideAtHalfSizeBreaksIntoLines() {
        let fontSize = BlockLayout.Math.fontSize
        let indent = BlockLayout.Math.continuationIndent * fontSize
        let medium = 4 * fontSize / 18
        for latex in Self.wideBoard.prefix(2) + [#"\color{red} "# + Self.wideBoard[0]] {
            guard let natural = MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: .black,
                                                          background: .white) else { XCTFail(latex); continue }
            for column: CGFloat in [610, 450, 285, 270] {
                let label = "\(latex.prefix(30)) in \(column)"
                guard let layout = MathFormula.displayLayout(latex, fontSize: fontSize, textColor: .black,
                                                             background: .white, columnWidth: column)
                else { XCTFail(label); continue }
                XCTAssertFalse(layout.display === natural.display, "\(label): broken")
                let lines = layout.display.subDisplays.compactMap { $0 as? MTMathListDisplay }
                XCTAssertEqual(lines.count, layout.display.subDisplays.count, label)
                XCTAssertGreaterThan(lines.count, 1, label)
                let wrap = BlockLayout.Math.wrapWidth(columnWidth: column)
                XCTAssertEqual(layout.lineCount, lines.count, label)
                let box = BlockLayout.Math.displayFrame(formula: layout.size, isBroken: true, columnWidth: column)
                XCTAssertLessThanOrEqual(box.width, column, "\(label): never wider than the column")
                let scale = BlockLayout.Math.displayScale(formulaWidth: layout.size.width, isBroken: true,
                                                          columnWidth: column)
                XCTAssertEqual(scale, BlockLayout.Math.minimumDisplayScale, accuracy: 0.0001,
                               "\(label): drawn at the floor (the widest line fits the wrap)")
                XCTAssertEqual(Self.text(of: layout.display), Self.text(of: natural.display),
                               "\(label): every atom once, in order")
                XCTAssertEqual(Self.text(of: lines[0]).first, Self.text(of: natural.display).first,
                               "\(label): the first line starts as the formula")
                for (number, line) in lines.enumerated() {
                    XCTAssertLessThanOrEqual(line.position.x + line.width, wrap + 0.5, "\(label) line \(number)")
                    if number == 0 {
                        XCTAssertEqual(line.position.x, 0, label)
                    } else {
                        let text = Self.text(of: line)
                        XCTAssertTrue(["+", "=", "-"].contains(String(text.first ?? " ")),
                                      "\(label) line \(number) starts with its operator: \(text)")
                        let subDisplays = line.subDisplays
                        guard subDisplays.count > 1 else { XCTFail(label); continue }
                        XCTAssertEqual(line.position.x + subDisplays[0].position.x, indent, accuracy: 0.001,
                                       "\(label) line \(number): the operator a quad in")
                        if text.first == "+" {
                            let after = subDisplays[1].position.x - (subDisplays[0].position.x + subDisplays[0].width)
                            XCTAssertEqual(after, medium, accuracy: 0.01, "\(label) line \(number): a binary `+`")
                        }
                    }
                    if number < lines.count - 1 {
                        // The ink of this line and the next keep the gap.
                        let above = MathFormula.drawnBox(of: line).offsetBy(dx: 0, dy: line.position.y)
                        let next = lines[number + 1]
                        let below = MathFormula.drawnBox(of: next).offsetBy(dx: 0, dy: next.position.y)
                        XCTAssertGreaterThanOrEqual(above.minY - below.maxY,
                                                    BlockLayout.Math.brokenLineGap * fontSize - 0.01,
                                                    "\(label) lines \(number), \(number + 1): clear")
                        XCTAssertGreaterThanOrEqual(line.position.y - next.position.y,
                                                    BlockLayout.Math.brokenLineSpacing * fontSize - 0.01, label)
                    }
                }
                // Balanced: no line far narrower than the widest unless a
                // relation (or the line count) asks for it.
                if latex.hasPrefix("a_{1}"), column == 610 {
                    XCTAssertEqual(lines.count, 2, label)
                    XCTAssertEqual(scale * fontSize, 14, accuracy: 0.001,
                                   "\(label): the body text's 14 pt (18.4 when it grew to fill the column)")
                }
                // The chain: a line starts at a `=` wherever one is near the balanced break.
                if latex.hasPrefix("(a+b)^4"), column < 400 {
                    XCTAssertEqual(Self.text(of: lines[0]).filter { $0 == "(" }.count,
                                   Self.text(of: lines[0]).filter { $0 == ")" }.count,
                                   "\(label): no line ends inside parentheses")
                    XCTAssertEqual(Self.text(of: lines[1]).first, "=", label)
                }
            }
        }
    }

    /// A top-level colour switch does not make the rest of the formula
    /// unbreakable (the engine's \color would hold it as one atom): its run
    /// breaks like the rest and every line carries its colour; text before
    /// the switch keeps the formula's colour; a colour group nested in the
    /// run stays one piece. Through the renderer and the colour rule, on a
    /// light page.
    @MainActor
    func testABreakFallsInsideATopLevelColourRun() {
        let fontSize = BlockLayout.Math.fontSize
        let red = MathColorRule.drawnColor(NSColor(red: 1, green: 0, blue: 0, alpha: 1), on: .white, textColor: .black)
        let terms = (1...26).map { "a_{\($0)}" }.joined(separator: " + ")
        func layoutRuns(_ latex: String, _ column: CGFloat) -> [[(text: String, color: NSColor?)]] {
            guard let layout = MathFormula.displayLayout(latex, fontSize: fontSize, textColor: .black,
                                                         background: .white, columnWidth: column) else { return [] }
            return layout.display.subDisplays.map { Self.runs(of: $0) }
        }
        let lines = layoutRuns(#"x = \color{red} "# + terms, 285)
        XCTAssertGreaterThan(lines.count, 1, "it breaks")
        for (number, line) in lines.enumerated() {
            for run in line where !(number == 0 && "x=".contains(run.text)) {
                XCTAssertTrue(Self.same(run.color, red), "line \(number): \(run.text) in the run's colour")
            }
        }
        XCTAssertTrue(lines.first?.filter { "x=".contains($0.text) }.allSatisfy { Self.same($0.color, .black) } ?? false,
                      "before the switch: the formula's colour")
        // A second switch takes over on the lines after it.
        let two = layoutRuns(#"\color{red} "# + terms + #" = \color{blue} b + c"#, 285)
        let blue = NSColor(red: 0, green: 0, blue: 1, alpha: 1)
        XCTAssertTrue(two.last?.contains { $0.text == "c" && Self.same($0.color, blue) } ?? false, "\(two.last ?? [])")
        // A nested group of the same length stays one piece: too wide for a
        // line, the formula cannot break and shrinks.
        let nested = #"x = \color{red} {\color{blue} "# + terms + "}"
        let natural = MathFormula.cachedDisplay(nested, fontSize: fontSize, textColor: .black, background: .white)
        XCTAssertTrue(MathFormula.displayLayout(nested, fontSize: fontSize, textColor: .black, background: .white,
                                                columnWidth: 285)?.display === natural?.display, "one piece")
        // Control: the formula as the engine reads it (no switch taken out)
        // has no break point after the switch.
        let atoms = MathFormula.parse(#"x = \color{red} "# + terms)?.finalized.atoms ?? []
        XCTAssertEqual(MathLineBreaking.breakPoints(in: atoms), [1], "only before the `=`")
    }

    /// What cannot break shrinks below the floor to the column, keeping its
    /// own layout: a matrix after `A =` (breaking `A` off would save less
    /// than the continuation indent), `aligned`, a wide fraction, a run of
    /// `\text`, a formula without a break point. Nothing is ever wider than
    /// the column.
    @MainActor
    func testAFormulaThatCannotBreakShrinksToTheColumn() {
        let fontSize = BlockLayout.Math.fontSize
        let unbreakable = Array(Self.wideBoard.suffix(3)) + [
            #"\text{"# + String(repeating: "a long sentence of words ", count: 8) + "}",
            String(repeating: "x y z ", count: 60),
        ]
        for latex in unbreakable {
            guard let natural = MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: .black,
                                                          background: .white) else { XCTFail(latex); continue }
            for column: CGFloat in [610, 285, 120] {
                let label = "\(latex.prefix(30)) in \(column)"
                XCTAssertTrue(BlockLayout.Math.needsBreaking(formulaWidth: natural.size.width, columnWidth: column),
                              "\(label): past the floor")
                let layout = MathFormula.displayLayout(latex, fontSize: fontSize, textColor: .black,
                                                       background: .white, columnWidth: column)
                XCTAssertTrue(layout?.display === natural.display, "\(label): its own layout")
                XCTAssertEqual(layout?.lineCount, 1, label)
                let box = BlockLayout.Math.displayFrame(formula: natural.size, isBroken: false, columnWidth: column)
                XCTAssertEqual(box.width, column, "\(label): shrunk to the column")
                XCTAssertLessThan(BlockLayout.Math.displayScale(formulaWidth: natural.size.width, isBroken: false,
                                                                columnWidth: column),
                                  BlockLayout.Math.minimumDisplayScale, "\(label): below the floor")
            }
        }
    }

    /// One layout for the row, the view and print, at every width: the
    /// measurer's height is the view's box, the view draws the layout of the
    /// column it is handed, print (`PrintableMathBlockView`, compiled only) asks the
    /// same function (`MathFormula.displayBlock`) with the printed column
    /// (532 pt is among the widths); the accessibility label stays the
    /// whole LaTeX.
    @MainActor
    func testABrokenFormulaIsMeasuredAsItIsDrawnAndPrinted() {
        let theme = Self.lightTheme
        let chrome = 2 * BlockLayout.Math.verticalPadding + 2 * BlockLayout.Document.mathOuterVerticalPadding
        for latex in Self.wideBoard + [#"x = \color{red} "# + Self.wideBoard[0]] {
            let view = MathFormulaView()
            view.show(latex, fontSize: BlockLayout.Math.fontSize, textColor: NSColor(theme.textColor),
                      background: NSColor(theme.backgroundColor), columnWidth: 0)
            XCTAssertEqual(view.accessibilityLabel(), latex)
            for column: CGFloat in [900, 610, 532, 450, 300, 285, 270, 200] {
                let block = MarkdownBlock(id: "m", content: .mathBlock(latex: latex), sourceLine: 0)
                let row = BlockHeightMeasurer.measure(blocks: [block], theme: theme, fontScale: 1,
                                                      contentWidth: column, math: .swiftMath).table.heights[0]
                view.show(latex, fontSize: BlockLayout.Math.fontSize, textColor: NSColor(theme.textColor),
                          background: NSColor(theme.backgroundColor), columnWidth: column)
                let box = view.boxSize
                let label = "\(latex.prefix(30)) in \(column)"
                XCTAssertEqual(row - chrome, box.height, accuracy: 0.0001, "\(label): measured = drawn")
                XCTAssertLessThanOrEqual(box.width, column, label)
                view.frame = CGRect(origin: .zero, size: box)
                XCTAssertTrue(Self.sameLines(view.drawn?.layout, view.layout(inColumn: column)),
                              "\(label): the view draws the measured layout")
                // Print: the same function, black on white paper, the same box.
                let printed = MathFormula.displayBlock(latex, fontSize: BlockLayout.Math.fontSize, textColor: .black,
                                                       background: .white, columnWidth: column)
                XCTAssertEqual(printed?.box.size, box, "\(label): printed as drawn")
                XCTAssertEqual(printed?.layout.lineCount, view.layout(inColumn: column)?.lineCount, label)
            }
        }
    }

    /// A width change typesets nothing for a formula that fits (on one line
    /// at any scale down to half), and for a broken one only when the column
    /// crosses a `wrapBucket` — then one typeset per line: the pieces were
    /// measured once, on the first break (one typeset each), and choosing
    /// lines is arithmetic. The view at the measurer's width typesets
    /// nothing more. Broken layouts and measured pieces are bounded. Work
    /// counters, no clock.
    @MainActor
    func testAResizeTypesetsOnlyWhenTheBucketChanges() {
        let theme = Self.lightTheme
        // Whatever ran before: earlier the shared caches were dropped
        // wholesale at their limits, so a count of typesets depended on how
        // full they were (473 / 490 / 511 entries gave 39 /
        // 22 / 1 typesets where 0 was asserted). The worst start — a full
        // picture cache —, then the seam.
        Self.fillPictureCache()
        MathFormula.resetCachesForTesting()
        // A fixed id, never a random one: about 1 % of random ids made the
        // long formulas wider than 382 pt holds at 0.7, so they broke and
        // typeset at every width ("105 vs 0"). The caches were reset above.
        let id = "0A1B2C3D"
        // A document of ordinary formulas, some scaled at narrow widths (the
        // longest, 531 pt, stays on one line down to 372 pt at 0.7).
        let ordinary = (0..<40).map { index in
            MarkdownBlock(id: "o\(index)", content: .mathBlock(latex: #"\frac{a_{\#(index)}}{b} + \sqrt{x} = \text{\#(id)}"#
                + (index % 4 == 0 ? String(repeating: " + c", count: 10) : "")), sourceLine: index)
        }
        _ = BlockHeightMeasurer.measure(blocks: ordinary, theme: theme, fontScale: 1, contentWidth: 700, math: .swiftMath)
        var before = MathFormula.typesetsForTesting
        for column in stride(from: CGFloat(690), through: 380, by: -7) {
            _ = BlockHeightMeasurer.measure(blocks: ordinary, theme: theme, fontScale: 1, contentWidth: column,
                                            math: .swiftMath)
        }
        XCTAssertEqual(MathFormula.typesetsForTesting - before, 0, "formulas that fit: no typeset per width")
        // A broken one: its pieces once, then per bucket one typeset per line.
        let latex = Self.wideBoard[0] + " + \\text{\(id)}"
        let wide = MarkdownBlock(id: "w", content: .mathBlock(latex: latex), sourceLine: 0)
        _ = BlockHeightMeasurer.measure(blocks: [wide], theme: theme, fontScale: 1, contentWidth: 2000, math: .swiftMath)
        before = MathFormula.typesetsForTesting
        _ = BlockHeightMeasurer.measure(blocks: [wide], theme: theme, fontScale: 1, contentWidth: 288, math: .swiftMath)
        let pieces = MathFormula.breakAnalysis(latex, fontSize: BlockLayout.Math.fontSize)?.widths.count ?? 0
        let lines = { (column: CGFloat) in
            MathFormula.displayLayout(latex, fontSize: BlockLayout.Math.fontSize, textColor: NSColor(theme.textColor),
                                      background: MathGround.page(theme), columnWidth: column)?.display.subDisplays.count ?? 0
        }
        XCTAssertEqual(pieces, 28)
        XCTAssertEqual(MathFormula.typesetsForTesting - before, pieces + lines(288), "the pieces once, then the lines")
        before = MathFormula.typesetsForTesting
        for column in stride(from: CGFloat(288), through: 319.5, by: 0.5) {
            _ = BlockHeightMeasurer.measure(blocks: [wide], theme: theme, fontScale: 1, contentWidth: column,
                                            math: .swiftMath)
        }
        XCTAssertEqual(MathFormula.typesetsForTesting - before, 0, "within a bucket: no typeset")
        _ = BlockHeightMeasurer.measure(blocks: [wide], theme: theme, fontScale: 1, contentWidth: 320, math: .swiftMath)
        XCTAssertEqual(MathFormula.typesetsForTesting - before, lines(320), "a new bucket: its lines alone")
        before = MathFormula.typesetsForTesting
        let view = MathFormulaView()
        view.show(latex, fontSize: BlockLayout.Math.fontSize, textColor: NSColor(theme.textColor),
                  background: NSColor(theme.backgroundColor), columnWidth: 320)
        _ = view.boxSize
        XCTAssertEqual(MathFormula.typesetsForTesting - before, 0, "the view takes the measurer's layout")
        // Bounded: far more broken layouts and pieces than the budgets hold (one per font size).
        let short = (1...20).map { "a_{\($0)}" }.joined(separator: " + ")
        for step in 0..<600 {
            _ = MathFormula.displayLayout(short, fontSize: 10 + CGFloat(step) / 100, textColor: .black,
                                          background: .white, columnWidth: 60)
        }
        XCTAssertLessThanOrEqual(MathFormula.pictureCostForTesting, MathFormula.pictureBudget)
        XCTAssertLessThanOrEqual(MathFormula.geometryCostForTesting, MathFormula.geometryBudget)
    }

    // MARK: - v1.17: a hostile formula cannot hang the window

    /// A formula nested deeper than the parser's stack allows fails to parse
    /// (`MTMathListBuilder.maximumDepth`, local edit 4), and one whose lists
    /// nest deeper than `MathInk.maximumNesting` is never handed to the
    /// typesetter: either way a `$$` block shows its source (`typesets` is
    /// false), an inline one its italic literal, a quote's its code-font
    /// source, print its source — and nothing crashes in this Debug build,
    /// where upstream's parser overflowed the stack at 544 nested `\sqrt{`
    /// and 740 unbraced `\sqrt`. Deciding costs time linear in the formula
    /// (1 000 nested `\sqrt` cost 5.5 s per typeset before). Formulas within
    /// the limits still draw: 40 nested fractions, 64 nested scripts, a
    /// 400-row `aligned` of 6 400 commands.
    @MainActor
    func testADeeplyNestedFormulaIsShownAsItsSourceAtLinearCost() {
        let theme = Self.lightTheme
        func repeated(_ open: String, _ count: Int, _ middle: String, _ close: String = "") -> String {
            String(repeating: open, count: count) + middle + String(repeating: close, count: count)
        }
        let shapes: [(String, (Int) -> String)] = [
            ("sqrt", { repeated(#"\sqrt{"#, $0, "x", "}") }),
            ("power", { repeated("x^{", $0, "y", "}") }),
            ("frac", { repeated(#"\frac{1}{"#, $0, "x", "}") }),
            ("group", { repeated(#"\left("#, $0, "x", #"\right)"#) }),
            ("environment", { repeated(#"\begin{matrix}"#, $0, "x", #"\end{matrix}"#) }),
            ("colour", { repeated(#"\color{#FF0000}{"#, $0, "x", "}") }),
            ("bare sqrt", { repeated(#"\sqrt"#, $0, " x") }),
            ("bare frac", { repeated(#"\frac1"#, $0, "2") }),
            ("bare colour", { repeated(#"\color{#FF0000}"#, $0, "x") }),
        ]
        for (name, nested) in shapes {
            for depth in [100, 1000, 5000] {
                let deep = nested(depth)
                XCTAssertFalse(MathRendering.swiftMath.typesets(deep), "\(name) \(depth): a $$ block shows its source")
                XCTAssertNil(MathRendering.swiftMath.inlineImage(deep, theme, 14), "\(name) \(depth): the italic literal")
                XCTAssertNil(MathRendering.swiftMath.displayInText?(deep, theme, 20, nil, MathGround.page(theme)),
                             "\(name) \(depth)")
                XCTAssertNil(MathFormula.render(deep, fontSize: 14, textColor: .black, background: .white),
                             "\(name) \(depth): print")
            }
            let shallow = nested(12)
            XCTAssertTrue(MathRendering.swiftMath.typesets(shallow), "\(name): within the limits")
            XCTAssertNotNil(MathRendering.swiftMath.inlineImage(shallow, theme, 14), name)
        }
        // The parser's limit: past it the parse fails, below it it does not.
        var error: NSError?
        XCTAssertNil(MTMathListBuilder.build(fromString: repeated(#"\sqrt"#, MTMathListBuilder.maximumDepth, " x"),
                                             error: &error))
        XCTAssertNotNil(error)
        error = nil
        XCTAssertNotNil(MTMathListBuilder.build(fromString: repeated(#"\sqrt"#, MTMathListBuilder.maximumDepth - 2, " x"),
                                                error: &error))
        XCTAssertNil(error)
        // The list limit: 64 nested scripts typeset, 65 do not.
        let atLimit = shapes[1].1(MathInk.maximumNesting - 1), past = shapes[1].1(MathInk.maximumNesting)
        let list = MTMathListBuilder.build(fromString: atLimit, error: &error)
        XCTAssertEqual(MathInk.nesting(of: list, limit: 1000), MathInk.maximumNesting)
        XCTAssertTrue(MathInk.nestsWithinLimit(list))
        XCTAssertNotNil(MathFormula.typeset(atLimit, fontSize: 14, textColor: .black, background: .white))
        XCTAssertFalse(MathInk.nestsWithinLimit(MTMathListBuilder.build(fromString: past, error: &error)))
        XCTAssertNil(MathFormula.typeset(past, fontSize: 14, textColor: .black, background: .white))
        // Deep but fine, and long but flat.
        XCTAssertTrue(MathRendering.swiftMath.typesets(shapes[2].1(40)), "40 nested fractions")
        let greek = #"\alpha + \beta + \gamma + \delta + \epsilon + \zeta + \eta + \theta + \iota + \kappa + "#
            + #"\lambda + \mu + \nu + \xi + \pi"#
        let rows = (1...400).map { #"a_{\#($0)} &= "# + greek + #" \\"# }
        let aligned = #"\begin{aligned} "# + rows.joined(separator: " ") + #" \end{aligned}"#
        // 6 402 commands: more than the 5 000 a byte scan once allowed.
        XCTAssertEqual(aligned.components(separatedBy: #"\"#).count - 1, 6402 + 400, "\\\\ counts twice")
        XCTAssertTrue(MathRendering.swiftMath.typesets(aligned), "400 rows")
        // Linear: past the list limit, 3× the nesting costs about 3× (the
        // parse and the walk), not the typesetter's growth (`\frac`: 9×).
        let result = CostScaling.compare(small: 80, factor: 3, limit: 5) { n in
            let latex = shapes[2].1(n)
            return { _ = MathFormula.typeset(latex, fontSize: 14, textColor: .black, background: .white) }
        }
        XCTAssertLessThan(result.ratio, 5, "\(result)")
        // And past the parser's limit too: 8× the input costs about 8×.
        let chains = CostScaling.compare(small: 1000, limit: 24) { n in
            let latex = shapes[6].1(n)
            return { _ = MathFormula.typeset(latex, fontSize: 14, textColor: .black, background: .white) }
        }
        XCTAssertLessThan(chains.ratio, 24, "\(chains)")
    }

    /// A `$$` block is typeset once per parse for its row and its view, and
    /// not again when the window's width changes; the `typesets` check is
    /// one more (black on white, print's key). Before: three per parse and
    /// one per width change. A work counter, not a cache probe: the count
    /// holds whatever the cache held before (a fresh formula, every step
    /// after its first typeset is a lookup of the entry just made).
    @MainActor
    func testADisplayFormulaIsTypesetOnceForItsRowAndItsView() {
        let theme = Self.lightTheme
        let latex = #"\frac{a}{b} + \text{"# + UUID().uuidString + "}"
        let parsed = MarkdownBlockParser(theme: theme, fontScale: 1).parse("$$\n" + latex + "\n$$")
        MathFormula.resetCachesForTesting()   // whatever ran before
        let before = MathFormula.typesetsForTesting
        // The parse task's main-actor step, then a width change.
        let blocks = MathRendering.swiftMath.substitutingUntypesettableMath(in: parsed)
        guard case .mathBlock = blocks.first?.content else { return XCTFail("a $$ block") }
        let raw = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600, math: nil)
        let measured = BlockHeightMeasurer.measureMathRows(raw.mathPendingRows, in: raw, blocks: blocks, theme: theme,
                                                           fontScale: 1, contentWidth: 600, math: .swiftMath)
        // (about 512 pt wide: still one line, scaled, at 400)
        let narrower = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 400,
                                                   math: nil)
        _ = BlockHeightMeasurer.measureMathRows(narrower.mathPendingRows, in: narrower, blocks: blocks, theme: theme,
                                                fontScale: 1, contentWidth: 400, math: .swiftMath)
        // The view.
        let view = MathFormulaView()
        view.show(latex, fontSize: BlockLayout.Math.fontSize, textColor: NSColor(theme.textColor),
                  background: NSColor(theme.backgroundColor), columnWidth: 600)
        XCTAssertEqual(MathFormula.typesetsForTesting - before, 2, "the check, then one for row and view")
        XCTAssertEqual(view.naturalSize.height,
                       measured.table.heights[0] - 2 * BlockLayout.Math.verticalPadding
                       - 2 * BlockLayout.Document.mathOuterVerticalPadding)
        // Bounded.
        for index in 0..<2000 {
            _ = MathFormula.cachedDisplay((1...12).map { "x_{\(index),\($0)}" }.joined(separator: " + "), fontSize: 7,
                                          textColor: .black, background: .white)
        }
        XCTAssertLessThanOrEqual(MathFormula.pictureCostForTesting, MathFormula.pictureBudget)
    }

    /// A `$$` formula reads to accessibility as an image labelled with its
    /// LaTeX source.
    @MainActor
    func testADisplayFormulaIsAnImageLabelledWithItsSource() {
        let view = MathFormulaView()
        let latex = #"\frac{a}{b} + \sqrt[3]{x}"#
        view.show(latex, fontSize: 20, textColor: .black, background: .white, columnWidth: 0)
        XCTAssertTrue(view.isAccessibilityElement())
        XCTAssertEqual(view.accessibilityRole(), .image)
        XCTAssertEqual(view.accessibilityLabel(), latex)
    }

    /// The colour rule reaches the `$$` view too: an author's black on a dark
    /// theme is drawn in the text colour.
    @MainActor
    func testTheDisplayViewDrawsWithTheColourRule() {
        let theme = Self.darkTheme
        let view = MathFormulaView()
        view.show(#"\textcolor{#000000}{x = 2}"#, fontSize: 20, textColor: NSColor(theme.textColor),
                  background: NSColor(theme.backgroundColor), columnWidth: 0)
        view.frame = CGRect(origin: .zero, size: view.naturalSize)
        let background = NSColor(theme.backgroundColor)
        let shown = NSImage(size: view.naturalSize)
        shown.addRepresentation(Self.bitmap(view.naturalSize, background: background) { view.draw(view.bounds) })
        XCTAssertGreaterThan(Self.visiblePixels(shown, on: background), 0)
    }

    // MARK: - v1.17: wide formulas — bounds and line counts

    /// Only a group the parser flattens into the list — a bare one, a
    /// font command's argument — and that could hold a break point counts
    /// toward `maximumGroups` (each such group costs two parses). Earlier
    /// every top-level `{` counted, a fraction's two arguments too:
    /// 33 fractions (66 groups), 33 second derivatives and 69 terms with
    /// `\mathrm{d}x` never broke and shrank to about 0.3 at 300 pt (now
    /// broken and drawn at the floor's 0.7). Control:
    /// with every `{` counted, the three return nil and stay on one line.
    func testCommandArgumentsDoNotCountAsGroups() {
        let fractions = (1...33).map { #"\frac{1}{\#($0)}"# }.joined(separator: " + ")
        let derivatives = (1...33).map { #"\frac{\partial^2 u}{\partial x_{\#($0)}^2}"# }.joined(separator: " + ")
        let differentials = (1...69).map { #"f_{\#($0)}\,\mathrm{d}x"# }.joined(separator: " + ")
        for latex in [fractions, derivatives, differentials] {
            let label = String(latex.prefix(40))
            XCTAssertNotNil(MathLineBreaking.groupedAtoms(in: latex), label)
            guard let natural = MathFormula.cachedDisplay(latex, fontSize: 20, textColor: .black, background: .white),
                  let layout = MathFormula.displayLayout(latex, fontSize: 20, textColor: .black, background: .white,
                                                         columnWidth: 300) else { XCTFail(label); continue }
            XCTAssertFalse(layout.display === natural.display, "\(label): broken at 300 pt")
            XCTAssertEqual(BlockLayout.Math.displayScale(formulaWidth: layout.size.width, isBroken: true, columnWidth: 300),
                           BlockLayout.Math.minimumDisplayScale, accuracy: 0.0001, label)
        }
        // What is read as one atom, what is flattened (kept whole, a line may start before it).
        let cases: [(String, String)] = [
            (#"\sqrt[3]{a+b} + c = {d + e}"#, "□|+c|=d+e"),
            (#"x^{2}{a + b} = c"#, "xa+b|=c"),
            (#"\mathrm{d}x + {a + b} = c"#, "dx|+a+b|=c"),
            (#"\hat{a} + \textcolor{red}{b + c} = {d - e}"#, "\u{0302}|+□|=d−e"),
            // A command takes as many groups as it has
            // arguments; the group after them is bare, so no line starts
            // inside it (earlier every group after a command was
            // read as one of its arguments).
            (#"\frac{a}{b}{c + d} + e = f"#, "□c+d|+e|=f"),
            (#"\textcolor{red}{a}{b + c} = d"#, "□b+c|=d"),
            (#"\sqrt[3]{a}{b + c} = d"#, "□b+c|=d"),
        ]
        for (latex, expected) in cases { XCTAssertEqual(Self.breaks(latex), expected, latex) }
    }

    /// The colour pass reads each byte a bounded number of times, closed
    /// nested chains too. Earlier a command whose second or third
    /// argument (or the `{` after a `[model]`) was missing decoded its first
    /// argument and went on INSIDE it, so the next nested command decoded the
    /// same text again: `\fcolorbox{` × k then `}` × k took 0.28 s at 75 KB
    /// and 4.4 s at 240 KB. A work counter, not the clock: the bytes the pass
    /// visits, decodes or copies, for n and 4n (a quadratic pass gives about
    /// 16×, and fails in milliseconds instead of hanging). Control: without
    /// `maximumColourBytes` and with the pass going on after the command's
    /// name, the closed chains grow about 16×.
    func testTheColourPassReadsEachByteABoundedNumberOfTimes() {
        let chains: [(String, (Int) -> String)] = [
            (#"\fcolorbox{"#, { String(repeating: "}", count: $0) }),
            (#"\fcolorbox{red}{"#, { String(repeating: "}", count: $0) }),
            (#"\definecolor{"#, { String(repeating: "}", count: $0) }),
            (#"\definecolor{a}{rgb}{"#, { String(repeating: "}", count: $0) }),
            (#"\textcolor{"#, { String(repeating: "}", count: $0) }),
            (#"\colorbox[rgb]{"#, { String(repeating: "}", count: $0) }),
            (#"\color{"#, { String(repeating: "}", count: $0) }),
            (#"\color["#, { _ in "]" }),
            (#"\color{"#, { _ in "" }), (#"\fcolorbox{"#, { _ in "" }), (#"\definecolor{"#, { _ in "" }),
        ]
        func work(_ latex: String) -> Int {
            let before = MathColorNames.prepareWorkForTesting
            _ = MathColorNames.prepare(latex)
            return MathColorNames.prepareWorkForTesting - before
        }
        for (open, close) in chains {
            let formula = { (n: Int) in String(repeating: open, count: n) + "x" + close(n) }
            let small = work(formula(200)), large = work(formula(800))
            let label = "\(open)…\(close(1))"
            XCTAssertGreaterThan(small, 0, label)
            XCTAssertLessThan(Double(large) / Double(small), 5, "\(label): \(small) → \(large)")
            XCTAssertLessThan(large, 8 * formula(800).utf8.count, "\(label): bytes read at most a few times each")
        }
        // A colour longer than any colour is none (drawn in the formula's colour).
        let long = String(repeating: "a", count: MathColorNames.maximumColourBytes + 1)
        XCTAssertEqual(MathColorNames.prepare(#"\textcolor{\#(long)}{x}"#).latex, #"\textcolor{}{x}"#)
        XCTAssertEqual(MathColorNames.prepare(#"\textcolor{red}{x}"#).latex, #"\textcolor{red}{x}"#)
        // Missing arguments: left as written (the parser decides).
        for latex in [#"\fcolorbox{red} x"#, #"\color[rgb] x"#, #"\definecolor{a}{rgb} x"#] {
            XCTAssertEqual(MathColorNames.prepare(latex).latex, latex)
        }
    }

    /// A formula that breaks gets the lines filling gives, or ONE more
    /// when that keeps more parentheses whole (`MathLineBreaking.lineCount`,
    /// the one place it is decided). Earlier the fewest breaks inside
    /// parentheses came first at any count: eight `(a + … + f)` groups at a
    /// 200 pt column took 8 lines where filling takes 5, and a fuzz of 20 000
    /// inputs found 472 past filling + 1. Here: eight four-term groups at a
    /// 256 pt column (filling 6 lines), and 1 500 random
    /// inputs of parenthesised runs checked against every partition (the
    /// count, no line past the wrap width, the fewest breaks inside
    /// parentheses any filling or filling + 1 lines allow). Control: the
    /// round-7 order (parentheses before lines, at any count) fails both.
    func testTheLinesAreTheFillingCountOrOneMore() {
        typealias Rank = MathLineBreaking.Rank
        /// A line of pieces i…j, as `lines` measures it.
        func extent(_ widths: [CGFloat], _ leads: [CGFloat], _ joins: [CGFloat], _ indent: CGFloat,
                    _ range: ClosedRange<Int>) -> CGFloat {
            var total = widths[range].reduce(0, +)
            for piece in range where piece > range.lowerBound { total += joins[piece] }
            return total - (range.lowerBound > 0 ? leads[range.lowerBound] - indent : 0)
        }
        func filling(_ widths: [CGFloat], _ leads: [CGFloat], _ joins: [CGFloat], _ indent: CGFloat,
                     wrap: CGFloat) -> Int? {
            var count = 0, first = 0
            while first < widths.count {
                guard extent(widths, leads, joins, indent, first...first) <= wrap else { return nil }
                var last = first
                while last + 1 < widths.count, extent(widths, leads, joins, indent, first...(last + 1)) <= wrap { last += 1 }
                count += 1
                first = last + 1
            }
            return count
        }
        // Eight groups, through the app's own layout.
        let groups = (1...8).map { group in
            "(" + (1...4).map { "a_{\(group)\($0)}" }.joined(separator: " + ") + ")"
        }.joined(separator: " + ")
        let indent = BlockLayout.Math.continuationIndent * 20
        let wrap = BlockLayout.Math.wrapWidth(columnWidth: 256)
        guard let analysis = MathFormula.breakAnalysis(groups, fontSize: 20),
              let filled = filling(analysis.widths, analysis.leads, analysis.joins, indent, wrap: wrap),
              let layout = MathFormula.displayLayout(groups, fontSize: 20, textColor: .black, background: .white,
                                                     columnWidth: 256) else { return XCTFail("eight groups") }
        XCTAssertEqual(filled, 6)
        XCTAssertLessThanOrEqual(layout.display.subDisplays.count, filled + 1, "filling gives \(filled)")
        // Random small inputs against every partition.
        var seed: UInt64 = 0x9E37_79B9_7F4A_7C15
        func random(_ bound: Int) -> Int {
            seed = seed &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int((seed >> 33) % UInt64(bound))
        }
        var checked = 0
        for _ in 0..<1500 {
            let count = 2 + random(10)
            let widths = (0..<count).map { _ in CGFloat(1 + random(20)) }
            let leads = (0..<count).map { _ in CGFloat(random(2)) }
            let joins = (0..<count).map { _ in CGFloat(random(2)) }
            // Runs of pieces inside parentheses, each opened by a top-level break.
            var ranks: [Rank] = []
            while ranks.count < count {
                ranks.append(random(4) == 0 ? .relation : .binary)
                ranks += [Rank](repeating: .insideParentheses, count: random(4))
            }
            ranks = Array(ranks.prefix(count))
            let indent = CGFloat(random(3))
            let wrap = CGFloat(20 + random(40))
            guard let made = MathLineBreaking.lines(widths: widths, leads: leads, joins: joins, ranks: ranks,
                                                    wrapWidth: wrap, indent: indent),
                  let filled = filling(widths, leads, joins, indent, wrap: wrap) else { continue }
            checked += 1
            let label = "\(widths) \(ranks.map(\.rawValue)) wrap \(wrap) indent \(indent)"
            XCTAssertTrue(made.count == filled || made.count == filled + 1, "\(made.count) lines, filling \(filled): \(label)")
            XCTAssertEqual(made.flatMap { Array($0) }, Array(0..<count), label)
            for line in made { XCTAssertLessThanOrEqual(extent(widths, leads, joins, indent, line), wrap + 0.001, label) }
            // The fewest breaks inside parentheses of every partition into filling or filling + 1 lines.
            var fewest = Int.max
            for mask in 0..<(1 << (count - 1)) {
                var starts = [0]
                for piece in 1..<count where mask & (1 << (piece - 1)) != 0 { starts.append(piece) }
                guard starts.count <= filled + 1 else { continue }
                let lines = starts.indices.map { starts[$0]...((($0 + 1) < starts.count ? starts[$0 + 1] : count) - 1) }
                guard lines.allSatisfy({ extent(widths, leads, joins, indent, $0) <= wrap }) else { continue }
                fewest = min(fewest, starts.dropFirst().filter { ranks[$0] == .insideParentheses }.count)
            }
            XCTAssertEqual(made.dropFirst().filter { ranks[$0.lowerBound] == .insideParentheses }.count, fewest, label)
        }
        XCTAssertGreaterThan(checked, 500)
    }

    /// A switch right after `^` or `_` colours only the script's atom
    /// (`x^\color{red}2 + y`: the 2 — earlier the rest of the group,
    /// `2 + y`, became the script); a script right after a switch keeps its
    /// base and takes the colour (`x\color{red}^2 + y`: x's red 2, then a red
    /// `+ y` — earlier a script of an empty base, which is TeX's own
    /// reading). Control: the earlier pass writes `x^\color{red}{2 + y}` and
    /// `x\color{red}{^2 + y}`.
    func testAColourSwitchNextToAScriptKeepsTheScriptsBase() {
        let red = Self.drawnOnTheLightPage(NSColor(red: 1, green: 0, blue: 0, alpha: 1))
        XCTAssertEqual(MathColorNames.prepare(#"x^\color{red}2 + y"#).latex, #"x^\color{red}{2} + y"#)
        XCTAssertEqual(MathColorNames.prepare(#"x^\color{red}{ab} + y"#).latex, #"x^\color{red}{ab} + y"#)
        XCTAssertEqual(MathColorNames.prepare(#"x_\color{red}\alpha + y"#).latex, #"x_\color{red}{\alpha} + y"#)
        XCTAssertEqual(MathColorNames.prepare(#"x\color{red}^2 + y"#).latex, #"x^\color{red}{2}\color{red}{ + y}"#)
        let cases: [(String, String, String)] = [
            (#"x^\color{red}2 + y"#, "2", "x+y"),
            (#"x^\color{red}\frac{a}{b} + y"#, "ab", "x+y"),
            (#"x\color{red}^2 + y"#, "2+y", "x"),
            (#"x\color{red}_1^2 + y"#, "12+y", "x"),
            (#"{x \color{red}^2} + y"#, "2", "x+y"),
        ]
        for (latex, coloured, plain) in cases {
            let drawn = split(latex, red)
            XCTAssertEqual(drawn.coloured.sorted(), coloured.sorted(), "\(latex): in the colour")
            XCTAssertEqual(drawn.text, plain, "\(latex): in the text colour")
            // No script of an empty base anywhere at the top level.
            var error: NSError?
            let list = MTMathListBuilder.build(fromString: MathColorNames.prepare(latex).latex, error: &error)
            XCTAssertNil(error, latex)
            for atom in list?.atoms ?? [] {
                let scripted = atom.superScript != nil || atom.subScript != nil
                XCTAssertFalse(scripted && atom.nucleus.isEmpty && !(atom is MTFraction), "\(latex): an empty base")
            }
            XCTAssertTrue(list?.atoms.first?.superScript != nil || list?.atoms.first?.subScript != nil
                          || latex.hasPrefix("{"), "\(latex): x keeps its script")
        }
        // The line breaker reads the same: x keeps its script, the run breaks like the rest.
        XCTAssertEqual(Self.breaks(#"x\color{red}^2 + y = z"#), "x|+y|=z")
        XCTAssertEqual(Self.breaks(#"x^\color{red}2 + y = z"#), "x|+y|=z")
        // Switches written one after another keep the atom's
        // script in BOTH passes — the main one (drawn) and the separating one
        // (the line breaker). Control: a second switch giving
        // `^` an empty base in the main pass only.
        let blue = Self.drawnOnTheLightPage(NSColor(red: 0, green: 0, blue: 1, alpha: 1))
        for latex in [#"x\color{red}\color{blue}^2 + y"#, #"x\color{red} \color{blue}_1 + y"#] {
            var error: NSError?
            let prepared = MathColorNames.prepare(latex).latex
            let list = MTMathListBuilder.build(fromString: prepared, error: &error)
            XCTAssertNil(error, "\(latex) → \(prepared)")
            for atom in list?.atoms ?? [] {
                let scripted = atom.superScript != nil || atom.subScript != nil
                XCTAssertFalse(scripted && atom.nucleus.isEmpty, "\(latex) → \(prepared): an empty base")
            }
            XCTAssertTrue(list?.atoms.first?.superScript != nil || list?.atoms.first?.subScript != nil,
                          "\(latex) → \(prepared): x keeps its script")
            XCTAssertEqual(Self.breaks(latex + " = z"), "x|+y|=z", "\(latex): the breaker reads it the same")
        }
        let stacked = split(#"x\color{red}\color{blue}^2 + y"#, blue)
        XCTAssertEqual(stacked.coloured.sorted(), "2+y".sorted(), "the last switch's colour")
        XCTAssertEqual(stacked.text, "x")
        // A prime is an ordinary atom in this engine (`'` = U+0027, never a
        // script: `x'` draws x and an upright prime), so after a switch it
        // is drawn as without the switch, in the colour, and both passes
        // read it so — no base is empty, no look changes.
        for (latex, plain) in [(#"x\color{red}'+y"#, #"x'+y"#), (#"x\color{red}''+y"#, #"x''+y"#),
                               (#"x\color{red}\color{blue}' + y"#, #"x' + y"#)] {
            var error: NSError?
            let list = MTMathListBuilder.build(fromString: MathColorNames.prepare(latex).latex, error: &error)
            XCTAssertNil(error, latex)
            for atom in list?.atoms ?? [] {
                XCTAssertFalse((atom.superScript != nil || atom.subScript != nil) && atom.nucleus.isEmpty, latex)
            }
            XCTAssertEqual(Self.breaks(latex + " = z"), Self.breaks(plain + " = z"), latex)
            let drawn = Self.typesetForComparison(latex), without = Self.typesetForComparison(plain)
            XCTAssertEqual(drawn?.width ?? 0, without?.width ?? -1, accuracy: 0.001, "\(latex): laid out as \(plain)")
        }
        let primed = split(#"x\color{red}'+y"#, red)
        XCTAssertEqual(primed.text, "x", "the prime and the rest in the colour")
        XCTAssertTrue(primed.coloured.contains("+") && primed.coloured.contains("y"), primed.coloured)
    }

    /// CGContext's text matrix is NOT part of the graphics state
    /// (`saveGState` does not keep it), and the engine draws glyphs with
    /// `CTLineDraw` / `CTFontDrawGlyphs`, which use it. A text field drawn
    /// before a formula into the same context (one bitmap: `cacheDisplay`,
    /// a print page) left it flipped, and the formula's glyphs came out
    /// upside down. Each path that draws a
    /// formula — the `$$` view, the formula image (inline, quotes, print),
    /// and SwiftUI's renderer that print and PDF use — draws the same ink
    /// after a text as alone. Control: without `MathFormula.drawUpright`
    /// the view path differs.
    @MainActor
    func testAFormulaIsDrawnUprightAfterTextInTheSameContext() {
        let latex = #"p(x) = b + d_{2} + \frac{q}{y}"#
        let image = MathFormula.render(latex, fontSize: 20, textColor: .black, background: .white)!.image
        let size = CGSize(width: ceil(image.size.width) + 20, height: ceil(image.size.height) + 40)
        /// Pixels of the formula's area that differ between two renders.
        func differing(_ a: NSBitmapImageRep, _ b: NSBitmapImageRep, lastRows: Int? = nil) -> Int {
            var count = 0
            let rows = min(a.pixelsHigh, b.pixelsHigh)
            for y in (rows - min(rows, lastRows ?? rows))..<rows { autoreleasepool {
                for x in 0..<min(a.pixelsWide, b.pixelsWide) {
                    guard let p = a.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                          let q = b.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if abs(p.redComponent - q.redComponent) + abs(p.greenComponent - q.greenComponent)
                        + abs(p.blueComponent - q.blueComponent) > 0.25 { count += 1 }
                }
            } }
            return count
        }
        /// The formula's area of a container drawn with `cacheDisplay`: a text field first (or hidden), then `formula`.
        func viewRender(textFirst: Bool, formula: NSView) -> NSBitmapImageRep {
            let container = PaintedGround(frame: NSRect(origin: .zero, size: size))
            let label = NSTextField(labelWithString: "Text first, drawn into the same bitmap")
            label.font = NSFont.systemFont(ofSize: 14)
            label.frame = NSRect(x: 4, y: size.height - 22, width: size.width - 8, height: 18)
            label.isHidden = !textFirst
            container.addSubview(label)
            formula.frame = NSRect(x: 10, y: 4, width: image.size.width, height: image.size.height)
            container.addSubview(formula)
            let rep = container.bitmapImageRepForCachingDisplay(in: container.bounds)!
            container.cacheDisplay(in: container.bounds, to: rep)
            // Only the formula's area (the bottom of the bitmap, below the text).
            let area = NSRect(x: 10, y: 4, width: image.size.width, height: image.size.height)
            let crop = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(area.width * 2), pixelsHigh: Int(area.height * 2),
                                        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
            crop.size = area.size
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: crop)
            rep.draw(in: NSRect(origin: .zero, size: area.size), from: area, operation: .copy, fraction: 1,
                     respectFlipped: false, hints: nil)
            NSGraphicsContext.restoreGraphicsState()
            return crop
        }
        func mathView() -> NSView {
            let view = MathFormulaView()
            view.show(latex, fontSize: 20, textColor: .black, background: .white, columnWidth: 0)
            return view
        }
        func imageView() -> NSView { NSImageView(image: image) }
        for (path, make) in [("the $$ view", mathView), ("the formula image", imageView)] {
            let alone = viewRender(textFirst: false, formula: make())
            let after = viewRender(textFirst: true, formula: make())
            XCTAssertGreaterThan(Self.ink(NSImage(cgImage: alone.cgImage!, size: alone.size)), 100, path)
            XCTAssertEqual(differing(alone, after), 0, "\(path): the same ink after a text field")
        }
        // Text drawn straight into a bitmap, then the formula image (as TextKit draws an attachment).
        func drawnRender(textFirst: Bool) -> NSBitmapImageRep {
            Self.bitmap(size) {
                if textFirst {
                    NSAttributedString(string: "Text first, drawn into the same bitmap",
                                       attributes: [.font: NSFont.systemFont(ofSize: 14)])
                        .draw(at: NSPoint(x: 4, y: size.height - 22))
                }
                image.draw(in: NSRect(x: 10, y: 4, width: image.size.width, height: image.size.height))
            }
        }
        XCTAssertEqual(differing(drawnRender(textFirst: false), drawnRender(textFirst: true),
                                 lastRows: Int(image.size.height * 2) + 8), 0, "an image after drawn text")
        // Print and PDF: SwiftUI's renderer, a text then the formula image, in one context.
        func swiftUIRender(textFirst: Bool) -> NSBitmapImageRep {
            let content = VStack(alignment: .leading, spacing: 4) {
                Text("Text first, drawn into the same context").font(.system(size: 14)).opacity(textFirst ? 1 : 0)
                Image(nsImage: image)
            }.padding(4).background(Color.white)
            let renderer = ImageRenderer(content: content)
            var made: NSBitmapImageRep?
            renderer.render { size, draw in
                let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(ceil(size.width)) * 2,
                                           pixelsHigh: Int(ceil(size.height)) * 2, bitsPerSample: 8, samplesPerPixel: 4,
                                           hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                           bytesPerRow: 0, bitsPerPixel: 0)!
                rep.size = size
                NSGraphicsContext.saveGraphicsState()
                let context = NSGraphicsContext(bitmapImageRep: rep)!
                NSGraphicsContext.current = context
                context.cgContext.scaleBy(x: 2, y: 2)
                draw(context.cgContext)
                NSGraphicsContext.restoreGraphicsState()
                made = rep
            }
            return made!
        }
        let printAlone = swiftUIRender(textFirst: false), printAfter = swiftUIRender(textFirst: true)
        XCTAssertGreaterThan(Self.ink(NSImage(cgImage: printAlone.cgImage!, size: printAlone.size)), 100, "print")
        // The formula's rows: the bottom of the render, above the padding.
        XCTAssertEqual(printAlone.pixelsHigh, printAfter.pixelsHigh)
        XCTAssertEqual(differing(printAlone, printAfter, lastRows: Int(image.size.height * 2) + 8), 0,
                       "print: the same ink after a text")
    }

    /// The `$$` view draws the column its row was measured for — handed in
    /// as data — whatever frame SwiftUI gives it. Found in the window:
    /// the view inferred its column from its own width, but
    /// SwiftUI rounds frames to the pixel grid (a 251.3 pt box got 252 pt)
    /// and a broken box is narrower than its column, so the width matched
    /// no column: the view laid out the column of its own width (five lines
    /// instead of four) and scaled it to its frame — larger type than
    /// measured, cut by the next block. Here, after a wider column first
    /// (the launch, before the sidebars arrive): frames rounded up and down,
    /// the column's own width; the drawing (lines, scale) is the measured
    /// one and its ink stays in the measured box. Control: the round-9 view
    /// (the column read back from the width) fails.
    @MainActor
    func testTheDisplayViewDrawsTheColumnItsRowWasMeasuredFor() {
        var checked = 0
        for terms in 8...24 {
            let latex = "p(x) = c_{0} + " + (1...terms).map { "c_{\($0)} x^{\($0)}" }.joined(separator: " + ")
            for column: CGFloat in [610, 330, 286, 270] {
                guard let measured = MathFormula.displayBlock(latex, fontSize: 20, textColor: .black, background: .white,
                                                              columnWidth: column),
                      measured.layout.lineCount > 1 else { continue }
                checked += 1
                let view = MathFormulaView()
                view.show(latex, fontSize: 20, textColor: .black, background: .white, columnWidth: 836)
                view.show(latex, fontSize: 20, textColor: .black, background: .white, columnWidth: column)
                let box = measured.box.size
                XCTAssertEqual(view.boxSize, box, "\(terms) terms in \(column)")
                for frame in [box, CGSize(width: ceil(box.width), height: ceil(box.height)),
                              CGSize(width: floor(box.width), height: box.height), CGSize(width: column, height: box.height)] {
                    let label = "\(terms) terms in \(column), frame \(frame)"
                    view.frame = CGRect(origin: .zero, size: frame)
                    let rep = Self.drawn(view)
                    XCTAssertEqual(view.lastDrawForTesting?.lineCount, measured.layout.lineCount, "\(label): the measured lines")
                    XCTAssertEqual(view.lastDrawForTesting?.scale ?? 0, BlockLayout.Math.minimumDisplayScale,
                                   accuracy: 0.0001, "\(label): the measured scale")
                    let placed = CGRect(x: (frame.width - box.width) / 2, y: (frame.height - box.height) / 2,
                                        width: box.width, height: box.height).insetBy(dx: -1, dy: -1)
                    guard let ink = Self.inkBox(rep) else { XCTFail(label); continue }
                    XCTAssertTrue(placed.contains(ink), "\(label): \(ink) inside the measured box")
                }
            }
        }
        XCTAssertGreaterThan(checked, 20, "broken formulas at every column")
    }

    /// Continuous, f = 0.7: a `$$`
    /// formula's type never shrinks when the column widens, and never jumps.
    /// Every 1 pt, as the view draws it (`lastDrawForTesting`):
    /// non-decreasing; continuous (at most 0.2 pt × zoom per point of
    /// column); while broken exactly 0.7 × the formula's size (the body
    /// text) — unless one piece between break points is wider than the
    /// column at 0.7: then the whole formula is drawn so that piece fits
    /// (the piece rule), one size for the formula; and the row height changes
    /// only where the line count or that size does. A long sum and
    /// chain, three probe formulas, and two wide-piece probes (a
    /// formula with a wide `\left(…\right)^2`, a sum beside a 24-entry
    /// matrix) at 100 %, and at 200 % / 300 % the wide-piece probes.
    /// Control: the older rule (a broken formula grows to fill its
    /// column) drops as the window widens; without the piece rule a piece wider than the
    /// wrap put the whole formula on one shrunk line (6.2 → 14 pt jumps).
    @MainActor
    func testAWideFormulasTypeNeverShrinksAsTheColumnWidens() {
        let probes = [
            #"\(\text{Check convergence on }[0,+\infty)\text{: for }x^{p}\text{ with }p>-1\text{, }\int_{0}^{1} x^{p} dx\text{ converges, but }\int_{1}^{+\infty} x^{p} dx\text{ diverges. Here, }p=\frac{1}{16}>-1\text{, so the integral from 1 to }+\infty\text{ diverges.}\)"#,
            #"x = 1 \quad \text{and} \quad y = 2 \qquad a - b \qquad \int\!\!\!\int f(x,y)\,dx\,dy"#,
            #"\begin{pmatrix} -1 & 2 \\ 3 & -4 \end{pmatrix} \qquad |x| = \begin{cases} -x & x < 0 \\ x & x \ge 0 \end{cases}"#,
        ]
        let wideParenthesis = "E = \\left(" + (1...14).map { "a_{\($0)}" }.joined(separator: " + ") + "\\right)^2 + "
            + (1...8).map { "b_{\($0)}" }.joined(separator: " + ")
        let besideMatrix = Self.wideBoard[0] + #" + \begin{pmatrix} "# + (1...24).map { "m_{\($0)}" }.joined(separator: " & ")
            + #" \end{pmatrix}"#
        var runs: [(latex: String, fontSize: CGFloat, columns: ClosedRange<Int>)] =
            (Array(Self.wideBoard.prefix(2)) + probes + [wideParenthesis, besideMatrix]).map { ($0, 20, 250...900) }
        runs += [(wideParenthesis, 40, 250...900), (Self.wideBoard[1], 60, 150...400)]
        var brokenColumns = 0, widened = 0
        for run in runs {
            let floorType = run.fontSize * BlockLayout.Math.minimumDisplayScale
            let view = MathFormulaView()
            var previous: (type: CGFloat, lines: Int, height: CGFloat, scale: CGFloat)?
            for column in run.columns.map({ CGFloat($0) }) {
                let label = "\(run.latex.prefix(24)) ×\(run.fontSize / 20) at \(Int(column))"
                view.show(run.latex, fontSize: run.fontSize, textColor: .black, background: .white, columnWidth: column)
                guard let drawn = view.drawn, drawn.layout.size.width > 0 else { XCTFail(label); continue }
                view.frame = CGRect(origin: .zero, size: drawn.box.size)
                _ = Self.drawn(view)
                guard let drew = view.lastDrawForTesting else { XCTFail(label); continue }
                let layout = drawn.layout, box = drawn.box.size
                let type = run.fontSize * drew.scale
                XCTAssertEqual(drew.lineCount, layout.lineCount, label)
                XCTAssertLessThanOrEqual(box.width, column + 0.0001, label)
                if layout.lineCount > 1 {
                    brokenColumns += 1
                    if layout.size.width * BlockLayout.Math.minimumDisplayScale > column {
                        // A piece wider than the column at 0.7: the formula fits it.
                        widened += 1
                        XCTAssertEqual(drew.scale, column / layout.size.width, accuracy: 0.000_001, "\(label): the widest fits")
                    } else {
                        XCTAssertEqual(type, floorType, "\(label): broken, exactly the body text's size")
                    }
                }
                if let previous {
                    XCTAssertGreaterThanOrEqual(type, previous.type, "\(label): a wider column never shrinks it")
                    XCTAssertLessThanOrEqual(abs(type - previous.type), 0.2 * run.fontSize / 20, "\(label): no jump")
                    if previous.lines > 1, layout.lineCount == previous.lines, drew.scale == previous.scale {
                        XCTAssertEqual(box.height, previous.height, "\(label): same lines, same height")
                    }
                }
                previous = (type, layout.lineCount, box.height, drew.scale)
            }
        }
        XCTAssertGreaterThan(brokenColumns, 1000, "the range exercises broken layouts")
        XCTAssertGreaterThan(widened, 50, "the range exercises pieces wider than the column at 0.7")
        // `E` stays with `= \left(…\right)^2` (it stood alone).
        XCTAssertEqual(MathFormula.displayLayout(wideParenthesis, fontSize: 20, textColor: .black, background: .white,
                                                 columnWidth: 400)?.lineCount, 2, "E = (…)², then the b's")
        // Control: the broken formula scaled to fill its column, as rounds 6–9 drew it.
        var drops = 0
        for latex in Self.wideBoard.prefix(2) {
            var previous: CGFloat?
            for column in stride(from: CGFloat(250), through: 900, by: 1) {
                guard let layout = MathFormula.displayLayout(latex, fontSize: 20, textColor: .black,
                                                             background: .white, columnWidth: column) else { continue }
                let filled = 20 * min(1, column / layout.size.width)
                if let previous, filled < previous - 0.5 { drops += 1 }
                previous = filled
            }
        }
        XCTAssertGreaterThan(drops, 0, "growing to fill the column makes the type drop as the column widens")
    }

    /// A broken formula is drawn at EXACTLY 0.7 × its size,
    /// at every zoom — its placed box (the ink past the engine's box, rounded
    /// up to a whole point) is never wider than the wrap width. The chain's
    /// lines filled 137.1 of a 137.14 pt wrap and the box rounded up to 138:
    /// at a 96 pt column it was drawn at 13.91 pt (14 at 95), and at 300 % at
    /// 288 pt 41.94 (42 at 287). Sample formulas, every 1 pt, at 100,
    /// 200 and 300 %. A column where one piece, drawn alone, is wider than
    /// the wrap width is the piece rule's (the formula shrinks until that piece fits:
    /// `testAWideFormulasTypeNeverShrinksAsTheColumnWidens`). Control: the
    /// lines filled to the wrap width itself.
    @MainActor
    func testABrokenFormulaIsDrawnAtExactlyTheFloor() {
        let probes = [
            #"\int_0^1 x^2\,dx + \int_0^1 x^3\,dx + \int_0^1 x^4\,dx + \int_0^1 x^5\,dx = \frac{1}{3} + \frac{1}{4} + \frac{1}{5} + \frac{1}{6}"#,
            #"f(x) = x^{2} + x^{3} + x^{4} + x^{5} + x^{6} + x^{7} + x^{8} + x^{9} + x^{10} + x^{11} + x^{12}"#,
        ]
        var broken = 0, widened = 0
        for latex in Array(Self.wideBoard.prefix(2)) + probes {
            for zoom: CGFloat in [1, 2, 3] {
                let fontSize = BlockLayout.Math.fontSize * zoom
                guard let pieces = MathFormula.breakAnalysis(latex, fontSize: fontSize) else { XCTFail(latex); continue }
                // The widest piece on a line of its own, as drawn.
                let widestPiece = MathLineBreaking.narrowestLine(
                    widths: pieces.widths, leads: pieces.leads, joins: pieces.joins,
                    indent: BlockLayout.Math.continuationIndent * fontSize) + pieces.leftOverhang + pieces.rightOverhang
                for column in stride(from: CGFloat(60) * zoom, through: 900, by: 1) {
                    guard let block = MathFormula.displayBlock(latex, fontSize: fontSize, textColor: .black,
                                                               background: .white, columnWidth: column),
                          block.layout.lineCount > 1 else { continue }
                    guard widestPiece <= BlockLayout.Math.wrapWidth(columnWidth: column).rounded(.down) else {
                        widened += 1
                        continue
                    }
                    broken += 1
                    let scale = BlockLayout.Math.displayScale(formulaWidth: block.layout.size.width, isBroken: true,
                                                              columnWidth: column)
                    XCTAssertEqual(scale, BlockLayout.Math.minimumDisplayScale,
                                   "\(latex.prefix(20)) ×\(Int(zoom)) at \(Int(column)): \(block.layout.size.width) wide")
                    XCTAssertLessThanOrEqual(block.layout.size.width,
                                             BlockLayout.Math.wrapWidth(columnWidth: column), "within the wrap")
                }
            }
        }
        XCTAssertGreaterThan(broken, 5000, "the range exercises broken layouts")
        XCTAssertLessThan(widened, broken / 10, "few columns are B2's")
        // Columns that failed once.
        for (fontSize, column) in [(CGFloat(20), CGFloat(96)), (60, 288)] {
            let block = MathFormula.displayBlock(Self.wideBoard[1], fontSize: fontSize, textColor: .black,
                                                 background: .white, columnWidth: column)
            XCTAssertGreaterThan(block?.layout.lineCount ?? 0, 1)
            XCTAssertEqual(block?.box.width ?? 0, (block?.layout.size.width ?? 0) * BlockLayout.Math.minimumDisplayScale)
        }
    }

    /// The window's check, headless: a window check's document
    /// (`math19.md`: an ordinary formula, the 26-term sum, the chain, a
    /// matrix that cannot break, a `\color` sum after a table of colours),
    /// measured by the REAL measurer and drawn by the REAL row view
    /// (`MathBlockView` in an `NSHostingView`, inside the outer padding the
    /// row adds) at the columns of that check — both sidebars (330 pt;
    /// 371 and 386, what its screenshots show), 270, side by side
    /// (286), 610 — at 100 % and 125 %, after a wider
    /// column first (the launch). Every broken formula is drawn in exactly
    /// 0.7 × 20 pt × zoom with the measured lines, and its ink — drawn
    /// unclipped, as the window draws past a view's bounds — lies inside its
    /// measured row: nothing above the row's top, nothing below its bottom.
    /// Control: the round-9 view (column read back from the width) draws
    /// the sum's five-line layout at another scale.
    @MainActor
    func testTheRealRowDrawsEachFormulaInsideItsMeasuredRow() {
        let markdown = #"""
        # Math checks 19

        Ordinary display formula, fits:

        $$E = mc^2 + \frac{1}{2} m v^2$$

        ## Wide sum

        $$a_1 + a_2 + a_3 + a_4 + a_5 + a_6 + a_7 + a_8 + a_9 + a_{10} + a_{11} + a_{12} + a_{13} + a_{14} + a_{15} + a_{16} + a_{17} + a_{18} + a_{19} + a_{20} + a_{21} + a_{22} + a_{23} + a_{24} + a_{25} + a_{26} = \sum_{i=1}^{26} a_i$$

        ## Chain

        $$(a+b)^4 = (a+b)^2(a+b)^2 = (a^2+2ab+b^2)(a^2+2ab+b^2) = a^4+2a^3b+a^2b^2+2a^3b+4a^2b^2+2ab^3+a^2b^2+2ab^3+b^4 = a^4+4a^3b+6a^2b^2+4ab^3+b^4$$

        ## Wide matrix (cannot break)

        $$A = \begin{pmatrix} a_{1,1} & a_{1,2} & a_{1,3} & a_{1,4} & a_{1,5} & a_{1,6} & a_{1,7} & a_{1,8} & a_{1,9} & a_{1,10} & a_{1,11} & a_{1,12} & a_{1,13} & a_{1,14} \\ b_{1,1} & b_{1,2} & b_{1,3} & b_{1,4} & b_{1,5} & b_{1,6} & b_{1,7} & b_{1,8} & b_{1,9} & b_{1,10} & b_{1,11} & b_{1,12} & b_{1,13} & b_{1,14} \end{pmatrix}$$

        ## Colours

        Box: $\fcolorbox{red}{yellow}{x+y}$ and $\colorbox{yellow}{z}$.

        $$\color{purple} c_1 + c_2 + c_3 + c_4 + c_5 + c_6 + c_7 + c_8 + c_9 + c_{10} + c_{11} + c_{12} + c_{13} + c_{14} + c_{15} + c_{16} + c_{17} + c_{18} + c_{19} + c_{20} + c_{21} + c_{22} + c_{23} + c_{24} = C$$

        | Header $\textcolor{#000000}{k}$ | $\sqrt{x}$ |
        |---|---|
        | $\color{red} a + b$ | ${\color{blue}c}$ |
        """#
        let theme = Self.lightTheme
        let margin: CGFloat = 60
        func formulaView(in view: NSView) -> MathFormulaView? {
            if let found = view as? MathFormulaView { return found }
            for subview in view.subviews { if let found = formulaView(in: subview) { return found } }
            return nil
        }
        var broken = 0, rows = 0
        for fontScale: CGFloat in [1, 1.25] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
            let mathIndices = blocks.indices.filter { if case .mathBlock = blocks[$0].content { return true }; return false }
            XCTAssertEqual(mathIndices.count, 5)
            let launch = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale, contentWidth: 836,
                                                     math: .swiftMath)
            for column: CGFloat in [330, 270, 286, 371, 386, 610] {
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                           contentWidth: column, math: .swiftMath)
                for index in mathIndices {
                    guard case .mathBlock(let latex) = blocks[index].content else { continue }
                    let label = "\(latex.prefix(24)) at \(Int(column)) ×\(fontScale)"
                    func row(_ table: BlockHeightTable) -> AnyView {
                        AnyView(MathBlockView(latex: latex, theme: theme, fontScale: fontScale,
                                              columnWidth: table.contentWidth)
                            .padding(.vertical, BlockLayout.Document.mathOuterVerticalPadding))
                    }
                    let rowHeight = measured.table.heights[index]
                    let container = PaintedGround(frame: NSRect(x: 0, y: 0, width: 900, height: rowHeight + 2 * margin))
                    let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered,
                                          defer: true)
                    window.contentView = container
                    // The launch: the row first measured for a wider column, then for this one.
                    let host = NSHostingView(rootView: row(launch.table))
                    container.addSubview(host)
                    host.frame = NSRect(x: 0, y: margin, width: 836, height: launch.table.heights[index])
                    host.layoutSubtreeIfNeeded()
                    host.rootView = row(measured.table)
                    host.frame = NSRect(x: 0, y: margin, width: column, height: rowHeight)
                    host.layoutSubtreeIfNeeded()
                    guard let view = formulaView(in: host) else { XCTFail("\(label): no formula view"); continue }
                    guard let expected = MathFormula.displayBlock(latex, fontSize: BlockLayout.Math.fontSize * fontScale,
                                                                  textColor: NSColor(theme.textColor),
                                                                  background: MathGround.page(theme),
                                                                  columnWidth: column) else { XCTFail(label); continue }
                    rows += 1
                    // The view's frame in the container, and its drawing there, unclipped.
                    let frame = view.convert(view.bounds, to: container)
                    let rep = Self.bitmap(container.bounds.size) {
                        let context = NSGraphicsContext.current!.cgContext
                        context.translateBy(x: frame.minX, y: frame.minY)
                        view.draw(view.bounds)
                    }
                    let rowRect = host.frame
                    XCTAssertTrue(rowRect.insetBy(dx: -0.5, dy: -0.5).contains(frame), "\(label): \(frame) in \(rowRect)")
                    guard let ink = Self.inkBox(rep), let drew = view.lastDrawForTesting else { XCTFail(label); continue }
                    XCTAssertEqual(drew.lineCount, expected.layout.lineCount, "\(label): the measured lines")
                    if expected.layout.lineCount > 1 {
                        broken += 1
                        // 0.7 × 20 pt × zoom exactly, unless one piece is wider
                        // than the column at 0.7 (the matrix after `A =`).
                        let fontSize = BlockLayout.Math.fontSize * fontScale
                        let pieces = MathFormula.breakAnalysis(latex, fontSize: fontSize)
                        let widestPiece = pieces.map {
                            MathLineBreaking.narrowestLine(widths: $0.widths, leads: $0.leads, joins: $0.joins,
                                                         indent: BlockLayout.Math.continuationIndent * fontSize)
                                + $0.leftOverhang + $0.rightOverhang
                        } ?? .infinity
                        if widestPiece <= BlockLayout.Math.wrapWidth(columnWidth: column).rounded(.down) {
                            XCTAssertEqual(drew.scale * fontSize, 14 * fontScale, "\(label): the body text's size")
                        } else {
                            XCTAssertEqual(drew.scale, column / expected.layout.size.width, accuracy: 0.000_001,
                                           "\(label): the widest piece fits the column")
                        }
                    }
                    XCTAssertGreaterThanOrEqual(ink.minY, rowRect.minY - 0.5, "\(label): nothing below the row")
                    XCTAssertLessThanOrEqual(ink.maxY, rowRect.maxY + 0.5, "\(label): nothing above the row")
                    window.contentView = nil
                }
            }
        }
        XCTAssertEqual(rows, 60)
        XCTAssertGreaterThan(broken, 12, "the sum, the chain and the colour sum break at these columns")
    }

    /// The rule never draws a colour with LESS contrast
    /// against its ground than the colour as written — it keeps the written
    /// one then. Pure white on a mid-grey box in Auto dark became the theme's
    /// text colour (#E0E0E0-ish) at 3.39 : 1, worse than white's 4.48. Over
    /// 11 grounds (theme pages, a header band, mid greys where both ends
    /// nearly reach 4.5, saturated boxes) × 14 written colours × three
    /// formula colours. Control: the rule without that guard.
    func testAColourIsNeverDrawnWithLessContrastThanWritten() {
        let dark = Self.darkTheme, light = Self.lightTheme
        let grounds: [NSColor] = [
            MathGround.page(light), MathGround.page(dark), MathGround.tableHeader(light), MathGround.tableHeader(dark),
            Self.srgb(0x777777), Self.srgb(0x767676), Self.srgb(0x808080), Self.srgb(0x5A5A5A),
            Self.srgb(0x8B0000), Self.srgb(0xFFD700), Self.srgb(0x4169E1),
        ]
        let written: [NSColor] = [0x000000, 0xFFFFFF, 0x333333, 0x777777, 0xBBBBBB, 0xE0E0E0, 0xFF0000, 0x0000FF,
                                  0x008000, 0xFFA500, 0xFFFF00, 0x800080, 0x000080, 0x008080].map { Self.srgb($0) }
        let texts = [NSColor(dark.textColor), NSColor(light.textColor), Self.srgb(0xE0E0E0)]
        var checked = 0
        for ground in grounds {
            for colour in written {
                for text in texts {
                    let before = MathColorRule.contrast(colour, on: ground) ?? 0
                    let drawn = MathColorRule.drawnColor(colour, on: ground, textColor: text)
                    let after = MathColorRule.contrast(drawn, on: ground) ?? 0
                    XCTAssertGreaterThanOrEqual(after, before - 0.0001,
                                                "\(colour) on \(ground) with \(text): \(before) → \(after)")
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 11 * 14 * 3)
        // The failing case: pure white on #777777 with a light-grey text colour stays white.
        let white = Self.srgb(0xFFFFFF)
        XCTAssertTrue(MathColorRule.drawnColor(white, on: Self.srgb(0x777777), textColor: Self.srgb(0xE0E0E0)) === white)
    }

    /// SwiftUI centres the box in
    /// the column and puts each edge on a whole point, so the view's frame is
    /// the box ± 1 pt — and the round-9 view, which read its column back from
    /// that width, drew another column's lines in 703 of 3 903 (formula,
    /// column) cases over 250–900 pt, taller than its row. Here the view is
    /// asked for sizes the way SwiftUI asks (intrinsic, 0, infinity, an
    /// earlier column, the real one), framed the way SwiftUI frames it (edges
    /// rounded) and at every width from box − 1 to box + 1 in 0.25 pt steps,
    /// and DRAWN: the drawing — lines, scale — never depends on the frame;
    /// it is the measurer's (0.7 while broken), for the sample formulas at
    /// every column 250–900 pt. Three window cases are pinned with
    /// their ink: the fixture sum at 360 (box 324.8 × 71: an earlier rule drew 4
    /// lines at 18.05 pt, 112.8 pt tall), the `\color` sum at 360 (82 pt in
    /// a 47 pt row), the chain at 353 (15.1 pt). Control: reading the column
    /// back from the width.
    @MainActor
    func testTheDrawingNeverDependsOnTheFrameSwiftUIGives() {
        let sum = #"a_1 + a_2 + a_3 + a_4 + a_5 + a_6 + a_7 + a_8 + a_9 + a_{10} + a_{11} + a_{12} + a_{13} + a_{14} + a_{15} + a_{16} + a_{17} + a_{18} + a_{19} + a_{20} + a_{21} + a_{22} + a_{23} + a_{24} + a_{25} + a_{26} = \sum_{i=1}^{26} a_i"#
        let chain = #"(a+b)^4 = (a+b)^2(a+b)^2 = (a^2+2ab+b^2)(a^2+2ab+b^2) = a^4+2a^3b+a^2b^2+2a^3b+4a^2b^2+2ab^3+a^2b^2+2ab^3+b^4 = a^4+4a^3b+6a^2b^2+4ab^3+b^4"#
        let coloured = #"\color{purple} c_1 + c_2 + c_3 + c_4 + c_5 + c_6 + c_7 + c_8 + c_9 + c_{10} + c_{11} + c_{12} + c_{13} + c_{14} + c_{15} + c_{16} + c_{17} + c_{18} + c_{19} + c_{20} + c_{21} + c_{22} + c_{23} + c_{24} = C"#
        let polynomial = "p(x) = c_{0} + " + (1...13).map { "c_{\($0)} x^{\($0)}" }.joined(separator: " + ") + " + r(x)"
        let theme = Self.lightTheme
        let text = NSColor(theme.textColor), page = MathGround.page(theme)
        /// The frames SwiftUI may give a box in a column: edges on whole points, and box − 1 … box + 1.
        func frames(_ box: CGSize, in column: CGFloat) -> [CGSize] {
            let left = ((column - box.width) / 2).rounded(), right = ((column + box.width) / 2).rounded()
            return [CGSize(width: right - left, height: box.height)]
                + stride(from: CGFloat(-1), through: 1, by: 0.25).map { CGSize(width: box.width + $0, height: box.height) }
        }
        var cases = 0
        for latex in [sum, chain, coloured, polynomial] {
            let view = MathFormulaView()
            for step in 0...650 {
                let column = CGFloat(250 + step)
                view.show(latex, fontSize: 20, textColor: text, background: page, columnWidth: column)
                // SwiftUI's questions first; none of them changes what is drawn.
                for asked in [view.intrinsicContentSize.width, 0, .infinity, 836, column] { _ = view.size(inColumn: asked) }
                guard let expected = MathFormula.displayBlock(latex, fontSize: 20, textColor: text, background: page,
                                                              columnWidth: column) else { XCTFail(latex); continue }
                let scale = BlockLayout.Math.displayScale(formulaWidth: expected.layout.size.width,
                                                          isBroken: expected.layout.lineCount > 1, columnWidth: column)
                XCTAssertEqual(view.boxSize, expected.box.size, "\(latex.prefix(12)) at \(Int(column))")
                for frame in frames(expected.box.size, in: column) {
                    view.frame = CGRect(origin: .zero, size: frame)
                    _ = Self.drawn(view)
                    cases += 1
                    let label = "\(latex.prefix(12)) at \(Int(column)), frame \(frame.width)"
                    XCTAssertEqual(view.lastDrawForTesting?.lineCount, expected.layout.lineCount, "\(label): the measured lines")
                    XCTAssertEqual(view.lastDrawForTesting?.scale ?? 0, scale, accuracy: 0.000_001, "\(label): the measured scale")
                }
            }
        }
        XCTAssertEqual(cases, 4 * 651 * 10)
        // The window cases, with their ink (no taller than the row's box).
        for (latex, column, lines) in [(sum, CGFloat(360), 3), (coloured, 360, 0), (chain, 353, 0)] {
            let view = MathFormulaView()
            view.show(latex, fontSize: 20, textColor: text, background: page, columnWidth: column)
            guard let expected = view.drawn else { XCTFail(latex); continue }
            if lines > 0 { XCTAssertEqual(expected.layout.lineCount, lines, "\(latex.prefix(12)) at \(column)") }
            XCTAssertGreaterThan(expected.layout.lineCount, 1, "\(latex.prefix(12)) at \(column): broken")
            for frame in frames(expected.box.size, in: column) {
                view.frame = CGRect(origin: .zero, size: frame)
                let label = "\(latex.prefix(12)) at \(column), frame \(frame.width)"
                guard let ink = Self.inkBox(Self.drawn(view)) else { XCTFail(label); continue }
                XCTAssertEqual(view.lastDrawForTesting?.scale ?? 0, BlockLayout.Math.minimumDisplayScale, accuracy: 0.000_001, label)
                XCTAssertLessThanOrEqual(ink.height, expected.box.height + 0.5, "\(label): no taller than the row's box")
            }
        }
    }

    /// A `$$` its list item owns (it starts at the item's text) is
    /// fitted, measured, drawn and printed in the ITEM's column — the
    /// content width less the item's indent — never the whole content width:
    /// fitted to 819 pt and drawn from the item's text 26 pt in, a formula
    /// overflowed the column by the indent (and print cut its last points).
    /// Under a first-level item, under item 10 of an ordered list, three
    /// levels deep; columns of the 900 / 560 / 330 pt windows and the
    /// side-by-side half; a formula broken everywhere, one broken only in
    /// the narrow columns, and one that fits the whole column at 0.7 but not
    /// the item's (the case that overflowed). Measured by the REAL measurer,
    /// drawn by the REAL row (`MathBlockView` padded by the item's inset, as
    /// `MarkdownView` places it), after a wider column first: the drawing is
    /// the measured layout of the ITEM's column, its ink between the item's
    /// text and the column's right edge and inside the row. Print: the same
    /// function at the printed item column (532 pt less `printedListIndent`;
    /// `PrintableMathBlockView` is compiled only, as `MarkdownExport.swift`
    /// is not in this target). Control: the whole content width as the column.
    @MainActor
    func testADisplayFormulaUnderAListItemFitsTheItemsColumn() {
        let theme = Self.lightTheme
        func markdown(_ latex: String) -> String {
            let ten = (1...10).map { "\($0). item \($0)" }.joined(separator: "\n")
            return "- first level\n\n  $$\n  \(latex)\n  $$\n\n" + ten + "\n\n    $$\n    \(latex)\n    $$\n\n"
                + "- one\n  - two\n    - three\n\n      $$\n      \(latex)\n      $$\n"
        }
        func mathRows(_ blocks: [MarkdownBlock]) -> [Int] {
            blocks.indices.filter { if case .mathBlock = blocks[$0].content { return true }; return false }
        }
        // The case that overflowed: fits the whole 836 pt column at 0.7, not the first-level item's.
        let probe = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown("x"))
        let firstInset = BlockLayout.ListInset.leading(listIndent: probe[mathRows(probe)[0]].listIndent, contentWidth: 836)
        XCTAssertGreaterThan(firstInset, 10, "the first-level item's text is indented")
        func natural(_ latex: String) -> CGFloat {
            MathFormula.cachedDisplay(latex, fontSize: BlockLayout.Math.fontSize, textColor: .black, background: .white)?
                .size.width ?? 0
        }
        let polynomials = (1...40).flatMap { n in (0...6).map { letters in
            "p(x) = c_{0} + " + (1...n).map { "c_{\($0)} x^{\($0)}" }.joined(separator: " + ")
                + (letters > 0 ? " + " + String(repeating: "a", count: letters) : "") } }
        guard let between = polynomials.first(where: {
            let width = natural($0) * BlockLayout.Math.minimumDisplayScale
            return width > 836 - firstInset + 1 && width < 835
        }) else { return XCTFail("no formula between the item's column and the whole one") }
        let formulas = [Self.wideBoard[0], "p(x) = c_{0} + " + (1...6).map { "c_{\($0)} x^{\($0)}" }.joined(separator: " + "),
                        between]
        let margin: CGFloat = 40
        func formulaView(in view: NSView) -> MathFormulaView? {
            if let found = view as? MathFormulaView { return found }
            for subview in view.subviews { if let found = formulaView(in: subview) { return found } }
            return nil
        }
        var rows = 0, broken = 0, unbroken = 0, differs = 0
        for latex in formulas {
            for fontScale: CGFloat in [1, 1.25] {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown(latex))
                let indices = mathRows(blocks)
                XCTAssertEqual(indices.count, 3, latex)
                XCTAssertTrue(indices.allSatisfy { blocks[$0].listIndent > 0 }, "every formula is its item's")
                let launch = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                         contentWidth: 836, math: .swiftMath)
                for column: CGFloat in [836, 819, 610, 496, 330, 286, 270] {
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                               contentWidth: column, math: .swiftMath)
                    for index in indices {
                        let label = "\(latex.prefix(16)) block \(index) at \(Int(column)) ×\(fontScale)"
                        let fontSize = BlockLayout.Math.fontSize * fontScale
                        let inset = BlockLayout.ListInset.leading(listIndent: blocks[index].listIndent, contentWidth: column)
                        let itemColumn = column - inset
                        guard let expected = MathFormula.displayBlock(latex, fontSize: fontSize,
                                                                      textColor: NSColor(theme.textColor),
                                                                      background: MathGround.page(theme),
                                                                      columnWidth: itemColumn),
                              let whole = MathFormula.displayBlock(latex, fontSize: fontSize,
                                                                   textColor: NSColor(theme.textColor),
                                                                   background: MathGround.page(theme),
                                                                   columnWidth: column)
                        else { XCTFail(label); continue }
                        if whole.layout.lineCount != expected.layout.lineCount || whole.box.size != expected.box.size {
                            differs += 1
                        }
                        // The measurer: the item's column.
                        let chrome = 2 * BlockLayout.Math.verticalPadding + 2 * BlockLayout.Document.mathOuterVerticalPadding
                        XCTAssertEqual(measured.table.heights[index], expected.box.height + chrome, "\(label): measured")
                        // The row, as MarkdownView places it, after the launch's wider column.
                        func row(_ table: BlockHeightTable) -> AnyView {
                            let rowInset = BlockLayout.ListInset.leading(listIndent: blocks[index].listIndent,
                                                                         contentWidth: table.contentWidth)
                            return AnyView(MathBlockView(latex: latex, theme: theme, fontScale: fontScale,
                                                         columnWidth: table.contentWidth - rowInset)
                                .padding(.vertical, BlockLayout.Document.mathOuterVerticalPadding)
                                .padding(.leading, rowInset))
                        }
                        let rowHeight = measured.table.heights[index]
                        let container = PaintedGround(frame: NSRect(x: 0, y: 0, width: 900, height: rowHeight + 2 * margin))
                        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless],
                                              backing: .buffered, defer: true)
                        window.contentView = container
                        let host = NSHostingView(rootView: row(launch.table))
                        container.addSubview(host)
                        host.frame = NSRect(x: 0, y: margin, width: 836, height: launch.table.heights[index])
                        host.layoutSubtreeIfNeeded()
                        host.rootView = row(measured.table)
                        host.frame = NSRect(x: 0, y: margin, width: column, height: rowHeight)
                        host.layoutSubtreeIfNeeded()
                        guard let view = formulaView(in: host) else { XCTFail("\(label): no view"); continue }
                        let frame = view.convert(view.bounds, to: container)
                        let rep = Self.bitmap(container.bounds.size) {
                            let context = NSGraphicsContext.current!.cgContext
                            context.translateBy(x: frame.minX, y: frame.minY)
                            view.draw(view.bounds)
                        }
                        rows += 1
                        guard let ink = Self.inkBox(rep), let drew = view.lastDrawForTesting else { XCTFail(label); continue }
                        XCTAssertEqual(drew.lineCount, expected.layout.lineCount, "\(label): the item column's lines")
                        XCTAssertEqual(drew.scale, BlockLayout.Math.displayScale(
                            formulaWidth: expected.layout.size.width, isBroken: expected.layout.lineCount > 1,
                            columnWidth: itemColumn), accuracy: 0.000_001, "\(label): the item column's scale")
                        if expected.layout.lineCount > 1 { broken += 1 } else { unbroken += 1 }
                        // The item's inset is fractional; the frame's edge goes on the
                        // pixel grid and a glyph's antialiased edge takes one pixel more.
                        XCTAssertGreaterThanOrEqual(ink.minX, inset - 1, "\(label): starts at the item's text")
                        XCTAssertLessThanOrEqual(ink.maxX, column + 0.5, "\(label): nothing past the column")
                        XCTAssertGreaterThanOrEqual(ink.minY, margin - 0.5, "\(label): nothing below the row")
                        XCTAssertLessThanOrEqual(ink.maxY, margin + rowHeight + 0.5, "\(label): nothing above the row")
                        window.contentView = nil
                    }
                }
                // Print: the printed item column (532 pt less the printed indent).
                for index in indices {
                    let printed = 532 - MarkdownRenderer.printedListIndent(blocks[index].listIndent)
                    let box = MathFormula.displayBlock(latex, fontSize: BlockLayout.Math.fontSize, textColor: .black,
                                                       background: .white, columnWidth: printed)?.box
                    XCTAssertLessThanOrEqual(box?.maxX ?? .infinity, printed + 0.0001, "\(latex.prefix(16)): printed")
                }
            }
        }
        XCTAssertEqual(rows, 3 * 2 * 7 * 3)
        XCTAssertGreaterThan(broken, 30, "broken formulas under items")
        XCTAssertGreaterThan(unbroken, 10, "unbroken formulas under items")
        XCTAssertGreaterThan(differs, 10, "the item's column changes the layout: the pin is width-dependent")
    }

    /// A break must save at least
    /// the continuation indent it costs (1 em). What stands before the
    /// widest piece stays on its first line, and what comes after it to the
    /// end stays on its line, when breaking it off would save less — ONE
    /// rule for both ends, a property of the formula's pieces, never of the
    /// column, so the lines cannot flip while the window is resized.
    /// `A = \begin{pmatrix}…`: `A` saves nothing (`A =` is about the indent),
    /// so the formula stays one line at every column (the piece rule alone put `A` by
    /// itself above `= matrix` for no larger type); `E = \left(…\right)^2 + …`
    /// keeps `E` with the parenthesis; the tails `matrix = A` and
    /// `\left(…\right)^2 = E` save about 2 em and take a line of their own.
    /// Every column 150–900 pt at 100, 200 and 300 %; while one piece is
    /// wider than a line the lines are the same at every column. The
    /// earlier sizes are unchanged (to 0.05 pt). Control: the piece rule
    /// without this rule.
    @MainActor
    func testABreakMustSaveTheIndentItCosts() {
        let row = { (i: Int) in (1...16).map { "a_{\(i),\($0)} x_{\($0)}" }.joined(separator: " & ") }
        let matrix = #"\begin{pmatrix} "# + (1...3).map(row).joined(separator: #" \\ "#) + #" \end{pmatrix}"#
        let parenthesis = "\\left(" + (1...14).map { "a_{\($0)}" }.joined(separator: " + ") + "\\right)^2"
        let wideParenthesis = "E = " + parenthesis + " + " + (1...8).map { "b_{\($0)}" }.joined(separator: " + ")
        let math19Matrix = #"A = \begin{pmatrix} "# + (1...14).map { "a_{1,\($0)}" }.joined(separator: " & ") + #" \\ "#
            + (1...14).map { "b_{1,\($0)}" }.joined(separator: " & ") + #" \end{pmatrix}"#
        // (formula, lines whenever it breaks: 0 = never breaks)
        let cases: [(String, Int)] = [("A = " + matrix, 0), (math19Matrix, 0), (wideParenthesis, 2),
                                      (matrix + " = A", 2), (parenthesis + " = E", 2)]
        for (latex, lines) in cases {
            for zoom: CGFloat in [1, 2, 3] {
                let fontSize = BlockLayout.Math.fontSize * zoom
                var widened = Set<Int>()
                for column in stride(from: CGFloat(150), through: 900, by: 1) {
                    let label = "\(latex.prefix(20))… ×\(Int(zoom)) at \(Int(column))"
                    guard let layout = MathFormula.displayLayout(latex, fontSize: fontSize, textColor: .black,
                                                                 background: .white, columnWidth: column)
                    else { XCTFail(label); continue }
                    if lines == 0 {
                        XCTAssertEqual(layout.lineCount, 1, "\(label): one line at every column")
                        continue
                    }
                    if layout.lineCount > 1 {
                        XCTAssertEqual(layout.lineCount, lines, label)
                        if layout.size.width * BlockLayout.Math.minimumDisplayScale > column { widened.insert(layout.lineCount) }
                    }
                }
                XCTAssertLessThanOrEqual(widened.count, 1, "\(latex.prefix(20))… ×\(Int(zoom)): the same lines while widened")
            }
        }
        // The tails do break at a narrow column (the rule keeps only what saves less than the indent).
        for latex in [matrix + " = A", parenthesis + " = E"] {
            XCTAssertEqual(MathFormula.displayLayout(latex, fontSize: 20, textColor: .black, background: .white,
                                                     columnWidth: 330)?.lineCount, 2, String(latex.suffix(4)) + ": its own line")
        }
        // The earlier sizes (the piece rule without this rule), unchanged.
        let sum = (1...26).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{26} a_i"#
        let besideMatrix = sum + #" + \begin{pmatrix} "# + (1...24).map { "m_{\($0)}" }.joined(separator: " & ")
            + #" \end{pmatrix}"#
        let longText = #"\(\text{Check convergence on }[0,+\infty)\text{: for }x^{p}\text{ with }p>-1\text{, }\int_{0}^{1} x^{p} dx\text{ converges, but }\int_{1}^{+\infty} x^{p} dx\text{ diverges. Here, }p=\frac{1}{16}>-1\text{, so the integral from 1 to }+\infty\text{ diverges.}\)"#
        let sizes: [(String, CGFloat, CGFloat, CGFloat)] = [
            (wideParenthesis, 1, 400, 11.7), (wideParenthesis, 2, 500, 14.7), (besideMatrix, 1, 767, 12.6),
            (besideMatrix, 1, 768, 12.6), (longText, 1, 250, 9.1), (longText, 1, 330, 12.0), (longText, 1, 415, 14.0),
            (Self.wideBoard[1], 3, 180, 40.0),
        ]
        for (latex, zoom, column, type) in sizes {
            let fontSize = BlockLayout.Math.fontSize * zoom
            guard let block = MathFormula.displayBlock(latex, fontSize: fontSize, textColor: .black, background: .white,
                                                       columnWidth: column) else { XCTFail(latex); continue }
            let scale = BlockLayout.Math.displayScale(formulaWidth: block.layout.size.width,
                                                      isBroken: block.layout.lineCount > 1, columnWidth: column)
            XCTAssertEqual(fontSize * scale, type, accuracy: 0.05, "\(latex.prefix(16)) ×\(Int(zoom)) at \(Int(column))")
        }
    }

    /// Formulas with explicit spaces next to their operators:
    /// `\,` `\;` `\quad` `\ ` `~` and a negative `\!` around `+` and `=`,
    /// spaces around `\left … \right`, a relation in a script.
    private static var spacedFormulas: [String] {
        [
            (1...26).map { "a_{\($0)}" }.joined(separator: #" \, + \, "#),
            #"x \quad = \quad y \, + \, z \quad + \quad w \; = \; v+u+t+s"#,
            (1...14).map { "b_{\($0)}" }.joined(separator: #" \; = \; "#),
            (1...14).map { "c_{\($0)}" }.joined(separator: #" \quad + \quad "#),
            (1...16).map { "d_{\($0)}" }.joined(separator: #" \ + \ "#),
            (1...16).map { "e_{\($0)}" }.joined(separator: " ~+~ "),
            (1...20).map { "f_{\($0)}" }.joined(separator: #" \! + \! "#),
            (1...8).map { #"\left( g_{\#($0)} + h \right) \,"# }.joined(separator: #" + \; "#) + #" = k^{a = b}"#,
        ]
    }

    /// A piece's trailing spaces belong to the next join. The
    /// engine's box ends at its last ink-bearing atom, so a piece typeset
    /// alone does not count the `\,` or `\quad` before the next operator,
    /// and a line of pieces came out narrower in the model than drawn:
    /// `a_1 \, + \, a_2 …` was drawn at 13.95 pt at 256 pt (14 at 255) and
    /// 13.69 at 480 pt, 2 lines at 14 pt at 927 pt and 1 line at 13.43 at
    /// 928; `x \quad = \quad y …` (pieces 307 pt, natural 356) one line at
    /// 12.6 pt at 224–249 but 2 lines at 14 at 223; at 200 % 42 → 37.8 pt
    /// from 671 to 672. Every 1 pt from 150 to 1000 at 100 and 200 %: the
    /// type never drops as the column widens, the lines never rise, and a
    /// broken formula whose widest line fits is drawn at exactly 0.7.
    /// And at both sizes every line of two neighbouring pieces, the whole
    /// formula and all but its head are as wide as the line breaker's
    /// extent says. A relation inside a script or inside `\left … \right`
    /// is no break point. Controls: the joins without the trailing spaces;
    /// without a glyph's ink past its advance.
    @MainActor
    func testSpacesNextToAnOperatorCountInTheLines() {
        // Seven `+` and one `=` at the top: nine pieces; `k^{a = b}` and the `+` inside each group stay whole.
        XCTAssertEqual(MathFormula.breakAnalysis(Self.spacedFormulas[7], fontSize: BlockLayout.Math.fontSize)?
            .widths.count, 9)
        for latex in Self.spacedFormulas {
            for zoom: CGFloat in [1, 2] {
                let fontSize = BlockLayout.Math.fontSize * zoom
                guard let pieces = MathFormula.breakAnalysis(latex, fontSize: fontSize) else { XCTFail(latex); continue }
                let font = MathFont.latinModernFont.mtfont(size: fontSize)
                let count = pieces.widths.count
                let extent = MathLineBreaking.lineExtent(widths: pieces.widths, leads: pieces.leads,
                                                         joins: pieces.joins, indent: 0)
                for range in (1..<count).map({ ($0 - 1)...$0 }) + [0...(count - 1), 1...(count - 1)] {
                    guard let display = MathFormula.line(pieces.list.lineList(range), font: font) else {
                        XCTFail(latex); continue
                    }
                    let drawn = display.width - (range.lowerBound > 0 ? MathFormula.lead(of: display) : 0)
                    XCTAssertEqual(drawn, extent(range.lowerBound, range.upperBound), accuracy: 0.0001,
                                   "\(latex.prefix(24))… ×\(Int(zoom)) pieces \(range): extent == drawn")
                }
                let narrowest = MathLineBreaking.narrowestLine(
                    widths: pieces.widths, leads: pieces.leads, joins: pieces.joins,
                    indent: BlockLayout.Math.continuationIndent * fontSize) + pieces.leftOverhang + pieces.rightOverhang
                var previous: (type: CGFloat, lines: Int)?
                for column in stride(from: CGFloat(150), through: 1000, by: 1) {
                    let label = "\(latex.prefix(24))… ×\(Int(zoom)) at \(Int(column))"
                    guard let block = MathFormula.displayBlock(latex, fontSize: fontSize, textColor: .black,
                                                               background: .white, columnWidth: column)
                    else { XCTFail(label); continue }
                    let lines = block.layout.lineCount
                    let scale = BlockLayout.Math.displayScale(formulaWidth: block.layout.size.width, isBroken: lines > 1,
                                                              columnWidth: column)
                    let type = fontSize * scale
                    if lines > 1, narrowest <= BlockLayout.Math.wrapWidth(columnWidth: column).rounded(.down) {
                        XCTAssertEqual(scale, BlockLayout.Math.minimumDisplayScale, "\(label): exactly 0.7")
                    }
                    if let previous {
                        XCTAssertGreaterThanOrEqual(type, previous.type, "\(label): never smaller when wider")
                        XCTAssertLessThanOrEqual(lines, previous.lines, "\(label): never more lines when wider")
                    }
                    previous = (type, lines)
                }
            }
        }
    }

    /// A width change that keeps a formula's lines typesets
    /// nothing, and a document's broken formulas keep their pieces. The piece rule made
    /// formulas break that used to fall back to one line, and while one
    /// piece is wider than a line the lines do not depend on the column —
    /// yet every 32 pt bucket stacked them again (a live resize of 30 wide
    /// formulas: 991 typesets over 311 steps where 555 had been); and the
    /// pieces were kept for 256 formulas, so a document of 500 typeset every
    /// formula's pieces again at every width. Stacked layouts are now kept by
    /// their lines, the pieces with the geometry (past 512
    /// formulas every cache was emptied at each width — 1 000 formulas over
    /// 10 widths took 144 s before and 151 s after this change). Work counters, no
    /// clock. Controls: no stack size kept by its lines; the measurer's
    /// path through the pictures (no geometry).
    @MainActor
    func testAWidthChangeThatKeepsTheLinesTypesetsNothing() {
        MathFormula.resetCachesForTesting()
        let id = UUID().uuidString.prefix(8)
        // One piece wider than a line from 250 to 479 pt (the piece rule widens the lines to it): the same lines throughout.
        let latex = "E = \\left(" + (1...14).map { "a_{\($0)}" }.joined(separator: " + ") + "\\right)^2 + "
            + (1...8).map { "b_{\($0)}" }.joined(separator: " + ") + " + \\text{\(id)}"
        func layout(_ column: CGFloat) -> MathFormula.Typeset? {
            MathFormula.displayLayout(latex, fontSize: 20, textColor: .black, background: .white, columnWidth: column)
        }
        let first = layout(250)
        var before = MathFormula.typesetsForTesting
        var lineCounts = Set<Int>()
        for column in stride(from: CGFloat(250), through: 479, by: 1) {
            lineCounts.insert(layout(column)?.lineCount ?? 0)
        }
        XCTAssertEqual(lineCounts, [first?.lineCount ?? -1], "the same lines at every width")
        XCTAssertEqual(MathFormula.typesetsForTesting - before, 0, "eight buckets, the same lines: no typeset")
        // A document of 600 broken formulas (more than the 512 the caches used to hold), measured
        // at one width and then another, as the measurer measures them: the second width
        // typesets each formula's new lines at most, never its pieces or the formula again; back
        // at the first width nothing is typeset. Then the view's pictures: within the budget.
        let formulas = (0..<600).map { index in (1...24).map { "a_{\($0)}" }.joined(separator: " + ") + " = z_{\(index)}\(id)" }
        func measured(_ column: CGFloat) -> Int {
            formulas.reduce(0) { lines, formula in
                lines + (MathFormula.displayGeometry(formula, fontSize: 20, textColor: .black, background: .white,
                                                     columnWidth: column)?.lineCount ?? 0)
            }
        }
        _ = measured(610)
        before = MathFormula.typesetsForTesting
        let lines = measured(400)
        XCTAssertGreaterThanOrEqual(lines, 2 * formulas.count, "broken at 400 pt")
        XCTAssertLessThanOrEqual(MathFormula.typesetsForTesting - before, lines, "the lines at most, never the pieces")
        before = MathFormula.typesetsForTesting
        _ = measured(610)
        XCTAssertEqual(MathFormula.typesetsForTesting - before, 0, "a width measured before: nothing typeset")
        for formula in formulas {
            _ = MathFormula.displayLayout(formula, fontSize: 20, textColor: .black, background: .white, columnWidth: 400)
        }
        XCTAssertLessThanOrEqual(MathFormula.pictureCostForTesting, MathFormula.pictureBudget)
        XCTAssertLessThanOrEqual(MathFormula.geometryCostForTesting, MathFormula.geometryBudget)
    }

    /// The same formula at the same width in two themes is two
    /// pictures, each drawn in its own ink on its own ground — on one line
    /// and broken (the lines chosen are the same; the stacked picture is
    /// not). A key without the ink and the ground (`StackKey`, the one-line
    /// key) passed every other test: after a theme switch the other theme's
    /// ink would be drawn. Controls: `StackKey` without the colours; the
    /// one-line key without them.
    @MainActor
    func testTwoThemesDrawTwoPicturesEachInItsInk() {
        MathFormula.resetCachesForTesting()
        let red = NSColor(srgbRed: 0.8, green: 0.1, blue: 0.1, alpha: 1)
        let blue = NSColor(srgbRed: 0.35, green: 0.55, blue: 1, alpha: 1)
        let themes: [(ink: NSColor, ground: NSColor)] = [(red, .white), (blue, .black)]
        for (latex, column) in [("a + b = c", CGFloat(600)), (Self.wideBoard[0], 400)] {
            var layouts: [MathFormula.Typeset] = []
            for theme in themes {
                // Measured, then drawn, as a row is.
                _ = MathFormula.displayBox(latex, fontSize: 20, textColor: theme.ink, background: theme.ground,
                                           columnWidth: column)
                guard let block = MathFormula.displayBlock(latex, fontSize: 20, textColor: theme.ink,
                                                           background: theme.ground, columnWidth: column) else {
                    return XCTFail(latex)
                }
                layouts.append(block.layout)
            }
            XCTAssertEqual(layouts[0].lineCount, layouts[1].lineCount, "\(latex.prefix(20)): the same lines")
            XCTAssertEqual(layouts[0].lineCount > 1, column == 400, "\(latex.prefix(20)): one line and broken")
            XCTAssertFalse(layouts[0].display === layouts[1].display, "\(latex.prefix(20)): two pictures")
            for (index, theme) in themes.enumerated() {
                let other = themes[1 - index].ink
                let core = Self.strongestInk(of: layouts[index], on: theme.ground)
                XCTAssertLessThan(Self.distance(core, theme.ink), 0.12, "\(latex.prefix(20)) theme \(index): its ink")
                XCTAssertGreaterThan(Self.distance(core, other), 0.4, "\(latex.prefix(20)) theme \(index): not the other's")
            }
        }
    }

    /// The pixel of `typeset` drawn on `ground` farthest from the ground: a
    /// glyph's core, drawn in the formula's ink.
    private static func strongestInk(of typeset: MathFormula.Typeset, on ground: NSColor) -> NSColor {
        let image = MathFormula.rendered(typeset).image
        let rep = bitmap(image.size, background: ground) { image.draw(in: NSRect(origin: .zero, size: image.size)) }
        var strongest = ground, farthest: CGFloat = -1
        for y in 0..<rep.pixelsHigh { autoreleasepool {
            for x in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let away = distance(pixel, ground)
                if away > farthest { farthest = away; strongest = pixel }
            }
        } }
        return strongest
    }

    /// The largest channel difference of two colours in sRGB.
    private static func distance(_ a: NSColor, _ b: NSColor) -> CGFloat {
        guard let a = a.usingColorSpace(.sRGB), let b = b.usingColorSpace(.sRGB) else { return 1 }
        return max(abs(a.redComponent - b.redComponent), abs(a.greenComponent - b.greenComponent),
                   abs(a.blueComponent - b.blueComponent))
    }

    // MARK: - The formula caches bounded by what they hold

    /// The generated corpus of the cost probes and a window check: sums,
    /// sums with a row vector, 3 × k matrices, a squared parenthesis and
    /// polynomials, 10 to 60 terms, all different.
    static func generatedCorpus(_ count: Int) -> [String] {
        (0..<count).map { i in
            let n = 10 + (i * 7) % 51, k = 8 + (i * 5) % 23
            let formula: String
            switch i % 5 {
            case 0: formula = (1...n).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{\#(n)} a_i"#
            case 1: formula = (1...(n / 2)).map { "s_{\($0)}" }.joined(separator: " + ") + #" + \begin{pmatrix} "#
                + (1...k).map { "m_{\($0)}" }.joined(separator: " & ") + #" \end{pmatrix}"#
            case 2: formula = #"A = \begin{pmatrix} "# + (1...3).map { r in
                (1...k).map { "a_{\(r),\($0)}" }.joined(separator: " & ") }.joined(separator: #" \\ "#) + #" \end{pmatrix}"#
            case 3: formula = "E = \\left(" + (1...k).map { "a_{\($0)}" }.joined(separator: " + ") + "\\right)^2 + "
                + (1...(n / 3)).map { "b_{\($0)}" }.joined(separator: " + ")
            default: formula = "p(x) = " + (0...(n / 2)).map { "c_{\($0)} x^{\($0)}" }.joined(separator: " + ")
            }
            return formula + " + z_{\(i)}"
        }
    }

    /// A cache bounded by cost lets the least recently used entries go, one
    /// at a time, until the rest fit — never everything at once — and keeps
    /// nothing that alone costs more than its limit.
    func testAMathCacheLetsTheLeastRecentlyUsedGoNeverEverything() {
        let cache = MathCache<String, Int>(costLimit: 100)
        cache.insert(1, forKey: "a", cost: 40)
        cache.insert(2, forKey: "b", cost: 40)
        XCTAssertEqual(cache.value(forKey: "a"), 1)   // "a" used: "b" is now the oldest
        cache.insert(3, forKey: "c", cost: 40)
        XCTAssertNil(cache.value(forKey: "b"), "the least recently used goes")
        XCTAssertEqual(cache.keysFromOldestForTesting, ["a", "c"])
        XCTAssertEqual(cache.totalCost, 80)
        cache.insert(4, forKey: "d", cost: 150)
        XCTAssertNil(cache.value(forKey: "d"), "too big alone: not kept")
        XCTAssertEqual(cache.keysFromOldestForTesting, ["a", "c"], "and nothing pushed out for it")
        cache.insert(5, forKey: "a", cost: 90)
        XCTAssertEqual(cache.keysFromOldestForTesting, ["a"], "a dearer value: the others go, oldest first")
        XCTAssertEqual(cache.totalCost, 90)
        cache.removeAll()
        XCTAssertEqual(cache.count, 0)
        XCTAssertEqual(cache.totalCost, 0)
    }

    /// The formula caches are bounded by what they hold
    /// (`pictureBudget`, `geometryBudget`), let the least recently used go
    /// first, never all at once, and let EVERYTHING go on memory pressure
    /// and when the last document window closes — while another document
    /// window is open they keep it. 120 formulas of the generated corpus,
    /// measured and drawn at 10 widths (far more than the budget holds):
    /// afterwards no display tree and no parsed list of them is alive (weak
    /// references; nothing else holds them here). Earlier the
    /// caches were bounded by count only and emptied at no close: 500
    /// formulas left 336 MB. Controls: the close not emptying them; the
    /// pressure handler doing nothing; a cache emptied wholesale at its
    /// limit; the costs counted as 1.
    @MainActor
    func testTheFormulaCachesKeepToTheirBudgetsAndLetGoAtTheLastClose() {
        final class Held {
            weak var display: MTMathListDisplay?
            weak var list: MTMathList?
            var alive: Bool { display != nil || list != nil }
        }
        let ink = NSColor(Self.lightTheme.textColor), page = MathGround.page(Self.lightTheme)
        let corpus = Self.generatedCorpus(120)
        func layOut(_ formulas: [String], columns: [CGFloat]) -> [Held] {
            var held: [Held] = []
            autoreleasepool {
                for column in columns {
                    for latex in formulas {
                        // The measurer's box, then the view's layout.
                        _ = MathFormula.displayBox(latex, fontSize: 20, textColor: ink, background: page,
                                                   columnWidth: column)
                        guard let block = MathFormula.displayBlock(latex, fontSize: 20, textColor: ink,
                                                                   background: page, columnWidth: column) else {
                            XCTFail(latex)
                            continue
                        }
                        let one = Held()
                        one.display = block.layout.display
                        one.list = block.layout.list
                        held.append(one)
                    }
                    XCTAssertLessThanOrEqual(MathFormula.pictureCostForTesting, MathFormula.pictureBudget)
                    XCTAssertLessThanOrEqual(MathFormula.geometryCostForTesting, MathFormula.geometryBudget)
                }
            }
            return held
        }
        MathFormula.resetCachesForTesting()
        var held = layOut(corpus, columns: Array(stride(from: CGFloat(610), through: 300, by: -31)))
        XCTAssertTrue(held.contains { !$0.alive }, "the budget let the least recently used go")
        XCTAssertTrue(held.last?.alive == true, "the most recent stays")
        XCTAssertGreaterThan(MathFormula.pictureCostForTesting, MathFormula.pictureBudget / 2, "never emptied at once")
        XCTAssertTrue(MathFormula.watchesMemoryPressureForTesting)
        // Memory pressure: everything goes.
        MathFormula.onMemoryPressure()
        XCTAssertEqual(held.filter(\.alive).count, 0, "kept after memory pressure")
        XCTAssertEqual(MathFormula.pictureCostForTesting + MathFormula.geometryCostForTesting, 0)
        // A document window closes while another is open: they stay.
        held = layOut(Array(corpus.prefix(20)), columns: [500])
        let closing = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                               backing: .buffered, defer: true)
        closing.isReleasedWhenClosed = false
        let open = ShownWindowStandIn(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                                      backing: .buffered, defer: true)
        open.isReleasedWhenClosed = false
        ClosedDocumentCaches.documentClosed(closing, among: [closing, open])
        XCTAssertEqual(held.filter(\.alive).count, held.count, "another document is open: its formulas stay")
        // The last one closes: everything goes.
        ClosedDocumentCaches.documentClosed(closing, among: [closing])
        XCTAssertEqual(held.filter(\.alive).count, 0, "kept after the last document window closed")
        XCTAssertEqual(MathFormula.pictureCostForTesting + MathFormula.geometryCostForTesting, 0)
    }

    /// What `pictures` counts for a typeset formula follows what it holds:
    /// its displays at `bytesPerDisplay` and its glyphs at `bytesPerGlyph`
    /// (measured), with the entry's overhead — twice the formula, about
    /// twice the cost.
    func testAPicturesCostFollowsItsDisplays() {
        guard let short = MathFormula.typeset((1...10).map { "a_{\($0)}" }.joined(separator: " + "), fontSize: 20,
                                              textColor: .black, background: .white),
              let long = MathFormula.typeset((1...20).map { "a_{\($0)}" }.joined(separator: " + "), fontSize: 20,
                                             textColor: .black, background: .white)
        else { return XCTFail("typesets") }
        let shortCost = MathFormula.estimatedBytes(of: short), longCost = MathFormula.estimatedBytes(of: long)
        XCTAssertEqual(shortCost, MathFormula.entryOverhead
                       + MathFormula.bytesPerDisplay * MathFormula.displayCount(of: short.display)
                       + MathFormula.bytesPerGlyph * MathFormula.glyphCount(of: short.display))
        XCTAssertGreaterThan(MathFormula.displayCount(of: short.display), 20, "every glyph run and script counts")
        XCTAssertEqual(Double(longCost - MathFormula.entryOverhead) / Double(shortCost - MathFormula.entryOverhead),
                       2, accuracy: 0.15)
        XCTAssertEqual(MathFormula.estimatedBytes(of: nil), MathFormula.entryOverhead)
    }

    /// A picture's cost counts the glyphs of its glyph runs —
    /// 400 letters in one run hold 108 KB and were estimated at 3.5 KB, so
    /// the 32 MiB budget could hold about 500 MB. The estimate of each kind
    /// is within half to twice what it holds (`measuredBytes`: measured once,
    /// not here — the allocator is not this test's subject), and it grows by
    /// `bytesPerGlyph` for every glyph a run gains. Control: glyphs not
    /// counted.
    func testAPicturesCostCountsItsGlyphs() {
        for (name, latex, held) in Self.measuredBytes {
            guard let typeset = MathFormula.typeset(latex, fontSize: 20, textColor: .black, background: .white)
            else { XCTFail(name); continue }
            let ratio = Double(MathFormula.estimatedBytes(of: typeset)) / Double(held)
            XCTAssertGreaterThanOrEqual(ratio, 0.5, name)
            XCTAssertLessThanOrEqual(ratio, 2, name)
        }
        let run = String(repeating: "abcdefghij", count: 40)
        guard let short = MathFormula.typeset(run, fontSize: 20, textColor: .black, background: .white),
              let long = MathFormula.typeset(run + run, fontSize: 20, textColor: .black, background: .white)
        else { return XCTFail("typesets") }
        XCTAssertEqual(MathFormula.glyphCount(of: long.display) - MathFormula.glyphCount(of: short.display), 400)
        XCTAssertEqual(MathFormula.estimatedBytes(of: long) - MathFormula.estimatedBytes(of: short),
                       400 * MathFormula.bytesPerGlyph
                       + MathFormula.bytesPerDisplay * (MathFormula.displayCount(of: long.display)
                                                        - MathFormula.displayCount(of: short.display)),
                       "400 more glyphs: 400 × bytesPerGlyph more")
    }

    /// What a kept typeset formula holds, measured once (macOS 27.2, 20 pt,
    /// black on white: malloc's bytes in use with the typesets kept, the
    /// median of five after a first typeset of each), for
    /// `testAPicturesCostCountsItsGlyphs`.
    private static var measuredBytes: [(name: String, latex: String, bytes: Int)] {
        let run = String(repeating: "abcdefghij", count: 40)
        let matrix = #"\begin{pmatrix} "# + (1...20).map { _ in (1...20).map { _ in "a" }.joined(separator: " & ") }
            .joined(separator: #" \\ "#) + #" \end{pmatrix}"#
        return [("400 letters in one run", run, 107_512),
                ("\\mathrm of 400 letters", #"\mathrm{"# + run + "}", 738_644),
                ("a 20 × 20 matrix", matrix, 930_900),
                ("a plain fraction", #"\frac{a}{b}"#, 4_966)]
    }

    // MARK: - A note's display formula (v1.17)

    /// A themed export prints a note's and a quote's display formulas as the
    /// theme's window draws them (Nord): through the palette's one call
    /// (`PrintPalette.displayFormula`) on its page, or on an alert's tint —
    /// the same picture, run for run, as the window's `$$` layout on the
    /// same ground. A note's in the NOTE's ink (the secondary role its text
    /// prints in, `FormulaTextInkAttribute`),
    /// an alert's in the theme's formula ink; the standard look
    /// prints that black on white paper.
    @MainActor
    func testAThemedExportPrintsDisplayFormulasInItsInkOnItsGround() throws {
        let theme = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
        let palette = ExportOptions.documentTheme(theme).palette
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1)
            .parse("T[^1]\n\n[^1]: See\n\n    $$x^2 + \\color{#2E3440}{y}$$\n\n> [!NOTE]\n> $$z^2$$\n")
        guard case .text(let list)? = blocks.last?.content,
              case .formula(let latex, let size, _, let ink)? = BlockTextConverter.printedPieces(of: list).last else {
            return XCTFail("no note formula")
        }
        XCTAssertEqual(ink, theme.secondaryTextColor, "the note's ink role")
        let window = (ink: NSColor(theme.textColor), page: MathGround.page(theme), alert: MathGround.alert(.note, theme: theme))
        let noteInk = NSColor(theme.secondaryTextColor)
        func colours(_ display: MTDisplay?) -> [String] {
            Self.runs(of: display).map { run in
                let c = run.color?.usingColorSpace(.sRGB)
                return [c?.redComponent, c?.greenComponent, c?.blueComponent].map { String(format: "%.3f", $0 ?? -1) }
                    .joined(separator: ",")
            }
        }
        let printed = try XCTUnwrap(palette.displayFormula(latex, fontSize: size, ink: ink.map { palette.nsColor($0) },
                                                           column: PrintableColumn.width))
        let shown = try XCTUnwrap(MathFormula.displayBlock(latex, fontSize: size, textColor: noteInk,
                                                           background: window.page, columnWidth: PrintableColumn.width))
        XCTAssertEqual(colours(printed.layout.display), colours(shown.layout.display), "the note's formula, Nord")
        XCTAssertFalse(colours(printed.layout.display).isEmpty)
        let onTint = try XCTUnwrap(palette.displayFormula("z^2", ground: palette.formulaAlert(.note),
                                                          column: PrintableColumn.width))
        let tintShown = try XCTUnwrap(MathFormula.displayBlock("z^2", fontSize: BlockLayout.Math.fontSize,
                                                               textColor: window.ink, background: window.alert,
                                                               columnWidth: PrintableColumn.width))
        XCTAssertEqual(colours(onTint.layout.display), colours(tintShown.layout.display), "an alert's formula, Nord")
        XCTAssertTrue(palette.drawsDisplayFormula("z^2", ground: palette.formulaAlert(.note)))
        XCTAssertFalse(palette.drawsDisplayFormula("\\frac{}{}"), "nothing to draw: its source prints")
        // The standard look: black ink.
        let standard = ExportOptions.standard(fonts: .system).palette
        let black = try XCTUnwrap(standard.displayFormula("z^2", column: PrintableColumn.width))
        XCTAssertEqual(Set(colours(black.layout.display)), ["0.000,0.000,0.000"])
    }

    /// The printed column (`PrintableMath.columnWidth`, MarkdownExport.swift is not compiled here).
    private enum PrintableColumn { static let width: CGFloat = 532 }

    /// A display formula in a quote that also holds a list and a hard break
    /// (lists in quotes, v1.17): the list lines are drawn as a list, the hard
    /// break breaks its line, and the formula is a display formula by the
    /// `$$` block's rule; a `[^b]` in it cites nothing.
    @MainActor
    func testADisplayFormulaInAQuoteWithAListAndAHardBreak() throws {
        let theme = Self.lightTheme
        let markdown = "T[^a]\n\n> - item one  \n>   more text\n> - item two\n>\n> $$\n> \\frac{a}{b} = c[^b]\n> $$\n\n[^a]: a\n[^b]: b\n"
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown)
        guard let quote = blocks.first(where: { if case .blockquote = $0.content { return true }; return false }),
              case .blockquote(let content, _) = quote.content else { return XCTFail("no quote") }
        XCTAssertEqual(MarkdownRenderer.quotedBodyLines(content, definitions: .none).last, .displayMath(latex: "\\frac{a}{b} = c[^b]"))
        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 400,
                                                   math: .swiftMath)
        let shown = try XCTUnwrap(measured.converted[quote.id])
        var displays = 0
        shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, _, _ in
            if value is DisplayMathAttachment { displays += 1 }
        }
        XCTAssertEqual(displays, 1)
        // Drawn lines: a hard break is the item's line break inside its
        // paragraph (U+2028, as a `<br>`), a paragraph ends in "\n".
        let lines = shown.string.components(separatedBy: CharacterSet(charactersIn: "\n\u{2028}"))
        XCTAssertTrue(lines.contains { $0.hasSuffix("item one") }, "\(lines)")
        XCTAssertTrue(lines.contains { $0.hasSuffix("more text") }, "the hard break: \(lines)")
        XCTAssertFalse(shown.string.contains("- item"), "drawn as a list: \(lines)")
        guard case .text(let list)? = blocks.last?.content else { return XCTFail("no list") }
        XCTAssertEqual(String(FootnoteLinks.removingBackLinks(list).characters).components(separatedBy: "\n")
            .dropFirst(), ["1. a"], "b is cited only inside the formula")
    }

    /// A bitmap of `image` drawn `size` big (1 px per point), for pixel comparisons.
    private func pixels(_ draw: (CGRect) -> Void, size: CGSize) -> [UInt8] {
        let width = Int(ceil(size.width)), height = Int(ceil(size.height))
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: width * 4, bitsPerPixel: 32)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.white.setFill()
        CGRect(x: 0, y: 0, width: width, height: height).fill()
        draw(CGRect(origin: .zero, size: size))
        NSGraphicsContext.restoreGraphicsState()
        return Array(UnsafeBufferPointer(start: rep.bitmapData, count: width * height * 4))
    }

    /// Pixels whose colour differs by more than `tolerance` in a channel
    /// (antialiasing of the same drawing through an image is not exact).
    private func differing(_ a: [UInt8], _ b: [UInt8], tolerance: Int = 96) -> Int {
        guard a.count == b.count else { return Int.max }
        return stride(from: 0, to: a.count, by: 4).filter { i in
            (0..<3).contains { abs(Int(a[i + $0]) - Int(b[i + $0])) > tolerance }
        }.count
    }

    /// Pixels with ink: darker than `below` (mid grey; a note's grey ink
    /// on white needs a lighter bar).
    private func inked(_ a: [UInt8], below: Int = 128) -> Int {
        // Typed step by step: one expression of this is more than the
        // compiler of Xcode 16 (CI) type-checks in its time limit.
        let limit: Int = 3 * below
        var count: Int = 0
        for i in stride(from: 0, to: a.count, by: 4) {
            let red: Int = Int(a[i])
            let green: Int = Int(a[i + 1])
            let blue: Int = Int(a[i + 2])
            if red + green + blue < limit { count += 1 }
        }
        return count
    }

    /// A display formula in a note (`$$` paragraphs of a footnote) follows
    /// the `$$` block's rule at the width of its LINE: on one line while it
    /// fits at 0.7, else broken into lines there — the box the layout gives
    /// it is `MathFormula.displayBox` at that width, the drawing is that
    /// width's layout, an indent narrows the line, the view's text view lays
    /// the list out as tall as the measurer did, and laying it out again at a
    /// width seen before typesets nothing. Typeset at the note's size, 20 x
    /// 12/14. Before 1.17 the same LaTeX was raw text in the list.
    @MainActor
    func testANotesDisplayFormulaTakesTheBlockRuleAtItsLinesWidth() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let wide = (1...16).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{16} a_i"#
        let blocks = MarkdownBlockParser(theme: theme, fontScale: 1)
            .parse("T[^1]\n\n[^1]: Wide:\n\n    $$\n    \(wide)\n    $$\n")
        let list = try XCTUnwrap(blocks.last)
        let size: CGFloat = 20 * 12 / 14
        // The note's ink (`testANotesFormulasTakeTheNotesInk`): what it is drawn in.
        let ink = NSColor(theme.secondaryTextColor), page = MathGround.page(theme)
        let natural = try XCTUnwrap(MathFormula.cachedDisplay(wide, fontSize: size, textColor: ink, background: page)).size
        var shapes: [String] = []
        // Natural: the column holds the hang and twice the ↩'s width besides
        // the formula (every formula of the list).
        for width in [natural.width + 60, natural.width * 0.85, natural.width * 0.5] {
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                                       math: .swiftMath)
            let shown = try XCTUnwrap(measured.converted[list.id])
            let textWidth = BlockLayout.clampedWidth(width)
            // The width a formula's line gives it: the column less the note's
            // hang (`FootnoteHang`), whole points (`FittingMathAttachment.availableWidth`).
            let formulaAt = (shown.string as NSString).range(of: "\u{FFFC}").location
            let hang = (shown.attribute(.paragraphStyle, at: formulaAt, effectiveRange: nil) as? NSParagraphStyle)?
                .headIndent ?? 0
            XCTAssertGreaterThan(hang, 0, "\(width): the note's hang")
            let line = floor(textWidth - hang)
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
            view.configureForSelfSizing()
            view.textStorage?.setAttributedString(shown)
            let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
            manager.ensureLayout(for: container)
            XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                           BlockHeightMeasurer.exactHeight(text: shown, width: textWidth), "\(width): measured as laid out")
            let index = (shown.string as NSString).range(of: "\u{FFFC}").location
            let attachment = try XCTUnwrap(shown.attribute(.attachment, at: index, effectiveRange: nil)
                as? DisplayMathAttachment)
            let laidOut = manager.attachmentSize(forGlyphAt: manager.glyphIndexForCharacter(at: index))
            // The note's ↩ follows the formula on its line: the formula
            // takes the line less twice the ↩'s width
            // (`testANotesBackLinkStaysOnItsFormulasLine`), after the ↩'s width
            // as room that centres it (`DisplayMathAttachment.placement`).
            XCTAssertGreaterThan(attachment.reserved, 0, "\(width): the ↩'s room")
            let fit = attachment.formulaWidth(onLine: line)
            XCTAssertEqual(fit, line - attachment.reserved)
            let pad = attachment.placement(onLine: line).pad
            let block = try XCTUnwrap(MathFormula.displayBlock(wide, fontSize: size, textColor: ink, background: page,
                                                               columnWidth: fit))
            XCTAssertEqual(laidOut.width - pad, block.box.width, accuracy: 0.001, "\(width): the block's box at the line")
            XCTAssertEqual(laidOut.height, block.box.height, accuracy: 0.001, "\(width)")
            XCTAssertEqual(DisplayMathAttachment.lineWidth(textContainer: container, characterIndex: index), line)
            XCTAssertEqual(block.layout.lineCount > 1,
                           BlockLayout.Math.needsBreaking(formulaWidth: natural.width, columnWidth: fit), "\(width)")
            shapes.append(block.layout.lineCount > 1 ? "broken" : laidOut.width < natural.width - 0.5 ? "scaled" : "natural")
            // What it draws is that width's layout, not another's.
            let drawn = pixels({ rect in
                attachment.image(forBounds: rect, textContainer: container, characterIndex: index)?.draw(in: rect)
            }, size: laidOut)
            let scale = BlockLayout.Math.displayScale(formulaWidth: block.layout.size.width,
                                                      isBroken: block.layout.lineCount > 1, columnWidth: fit)
            // Drawn through an image of the laid-out size, as the attachment
            // draws (a fractional size is resampled the same way), right of
            // the room that centres it.
            func direct(_ layout: MathFormula.Typeset, scale: CGFloat) -> [UInt8] {
                pixels({ rect in
                    NSImage(size: rect.size, flipped: false) { image in
                        let context = NSGraphicsContext.current!.cgContext
                        context.translateBy(x: image.minX + pad + (image.width - pad - layout.size.width * scale) / 2,
                                            y: image.minY + (image.height - layout.size.height * scale) / 2)
                        context.scaleBy(x: scale, y: scale)
                        MathFormula.drawUpright(layout.display, in: context)
                        return true
                    }.draw(in: rect)
                }, size: laidOut)
            }
            let same = direct(block.layout, scale: scale)
            XCTAssertGreaterThan(inked(drawn, below: 200), 200, "\(width): something is drawn")
            XCTAssertLessThan(differing(drawn, same), inked(same, below: 200) / 50, "\(width): draws the measured layout")
            // Control: the layout of the other shape, in the same box, is told apart.
            let other = try XCTUnwrap(MathFormula.displayBlock(wide, fontSize: size, textColor: ink, background: page,
                                                               columnWidth: block.layout.lineCount > 1 ? 10_000 : 200))
            let otherScale = min((laidOut.width - pad) / other.layout.size.width,
                                 laidOut.height / other.layout.size.height)
            XCTAssertGreaterThan(differing(drawn, direct(other.layout, scale: otherScale)), inked(same, below: 200) / 5,
                                 "\(width): the comparison sees a wrong layout")
            // An indent narrows the line it is laid out on.
            let indented = NSMutableAttributedString(attributedString: shown)
            let style = (shown.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)?
                .mutableCopy() as? NSMutableParagraphStyle
            style?.headIndent += 30
            style?.firstLineHeadIndent += 30
            indented.addAttribute(.paragraphStyle, value: style!, range: NSRange(location: index, length: 1))
            let narrow = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
            narrow.configureForSelfSizing()
            narrow.textStorage?.setAttributedString(indented)
            narrow.layoutManager?.ensureLayout(for: narrow.textContainer!)
            let narrowed = narrow.layoutManager!.attachmentSize(forGlyphAt: narrow.layoutManager!.glyphIndexForCharacter(at: index))
            let narrowPlace = attachment.placement(onLine: line - 30)
            XCTAssertEqual(narrowed.width - narrowPlace.pad, narrowPlace.box.width, accuracy: 0.001, "\(width): indented")
            let box = try XCTUnwrap(MathFormula.displayBox(wide, fontSize: size, textColor: ink, background: page,
                                                           columnWidth: attachment.formulaWidth(onLine: line - 30)))
            XCTAssertEqual(narrowPlace.box.width, box.width, accuracy: 0.001, "\(width): indented")
        }
        XCTAssertEqual(shapes, ["natural", "scaled", "broken"])
        // A width seen before: laid out again, nothing typeset.
        let typesets = MathFormula.typesetsForTesting
        for width in [natural.width * 0.5, natural.width + 60] {
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: width,
                                                       math: .swiftMath)
            _ = BlockHeightMeasurer.exactHeight(text: try XCTUnwrap(measured.converted[list.id]),
                                                width: BlockLayout.clampedWidth(width))
        }
        XCTAssertEqual(MathFormula.typesetsForTesting, typesets, "re-wrap, never re-typeset")
        // Print: the list's text, then the formula alone at the note's size.
        guard case .text(let attributed) = list.content else { return XCTFail("no list") }
        let pieces = BlockTextConverter.printedPieces(of: attributed)
        XCTAssertEqual(pieces.count, 2)
        if case .text(let text) = pieces.first {
            XCTAssertEqual(String(text.characters), "────────────────────────────────\n1. Wide:")
        } else { XCTFail("text first") }
        XCTAssertEqual(pieces.last, .formula(latex: wide, fontSize: BlockTextConverter.displayFormulaSize(
            textSize: 12, fontScale: 1), followsDisplay: false, ink: theme.secondaryTextColor))
        XCTAssertEqual(BlockTextConverter.displayFormulaSize(textSize: 12, fontScale: 1), size, accuracy: 0.0001)
    }

    /// A note that ends in a display formula keeps its ↩ (v1.17) right
    /// after the formula, on the formula's line: the formula
    /// is fitted to its line LESS twice the ↩'s width
    /// (`DisplayMathAttachment.reserved`: the ↩ on its
    /// right, as much room left of it), so at every width — natural, scaled,
    /// broken; 100 and 200 % — the ↩ is laid out on the formula's line and
    /// inside it, still the note's
    /// link back (#fnref:1), and the list is measured as it is laid out. A
    /// copy has the formula's source and no arrow; print has no arrow.
    /// Control: the scaled formula fills its WHOLE line, so it leaves the ↩
    /// no room there (fitted to the whole line, checked once by hand, the ↩
    /// went to a line of its own at both zooms). Before: the converter
    /// replaced the whole line by the formula, and the note's ↩ was lost
    /// (this test fails at its first check when the converter drops it).
    @MainActor
    func testANotesBackLinkStaysOnItsFormulasLine() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let wide = (1...16).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{16} a_i"#
        let source = "T[^1]\n\n[^1]: Wide:\n\n    $$\n    \(wide)\n    $$\n"
        let ink = NSColor(theme.textColor), page = MathGround.page(theme)
        var shapes: [String] = []
        var overflowsWithoutRoom = 0
        for fontScale: CGFloat in [1, 2] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(source)
            let list = try XCTUnwrap(blocks.last)
            let size = 20 * 12 / 14 * fontScale
            let natural = try XCTUnwrap(MathFormula.cachedDisplay(wide, fontSize: size, textColor: ink,
                                                                  background: page)).size
            for width in [natural.width + 60 * fontScale, natural.width * 0.9, natural.width * 0.5] {
                let label = "\(Int(width)) ×\(fontScale)"
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                           contentWidth: width, math: .swiftMath)
                let shown = try XCTUnwrap(measured.converted[list.id])
                let string = shown.string as NSString
                let index = string.range(of: "\u{FFFC}").location
                let back = string.range(of: FootnoteLinks.backLinkText)
                guard index != NSNotFound, back.location == index + 1 else {
                    return XCTFail("\(label): the ↩ right after the formula: \(shown.string)")
                }
                guard case .reference(1)? = FootnoteLinks.aim(ofLink: shown.attribute(.link, at: back.location,
                                                                                         effectiveRange: nil))
                else { return XCTFail("\(label): the ↩ is the note's link back") }
                let attachment = try XCTUnwrap(shown.attribute(.attachment, at: index, effectiveRange: nil)
                    as? DisplayMathAttachment)
                let arrow = shown.attributedSubstring(from: back).size().width
                XCTAssertEqual(attachment.lead, floor(arrow), "\(label): the room, whole points rounded down")
                XCTAssertEqual(attachment.reserved, ceil(2 * arrow), "\(label): its room on both sides")
                XCTAssertGreaterThan(arrow, 6 * fontScale, "\(label): the ↩ takes room")

                let textWidth = BlockLayout.clampedWidth(width)
                // The column less the note's hang (`FootnoteHang`).
                let hang = (shown.attribute(.paragraphStyle, at: index, effectiveRange: nil) as? NSParagraphStyle)?
                    .headIndent ?? 0
                XCTAssertGreaterThan(hang, 0, "\(label): the note's hang")
                let line = floor(textWidth - hang)
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
                view.configureForSelfSizing()
                view.textStorage?.setAttributedString(shown)
                let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
                manager.ensureLayout(for: container)
                XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                               BlockHeightMeasurer.exactHeight(text: shown, width: textWidth), "\(label): measured")
                let formulaGlyph = manager.glyphIndexForCharacter(at: index)
                let arrowGlyph = manager.glyphIndexForCharacter(at: NSMaxRange(back) - 1)
                XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: arrowGlyph, effectiveRange: nil).minY,
                               manager.lineFragmentRect(forGlyphAt: formulaGlyph, effectiveRange: nil).minY,
                               "\(label): on the formula's line")
                let arrowBox = manager.boundingRect(forGlyphRange: NSRange(location: arrowGlyph, length: 1),
                                                    in: container)
                XCTAssertLessThanOrEqual(arrowBox.maxX, textWidth + 0.5, "\(label): inside the line")
                let formulaBox = manager.boundingRect(forGlyphRange: NSRange(location: formulaGlyph, length: 1),
                                                      in: container)
                XCTAssertLessThanOrEqual(formulaBox.maxX, arrowBox.minX + 0.5, "\(label): the ↩ after the formula")
                // Its box: the block rule at the line less twice the ↩'s width,
                // after the ↩'s width as room that centres it
                // (`DisplayMathAttachment.placement`).
                let pad = attachment.placement(onLine: line).pad
                let laidOut = manager.attachmentSize(forGlyphAt: formulaGlyph)
                let block = try XCTUnwrap(MathFormula.displayBlock(wide, fontSize: size, textColor: ink,
                                                                   background: page,
                                                                   columnWidth: line - attachment.reserved))
                XCTAssertEqual(laidOut.width - pad, block.box.width, accuracy: 0.001, "\(label): the line less the ↩")
                XCTAssertEqual(pad, attachment.lead, "\(label): the ↩'s width as room left of it")
                XCTAssertEqual(laidOut.height, block.box.height, accuracy: 0.001, label)
                shapes.append(block.layout.lineCount > 1 ? "broken"
                              : laidOut.width < natural.width - 0.5 ? "scaled" : "natural")
                // Control: the whole line's box leaves no room for the ↩.
                let whole = try XCTUnwrap(MathFormula.displayBox(wide, fontSize: size, textColor: ink,
                                                                 background: page, columnWidth: line))
                if whole.width + arrow > line { overflowsWithoutRoom += 1 }
            }
            // Copy: the formula's source, no arrow.
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                       contentWidth: natural.width * 0.9, math: .swiftMath)
            let copied = DocumentCopyBuilder.build([.text(try XCTUnwrap(measured.converted[list.id]))]).plain
            XCTAssertTrue(copied.hasSuffix("1. Wide:\n$$\n\(wide)\n$$"), copied)
            XCTAssertFalse(copied.contains("\u{21A9}"))
            XCTAssertFalse(copied.contains("\u{2060}"))
            // Print: no arrow; the formula last, alone.
            guard case .text(let paper)? = PrintPreparation.printable(blocks).last?.content else {
                return XCTFail("no printed list")
            }
            let pieces = BlockTextConverter.printedPieces(of: paper)
            XCTAssertEqual(pieces.last, .formula(latex: wide, fontSize: BlockTextConverter.displayFormulaSize(
                textSize: 12 * fontScale, fontScale: fontScale), followsDisplay: false, ink: theme.secondaryTextColor))
            for case .text(let text) in pieces {
                XCTAssertFalse(String(text.characters).contains("\u{21A9}"), "printed: \(text)")
            }
        }
        XCTAssertEqual(shapes, ["natural", "scaled", "broken", "natural", "scaled", "broken"])
        // The scaled formula fills its whole line at both zooms.
        XCTAssertEqual(overflowsWithoutRoom, 2, "the fixture fills its line: the room matters")
    }

    /// Print takes a note's inline formulas at the NOTE's size, as the
    /// window does:
    /// what `PrintableMath.text` reads in the PRINTED list — the print parse
    /// at actual size, `PrintPreparation.printable`, `printedPieces`,
    /// `onPaper(printedLines)` — sizes a note's `$y^2$` and in-text `$$x^2$$`
    /// at 12 and a body paragraph's at 14 (`FormulaTextSizeAttribute` →
    /// `inlineFormulaSize`). Typeset there, the printed picture is the
    /// window's attachment picture, size for size, and its ink stands to the
    /// note font's cap height as a body formula's to the body's (14/12 apart
    /// from the body's ink). `MarkdownExport.swift` is not in this target:
    /// the scan pins that `PrintableMath.text` sizes each formula this way.
    /// Measured in a real export of a window fixture: x² placed at
    /// 12 x 11 pt and y² at 11 x 13 pt, the window's attachments to the point.
    @MainActor
    func testAPrintedNotesInlineFormulasTakeTheNotesSize() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.exportTheme(for: .light)
        let source = "Body $y^2$ and[^1] $$x^2$$.\n\n[^1]: Note $y^2$ and $$x^2$$ inline.\n\n    $$\\frac{a}{b}$$\n"
        let blocks = PrintPreparation.printable(MarkdownBlockParser(theme: theme, fontScale: 1).parse(source))
        /// Each printed inline formula with the size `PrintableMath.text` gives it.
        func printedSizes(_ attributed: AttributedString) -> [String] {
            var sizes: [String] = []
            for piece in BlockTextConverter.printedPieces(of: attributed) {
                guard case .text(let text) = piece else { continue }
                let paper = FootnoteLinks.onPaper(MarkdownRenderer.printedLines(text))
                var index = paper.startIndex
                for segment in InlineMathSegmenter.pieces(of: paper) {
                    guard let end = paper.characters.index(index, offsetBy: segment.length,
                                                           limitedBy: paper.endIndex) else { break }
                    if case .math(let latex) = segment.segment {
                        let textSize = paper[index..<end].runs.first?[FormulaTextSizeAttribute.self]
                        sizes.append("\(latex) @ \(BlockTextConverter.inlineFormulaSize(textSize: textSize, fontScale: 1))")
                    }
                    index = end
                }
            }
            return sizes
        }
        guard case .text(let body)? = blocks.first?.content, case .text(let list)? = blocks.last?.content,
              blocks.last?.isFootnoteList == true else { return XCTFail("no paragraph or list") }
        XCTAssertEqual(printedSizes(body), ["y^2 @ 14.0", "x^2 @ 14.0"], "a body paragraph: as before")
        XCTAssertEqual(printedSizes(list), ["y^2 @ 12.0", "x^2 @ 12.0"], "a note: the note's size")

        // The window's attachment in the same note is the printed picture's size.
        let window = MarkdownBlockParser(theme: theme, fontScale: 1).parse(source)
        let shown = try XCTUnwrap(BlockHeightMeasurer.measure(blocks: window, theme: theme, fontScale: 1,
                                                              contentWidth: 532, math: .swiftMath)
            .converted[try XCTUnwrap(window.last).id])
        var attached: [CGSize] = []
        shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, _, _ in
            if let fitting = value as? FittingMathAttachment, let size = fitting.image?.size { attached.append(size) }
        }
        func printed(_ latex: String, _ size: CGFloat) throws -> NSImage {
            try XCTUnwrap(MathFormula.render(latex, fontSize: size, textColor: .black, background: .white,
                                             labelMode: .text, textAlignment: .left)?.image)
        }
        XCTAssertEqual(attached, [try printed("y^2", 12).size, try printed("x^2", 12).size])

        // The ink against the text it stands in.
        func inkHeight(_ image: NSImage) throws -> CGFloat {
            try XCTUnwrap(Self.inkBox(Self.bitmap(image.size) {
                image.draw(in: NSRect(origin: .zero, size: image.size))
            })).height
        }
        let note = try inkHeight(printed("y^2", 12)), bodyInk = try inkHeight(printed("y^2", 14))
        let noteCap = theme.fonts.appKit(size: 12).capHeight, bodyCap = theme.fonts.appKit(size: 14).capHeight
        XCTAssertEqual(note / noteCap, bodyInk / bodyCap, accuracy: 0.1, "in proportion to its text")
        XCTAssertEqual(bodyInk / note, 14 / 12, accuracy: 0.08, "control: the body's size is told apart")

        // `PrintableMath.text` sizes each formula from the run it stands in.
        let export = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/MarkdownExport.swift"), encoding: .utf8)
        let function = try XCTUnwrap(export.range(of: "static func text(from source: AttributedString"))
        // The whole function: up to the next declaration's doc comment (its
        // own comments are indented deeper). A fixed character count ran out
        // when the function grew (1.17: the window's line box).
        let rest = export[function.lowerBound...]
        let printText = rest[..<(rest.range(of: "\n    /// ")?.lowerBound ?? rest.endIndex)]
        XCTAssertGreaterThan(printText.count, 2_000, "the scan holds the function's body")
        XCTAssertTrue(printText.contains("textSize = run[FormulaTextSizeAttribute.self]"))
        XCTAssertTrue(printText.contains("fontSize ?? BlockTextConverter.inlineFormulaSize(textSize: textSize, fontScale: 1)"))
    }

    /// A note's display formula sits in the note's HANGING column (the
    /// footnote hang, `FootnoteHang`): its line keeps the hang the
    /// list gave it (the converter changes only the alignment and the air
    /// of the line's OWN style), so the formula is fitted to the column
    /// less the hang and less twice the ↩'s width (every formula of the
    /// list) and centred between the hang and the
    /// right edge — before a ↩ with the ↩'s width as room left of it in its
    /// box (`DisplayMathAttachment.placement`) — its ↩ on its line and inside
    /// it (`testEveryDisplayFormulaOfANoteHasOneCentre`);
    /// a formula-only note too (its number's line, then the formula); a
    /// formula followed by more text as well. Measured == laid out. At 560
    /// and 330 pt, at 100 and 200 %. Before (the plain merge of the hang):
    /// the formula's line got a fresh centred style, so it lost the hang and
    /// was centred on the whole column.
    @MainActor
    func testANotesDisplayFormulaIsCentredInTheHangingColumn() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let wide = (1...16).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{16} a_i"#
        let refs = (1...10).map { "[^\($0)]" }.joined(separator: " ")
        let plain = (4...9).map { "[^\($0)]: Plain \($0).\n" }.joined()
        let source = "T \(refs).\n\n[^1]: One.\n[^2]: $$x^2 + y^2 = z^2$$\n[^3]: See\n\n    $$a + b$$\n\n    after.\n"
            + plain + "[^10]: Wide:\n\n    $$\n    \(wide)\n    $$\n"
        var checked = 0
        for fontScale: CGFloat in [1, 2] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(source)
            let list = try XCTUnwrap(blocks.last)
            for width: CGFloat in [560, 330] {
                let label = "\(Int(width)) ×\(fontScale)"
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                           contentWidth: width, math: .swiftMath)
                let shown = try XCTUnwrap(measured.converted[list.id])
                let string = shown.string as NSString
                // The hang the list gave its notes: a later line's head indent.
                let one = string.range(of: "One.")
                let hang = try XCTUnwrap((shown.attribute(.paragraphStyle, at: one.location, effectiveRange: nil)
                    as? NSParagraphStyle)?.headIndent)
                XCTAssertGreaterThan(hang, 10 * fontScale, "\(label): the notes hang")
                let textWidth = BlockLayout.clampedWidth(width)
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
                view.configureForSelfSizing()
                view.textStorage?.setAttributedString(shown)
                let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
                manager.ensureLayout(for: container)
                XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                               BlockHeightMeasurer.exactHeight(text: shown, width: textWidth), "\(label): measured")
                var formulas: [String] = []
                shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
                    guard let attachment = value as? DisplayMathAttachment else { return }
                    let latex = shown.attribute(.qmdDisplayMathSource, at: range.location, effectiveRange: nil)
                        as? String ?? "?"
                    formulas.append(String(latex.prefix(5)))
                    let style = shown.attribute(.paragraphStyle, at: range.location, effectiveRange: nil)
                        as? NSParagraphStyle
                    XCTAssertEqual(style?.headIndent ?? 0, hang, accuracy: 0.001, "\(label) \(latex.prefix(5)): the hang")
                    XCTAssertEqual(style?.firstLineHeadIndent ?? 0, hang, accuracy: 0.001, "\(label): its first line too")
                    XCTAssertEqual(style?.alignment, .center, label)
                    // Fitted to the hanging column less twice the ↩'s width.
                    let line = floor(textWidth - hang)
                    XCTAssertEqual(DisplayMathAttachment.lineWidth(textContainer: container, characterIndex: range.location),
                                   line, "\(label): the column the formula is laid out in")
                    let place = attachment.placement(onLine: line)
                    let glyph = manager.glyphIndexForCharacter(at: range.location)
                    let laidOut = manager.attachmentSize(forGlyphAt: glyph)
                    let ink = NSColor(theme.secondaryTextColor)
                    let size = BlockTextConverter.displayFormulaSize(textSize: 12 * fontScale, fontScale: fontScale)
                    if let block = MathFormula.displayBlock(latex, fontSize: size, textColor: ink,
                                                            background: MathGround.page(theme),
                                                            columnWidth: place.width) {
                        XCTAssertEqual(laidOut.width - place.pad, block.box.width, accuracy: 0.001,
                                       "\(label): the box at the column")
                    } else { XCTFail(label) }
                    // The formula centred in the hanging column, its ↩ on its line.
                    let glyphBox = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    let box = CGRect(x: glyphBox.minX + place.pad, y: glyphBox.minY,
                                     width: glyphBox.width - place.pad, height: glyphBox.height)
                    XCTAssertGreaterThanOrEqual(box.minX, hang - 0.5, "\(label): inside the hanging column")
                    let after = NSMaxRange(range)
                    if after < string.length, string.substring(from: after).hasPrefix(FootnoteLinks.backLinkText) {
                        let arrow = manager.glyphIndexForCharacter(at: after + FootnoteLinks.backLinkText.utf16.count - 1)
                        let arrowBox = manager.boundingRect(forGlyphRange: NSRange(location: arrow, length: 1), in: container)
                        XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: arrow, effectiveRange: nil).minY,
                                       manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY,
                                       "\(label): the ↩ on the formula's line")
                        XCTAssertLessThanOrEqual(arrowBox.maxX, textWidth + 0.5, "\(label): the ↩ inside the line")
                        XCTAssertEqual(place.pad, attachment.lead, "\(label): the ↩'s width as room left of it")
                    } else {
                        XCTAssertEqual(place.pad, 0, "\(label): no ↩, no room")
                    }
                    XCTAssertEqual(box.midX, (hang + textWidth) / 2, accuracy: 0.5,
                                   "\(label) \(latex.prefix(5)): centred in the hanging column")
                    checked += 1
                }
                XCTAssertEqual(formulas, ["x^2 +", "a + b", "a_{1}"], label)
            }
        }
        XCTAssertEqual(checked, 12)
    }

    /// Every display formula of one note has ONE centre: the centre of the
    /// note's hanging column (`FootnoteHang`), the note's LAST formula too,
    /// whose ↩ follows it on its line without shifting it (else
    /// "[^1]: Two:⏎⏎    $$x^2$$⏎⏎    $$y^3+1$$" at 640 pt put the two
    /// centres at 320.0 and 312.3, the last centred together with its ↩):
    /// every formula of the list is fitted to its line less twice the ↩'s
    /// width and the last one carries the ↩'s width as room left of it
    /// (`DisplayMathAttachment.placement`) — a wide one
    /// its line scales or breaks too. The ↩ stays on the formula's line and
    /// inside it, right after the formula, in every case and in a
    /// formula-only note; the list is measured as laid out, and each box
    /// (its room aside) is the block rule at the width its line gives it. At
    /// 560 and 330 pt, at 100 and 200 %.
    @MainActor
    func testEveryDisplayFormulaOfANoteHasOneCentre() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let wide = (1...16).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{16} a_i"#
        let source = "T[^1] [^2] [^3].\n\n[^1]: Two:\n\n    $$x^2$$\n\n    $$y^3+1$$\n"
            + "[^2]: Wide last:\n\n    $$x^2$$\n\n    $$\(wide)$$\n[^3]: $$a + b$$\n"
        // The formulas in order, one group per note.
        let notes = [["x^2", "y^3+1"], ["x^2", wide], ["a + b"]]
        var checked = 0, shapes: Set<String> = []
        for fontScale: CGFloat in [1, 2] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(source)
            let list = try XCTUnwrap(blocks.last)
            for width: CGFloat in [560, 330] {
                let label = "\(Int(width)) ×\(fontScale)"
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                           contentWidth: width, math: .swiftMath)
                let shown = try XCTUnwrap(measured.converted[list.id])
                let string = shown.string as NSString
                let hang = try XCTUnwrap((shown.attribute(.paragraphStyle, at: string.range(of: "Two:").location,
                                                          effectiveRange: nil) as? NSParagraphStyle)?.headIndent)
                XCTAssertGreaterThan(hang, 10 * fontScale, "\(label): the notes hang")
                let textWidth = BlockLayout.clampedWidth(width)
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
                view.configureForSelfSizing()
                view.textStorage?.setAttributedString(shown)
                let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
                manager.ensureLayout(for: container)
                XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                               BlockHeightMeasurer.exactHeight(text: shown, width: textWidth), "\(label): measured")
                let column = (hang + textWidth) / 2
                var formulas: [(latex: String, centre: CGFloat)] = []
                shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
                    guard let attachment = value as? DisplayMathAttachment else { return }
                    let latex = shown.attribute(.qmdDisplayMathSource, at: range.location, effectiveRange: nil)
                        as? String ?? "?"
                    let glyph = manager.glyphIndexForCharacter(at: range.location)
                    let glyphBox = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    // The block rule at the width its line gives it (view == measurer), right of its room.
                    guard let line = DisplayMathAttachment.lineWidth(textContainer: container,
                                                                     characterIndex: range.location),
                          let block = MathFormula.displayBlock(
                            latex, fontSize: BlockTextConverter.displayFormulaSize(textSize: 12 * fontScale,
                                                                                   fontScale: fontScale),
                            textColor: NSColor(theme.secondaryTextColor), background: MathGround.page(theme),
                            columnWidth: attachment.placement(onLine: line).width) else {
                        return XCTFail("\(label) \(latex.prefix(5)): no line or block")
                    }
                    let pad = attachment.placement(onLine: line).pad
                    let box = CGRect(x: glyphBox.minX + pad, y: glyphBox.minY, width: glyphBox.width - pad,
                                     height: glyphBox.height)
                    XCTAssertEqual(box.width, block.box.width, accuracy: 0.01, "\(label) \(latex.prefix(5)): the box")
                    if latex == wide {
                        shapes.insert(block.layout.lineCount > 1 ? "broken" : block.box.width < block.layout.size.width - 0.5
                                      ? "scaled" : "natural")
                    }
                    // The ↩ after a note's last formula: on its line, inside it, after it.
                    let after = NSMaxRange(range)
                    guard after < string.length, string.substring(from: after).hasPrefix(FootnoteLinks.backLinkText)
                    else {
                        formulas.append((latex, box.midX))
                        return XCTAssertEqual(box.midX, column, accuracy: 0.5,
                                              "\(label) \(latex.prefix(5)): centred in the hanging column")
                    }
                    let arrow = manager.glyphIndexForCharacter(at: after + FootnoteLinks.backLinkText.utf16.count - 1)
                    let arrowBox = manager.boundingRect(forGlyphRange: NSRange(location: arrow, length: 1), in: container)
                    XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: arrow, effectiveRange: nil).minY,
                                   manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY,
                                   "\(label) \(latex.prefix(5)): the ↩ on the formula's line")
                    XCTAssertLessThanOrEqual(arrowBox.maxX, textWidth + 0.5, "\(label): the ↩ inside the line")
                    XCTAssertLessThanOrEqual(box.maxX, arrowBox.minX + 0.5, "\(label): the ↩ after the formula")
                    // The ↩'s width as room left of it: the formula is centred.
                    XCTAssertGreaterThan(pad, 0, label)
                    XCTAssertEqual(pad, attachment.lead, label)
                    formulas.append((latex, box.midX))
                    XCTAssertEqual(box.midX, column, accuracy: 0.5,
                                   "\(label) \(latex.prefix(5)): centred in the hanging column")
                    checked += 1
                }
                XCTAssertEqual(formulas.map(\.latex), notes.flatMap { $0 }, label)
                var start = 0
                for note in notes {
                    let centres = formulas.dropFirst(start).prefix(note.count).map(\.centre)
                    start += note.count
                    XCTAssertLessThanOrEqual((centres.max() ?? 0) - (centres.min() ?? 0), 0.5,
                                             "\(label) \(note.first ?? ""): one centre for the note's formulas")
                }
            }
        }
        // Three notes, each ending in a formula with its ↩, at four sizes.
        XCTAssertEqual(checked, 12)
        XCTAssertTrue(shapes.contains("scaled") || shapes.contains("broken"), "the wide one fills its line: \(shapes)")
    }

    /// The same formula written twice in one note is laid out the same both
    /// times (else the binomial expansion twice at 300 pt,
    /// 100 %, was scaled once and broken once, the last one fitted narrower
    /// for its ↩): every display formula of the list is fitted to its line
    /// less twice the ↩'s width, the ↩ there or not.
    /// At 300, 424 and 560 pt, at 100 and 200 %: both copies of the binomial
    /// get the same box height (the same step, the same scale; the room left
    /// of the last one never changes a height), the last one's ↩ on its
    /// line; the small last formulas of another note still share the centre
    /// of its column within 0.5 pt (centres from the formulas' right edges,
    /// as they are laid out at their natural widths); measured == laid out.
    @MainActor
    func testTheSameFormulaTwiceInANoteIsLaidOutTheSameBothTimes() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let binom = #"(a+b)^n = \sum_{k=0}^{n} \binom{n}{k} a^{n-k} b^k = a^n + n a^{n-1} b + \cdots + b^n"#
        let source = "T[^1] [^2].\n\n[^1]: The same formula twice:\n\n    $$\(binom)$$\n\n    $$\(binom)$$\n"
            + "[^2]: Two:\n\n    $$x^2$$\n\n    $$y^3+1$$\n"
        let ink = NSColor(theme.secondaryTextColor), page = MathGround.page(theme)
        var checked = 0
        for fontScale: CGFloat in [1, 2] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(source)
            let list = try XCTUnwrap(blocks.last)
            let size = BlockTextConverter.displayFormulaSize(textSize: 12 * fontScale, fontScale: fontScale)
            for width: CGFloat in [300, 424, 560] {
                let label = "\(Int(width)) ×\(fontScale)"
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                           contentWidth: width, math: .swiftMath)
                let shown = try XCTUnwrap(measured.converted[list.id])
                let string = shown.string as NSString
                let hang = try XCTUnwrap((shown.attribute(.paragraphStyle, at: string.range(of: "Two:").location,
                                                          effectiveRange: nil) as? NSParagraphStyle)?.headIndent)
                let textWidth = BlockLayout.clampedWidth(width)
                let view = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
                view.configureForSelfSizing()
                view.textStorage?.setAttributedString(shown)
                let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
                manager.ensureLayout(for: container)
                XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                               BlockHeightMeasurer.exactHeight(text: shown, width: textWidth), "\(label): measured")
                var laidOut: [(latex: String, height: CGFloat, maxX: CGFloat, glyph: Int, index: Int)] = []
                shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
                    guard value is DisplayMathAttachment else { return }
                    let glyph = manager.glyphIndexForCharacter(at: range.location)
                    let box = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
                    laidOut.append((shown.attribute(.qmdDisplayMathSource, at: range.location, effectiveRange: nil)
                                        as? String ?? "?", manager.attachmentSize(forGlyphAt: glyph).height,
                                    box.maxX, glyph, range.location))
                }
                XCTAssertEqual(laidOut.map(\.latex), [binom, binom, "x^2", "y^3+1"], label)
                guard laidOut.count == 4 else { continue }
                // The binomial twice: one height, so one step and one scale.
                XCTAssertEqual(laidOut[0].height, laidOut[1].height, accuracy: 0.01,
                               "\(label): the binomial laid out the same both times")
                // Its last copy's ↩ on its line.
                let back = NSMaxRange(NSRange(location: laidOut[1].index, length: 1))
                XCTAssertTrue(string.substring(from: back).hasPrefix(FootnoteLinks.backLinkText), label)
                let arrow = manager.glyphIndexForCharacter(at: back + FootnoteLinks.backLinkText.utf16.count - 1)
                XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: arrow, effectiveRange: nil).minY,
                               manager.lineFragmentRect(forGlyphAt: laidOut[1].glyph, effectiveRange: nil).minY,
                               "\(label): the ↩ on the binomial's line")
                XCTAssertLessThanOrEqual(manager.boundingRect(forGlyphRange: NSRange(location: arrow, length: 1),
                                                              in: container).maxX, textWidth + 0.5, label)
                // The small ones: one centre, the hanging column's.
                for small in laidOut[2...] {
                    let natural = try XCTUnwrap(MathFormula.displayBox(small.latex, fontSize: size, textColor: ink,
                                                                       background: page, columnWidth: 10_000))
                    XCTAssertEqual(small.maxX - natural.width / 2, (hang + textWidth) / 2, accuracy: 0.5,
                                   "\(label) \(small.latex): centred in the hanging column")
                }
                checked += 1
            }
        }
        XCTAssertEqual(checked, 6)
    }

    /// Every display formula of the footnote list leaves the list's room for
    /// a note's ↩ on both sides (`FormulaRoomAttribute`): the same
    /// formula written twice in a note is laid out the same both times at
    /// EVERY width — the same lines and the same scale (heights within 0.5
    /// pt) — and both copies sit as `noteFormulaCentres` checks them (one
    /// centre, the ↩ on its line), for the six formulas of a cost run,
    /// at 100 and 200 %, from 280 to 900 pt in 2 pt steps; the list is
    /// measured as laid out. Control by hand: with the list's formulas
    /// untagged (the ↩'s room on the last one only, as before), 1 134 of
    /// the 3 732 widths differed.
    @MainActor
    func testTheSameFormulaTwiceIsLaidOutTheSameAtEveryWidth() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let formulas = [
            #"e^x = 1 + x + \frac{x^2}{2!} + \frac{x^3}{3!} + \frac{x^4}{4!} + \cdots + \frac{x^n}{n!} + \cdots"#,
            #"(a+b)^n = \sum_{k=0}^{n} \binom{n}{k} a^{n-k} b^k = a^n + n a^{n-1} b + \cdots + b^n"#,
            #"P(A \mid B) = \frac{P(B \mid A)\,P(A)}{P(B \mid A)\,P(A) + P(B \mid \neg A)\,P(\neg A)}"#,
            #"f(x) = \frac{a_0}{2} + \sum_{n=1}^{\infty} \left( a_n \cos\frac{n\pi x}{L} + b_n \sin\frac{n\pi x}{L} \right)"#,
            #"\left( \sum_{k=1}^n a_k b_k \right)^2 \le \left( \sum_{k=1}^n a_k^2 \right) \left( \sum_{k=1}^n b_k^2 \right)"#,
            #"x = \frac{-b \pm \sqrt{b^2 - 4ac}}{2a}"#,
        ]
        var compared = 0, differing: [String] = []
        for fontScale: CGFloat in [1, 2] {
            let size = BlockTextConverter.displayFormulaSize(textSize: 12 * fontScale, fontScale: fontScale)
            let ink = NSColor(theme.secondaryTextColor), page = MathGround.page(theme)
            for latex in formulas {
                let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale)
                    .parse("T[^1].\n\n[^1]: Twice:\n\n    $$\(latex)$$\n\n    $$\(latex)$$\n")
                let list = try XCTUnwrap(blocks.last)
                var width: CGFloat = 280
                while width <= 900 {
                    try autoreleasepool {
                        let label = "\(latex.prefix(8)) \(Int(width)) ×\(fontScale)"
                        let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                                   contentWidth: width, math: .swiftMath)
                        let shown = try XCTUnwrap(measured.converted[list.id])
                        let laidOut = try noteFormulaCentres(shown, width: width, label: label)
                        guard laidOut.count == 2 else { return XCTFail("\(label): two formulas") }
                        let lines = laidOut.map {
                            MathFormula.displayGeometry(latex, fontSize: size, textColor: ink, background: page,
                                                        columnWidth: $0.fit)?.lineCount ?? 0
                        }
                        if lines[0] != lines[1] || abs(laidOut[0].height - laidOut[1].height) > 0.5 {
                            differing.append("\(label): \(lines) lines, \(laidOut.map(\.height)) high")
                        }
                        compared += 1
                    }
                    width += 2
                }
            }
        }
        XCTAssertEqual(compared, 2 * 6 * 311)
        XCTAssertEqual(differing, [], "the copies differ")
    }

    /// A notes run, at 7 zooms x 7
    /// widths: a footnote list with two small formulas in a note, a wide one,
    /// a formula-only note, a formula after text, a formula in the last note,
    /// and the binomial expansion twice, is measured exactly as it is laid
    /// out, and every formula sits as `noteFormulaCentres` checks it (one
    /// centre, the ↩ on its line, inside it, after the formula, one
    /// selection rectangle over a formula and its ↩).
    @MainActor
    func testTheFootnoteListIsMeasuredAsLaidOutAtSevenZoomsAndWidths() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let wide = (1...16).map { "a_{\($0)}" }.joined(separator: " + ") + #" = \sum_{i=1}^{16} a_i"#
        let binom = #"(a+b)^n = \sum_{k=0}^{n} \binom{n}{k} a^{n-k} b^k = a^n + n a^{n-1} b + \cdots + b^n"#
        let refs = (1...12).map { "[^\($0)]" }.joined(separator: " ")
        let plain = (5...10).map { "[^\($0)]: Plain \($0).\n" }.joined()
        let source = "T \(refs).\n\n[^1]: Two:\n\n    $$x^2$$\n\n    $$y^3+1$$\n[^2]: Wide:\n\n    $$\n    \(wide)\n    $$\n"
            + "[^3]: $$E = mc^2$$\n[^4]: Text $$a+b$$ inline then\n\n    $$\\int_0^1 x\\,dx = \\frac{1}{2}$$\n" + plain
            + "[^11]: Twice:\n\n    $$\(binom)$$\n\n    $$\(binom)$$\n"
            + "[^12]: Last:\n\n    $$\\sum_{k=1}^{n} k = \\frac{n(n+1)}{2}$$\n"
        var checked = 0
        for fontScale: CGFloat in [0.5, 0.75, 1, 1.25, 1.5, 2, 3] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(source)
            let list = try XCTUnwrap(blocks.last)
            for width: CGFloat in [330, 420, 500, 560, 640, 760, 900] {
                try autoreleasepool {
                    let label = "\(Int(width)) ×\(fontScale)"
                    let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                               contentWidth: width, math: .swiftMath)
                    let shown = try XCTUnwrap(measured.converted[list.id])
                    XCTAssertEqual(try noteFormulaCentres(shown, width: width, label: label).count, 8, label)
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 49)
    }

    /// A note's last formula drawn OUTSIDE a layout (no text container: no
    /// line to read) is drawn as in its line: its bounds are taken as
    /// `attachmentBounds` gives them, the room left of it included, so the
    /// formula is drawn right of the room at the width left (else
    /// the fallback drew it across the room, half a ↩ left). The
    /// picture without a container is the picture in the layout, natural and
    /// scaled, at 100 and 200 %; a formula with no room (a quote's) draws as
    /// before.
    @MainActor
    func testALastFormulaDrawnOutsideItsLayoutKeepsItsRoom() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = MarkdownTheme.cached(for: .light)
        let binom = #"(a+b)^n = \sum_{k=0}^{n} \binom{n}{k} a^{n-k} b^k = a^n + n a^{n-1} b + \cdots + b^n"#
        var checked = 0
        for fontScale: CGFloat in [1, 2] {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: fontScale)
                .parse("T[^1].\n\n[^1]: Last:\n\n    $$\(binom)$$\n\n> Quote:\n>\n> $$\(binom)$$\n")
            for width in [900 * fontScale, 400 * fontScale] {
                let label = "\(Int(width)) ×\(fontScale)"
                let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: fontScale,
                                                           contentWidth: width, math: .swiftMath)
                for block in blocks {
                    guard let shown = measured.converted[block.id] else { continue }
                    let view = NSTextView(frame: NSRect(x: 0, y: 0, width: BlockLayout.clampedWidth(width), height: 10))
                    view.configureForSelfSizing()
                    view.textStorage?.setAttributedString(shown)
                    view.layoutManager?.ensureLayout(for: view.textContainer!)
                    shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
                        guard let display = value as? DisplayMathAttachment else { return }
                        let manager = view.layoutManager!
                        let size = manager.attachmentSize(forGlyphAt: manager.glyphIndexForCharacter(at: range.location))
                        let rect = CGRect(origin: .zero, size: size)
                        let inLayout = pixels({ _ in
                            display.image(forBounds: rect, textContainer: view.textContainer,
                                          characterIndex: range.location)?.draw(in: rect)
                        }, size: size)
                        let outside = pixels({ _ in
                            display.image(forBounds: rect, textContainer: nil, characterIndex: 0)?.draw(in: rect)
                        }, size: size)
                        let kind = block.isFootnoteList ? "note" : "quote"
                        XCTAssertGreaterThan(inked(inLayout, below: 200), 200, "\(label) \(kind): drawn")
                        XCTAssertEqual(differing(inLayout, outside), 0, "\(label) \(kind): the same picture outside")
                        XCTAssertEqual(display.lead > 0, block.isFootnoteList, "\(label) \(kind): room only in the note")
                        checked += 1
                    }
                }
            }
        }
        XCTAssertEqual(checked, 8)
    }

    /// The footnote list `shown` laid out at `width` as its view lays it out:
    /// measured == laid out; every display formula centred on the hanging
    /// column within 0.5 pt (its box less the room left of it,
    /// `DisplayMathAttachment.placement`), a note's last one beside its ↩
    /// too, with the ↩'s width as room left of it; a ↩ after it on its
    /// line, inside it, after the formula, and one selection rectangle over
    /// both. Each formula's fit width and box height, in order.
    @MainActor
    private func noteFormulaCentres(_ shown: NSAttributedString, width: CGFloat, label: String) throws
        -> [(fit: CGFloat, height: CGFloat)] {
        let string = shown.string as NSString
        // The hang: the head indent of a note's line ("N. " hangs every line of it).
        let firstNote = string.range(of: "\n").location
        let hang = try XCTUnwrap((shown.attribute(.paragraphStyle, at: firstNote + 1, effectiveRange: nil)
            as? NSParagraphStyle)?.headIndent, label)
        let textWidth = BlockLayout.clampedWidth(width)
        let view = NSTextView(frame: NSRect(x: 0, y: 0, width: textWidth, height: 10))
        view.configureForSelfSizing()
        view.textStorage?.setAttributedString(shown)
        let manager = try XCTUnwrap(view.layoutManager), container = try XCTUnwrap(view.textContainer)
        manager.ensureLayout(for: container)
        XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                       BlockHeightMeasurer.exactHeight(text: shown, width: textWidth), "\(label): measured")
        let column = (hang + textWidth) / 2
        var found: [(fit: CGFloat, height: CGFloat)] = []
        shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
            guard let attachment = value as? DisplayMathAttachment else { return }
            let latex = (shown.attribute(.qmdDisplayMathSource, at: range.location, effectiveRange: nil) as? String ?? "?")
                .prefix(8)
            guard let line = DisplayMathAttachment.lineWidth(textContainer: container, characterIndex: range.location)
            else { return XCTFail("\(label) \(latex): not laid out") }
            let place = attachment.placement(onLine: line)
            let glyph = manager.glyphIndexForCharacter(at: range.location)
            let glyphBox = manager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1), in: container)
            let formula = CGRect(x: glyphBox.minX + place.pad, y: glyphBox.minY, width: glyphBox.width - place.pad,
                                 height: glyphBox.height)
            XCTAssertEqual(formula.width, place.box.width, accuracy: 0.01, "\(label) \(latex): its box")
            found.append((place.width, manager.attachmentSize(forGlyphAt: glyph).height))
            let after = NSMaxRange(range)
            guard after < string.length, string.substring(from: after).hasPrefix(FootnoteLinks.backLinkText) else {
                return XCTAssertEqual(formula.midX, column, accuracy: 0.5, "\(label) \(latex): centred")
            }
            let end = after + FootnoteLinks.backLinkText.utf16.count
            let arrow = manager.glyphIndexForCharacter(at: end - 1)
            let arrowBox = manager.boundingRect(forGlyphRange: NSRange(location: arrow, length: 1), in: container)
            XCTAssertEqual(manager.lineFragmentRect(forGlyphAt: arrow, effectiveRange: nil).minY,
                           manager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil).minY,
                           "\(label) \(latex): the ↩ on the formula's line")
            XCTAssertLessThanOrEqual(arrowBox.maxX, textWidth + 0.5, "\(label) \(latex): the ↩ inside the line")
            XCTAssertGreaterThanOrEqual(arrowBox.minX, formula.maxX - 0.5, "\(label) \(latex): the ↩ after it")
            let both = manager.glyphRange(forCharacterRange: NSRange(location: range.location, length: end - range.location),
                                          actualCharacterRange: nil)
            var rects: [CGRect] = []
            manager.enumerateEnclosingRects(forGlyphRange: both, withinSelectedGlyphRange: both, in: container) { rect, _ in
                rects.append(rect)
            }
            XCTAssertEqual(rects.count, 1, "\(label) \(latex): one selection rectangle")
            // The room left of it: the ↩'s width in whole points, rounded down
            // (`DisplayMathAttachment.lead`), so its centre is at most half a point off.
            let arrowWidth = shown.attributedSubstring(from: NSRange(location: after, length: end - after)).size().width
            XCTAssertGreaterThan(place.pad, 0, "\(label) \(latex): the room left of it")
            XCTAssertEqual(place.pad, floor(arrowWidth), "\(label) \(latex): the room in whole points")
            XCTAssertEqual(formula.midX, column, accuracy: 0.5, "\(label) \(latex): centred")
        }
        return found
    }

    /// A display formula under a list item INSIDE a quote or an alert is
    /// drawn in the item's column, as a `$$` under an item at the top level
    /// is: its line carries the item's text x
    /// (`MarkdownRenderer.displayMathLine(_:under:)`), the converter keeps
    /// it, so the formula is laid out from the item's text to the body's
    /// right edge and centred there — a wide one BREAKS at the item's width
    /// where the whole body would have held it at 0.7 — and the body is
    /// measured as laid out. At 560 and 330 pt. A formula no item owns stays
    /// centred on the body (control). Print indents it by the item's
    /// characters, the x its later paragraph prints at
    /// (`PrintedQuoteLine.formula`'s `indent`). Before: centred on the
    /// quote's whole body, under the bullets.
    @MainActor
    func testADisplayFormulaUnderAnItemInAQuoteTakesTheItemsColumn() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let theme = Self.lightTheme
        let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
        let page = MathGround.page(theme), ink = NSColor(theme.textColor)
        func natural(_ latex: String) -> CGFloat {
            MathFormula.cachedDisplay(latex, fontSize: BlockLayout.Math.fontSize, textColor: ink, background: page)?
                .size.width ?? 0
        }
        let polynomials = (1...40).flatMap { n in (0...6).map { letters in
            "p(x) = c_{0} + " + (1...n).map { "c_{\($0)} x^{\($0)}" }.joined(separator: " + ")
                + (letters > 0 ? " + " + String(repeating: "a", count: letters) : "") } }
        func body(_ markdown: String) -> (block: MarkdownBlock, content: String, isAlert: Bool)? {
            guard let block = MarkdownBlockParser(theme: theme, fontScale: 1).parse(markdown).first else { return nil }
            switch block.content {
            case .blockquote(let content, _): return (block, content, false)
            case .alert(_, let content): return (block, content, true)
            default: return nil
            }
        }
        /// The body laid out at its view's width, as the quote's and the alert's text views do.
        func laidOut(_ markdown: String, width: CGFloat) throws
            -> (shown: NSAttributedString, manager: NSLayoutManager, container: NSTextContainer, bodyWidth: CGFloat,
                content: String, storage: NSTextStorage) {
            let quoted = try XCTUnwrap(body(markdown), markdown)
            let measured = BlockHeightMeasurer.measure(blocks: [quoted.block], theme: theme, fontScale: 1,
                                                       contentWidth: width, math: .swiftMath)
            let shown = try XCTUnwrap(measured.converted[quoted.block.id], markdown)
            let bodyWidth = quoted.isAlert ? BlockLayout.Alert.bodyWidth(contentWidth: width)
                : BlockLayout.Quote.bodyWidth(contentWidth: width, level: 1)
            let storage = NSTextStorage(attributedString: shown)
            let manager = NSLayoutManager()
            let container = NSTextContainer(size: NSSize(width: bodyWidth, height: .greatestFiniteMagnitude))
            container.lineFragmentPadding = 0
            manager.addTextContainer(container)
            storage.addLayoutManager(manager)
            manager.ensureLayout(for: container)
            XCTAssertEqual(ceil(manager.usedRect(for: container).height),
                           BlockHeightMeasurer.exactHeight(text: shown, width: bodyWidth), "\(markdown): measured")
            // The storage goes with the layout: a layout manager does not keep it.
            return (shown, manager, container, bodyWidth, quoted.content, storage)
        }
        func box(of range: NSRange, _ layout: (shown: NSAttributedString, manager: NSLayoutManager,
                                                container: NSTextContainer, bodyWidth: CGFloat, content: String,
                                                storage: NSTextStorage)) -> CGRect {
            layout.manager.boundingRect(forGlyphRange: layout.manager.glyphRange(forCharacterRange: range,
                                                                               actualCharacterRange: nil),
                                        in: layout.container)
        }
        var checked = 0
        for width: CGFloat in [560, 330] {
            for prefix in ["", "[!NOTE]\n> "] {
                // The item's text x and its column, from a short formula.
                let probe = try laidOut("> \(prefix)- item\n>\n>   under\n>\n>   $$x$$\n", width: width)
                let itemX = box(of: (probe.shown.string as NSString).range(of: "item"), probe).minX
                XCTAssertGreaterThan(itemX, 8, "\(width): the item's text is indented")
                let itemColumn = floor(probe.bodyWidth - itemX)
                guard let wide = polynomials.first(where: {
                    let scaled = natural($0) * BlockLayout.Math.minimumDisplayScale
                    return scaled > itemColumn + 2 && scaled < floor(probe.bodyWidth) - 2
                }) else { return XCTFail("\(width): no formula between the item's column and the body") }
                for (latex, owned) in [("x^2 + y^2 = z^2", true), (wide, true), ("x^2 + y^2 = z^2", false)] {
                    let markdown = owned ? "> \(prefix)- item\n>\n>   under\n>\n>   $$\(latex)$$\n"
                        : "> \(prefix)- item\n>\n> $$\(latex)$$\n"
                    let label = "\(Int(width)) \(prefix.isEmpty ? "quote" : "alert") \(latex.prefix(8)) owned \(owned)"
                    let layout = try laidOut(markdown, width: width)
                    let at = (layout.shown.string as NSString).range(of: "\u{FFFC}")
                    let attachment = try XCTUnwrap(layout.shown.attribute(.attachment, at: at.location,
                                                                          effectiveRange: nil) as? DisplayMathAttachment)
                    let style = layout.shown.attribute(.paragraphStyle, at: at.location, effectiveRange: nil)
                        as? NSParagraphStyle
                    let formula = box(of: at, layout)
                    let line = try XCTUnwrap(DisplayMathAttachment.lineWidth(textContainer: layout.container,
                                                                             characterIndex: at.location))
                    if owned {
                        XCTAssertEqual(style?.headIndent ?? 0, itemX, accuracy: 0.75, "\(label): the item's text x")
                        XCTAssertEqual(style?.firstLineHeadIndent ?? 0, style?.headIndent ?? -1, label)
                        XCTAssertEqual(line, floor(layout.bodyWidth - (style?.headIndent ?? 0)), "\(label): the column")
                        XCTAssertEqual((formula.minX + formula.maxX) / 2, (itemX + layout.bodyWidth) / 2,
                                       accuracy: 1.5, "\(label): centred in the item's column")
                    } else {
                        XCTAssertEqual(style?.headIndent ?? 0, 0, "\(label): no item, no indent")
                        XCTAssertEqual(line, floor(layout.bodyWidth), label)
                        XCTAssertEqual((formula.minX + formula.maxX) / 2, layout.bodyWidth / 2, accuracy: 1.5,
                                       "\(label): centred on the body")
                    }
                    let block = try XCTUnwrap(MathFormula.displayBlock(latex, fontSize: BlockLayout.Math.fontSize,
                                                                       textColor: ink, background: page,
                                                                       columnWidth: attachment.formulaWidth(onLine: line)))
                    XCTAssertEqual(formula.width, block.box.width, accuracy: 0.01, "\(label): the box at its column")
                    if latex == wide {
                        let whole = try XCTUnwrap(MathFormula.displayBlock(latex, fontSize: BlockLayout.Math.fontSize,
                                                                           textColor: ink, background: page,
                                                                           columnWidth: floor(layout.bodyWidth)))
                        XCTAssertGreaterThan(block.layout.lineCount, 1, "\(label): broken at the item's width")
                        XCTAssertEqual(whole.layout.lineCount, 1, "\(label): the whole body would hold it")
                    }
                    // Print: indented by the item's characters, the x its paragraph prints at.
                    let printed = renderer.printedQuotedBody(layout.content)
                    var indent: CGFloat = -1
                    var paragraphLead: CGFloat?
                    for line in printed {
                        switch line {
                        case .formula(_, _, _, let value): indent = value
                        case .text(let text) where String(text.characters).hasSuffix("under"):
                            // What prints before the paragraph's text: the item's indent characters.
                            let plain = String(text.characters)
                            let count = plain.distance(from: plain.startIndex, to: plain.range(of: "under")!.lowerBound)
                            let leadText = AttributedString(text[text.startIndex..<text.characters.index(
                                text.startIndex, offsetBy: count)])
                            paragraphLead = (try? NSAttributedString(leadText, including: \.appKit))?.size().width
                        default: break
                        }
                    }
                    if owned {
                        XCTAssertGreaterThan(indent, 0, "\(label): printed under the item")
                        XCTAssertEqual(indent, paragraphLead ?? -1, accuracy: 0.01, "\(label): at its paragraph's x")
                    } else {
                        XCTAssertEqual(indent, 0, "\(label): printed on the body")
                    }
                    checked += 1
                }
            }
        }
        XCTAssertEqual(checked, 12)
    }

    /// The pixel farthest from `ground` of what `draw` paints at `size` on
    /// it: a glyph's core, in the ink it was drawn in.
    private static func strongestInk(size: CGSize, on ground: NSColor, _ draw: () -> Void) -> NSColor {
        let rep = bitmap(size, background: ground, draw: draw)
        var strongest = ground, farthest: CGFloat = -1
        for y in 0..<rep.pixelsHigh { autoreleasepool {
            for x in 0..<rep.pixelsWide {
                guard let pixel = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let away = distance(pixel, ground)
                if away > farthest { farthest = away; strongest = pixel }
            }
        } }
        return strongest
    }

    /// A formula inside a footnote is drawn in the NOTE's ink, the
    /// secondary role its text is drawn in
    /// (a formula is part of its sentence, as a formula in link
    /// text takes the link's colour), inline and display, in the window and
    /// in print, in every look (light, dark, Nord; the standard print look
    /// and a themed export). Read from the run's own colour where the size
    /// is read (`FormulaTextInkAttribute`, tagged by `footnoteLook`). Pins
    /// by ROLE: the formula's strongest ink is the colour the note's text
    /// run carries, and not the text role's. Control: a body paragraph's,
    /// a quote's and a heading's formulas keep the text role and carry no
    /// tag. The formula caches key a picture by its ink: the same note
    /// converted in light, then in dark, then in light again draws each
    /// theme's note ink, never the one before (no stale formula after a
    /// theme change). Before: the note's formulas were in the text role
    /// (black in a grey note on paper, bright in a dim one in Nord).
    @MainActor
    func testANotesFormulasTakeTheNotesInk() throws {
        MathFormula.resetCachesForTesting()
        defer { MathFormula.resetCachesForTesting() }
        let source = "# Head $h^2$\n\nBody $y^2$ and[^1].\n\n> Quote $q^2$\n\n"
            + "[^1]: Note $y^2$ and\n\n    $$\\frac{a}{b}$$\n"
        let nord = MarkdownTheme.theme(named: ThemeName.nord, colorScheme: .dark)
        let themes = [("light", MarkdownTheme.cached(for: .light)), ("dark", MarkdownTheme.cached(for: .dark)),
                      ("nord", nord), ("light again", MarkdownTheme.cached(for: .light))]
        for (name, theme) in themes {
            let blocks = MarkdownBlockParser(theme: theme, fontScale: 1).parse(source)
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1, contentWidth: 600,
                                                       math: .swiftMath)
            let page = MathGround.page(theme)
            let noteText = NSColor(theme.secondaryTextColor), text = NSColor(theme.textColor)
            XCTAssertGreaterThan(Self.distance(noteText, text), 0.08, "\(name): the two roles differ")
            // The window: the list's inline and display formulas, in the note's ink.
            let list = try XCTUnwrap(blocks.last)
            let shown = try XCTUnwrap(measured.converted[list.id])
            let noteRun = (shown.string as NSString).range(of: "Note")
            let runInk = try XCTUnwrap(shown.attribute(.foregroundColor, at: noteRun.location, effectiveRange: nil)
                as? NSColor)
            XCTAssertLessThan(Self.distance(runInk, noteText), 0.002, "\(name): the note's text is the secondary role")
            let view = NSTextView(frame: NSRect(x: 0, y: 0, width: 600, height: 10))
            view.configureForSelfSizing()
            view.textStorage?.setAttributedString(shown)
            view.layoutManager?.ensureLayout(for: view.textContainer!)
            var inks: [String] = []
            shown.enumerateAttribute(.attachment, in: NSRange(location: 0, length: shown.length)) { value, range, _ in
                guard value != nil else { return }
                let size = view.layoutManager!.attachmentSize(forGlyphAt: view.layoutManager!
                    .glyphIndexForCharacter(at: range.location))
                let ink: NSColor
                if let display = value as? DisplayMathAttachment {
                    ink = Self.strongestInk(size: size, on: page) {
                        display.image(forBounds: CGRect(origin: .zero, size: size), textContainer: view.textContainer,
                                      characterIndex: range.location)?.draw(in: CGRect(origin: .zero, size: size))
                    }
                    inks.append("display")
                } else if let image = (value as? NSTextAttachment)?.image {
                    ink = Self.strongestInk(size: image.size, on: page) {
                        image.draw(in: NSRect(origin: .zero, size: image.size))
                    }
                    inks.append("inline")
                } else { return XCTFail("\(name): an attachment without a picture") }
                XCTAssertLessThan(Self.distance(ink, runInk), 0.04, "\(name): \(inks.last!) in the note's ink")
                XCTAssertGreaterThan(Self.distance(ink, text), 0.06, "\(name): \(inks.last!) not in the text role")
            }
            XCTAssertEqual(inks, ["inline", "display"], name)
            // Control: the body's, the quote's and the heading's formulas keep the text role.
            for index in blocks.indices.dropLast() {
                guard let converted = measured.converted[blocks[index].id] else { continue }
                converted.enumerateAttribute(.attachment, in: NSRange(location: 0, length: converted.length)) { value, _, _ in
                    guard let image = (value as? NSTextAttachment)?.image else { return }
                    let ink = Self.strongestInk(size: image.size, on: page) {
                        image.draw(in: NSRect(origin: .zero, size: image.size))
                    }
                    XCTAssertLessThan(Self.distance(ink, text), 0.04, "\(name): block \(index) in the text role")
                }
            }
            let renderer = MarkdownRenderer(theme: theme, fontScale: 1)
            for block in blocks.dropLast() {
                let texts: [AttributedString]
                switch block.content {
                case .text(let attributed): texts = [attributed]
                case .heading(let level, let title, _): texts = [renderer.renderHeader(title, level: level)]
                case .blockquote(let content, _): texts = [renderer.renderQuotedBody(content)]
                default: texts = []
                }
                for text in texts {
                    XCTAssertFalse(text.runs.contains { $0[FormulaTextInkAttribute.self] != nil }, "\(name): untagged")
                }
            }
        }

        // The caches key a picture by its ink: the same formula at the same
        // size on the same ground, in the note's ink, then the text's, then
        // the note's again — each drawn in its own (inline and display).
        let light = MarkdownTheme.cached(for: .light), ground = MathGround.page(light)
        let noteInk = NSColor(light.secondaryTextColor), textInk = NSColor(light.textColor)
        for ink in [noteInk, textInk, noteInk] {
            let inline = try XCTUnwrap(MathRendering.swiftMath.formulaImage(
                "y^2", theme: light, fontSize: 12, color: ink == textInk ? nil : ink))
            let drawnInline = Self.strongestInk(size: inline.size, on: ground) {
                inline.draw(in: NSRect(origin: .zero, size: inline.size))
            }
            XCTAssertLessThan(Self.distance(drawnInline, ink), 0.04, "inline, keyed by its ink")
            let display = try XCTUnwrap(MathRendering.swiftMath.displayInText?(
                "\\frac{a}{b}", light, 20 * 12 / 14, ink == textInk ? nil : ink, ground))
            let drawnDisplay = Self.strongestInk(size: display.naturalSize, on: ground) {
                display.draw(1_000, CGRect(origin: .zero, size: display.naturalSize),
                             NSGraphicsContext.current!.cgContext)
            }
            XCTAssertLessThan(Self.distance(drawnDisplay, ink), 0.04, "display, keyed by its ink")
        }

        // Print: the note's formulas in the ink its text prints in, the
        // options' secondary role, resolved on the palette's side; the body's
        // in the palette's formula ink. Standard look and a themed export.
        for (name, options) in [("standard", ExportOptions.standard(fonts: .system)),
                                ("nord", ExportOptions.documentTheme(nord))] {
            let palette = options.palette
            let blocks = PrintPreparation.printable(MarkdownBlockParser(theme: options.theme, fontScale: 1).parse(source))
            guard case .text(let list)? = blocks.last?.content else { return XCTFail("\(name): no list") }
            let noteRun = try XCTUnwrap(list.runs.first { String(list[$0.range].characters).contains("Note") })
            let noteColor = try XCTUnwrap(noteRun[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self])
            XCTAssertEqual(noteColor, options.theme.secondaryTextColor, "\(name): the note prints in the secondary role")
            var inline: [Color?] = []
            for run in list.runs where run[InlineFormulaAttribute.self] != nil {
                inline.append(BlockTextConverter.printedInk(of: run))
            }
            XCTAssertEqual(inline, [noteColor], "\(name): the inline formula's ink, as PrintableMath.text reads it")
            guard case .formula(let latex, let size, _, let ink)? = BlockTextConverter.printedPieces(of: list).last
            else { return XCTFail("\(name): no display formula") }
            XCTAssertEqual(ink, noteColor, "\(name): the display formula's ink")
            let printed = try XCTUnwrap(palette.displayFormula(latex, fontSize: size, ink: ink.map { palette.nsColor($0) },
                                                               column: PrintableColumn.width))
            let printedInk = Self.strongestInk(of: printed.layout, on: palette.formulaPage)
            XCTAssertLessThan(Self.distance(printedInk, palette.nsColor(noteColor)), 0.04, "\(name): printed in the note's ink")
            XCTAssertGreaterThan(Self.distance(printedInk, palette.mathText), 0.06, "\(name): not the formula ink")
            guard case .text(let body)? = blocks.first(where: {
                if case .text = $0.content { return !$0.isFootnoteList }; return false
            })?.content else { return XCTFail("\(name): no paragraph") }
            for run in body.runs where run[InlineFormulaAttribute.self] != nil {
                XCTAssertNil(BlockTextConverter.printedInk(of: run), "\(name): a body formula keeps the palette's ink")
            }
        }
        // `PrintableMath.text` takes a note's ink after a link's, before the palette's.
        let export = try String(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/MarkdownExport.swift"), encoding: .utf8)
        XCTAssertTrue(export.contains("textInk = BlockTextConverter.printedInk(of: run)"))
        XCTAssertTrue(export.contains("color: (linkColor ?? textInk).map { palette.nsColor($0) }"))
    }
}

/// A window that says it is shown, never ordered in: another document
/// window that is open (`ClosedDocumentCaches`).
final class ShownWindowStandIn: NSWindow {
    override var isVisible: Bool { true }
}

/// A view that paints itself white (a row's background, a test picture's ground).
private final class PaintedGround: NSView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor.white.setFill()
        bounds.fill()
    }
}
