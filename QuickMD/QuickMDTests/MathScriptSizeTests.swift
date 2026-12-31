import XCTest
import AppKit

/// A formula has three letter sizes, never a fourth (1.19, list item 73).
///
/// TeX's rule: a formula's letters, its scripts, and the scripts of scripts,
/// each a share of the FORMULA's size (the font's own `ScriptPercentScaleDown`
/// and `ScriptScriptPercentScaleDown`, 70 and 50 % in Latin Modern); a script of
/// a script's script stays at the third size. The engine typesets every list with
/// a font that already has the size of the list's style, and six places
/// scaled it by the style once more: `X^{Y^{Z}}` drew Z at 35 %, the limits of a
/// sum drew their own scripts so, and in an exponent the name of `\sin`, a
/// fraction's bar, a root's sign, an accent and every delimiter were 49 % beside
/// letters of 70 %. Now `MTTypesetter.font(_:from:to:)` is the ONE place that
/// changes a size, from the formula's size (`MTFont.formulaSize`), and
/// `styleFont` is the list's font as it is.
///
/// Expected sizes are the font's own shares (`Sizes`), never a number
/// (constraint 28).
///
/// Negative controls (run 2026-12-31, one part of the fix taken back at a time;
/// each fails the named tests): `styleFont` scaled again: the fraction, the
/// content-alone and the three-sizes test; `renderScript`: six of the eight;
/// `makeStack` (labels, arrows): the third-size and the three-sizes test;
/// `addLimitsToDisplay` and a size taken from the font at hand
/// (`formulaSize` left out): the style-switch and the three-sizes test, at the
/// 6 pt floor; `MTDisplayGenerator`: the integral's scripts; `\boxed` with the
/// script's font: the style-switch test. The engine of 1.18 fails all but
/// `testAScriptKeepsTheSecondSize`, which guards what already held.
final class MathScriptSizeTests: XCTestCase {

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

    /// The sizes the app draws formulas at: in notes (12 pt), in text (14) and `$$` (20), zoomed 50 to 200 %.
    private static let formulaSizes: [CGFloat] = [6, 9.8, 14, 20, 28, 40]

    private func font(_ size: CGFloat) -> MTFont { MathFont.latinModernFont.mtfont(size: size) }

    /// The three sizes of a formula set at `size`; the engine draws nothing under 6 pt.
    private struct Sizes {
        let text, script, scriptScript: CGFloat
        init(_ font: MTFont) {
            text = font.fontSize
            script = max(font.fontSize * font.mathTable!.scriptScaleDown, 6)
            scriptScript = max(font.fontSize * font.mathTable!.scriptScriptScaleDown, 6)
        }
    }

    private func typeset(_ latex: String, size: CGFloat = 20, style: MTLineStyle = .display,
                         file: StaticString = #filePath, line: UInt = #line) -> MTMathListDisplay? {
        var error: NSError?
        let list = MTMathListBuilder.build(fromString: latex, error: &error)
        XCTAssertNil(error, "\(latex) must parse", file: file, line: line)
        let display = MTTypesetter.createLineForMathList(list, font: font(size), style: style)
        XCTAssertNotNil(display, "\(latex) must typeset", file: file, line: line)
        return display
    }

    /// Every display in `display`'s tree, itself first.
    private static func tree(of display: MTDisplay) -> [MTDisplay] {
        [display] + MathFormula.children(of: display).flatMap(tree(of:))
    }

    /// The size a display's own glyphs are drawn at, nil for one that draws only its parts.
    private static func glyphSize(of display: MTDisplay) -> CGFloat? {
        switch display {
        case let line as MTCTLineDisplay:
            guard let string = line.attributedString, string.length > 0,
                  let font = string.attribute(NSAttributedString.Key(kCTFontAttributeName as String), at: 0,
                                              effectiveRange: nil) else { return nil }
            return CTFontGetSize(font as! CTFont)
        case let glyph as MTGlyphDisplay: return glyph.font?.fontSize
        case let construction as MTGlyphConstructionDisplay: return construction.font?.fontSize
        case let stretched as MTStretchedGlyphDisplay: return stretched.font.fontSize
        default: return nil
        }
    }

    /// Math italics mapped back to ASCII.
    private static func plain(_ string: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in string.unicodeScalars {
            switch scalar.value {
            case 0x1D434...0x1D44D: result.append(UnicodeScalar(scalar.value - 0x1D434 + 0x41)!)
            case 0x1D44E...0x1D467: result.append(UnicodeScalar(scalar.value - 0x1D44E + 0x61)!)
            default: result.append(scalar)
            }
        }
        return String(result)
    }

    /// The size `letters` are drawn at in `latex` (each test's letters occur once).
    private func size(of letters: String, in latex: String, at size: CGFloat = 20, style: MTLineStyle = .display,
                      file: StaticString = #filePath, line: UInt = #line) -> CGFloat {
        guard let display = typeset(latex, size: size, style: style, file: file, line: line) else { return 0 }
        for case let run as MTCTLineDisplay in Self.tree(of: display)
        where Self.plain(run.attributedString?.string ?? "").contains(letters) {
            return Self.glyphSize(of: run) ?? 0
        }
        XCTFail("\(latex) draws no \(letters)", file: file, line: line)
        return 0
    }

    // MARK: - Scripts of scripts

    /// `Z` is in a script's script in every formula, whatever holds the scripts.
    private static let secondLevel = [
        #"X^{Y^{Z}}"#, #"X_{Y_{Z}}"#, #"X_{Y^{Z}}"#, #"X^{Y_{Z}}"#, #"X_a^{Y_b^{Z}}"#,
        #"e^{-\frac{Y^{Z}}{2}}"#, #"\frac{X^{Y^{Z}}}{2}"#, #"\sqrt{X^{Y^{Z}}}"#, #"X^{\sqrt{Y^{Z}}}"#,
        #"\hat{X}^{Y^{Z}}"#, #"X^{\hat{Y}^{Z}}"#, #"X^{\overline{Y^{Z}}}"#, #"X^{\underline{Y_{Z}}}"#,
        #"X^{\left(Y^{Z}\right)}"#, #"\left(X^{Y^{Z}}\right)"#, #"X^{\binom{Y^{Z}}{2}}"#,
        #"X^{\color{red}{Y^{Z}}}"#, #"\begin{pmatrix} X^{Y^{Z}} & 0 \\ 0 & 1 \end{pmatrix}"#,
        #"\begin{smallmatrix} Y^{Z} & 0 \\ 0 & 1 \end{smallmatrix}"#, #"\boxed{X^{Y^{Z}}}"#,
        // Limits, labels and arrows set their scripts by code of their own.
        #"\sum_{Y_{Z}} i"#, #"\sum^{Y^{Z}} i"#, #"\sum_{i=1}^{Y_{Z}} i"#, #"\lim_{x \to Y^{Z}} f"#,
        #"\int_a^{Y^{Z}} f"#, #"X^{\sum_{Z} i}"#, #"X^{\sum^{Z} i}"#, #"X^{\int_{Z} f}"#, #"X^{\lim_{Z} f}"#,
        #"\underbrace{a+b}_{Y_{Z}}"#, #"\overbrace{a+b}^{Y^{Z}}"#, #"\overset{Y^{Z}}{=}"#, #"X^{\overset{Z}{=}}"#,
        #"\xrightarrow{Y^{Z}}"#, #"\xrightarrow[Y_{Z}]{a}"#, #"\scriptstyle Y^{Z}"#,
    ]

    func testAScriptsScriptHasTheFormulasThirdSize() {
        for size in Self.formulaSizes {
            let expected = Sizes(font(size)).scriptScript
            for latex in Self.secondLevel {
                for style in [MTLineStyle.display, .text] {
                    XCTAssertEqual(self.size(of: "Z", in: latex, at: size, style: style), expected, accuracy: 1e-9,
                                   "Z in \(latex) at \(size) pt")
                }
            }
        }
    }

    func testAScriptKeepsTheSecondSize() {
        for size in Self.formulaSizes {
            let expected = Sizes(font(size)).script
            for latex in Self.secondLevel where !latex.contains("X^{\\sum") && latex.contains("Y") {
                XCTAssertEqual(self.size(of: "Y", in: latex, at: size), expected, accuracy: 1e-9, "Y in \(latex) at \(size) pt")
            }
        }
    }

    /// TeX has no fourth size: `2^{2^{2^{2}}}` ends in two exponents of one size.
    func testDeeperScriptsStayAtTheThirdSize() {
        for size in Self.formulaSizes {
            let expected = Sizes(font(size)).scriptScript
            for latex in [#"X^{Y^{Z^{W}}}"#, #"X_{Y_{Z_{W}}}"#, #"X^{Y^{Z^{V^{W}}}}"#, #"\sum_{Y_{Z_{W}}} i"#,
                          #"X^{Y^{\frac{Z^{W}}{2}}}"#, #"\scriptscriptstyle Z^{W}"#, #"X^{Y^{\sum_{W} Z}}"#] {
                for letter in ["Z", "W"] {
                    XCTAssertEqual(self.size(of: letter, in: latex, at: size), expected, accuracy: 1e-9,
                                   "\(letter) in \(latex) at \(size) pt")
                }
            }
        }
    }

    /// A style switch names a size of the formula, however deep it stands, and
    /// also where the 6 pt floor held the letters around it up.
    func testAStyleSwitchInAScriptTakesTheFormulasSize() {
        for size in Self.formulaSizes {
            let sizes = Sizes(font(size))
            for (latex, expected) in [
                (#"X^{\displaystyle Z}"#, sizes.text), (#"X^{Y^{\displaystyle Z}}"#, sizes.text),
                (#"X^{Y^{W^{\textstyle Z}}}"#, sizes.text), (#"X^{Y^{\dfrac{Z}{2}}}"#, sizes.text),
                (#"\sum_{Y_{\displaystyle Z}} i"#, sizes.text), (#"X^{\boxed{Z}}"#, sizes.text),
                (#"X^{Y^{\scriptstyle Z}}"#, sizes.script), (#"X^{\boxed{Y^{Z}}}"#, sizes.script),
                (#"X^{\scriptscriptstyle Z}"#, sizes.scriptScript), (#"X^{\scriptscriptstyle Y^{Z}}"#, sizes.scriptScript),
            ] {
                XCTAssertEqual(self.size(of: "Z", in: latex, at: size), expected, accuracy: 1e-9,
                               "Z in \(latex) at \(size) pt")
            }
        }
    }

    /// A switch inside a coloured part, and a coloured part inside a switch: drawn at the size it was measured at.
    func testAStyleSwitchInAColouredPartHasItsSize() {
        for size in Self.formulaSizes {
            let sizes = Sizes(font(size))
            for (latex, expected) in [
                (#"\color{#FF0000}{\scriptstyle Z} b"#, sizes.script), (#"\textcolor{#FF0000}{\scriptstyle Z} b"#, sizes.script),
                (#"\scriptstyle \color{#FF0000}{\displaystyle Z} b"#, sizes.text),
                (#"X^{\color{#FF0000}{\displaystyle Z}}"#, sizes.text),
            ] {
                XCTAssertEqual(self.size(of: "Z", in: latex, at: size), expected, accuracy: 1e-9,
                               "Z in \(latex) at \(size) pt")
            }
        }
    }

    /// TeX sets a root's degree in `\scriptscriptstyle`, in an exponent too; the
    /// engine named a small style and handed over the large font, so the 3 of a
    /// cube root was as large as the letter under it.
    func testARootsDegreeHasTheThirdSize() {
        for size in Self.formulaSizes {
            let expected = Sizes(font(size)).scriptScript
            for latex in [#"\sqrt[Z]{x}"#, #"\sqrt[W^{Z}]{x}"#, #"\sqrt[Z+1]{\frac{a}{b}}"#, #"y^{\sqrt[Z]{x}}"#, #"y^{z^{\sqrt[Z]{x}}}"#,
                          #"\frac{\sqrt[Z]{x}}{2}"#, #"\sqrt[a]{\sqrt[Z]{x}}"#, #"\scriptstyle \sqrt[Z]{x}"#] {
                for style in [MTLineStyle.display, .text] {
                    XCTAssertEqual(self.size(of: "Z", in: latex, at: size, style: style), expected, accuracy: 1e-9,
                                   "the degree of \(latex) at \(size) pt")
                }
            }
        }
    }

    // MARK: - What stands around a script's letters

    /// What a display draws, whatever its place: per part its kind, box, rule
    /// and glyph size, and where the whole one's ink lies from its origin.
    private static func look(of display: MTDisplay) -> [String] {
        func number(_ value: CGFloat) -> String { String(Int((value * 10_000).rounded())) }
        let parts = tree(of: display).map { part -> String in
            var rule: CGFloat = 0
            if let fraction = part as? MTFractionDisplay { rule = fraction.lineThickness }
            if let radical = part as? MTRadicalDisplay { rule = radical.lineThickness }
            if let line = part as? MTLineDisplay { rule = line.lineThickness }
            return "\(type(of: part)) " + [part.width, part.ascent, part.descent, rule, glyphSize(of: part) ?? 0]
                .map(number).joined(separator: " ")
        }
        let ink = MTDisplayInk.bounds(of: display, in: CGPoint(x: -display.position.x, y: -display.position.y))
        return parts + ["ink " + [ink.minX, ink.minY, ink.width, ink.height].map(number).joined(separator: " ")]
    }

    /// The script of `y` in `y^{latex}`, `latex` on its own in the script's
    /// size: the same drawing. Holds for what draws no script, no space and no
    /// fraction bar of its own (those differ by style, not by size).
    func testAScriptIsDrawnAsItsContentAloneAtTheScriptsSize() {
        func only(_ display: MTMathListDisplay?) -> MTDisplay? {
            guard let display else { return nil }
            return display.subDisplays.count == 1 ? display.subDisplays[0] : display
        }
        for latex in [#"\binom{a}{b}"#, #"\sqrt{x}"#, #"\hat{x}"#, #"\vec{x}"#, #"\tilde{x}"#,
                      #"\widehat{abc}"#, #"\overrightarrow{AB}"#, #"\overline{ab}"#, #"\underline{ab}"#, #"\sin"#,
                      #"\operatorname{rank}"#, #"\lim"#, #"\left(\binom{a}{b}\right)"#, #"\left|x\right|"#,
                      #"\left\{\sqrt{\sqrt{x}}\right."#, #"\underbrace{abc}"#, #"\overbrace{abc}"#,
                      #"\sqrt{\binom{a}{b}}"#, #"\mathbf{ź}"#, #"ab"#] {
            for size in [14, 20, 28] as [CGFloat] {
                let sizes = Sizes(font(size))
                for (formula, scriptSize) in [("y^{\(latex)}", sizes.script), ("y_{\(latex)}", sizes.script),
                                              ("y^{z^{\(latex)}}", sizes.scriptScript),
                                              ("\\sum_{\(latex)} i", sizes.script)] {
                    guard let whole = typeset(formula, size: size),
                          let alone = only(typeset(latex, size: scriptSize, style: .text)) else { continue }
                    let expected = Self.look(of: alone)
                    let found = Self.tree(of: whole).contains { Self.look(of: $0) == expected }
                    XCTAssertTrue(found, "\(formula) at \(size) pt draws \(latex) as it is alone at \(scriptSize) pt")
                }
            }
        }
    }

    /// A fraction in a script: its bar as thick and as high, its parts as far
    /// from the bar, as the script's size asks.
    func testAFractionInAScriptHasTheScriptsBarAndGaps() throws {
        for size in [14, 20, 28] as [CGFloat] {
            let sizes = Sizes(font(size))
            for (latex, scriptSize) in [(#"y^{\frac{a}{b}}"#, sizes.script), (#"y_{\frac{a}{b}}"#, sizes.script),
                                        (#"\sum_{\frac{a}{b}} i"#, sizes.script), (#"y^{z^{\frac{a}{b}}}"#, sizes.scriptScript)] {
                let table = try XCTUnwrap(font(scriptSize).mathTable)
                let whole = try XCTUnwrap(typeset(latex, size: size))
                let fraction = try XCTUnwrap(Self.tree(of: whole).compactMap { $0 as? MTFractionDisplay }.first, latex)
                XCTAssertEqual(fraction.lineThickness, table.fractionRuleThickness, accuracy: 1e-6, "\(latex) at \(size) pt")
                XCTAssertEqual(fraction.linePosition, table.axisHeight, accuracy: 1e-6, "\(latex) at \(size) pt")
                let above = fraction.numeratorUp - (fraction.numerator?.descent ?? 0) - fraction.linePosition - fraction.lineThickness / 2
                let below = fraction.linePosition - fraction.lineThickness / 2 - (fraction.denominator?.ascent ?? 0) + fraction.denominatorDown
                XCTAssertGreaterThanOrEqual(above, table.fractionNumeratorGapMin - 1e-6, "\(latex) at \(size) pt")
                XCTAssertGreaterThanOrEqual(below, table.fractionDenominatorGapMin - 1e-6, "\(latex) at \(size) pt")
            }
        }
    }

    /// Every glyph a formula draws is one of its three sizes: the sign of a sum
    /// or an integral in an exponent, its delimiters and accents too.
    func testEveryGlyphHasOneOfTheFormulasThreeSizes() {
        let inScripts = [#"\sum_{i}^{n} i"#, #"\int_a^b f"#, #"\prod a"#, #"\left(\frac{a^2}{b_1}\right)"#, #"\hat{a}^2"#,
                         #"\sin^2 x"#, #"\lim_{n} a_n"#, #"\xrightarrow{a^b}"#, #"\widehat{abc}^{n}"#,
                         #"\sqrt[3]{x^2 + 1}"#, #"\begin{pmatrix} a & b^2 \\ c_n & d \end{pmatrix}"#, #"\boxed{a^2}"#]
        for size in Self.formulaSizes {
            let sizes = Sizes(font(size))
            for latex in inScripts.flatMap({ ["x^{\($0)}", "x_{\($0)}", "x^{y^{\($0)}}", "\\sum_{\($0)} j", $0] }) {
                guard let display = typeset(latex, size: size) else { continue }
                for glyph in Self.tree(of: display).compactMap(Self.glyphSize(of:)) {
                    XCTAssertTrue([sizes.text, sizes.script, sizes.scriptScript].contains { abs($0 - glyph) < 1e-9 },
                                  "\(latex) at \(size) pt draws a glyph at \(glyph) pt")
                }
            }
        }
    }

    /// The scripts beside an integral's sign hang from its edges by the drop of
    /// THEIR size, in an exponent the third one. The sign's own box is read
    /// without scripts (with them it takes theirs in).
    func testScriptsBesideASignInAScriptHangByTheirOwnSize() throws {
        func sign(_ latex: String, _ size: CGFloat) throws -> (sign: MTGlyphDisplay, line: MTMathListDisplay) {
            let whole = try XCTUnwrap(typeset(latex, size: size))
            for case let line as MTMathListDisplay in Self.tree(of: whole) {
                if let sign = line.subDisplays.compactMap({ $0 as? MTGlyphDisplay }).first { return (sign, line) }
            }
            XCTFail("\(latex) draws no sign")
            return (MTGlyphDisplay(withGlpyh: 0, range: NSRange(), font: nil), whole)
        }
        for size in [14, 20, 28] as [CGFloat] {
            let sizes = Sizes(font(size))
            for (latex, bare, scripts) in [(#"\int_{A}^{B} f"#, #"\int f"#, sizes.script),
                                           (#"y^{\int_{A}^{B} f}"#, #"y^{\int f}"#, sizes.scriptScript)] {
                let alone = try sign(bare, size).sign
                let line = try sign(latex, size).line
                func height(_ letter: String) throws -> CGFloat {
                    try XCTUnwrap(line.subDisplays.first { part in
                        Self.tree(of: part).contains { Self.plain(($0 as? MTCTLineDisplay)?.attributedString?.string ?? "") == letter }
                    }, "\(letter) in \(latex)").position.y
                }
                let drops = try XCTUnwrap(font(scripts).mathTable)
                XCTAssertEqual(try height("B"), alone.ascent - drops.superscriptBaselineDropMax, accuracy: 1e-6,
                               "B in \(latex) at \(size) pt")
                XCTAssertEqual(try height("A"), -alone.descent - drops.subscriptBaselineDropMin, accuracy: 1e-6,
                               "A in \(latex) at \(size) pt")
            }
        }
    }
}
