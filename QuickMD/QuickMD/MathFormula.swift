import AppKit

// MARK: - Colours written in a formula (v1.17)

/// What colour a formula's author asked for is drawn in.
///
/// The owner's rule (2026-11-26, board 2 of round 8, candidate C with its
/// exception): a colour written in a formula (`\color`, `\textcolor`,
/// `\colorbox`'s content; a name, a model or `#RRGGBB`, see
/// `MathColorNames`) is drawn as written when its contrast (WCAG 2) against
/// what it is drawn on is `minimumContrast` (4.5 : 1, WCAG AA for text) or
/// more. Below that it keeps its hue and its chroma (as much as sRGB holds)
/// and only its LIGHTNESS moves, in OKLCH, exactly as far as 4.5 : 1 —
/// lighter on a dark ground, darker on a light one (`adjusted`) —: pure blue
/// on Auto dark's page becomes a lighter blue, yellow on white an olive, CSS
/// green and purple on dark grounds lighter greens and purples; greys go the
/// same way (#333333 on a dark page becomes the grey that reads at 4.5).
/// Two exceptions: PURE black on a dark ground and PURE white on a light
/// one are the formula's own colour (`formulaInk`) — the author's "ink" on
/// the other theme. Why OKLCH: its lightness is perceptual and its hue does
/// not drift when the lightness moves (in CIELAB a blue made lighter turns
/// purple). Until board 2 the rule kept a colour down to 3 : 1 (greys) or
/// 1.75 : 1 (colours) and replaced it with the text colour below: pure blue
/// on Auto dark's page stayed at 1.93 : 1, hard to read.
///
/// "What it is drawn on" is the formula's ground (`MathGround`: the page, a
/// table's header band, an alert's tint; print: white paper) or the box an
/// author's `\colorbox` / `\fcolorbox` paints: ink on a box is judged
/// against the box. Boxes themselves are drawn as written, never adjusted.
/// The formula's own colour on a box it does not read on is black or white,
/// whichever reads better (`formulaInk`).
///
/// A colour is never drawn with less contrast than as written (on a
/// mid-grey box neither end may reach 4.5, and the formula's own colour may
/// read worse than the author's): it is drawn as written then.
///
/// One pure function, deterministic (fixed bisections), computed once per
/// (written colour, ground, formula colour) and kept (`drawnCache`): a
/// document of thousands of formulas in a few colours pays it a few times.
/// Used on the main thread, as the formula caches (`MathFormula.cache`).
/// Compiled into the app and the test target; every path that typesets
/// (`MathFormula.render`) goes through `drawnColor`.
enum MathColorRule {
    /// The contrast an author's colour is drawn with at least: 4.5 : 1.
    static let minimumContrast: CGFloat = 4.5

    /// The contrast at which the formula's own colour still counts as
    /// reading on a box (WCAG's 3 : 1 for large text; every built-in theme's
    /// text colour has 4.5 : 1 or more on each of its grounds since 1.17,
    /// `ReadableRoles`). The formula's own colour is the
    /// theme's choice and is never moved; only the author's colours are.
    static let formulaInkMinimumContrast: CGFloat = 3

    /// THE rule: `written` as it is drawn on `ground` in a formula whose own
    /// colour is `textColor`. A colour with no sRGB value (a pattern) is left
    /// alone.
    static func drawnColor(_ written: NSColor, on ground: NSColor, textColor: NSColor) -> NSColor {
        guard let key = DrawnKey(written: written, ground: ground, textColor: textColor) else { return written }
        if let kept = drawnCache.value(forKey: key) { return kept.color(written: written, textColor: textColor) }
        #if DEBUG
        evaluationsForTesting += 1
        #endif
        let made = decide(written, on: ground, textColor: textColor)
        drawnCache.insert(made, forKey: key, cost: drawnEntryCost)
        return made.color(written: written, textColor: textColor)
    }

    /// What the rule decided for one (colour, ground, formula colour).
    private enum Drawn {
        /// `formulaInk(nil)`: the formula's own colour; else black or white.
        case asWritten, formulaInk(NSColor?), adjusted(NSColor)
        /// As written and the formula's own colour come back as the very
        /// objects (`===`: the tree walk leaves such a display alone).
        func color(written: NSColor, textColor: NSColor) -> NSColor {
            switch self {
            case .asWritten: return written
            case .formulaInk(let ink): return ink ?? textColor
            case .adjusted(let color): return color
            }
        }
    }

    /// Never a colour with LESS contrast than the written one (round 10:
    /// pure white on a #777777 box in Auto dark became the theme's light
    /// grey at 3.39 : 1, worse than its own 4.48): the written colour then.
    private static func decide(_ written: NSColor, on ground: NSColor, textColor: NSColor) -> Drawn {
        guard let ratio = contrast(written, on: ground), ratio < minimumContrast,
              let srgb = written.usingColorSpace(.sRGB), let back = ground.usingColorSpace(.sRGB) else { return .asWritten }
        let groundIsDark = (contrast(.white, on: back) ?? 0) > (contrast(.black, on: back) ?? 0)
        let components = [srgb.redComponent, srgb.greenComponent, srgb.blueComponent]
        let made: Drawn
        let drawn: NSColor
        if srgb.alphaComponent >= 1, components.allSatisfy({ $0 <= 0 }) && groundIsDark
            || components.allSatisfy({ $0 >= 1 }) && !groundIsDark {
            let ink = formulaInk(textColor, on: back)
            made = .formulaInk(ink === textColor ? nil : ink)
            drawn = ink
        } else {
            drawn = adjusted(srgb, on: back, lighter: groundIsDark)
            made = .adjusted(drawn)
        }
        return (contrast(drawn, on: back) ?? 0) < ratio ? .asWritten : made
    }

    /// The formula's own colour on `ground`: `textColor` when it reads there
    /// (`formulaInkMinimumContrast`), else black or white, whichever reads
    /// better (text on an author's box).
    static func formulaInk(_ textColor: NSColor, on ground: NSColor) -> NSColor {
        if let ratio = contrast(textColor, on: ground), ratio >= formulaInkMinimumContrast { return textColor }
        return (contrast(.black, on: ground) ?? 0) >= (contrast(.white, on: ground) ?? 0) ? .black : .white
    }

    /// `written` (sRGB) with its OKLCH lightness moved only as far as
    /// `target` (`minimumContrast` unless asked; a theme's non-text roles
    /// ask for 3 : 1, `ReadableRoles`) against `ground` needs: lighter on a dark ground,
    /// darker on a light one — the other way when that end cannot reach it
    /// (a mid-tone box); black or white when neither can. Hue kept, chroma
    /// kept unless sRGB cannot hold it at that lightness (then the most it
    /// can, same lightness and hue). Two fixed bisections: deterministic.
    /// `written`'s alpha is not read and the result is opaque: a formula's
    /// colours are; a translucent theme colour gains alpha first instead
    /// (`ReadableRoles.move`).
    static func adjusted(_ written: NSColor, on ground: NSColor, lighter: Bool,
                         target: CGFloat = minimumContrast) -> NSColor {
        let start = OKLCH(written)
        func reaches(_ lightness: Double) -> Bool {
            (contrast(start.color(lightness: lightness), on: ground) ?? 0) >= target
        }
        var lighter = lighter
        if !reaches(lighter ? 1 : 0) { lighter.toggle() }
        guard reaches(lighter ? 1 : 0) else {
            return (contrast(.black, on: ground) ?? 0) >= (contrast(.white, on: ground) ?? 0) ? .black : .white
        }
        var fails = start.lightness, holds = lighter ? 1.0 : 0.0
        for _ in 0..<lightnessBisections {
            let middle = (fails + holds) / 2
            if reaches(middle) { holds = middle } else { fails = middle }
        }
        return start.color(lightness: holds)
    }

    /// Halvings of the lightness search: 32, far below a step of 8-bit sRGB.
    static let lightnessBisections = 32

    /// An sRGB colour in OKLCH (Björn Ottosson's OKLab, polar).
    struct OKLCH {
        let lightness: Double, chroma: Double, hue: Double

        init(lightness: Double, chroma: Double, hue: Double) {
            self.lightness = lightness
            self.chroma = chroma
            self.hue = hue
        }

        init(_ color: NSColor) {
            let srgb = color.usingColorSpace(.sRGB) ?? .black
            func linear(_ v: CGFloat) -> Double {
                let v = Double(min(1, max(0, v)))
                return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
            }
            let r = linear(srgb.redComponent), g = linear(srgb.greenComponent), b = linear(srgb.blueComponent)
            let l = cbrt(0.4122214708 * r + 0.5363325363 * g + 0.0514459929 * b)
            let m = cbrt(0.2119034982 * r + 0.6806995451 * g + 0.1073969566 * b)
            let s = cbrt(0.0883024619 * r + 0.2817188376 * g + 0.6299787005 * b)
            let a = 1.9779984951 * l - 2.4285922050 * m + 0.4505937099 * s
            let bb = 0.0259040371 * l + 0.7827717662 * m - 0.8086757660 * s
            lightness = 0.2104542553 * l + 0.7936177850 * m - 0.0040720468 * s
            chroma = (a * a + bb * bb).squareRoot()
            hue = atan2(bb, a)
        }

        /// Linear sRGB of this hue at `lightness` and `chroma` (may lie outside 0…1).
        private func linearRGB(lightness: Double, chroma: Double) -> (Double, Double, Double) {
            let a = chroma * cos(hue), b = chroma * sin(hue)
            let l = pow(lightness + 0.3963377774 * a + 0.2158037573 * b, 3)
            let m = pow(lightness - 0.1055613458 * a - 0.0638541728 * b, 3)
            let s = pow(lightness - 0.0894841775 * a - 1.2914855480 * b, 3)
            return (4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s,
                    -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s,
                    -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s)
        }

        /// This hue at `lightness`, with as much of this chroma as sRGB holds there.
        func color(lightness: Double) -> NSColor {
            func inGamut(_ chroma: Double) -> Bool {
                let (r, g, b) = linearRGB(lightness: lightness, chroma: chroma)
                let e = 1e-9
                return r >= -e && r <= 1 + e && g >= -e && g <= 1 + e && b >= -e && b <= 1 + e
            }
            var held = chroma
            if !inGamut(held) {
                var low = 0.0, high = chroma
                for _ in 0..<32 {
                    let middle = (low + high) / 2
                    if inGamut(middle) { low = middle } else { high = middle }
                }
                held = low
            }
            let (r, g, b) = linearRGB(lightness: lightness, chroma: held)
            func encoded(_ v: Double) -> CGFloat {
                let v = min(1, max(0, v))
                return CGFloat(v <= 0.0031308 ? 12.92 * v : 1.055 * pow(v, 1 / 2.4) - 0.055)
            }
            return NSColor(srgbRed: encoded(r), green: encoded(g), blue: encoded(b), alpha: 1)
        }
    }

    /// The decisions made, by (written colour, ground, formula colour) at
    /// 16 bits a channel: at most `drawnCacheLimit` of them, each costing
    /// `drawnEntryCost` (its node, slot, key and colour), the least recently
    /// used going first; emptied with the formula caches
    /// (`MathFormula.releaseCaches`).
    static let drawnCacheLimit = 1024
    static let drawnEntryCost = 256
    private static let drawnCache = MathCache<DrawnKey, Drawn>(costLimit: drawnCacheLimit * drawnEntryCost)

    /// Every decision let go (`MathFormula.releaseCaches`).
    static func releaseCache() {
        drawnCache.removeAll()
    }

    #if DEBUG
    /// Tests: decisions computed (cache misses), a work counter.
    static var evaluationsForTesting = 0
    /// Tests: how many decisions are kept.
    static var drawnCacheCountForTesting: Int { drawnCache.count }
    /// Tests that count decisions: the cache emptied, whatever ran before.
    static func resetCacheForTesting() { releaseCache() }
    #endif

    private struct DrawnKey: Hashable {
        /// Each colour's sRGB channels and alpha, 16 bits each.
        let written: UInt64, ground: UInt64, textColor: UInt64
        init?(written: NSColor, ground: NSColor, textColor: NSColor) {
            func channels(_ color: NSColor) -> UInt64? {
                guard let srgb = color.usingColorSpace(.sRGB) else { return nil }
                return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
                    .reduce(UInt64(0)) { $0 << 16 | UInt64((min(1, max(0, $1)) * 65535).rounded()) }
            }
            guard let w = channels(written), let g = channels(ground), let t = channels(textColor) else { return nil }
            self.written = w
            self.ground = g
            self.textColor = t
        }
    }

    /// The WCAG 2 contrast ratio of `color` drawn on `background` (a
    /// translucent `color` is blended over it first), or nil when either has
    /// no sRGB value (a pattern colour): such a colour is left alone.
    static func contrast(_ color: NSColor, on background: NSColor) -> CGFloat? {
        guard let back = background.usingColorSpace(.sRGB), let front = color.usingColorSpace(.sRGB) else { return nil }
        let alpha = front.alphaComponent
        func blend(_ f: CGFloat, _ b: CGFloat) -> CGFloat { f * alpha + b * (1 - alpha) }
        let shown = (blend(front.redComponent, back.redComponent), blend(front.greenComponent, back.greenComponent),
                     blend(front.blueComponent, back.blueComponent))
        let shownLuminance = luminance(shown)
        let backLuminance = luminance((back.redComponent, back.greenComponent, back.blueComponent))
        return (max(shownLuminance, backLuminance) + 0.05) / (min(shownLuminance, backLuminance) + 0.05)
    }

    /// WCAG 2 relative luminance of an sRGB colour.
    private static func luminance(_ rgb: (CGFloat, CGFloat, CGFloat)) -> CGFloat {
        func linear(_ value: CGFloat) -> CGFloat {
            let v = min(1, max(0, value))
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(rgb.0) + 0.7152 * linear(rgb.1) + 0.0722 * linear(rgb.2)
    }
}

// MARK: - Colour names written in a formula (v1.17)

/// What a colour an author wrote means, and how far it reaches. The engine
/// reads `#RRGGBB` only (`MTColor(fromHexString:)`: a name gives no colour,
/// `#F00` reads as a dark green), its parser takes a `{…}` of letters,
/// digits and `#` only (a model, `\definecolor` or `red!50` failed the WHOLE
/// formula, which showed its source), and its `\color` takes one argument.
/// All three are handled here, in our code — no engine edit
/// (`MathFormula.parse`):
/// - before parsing, `prepare` rewrites what the parser cannot take: a
///   colour argument with a model, or one the parser refuses, becomes
///   `{#RRGGBB}`, or `{}` when we do not read it; a
///   `\definecolor{name}{model}{value}` is taken out (it draws nothing) and
///   remembered for the rest of its formula; every `\color` becomes a
///   switch (below); `\fcolorbox{f}{b}{x}` becomes `\colorbox{b}{x}` — its
///   frame is left out: the engine's `\boxed` strokes its frame in the
///   colour it hands its content, so a frame of its own colour would need an
///   engine edit, and a frame in the text colour is not the author's;
/// - after parsing, `resolve` rewrites every colour atom's string (a name,
///   `#RGB`) to `#RRGGBB`, and `keepOperatorsBinary` keeps the spacing
///   around a switch.
/// A colour we cannot read never costs the reader the formula: its argument
/// is drawn in the formula's colour. Every colour then goes through
/// `MathColorRule` against its `MathGround`.
///
/// `\color{c}` is a SWITCH, as in LaTeX and in MathJax 3 (which GitHub
/// draws formulas with): it colours the REST of its group — up to the `}`
/// that closes the group, a cell's `&`, `\\` or `\cr`, `\right`, `\end`, a
/// fraction command (`\over`, `\atop`, `\choose`, `\brack`, `\brace`) or
/// the formula's end. These are where MathJax ends it (its colour is a
/// "style" stack item, closed by every closing item: `}`, a cell, `\right`,
/// `\end`, `\over`, the end — and `\middle`, which the engine does not
/// have, so it is no stop here); so the colour does not carry
/// across `&` or `\\` in an environment, one before `\left` colours the
/// whole `\left…\right`, one inside it stops at `\right`. After `^` or
/// `_` a switch colours only the script's atom (`x^\color{red}2 + y`: the
/// `2`, never `2 + y` as the script); a script right after a switch keeps
/// its base and takes the colour (`x\color{red}^2 + y` is
/// `x^\color{red}{2}\color{red}{ + y}`, never a script of an empty base
/// as TeX itself reads it). `prepare` wraps
/// the rest in braces — `{\color{red}Red}` (the usual idiom on GitHub)
/// becomes `{\color{red}{Red}}`, `a \color{red} + b` becomes
/// `a \color{red}{ + b}` — and the run is transparent to TeX's spacing, as
/// MathJax's colour is: that `+` stays a binary operator
/// (`keepOperatorsBinary`). A second switch in the same group nests in the
/// first, as the rest of the group is the second's. Not followed: MathJax
/// also draws the `\right` delimiter after a switch inside `\left…\right`
/// in its colour; here it keeps the formula's.
///
/// What a name means — as MathJax has it (its colour extension looks up
/// `\definecolor`s, then the 68 `dvipsnames` exactly, then hands the name to
/// the browser's CSS; KaTeX hands every name to CSS), so a document looks
/// as its author saw it there:
/// 1. `#RRGGBB`, `#RGB`;
/// 2. a colour its formula defined (`\definecolor`, exact name);
/// 3. the 68 `dvipsnames`, exact (`Red` = #ED1B23, `ForestGreen`), MathJax's
///    values;
/// 4. CSS's 148 names, in any case as CSS takes them (`red`, `Navy`,
///    `green` = #008000). LaTeX xcolor's base names (`red` … `violet`) are
///    all CSS names, so CSS's values win where the two differ (`green`,
///    `orange`, `purple`, `brown`, `lime`, `pink`, `violet`, `darkgray`,
///    `lightgray`): what GitHub and KaTeX draw.
/// Models (`\color[model]{value}`, `\textcolor[…]`, `\colorbox[…]`,
/// `\fcolorbox[…]{…}[…]{…}`, `\definecolor`): MathJax's `rgb` (three of
/// 0…1, ×255 rounded down), `RGB` (three of 0…255), `gray` (0…1) and
/// `named`, plus xcolor's `HTML` (six hex digits; MathJax refuses that one
/// and shows an error). Not read: other models (`cmyk`), values out of
/// range, a `\definecolor` in another formula (MathJax's hold for the page).
enum MathColorNames {
    /// A formula as the engine's parser takes it, and what it defines.
    struct Prepared: Equatable {
        let latex: String
        /// `\definecolor`d names → `#RRGGBB`.
        let defined: [String: String]
        /// Whether the formula names a colour command at all (else nothing to resolve).
        let mentionsColor: Bool
        /// `prepare(_:separatingTopLevelSwitches:)` only: each switch of the
        /// formula's own top level, taken out of `latex`.
        var topLevelSwitches: [TopLevelSwitch] = []
    }

    /// A `\color` of a formula's top level, taken out of it so that a line
    /// break can fall inside its run (`MathFormula` → line breaking).
    struct TopLevelSwitch: Equatable {
        /// Where it stood in `Prepared.latex` (a UTF-8 offset): its run is
        /// everything after it.
        let offset: Int
        /// `#RRGGBB`, or nil when the colour is not read (the run is then
        /// drawn in the formula's colour).
        let hex: String?
    }

    /// The longest colour model or value read (`\color[model]{value}`, the
    /// parts of `\definecolor`): 64 bytes. The longest name is 20; a longer
    /// text is no colour, and it is never decoded (`Rewriter`).
    static let maximumColourBytes = 64

    #if DEBUG
    /// Tests: bytes the colour pass visited, decoded or copied (a work
    /// counter: a quadratic pass fails a ratio fast instead of hanging).
    static var prepareWorkForTesting = 0
    #endif

    /// `latex` with every colour command the parser cannot take as it is
    /// rewritten (see the type): ONE pass over its bytes, every brace and
    /// bracket matched before it (`Rewriter`), so its cost is linear in the
    /// formula; a formula without "color" comes back untouched.
    /// `separatingTopLevelSwitches`: the switches of the formula's top level
    /// are taken out instead of wrapped (`Prepared.topLevelSwitches`) — the
    /// formula the line breaker reads, whose top-level atoms are then the
    /// atoms of those runs.
    static func prepare(_ latex: String, separatingTopLevelSwitches: Bool = false) -> Prepared {
        guard latex.contains("color") else { return Prepared(latex: latex, defined: [:], mentionsColor: false) }
        var rewriter = Rewriter(Array(latex.utf8), separating: separatingTopLevelSwitches)
        rewriter.run()
        #if DEBUG
        prepareWorkForTesting += rewriter.work
        #endif
        return Prepared(latex: String(decoding: rewriter.out, as: UTF8.self), defined: rewriter.defined,
                        mentionsColor: true, topLevelSwitches: rewriter.switches)
    }

    /// `prepare`'s pass. Until round 7 each colour command looked for its
    /// `}` (and `]`) by scanning on to the end of the formula, so one whose
    /// brace never closed cost the length of the rest: `\color{` × 20 000
    /// (140 KB) took 2.5 s, × 80 000 40 s, on the main thread, twice per
    /// inline formula. Now `closing` and `nextBracket` are built once, before
    /// the pass, and every lookup is constant time; no model or value longer
    /// than `maximumColourBytes` is decoded, and a command whose argument is
    /// missing is copied up to where its reading stopped, the pass going on
    /// after it (round 9: before, `\fcolorbox{` × k then `}` × k decoded
    /// the same text k times). Each byte is read a bounded number of times.
    private struct Rewriter {
        let bytes: [UInt8]
        let separating: Bool
        /// For each `{` (by index), the index of its `}`; -1: never closed
        /// (and for every other byte).
        private var closing: [Int]
        /// For each index, the first `]` at or after it; -1: none.
        private var nextBracket: [Int]
        var out: [UInt8] = []
        var defined: [String: String] = [:]
        var switches: [TopLevelSwitch] = []
        /// The groups open in the source, the formula itself first (one per
        /// `{`, `\left`, `\begin`, and the braces around a script's coloured
        /// atom): how many switch runs opened in each are not closed yet.
        private var openRuns = [0]
        /// What is due when the pass reaches a source index, the nearest
        /// last: the `}` after a script's coloured atom, then what the
        /// switches that coloured it do next (`switchesGoOn`).
        private var due: [(index: Int, step: Due)] = []
        private enum Due { case closeAtom, switchesGoOn([Argument]) }
        #if DEBUG
        /// Bytes visited, decoded or copied (`MathColorNames.prepareWorkForTesting`).
        var work = 0
        #endif

        init(_ bytes: [UInt8], separating: Bool) {
            self.bytes = bytes
            self.separating = separating
            var closing = [Int](repeating: -1, count: bytes.count)
            var open: [Int] = []
            var index = 0
            while index < bytes.count {
                switch bytes[index] {
                case UInt8(ascii: "\\"): index += 1   // an escaped brace is not a brace
                case UInt8(ascii: "{"): open.append(index)
                case UInt8(ascii: "}"): if let start = open.popLast() { closing[start] = index }
                default: break
                }
                index += 1
            }
            var nextBracket = [Int](repeating: -1, count: bytes.count)
            var next = -1
            for at in bytes.indices.reversed() {
                if bytes[at] == UInt8(ascii: "]") { next = at }
                nextBracket[at] = next
            }
            self.closing = closing
            self.nextBracket = nextBracket
            out.reserveCapacity(bytes.count + 16)
        }

        private mutating func count(_ amount: Int) {
            #if DEBUG
            work += amount
            #endif
        }

        mutating func run() {
            var index = 0
            while index < bytes.count {
                if let next = due.last, next.index <= index {
                    index = perform(due.removeLast().step, at: index)
                    continue
                }
                count(1)
                let byte = bytes[index]
                switch byte {
                case UInt8(ascii: "\\"):
                    index = command(at: index)
                    continue
                case UInt8(ascii: "{"):
                    openRuns.append(0)
                case UInt8(ascii: "}"):
                    closeGroup()
                case UInt8(ascii: "&"):
                    endCell()
                default:
                    break
                }
                out.append(byte)
                index += 1
            }
            while let next = due.popLast() { _ = perform(next.step, at: bytes.count) }
            // Runs still open: closed at the formula's end, innermost first.
            for runs in openRuns.reversed() { closeRuns(runs) }
        }

        /// The command at `index` (a `\`) handled and copied; the index after it.
        private mutating func command(at index: Int) -> Int {
            var end = index + 1
            while end < bytes.count, MathColorNames.isLetter(bytes[end]) { end += 1 }
            count(end - index)
            guard end > index + 1 else {
                // A control symbol (`\\`, `\{`): copied whole, never read as
                // a command; `\\` ends a row.
                let after = min(end + 1, bytes.count)
                if end < bytes.count, bytes[end] == UInt8(ascii: "\\") { endCell() }
                out.append(contentsOf: bytes[index..<after])
                return after
            }
            let spelled = bytes[index..<end]
            switch String(decoding: bytes[(index + 1)..<end], as: UTF8.self) {
            case "color":
                switch colourArgument(at: end) {
                case .missing(let after): return copied(from: index, to: after)
                case .read(let argument):
                    // After `^` or `_` (`x^\color{red}2`): the script's atom
                    // only, never the rest of the group as its script.
                    if afterScriptOperator() { return colourOneAtom(argument, at: argument.after) }
                    // Switches written one after another
                    // (`x\color{red}\color{blue}^2`) are one step: the
                    // scripts after the last are the atom's before them.
                    var chain = [argument]
                    var at = argument.after
                    while let following = followingSwitch(at: at) {
                        chain.append(following)
                        at = following.after
                    }
                    return switchesGoOn(chain, at: at)
                }
            case "textcolor", "colorbox":
                // The content that follows is read as any group.
                switch colourArgument(at: end) {
                case .missing(let after): return copied(from: index, to: after)
                case .read(let argument):
                    out.append(contentsOf: spelled)
                    out.append(contentsOf: argument.written)
                    return argument.after
                }
            case "fcolorbox":
                // `\fcolorbox[fmodel]{f}[bmodel]{b}{x}` (the box's model
                // defaults to the frame's, as MathJax reads it): `\colorbox{b}{x}`.
                let frameRead = colourArgument(at: end)
                guard case .read(let frame) = frameRead else { return copied(from: index, to: frameRead.after) }
                switch colourArgument(at: frame.after, defaultModel: frame.model) {
                case .missing(let after): return copied(from: index, to: after)
                case .read(let box):
                    out.append(contentsOf: Array(#"\colorbox"#.utf8))
                    out.append(contentsOf: box.written)
                    return box.after
                }
            case "definecolor":
                var at = end
                var parts: [Range<Int>] = []
                for _ in 0..<3 {
                    let start = skipSpaces(from: at)
                    guard let inside = group(at: start) else { return copied(from: index, to: at) }
                    parts.append(inside)
                    at = inside.upperBound + 1
                }
                // A name, model or value longer than a colour is never decoded.
                if parts.allSatisfy({ $0.count <= MathColorNames.maximumColourBytes }) {
                    let name = decoded(parts[0]).trimmingCharacters(in: .whitespaces)
                    let model = decoded(parts[1]).trimmingCharacters(in: .whitespaces)
                    if let hex = MathColorNames.hex(model: model, value: decoded(parts[2]), defined: defined) {
                        defined[name] = hex
                    }
                }
                return at
            case "left", "begin":
                out.append(contentsOf: spelled)
                openRuns.append(0)
                return end
            case "right", "end":
                closeGroup()
                out.append(contentsOf: spelled)
                return end
            case "cr", "over", "atop", "choose", "brack", "brace":
                endCell()
                out.append(contentsOf: spelled)
                return end
            default:
                break
            }
            // Any other command: copied, left to the parser.
            out.append(contentsOf: spelled)
            return end
        }

        /// A colour command whose argument is not there: what was read of it
        /// copied as written (left to the parser) — the pass goes on after
        /// it, never reading the same text again.
        private mutating func copied(from start: Int, to end: Int) -> Int {
            count(end - start)
            out.append(contentsOf: bytes[start..<end])
            return end
        }

        /// The switches' colours (`chain`: one, or several written one after
        /// another, the last innermost), their source going on at `index`.
        /// Scripts that follow them (`x\color{red}^2 + y`) stay the atom's
        /// before the switches — never an empty base's — and take the last
        /// switch's colour; then the runs start: the rest of the group,
        /// wrapped in braces, or (separating, the top level) taken out as
        /// `TopLevelSwitch`es. Both passes take this one rule (round 10: a
        /// second switch let the main pass give `^` an empty base while the
        /// separating pass gave it to `x`). A prime is not a script here: the
        /// engine reads `'` as an ordinary atom (U+0027, its `upquote`), so
        /// `x\color{red}'` draws as `x'` does, the prime in the colour.
        private mutating func switchesGoOn(_ chain: [Argument], at index: Int) -> Int {
            let last = chain[chain.count - 1]
            let next = skipSpaces(from: index)
            if next < bytes.count, bytes[next] == UInt8(ascii: "^") || bytes[next] == UInt8(ascii: "_") {
                count(next + 1 - index)
                out.append(contentsOf: bytes[index...next])
                return colourOneAtom(last, at: next + 1, thenGoOn: chain)
            }
            for argument in chain {
                if separating, openRuns.count == 1 {
                    switches.append(TopLevelSwitch(offset: out.count, hex: argument.hex))
                    continue
                }
                out.append(contentsOf: Array(#"\color"#.utf8))
                out.append(contentsOf: argument.written)
                out.append(UInt8(ascii: "{"))
                openRuns[openRuns.count - 1] += 1
            }
            return index
        }

        /// A `\color` switch right at `index` (spaces before it allowed) whose
        /// argument reads: it, its index after; nil otherwise (the main loop
        /// copies what is there).
        private mutating func followingSwitch(at index: Int) -> Argument? {
            let start = skipSpaces(from: index)
            let name = Array(#"\color"#.utf8)
            guard start + name.count <= bytes.count, Array(bytes[start..<(start + name.count)]) == name,
                  start + name.count == bytes.count || !MathColorNames.isLetter(bytes[start + name.count])
            else { return nil }
            guard case .read(let argument) = colourArgument(at: start + name.count) else { return nil }
            count(start + name.count - index)
            return argument
        }

        /// A script's atom in the switch's colour (`x^\color{red}{2}`): a
        /// group as it is (the colour's argument), else the next character,
        /// control symbol, or command with the groups and `[…]` right after
        /// it, in braces closed when the pass reaches its end. `thenGoOn`:
        /// the switches go on after it (`switchesGoOn`).
        private mutating func colourOneAtom(_ argument: Argument, at index: Int, thenGoOn: [Argument]? = nil) -> Int {
            let start = skipSpaces(from: index)
            count(start - index)
            out.append(contentsOf: bytes[index..<start])
            out.append(contentsOf: Array(#"\color"#.utf8))
            out.append(contentsOf: argument.written)
            if start < bytes.count, bytes[start] == UInt8(ascii: "{"), closing[start] >= 0 {
                if let chain = thenGoOn { due.append((closing[start] + 1, .switchesGoOn(chain))) }
                return start
            }
            let end = atomEnd(from: start)
            guard end > start else {
                // Nothing to colour (`x^\color{red}}`): an empty atom.
                out.append(contentsOf: Array("{}".utf8))
                return thenGoOn.map { switchesGoOn($0, at: start) } ?? start
            }
            out.append(UInt8(ascii: "{"))
            openRuns.append(0)
            if let chain = thenGoOn { due.append((end, .switchesGoOn(chain))) }
            due.append((end, .closeAtom))
            return start
        }

        /// Where the atom that starts at `start` ends (`start`: none there).
        private mutating func atomEnd(from start: Int) -> Int {
            guard start < bytes.count else { return start }
            switch bytes[start] {
            case UInt8(ascii: "}"), UInt8(ascii: "&"), UInt8(ascii: "^"), UInt8(ascii: "_"):
                return start
            case UInt8(ascii: "\\"):
                var end = start + 1
                while end < bytes.count, MathColorNames.isLetter(bytes[end]) { end += 1 }
                guard end > start + 1 else {
                    // `\\` ends a row: no atom.
                    if end < bytes.count, bytes[end] == UInt8(ascii: "\\") { return start }
                    return min(end + 1, bytes.count)
                }
                // Its arguments: the groups and `[…]` right after it.
                while true {
                    let next = skipSpaces(from: end)
                    if next < bytes.count, bytes[next] == UInt8(ascii: "{"), closing[next] >= 0 {
                        end = closing[next] + 1
                    } else if next < bytes.count, bytes[next] == UInt8(ascii: "["), nextBracket[next] >= 0 {
                        end = nextBracket[next] + 1
                    } else {
                        return end
                    }
                }
            default:
                // One character: its UTF-8 continuation bytes too.
                var end = start + 1
                while end < bytes.count, bytes[end] & 0xC0 == 0x80 { end += 1 }
                return end
            }
        }

        private mutating func perform(_ step: Due, at index: Int) -> Int {
            switch step {
            case .closeAtom:
                closeGroup()
                out.append(UInt8(ascii: "}"))
                return index
            case .switchesGoOn(let chain):
                return switchesGoOn(chain, at: index)
            }
        }

        /// Whether the output ends with `^` or `_` (spaces after it allowed):
        /// what comes next is a script's argument.
        private func afterScriptOperator() -> Bool {
            guard let last = out.lastIndex(where: { !MathColorNames.isSpace($0) }),
                  out[last] == UInt8(ascii: "^") || out[last] == UInt8(ascii: "_") else { return false }
            return last == 0 || out[last - 1] != UInt8(ascii: "\\")
        }

        /// A colour argument as the parser takes it (`{value}` when it can
        /// read it as written, else `{#RRGGBB}` or `{}`), what colour it is,
        /// its model and the index after it.
        struct Argument {
            let written: [UInt8]
            let hex: String?
            let model: String?
            let after: Int
        }

        /// What follows a colour command: its argument, or `.missing` with
        /// the index after what was read of it (a `[model]` with no `{value}`
        /// after it; the command's end when nothing was).
        enum ColourArgument {
            case read(Argument), missing(after: Int)
            var after: Int {
                switch self {
                case .read(let argument): return argument.after
                case .missing(let after): return after
                }
            }
        }

        /// The colour argument at `start` (`[model]{value}`, spaces allowed
        /// before each). A model or value longer than
        /// `MathColorNames.maximumColourBytes` is no colour and is never
        /// decoded: until round 9 a failing command decoded its whole
        /// argument and the pass went on inside it, so `\fcolorbox{` × k then
        /// `}` × k decoded the same text k times (0.28 s at 75 KB, 4.4 s at
        /// 240 KB).
        private mutating func colourArgument(at start: Int, defaultModel: String? = nil) -> ColourArgument {
            var at = skipSpaces(from: start)
            var model = defaultModel
            var readModel = false
            if at < bytes.count, bytes[at] == UInt8(ascii: "[") {
                let close = nextBracket[at]
                guard close >= 0 else { return .missing(after: start) }
                model = close - at - 1 <= MathColorNames.maximumColourBytes
                    ? MathColorNames.text(bytes[(at + 1)..<close]) : "?"
                count(min(close - at, MathColorNames.maximumColourBytes))
                at = skipSpaces(from: close + 1)
                readModel = true
            }
            guard let inside = group(at: at) else { return .missing(after: readModel ? at : start) }
            let after = inside.upperBound + 1
            guard inside.count <= MathColorNames.maximumColourBytes else {
                return .read(Argument(written: Array("{}".utf8), hex: nil, model: model, after: after))
            }
            let value = decoded(inside)
            let hex = model.map { MathColorNames.hex(model: $0, value: value, defined: defined) }
                ?? MathColorNames.hex(for: value.trimmingCharacters(in: .whitespaces), defined: defined)
            let readable = bytes[inside].allSatisfy {
                MathColorNames.isLetter($0) || MathColorNames.isDigit($0) || $0 == UInt8(ascii: "#")
            }
            if model == nil, readable {
                // The parser takes it; `resolve` reads it.
                count(after - start)
                return .read(Argument(written: Array(bytes[start..<after]), hex: hex, model: nil, after: after))
            }
            return .read(Argument(written: Array("{\(hex ?? "")}".utf8), hex: hex, model: model, after: after))
        }

        /// The inside of the `{…}` group that opens at `start`; nil when
        /// none opens there or it never closes.
        private func group(at start: Int) -> Range<Int>? {
            guard start < bytes.count, bytes[start] == UInt8(ascii: "{"), closing[start] >= 0 else { return nil }
            return (start + 1)..<closing[start]
        }

        private mutating func decoded(_ range: Range<Int>) -> String {
            count(range.count)
            return String(decoding: bytes[range], as: UTF8.self)
        }

        private mutating func skipSpaces(from start: Int) -> Int {
            var at = start
            while at < bytes.count, MathColorNames.isSpace(bytes[at]) { at += 1 }
            count(at - start)
            return at
        }

        private mutating func closeRuns(_ count: Int) {
            out.append(contentsOf: repeatElement(UInt8(ascii: "}"), count: count))
        }

        /// A `&`, `\\`, `\cr` or fraction command: the runs of this group
        /// end; what follows starts a cell.
        private mutating func endCell() {
            closeRuns(openRuns[openRuns.count - 1])
            openRuns[openRuns.count - 1] = 0
        }

        /// A `}`, `\right`, `\end`: the runs of this group end, and the group.
        private mutating func closeGroup() {
            closeRuns(openRuns[openRuns.count - 1])
            if openRuns.count > 1 { openRuns.removeLast() } else { openRuns[0] = 0 }
        }
    }

    /// `#RRGGBB` for a colour written without a model, or nil when it names
    /// no colour (see the type for the order).
    static func hex(for written: String, defined: [String: String] = [:]) -> String? {
        if written.hasPrefix("#") {
            let digits = Array(written.utf8.dropFirst())
            guard digits.allSatisfy(isHexDigit) else { return nil }
            let upper = String(decoding: digits, as: UTF8.self).uppercased()
            switch digits.count {
            case 6: return "#" + upper
            case 3: return "#" + upper.map { "\($0)\($0)" }.joined()
            default: return nil
            }
        }
        return defined[written] ?? dvipsnames[written] ?? css[written.lowercased()]
    }

    /// `#RRGGBB` for `value` in `model` (`\color[model]{value}`), or nil.
    static func hex(model: String, value: String, defined: [String: String] = [:]) -> String? {
        let parts = value.split(separator: ",", omittingEmptySubsequences: false)
            .map { $0.trimmingCharacters(in: .whitespaces) }
        func hex(_ channels: [Int]) -> String { "#" + channels.map { String(format: "%02X", $0) }.joined() }
        /// A decimal of 0…1 as MathJax reads it (`\d+(\.\d*)?|\.\d+`), ×255 rounded down.
        func unit(_ text: String) -> Int? {
            let dots = text.utf8.filter { $0 == UInt8(ascii: ".") }.count
            guard !text.isEmpty, text != ".", dots <= 1,
                  text.utf8.allSatisfy({ isDigit($0) || $0 == UInt8(ascii: ".") }),
                  let number = Double(text.hasPrefix(".") ? "0" + text : text), number <= 1 else { return nil }
            return Int((number * 255).rounded(.down))
        }
        switch model {
        case "", "named":
            return self.hex(for: value.trimmingCharacters(in: .whitespaces), defined: defined)
        case "rgb":
            let channels = parts.compactMap(unit)
            return parts.count == 3 && channels.count == 3 ? hex(channels) : nil
        case "RGB":
            let channels = parts.compactMap { part -> Int? in
                guard !part.isEmpty, part.utf8.allSatisfy(isDigit), let n = Int(part), n <= 255 else { return nil }
                return n
            }
            return parts.count == 3 && channels.count == 3 ? hex(channels) : nil
        case "gray":
            guard parts.count == 1, let level = unit(parts[0]) else { return nil }
            return hex([level, level, level])
        case "HTML":
            let digits = value.trimmingCharacters(in: .whitespaces)
            return digits.utf8.count == 6 ? self.hex(for: "#" + digits) : nil
        default:
            return nil
        }
    }

    /// Every colour atom in `list` (scripts, fractions, cells… included)
    /// with what its author wrote as `#RRGGBB`; unknown names are left as
    /// written (the engine gives them no colour).
    static func resolve(in list: MTMathList?, defined: [String: String] = [:]) {
        guard let list else { return }
        for atom in list.atoms {
            switch atom {
            case let color as MTMathColor:
                color.colorString = hex(for: color.colorString, defined: defined) ?? color.colorString
            case let color as MTMathTextColor:
                color.colorString = hex(for: color.colorString, defined: defined) ?? color.colorString
            case let box as MTMathColorbox:
                box.colorString = hex(for: box.colorString, defined: defined) ?? box.colorString
            default: break
            }
            for inner in MathInk.lists(inside: atom) { resolve(in: inner, defined: defined) }
        }
    }

    /// A switch's run (`a \color{red} + b`; every `MTMathColor` since
    /// `prepare` makes `\color` a switch) is transparent to TeX's spacing, as
    /// MathJax's colour is. The engine sets the run's list on its own, where
    /// a first binary operator turns unary (TeX's rule 5: `+` drawn tight to
    /// `b`, as a sign); one that the atom before the run keeps binary — not
    /// a binary operator, relation, opening, punctuation or large operator,
    /// and not the start of the list — gets an empty ordinary atom in front
    /// of it (TeX's `{}+`), which draws nothing and gives the `+` its spaces
    /// on both sides, exactly as without the colour. Every run in `list`,
    /// nested ones too; `previous`: the atom before `list` when it is itself
    /// a run's.
    static func keepOperatorsBinary(in list: MTMathList?, after previous: MTMathAtom? = nil) {
        guard let list else { return }
        func significant(_ atom: MTMathAtom) -> Bool { atom.type != .space && atom.type != .style }
        var previous = previous
        for atom in list.atoms {
            if let run = atom as? MTMathColor {
                if let inner = run.innerList, inner.atoms.first(where: significant)?.type == .binaryOperator,
                   let before = previous, !before.type.isNotBinaryOperator() {
                    inner.insert(MTMathAtom(type: .ordinary, value: ""), at: 0)
                }
                keepOperatorsBinary(in: run.innerList, after: previous)
            } else {
                for inner in MathInk.lists(inside: atom) { keepOperatorsBinary(in: inner) }
            }
            if significant(atom) { previous = atom }
        }
    }

    // MARK: Bytes

    fileprivate static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    fileprivate static func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    private static func isHexDigit(_ byte: UInt8) -> Bool {
        isDigit(byte) || (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "f"))
            || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "F"))
    }

    fileprivate static func isSpace(_ byte: UInt8) -> Bool {
        byte == UInt8(ascii: " ") || byte == UInt8(ascii: "\n") || byte == UInt8(ascii: "\t")
    }

    fileprivate static func text(_ bytes: ArraySlice<UInt8>) -> String {
        String(decoding: bytes, as: UTF8.self).trimmingCharacters(in: .whitespaces)
    }

    /// The 68 `dvipsnames` with MathJax's values (MathJax-src
    /// ts/input/tex/color/ColorConstants.ts).
    static let dvipsnames: [String: String] = [
        "Apricot": "#FBB982", "Aquamarine": "#00B5BE", "Bittersweet": "#C04F17", "Black": "#221E1F",
        "Blue": "#2D2F92", "BlueGreen": "#00B3B8", "BlueViolet": "#473992", "BrickRed": "#B6321C",
        "Brown": "#792500", "BurntOrange": "#F7921D", "CadetBlue": "#74729A", "CarnationPink": "#F282B4",
        "Cerulean": "#00A2E3", "CornflowerBlue": "#41B0E4", "Cyan": "#00AEEF", "Dandelion": "#FDBC42",
        "DarkOrchid": "#A4538A", "Emerald": "#00A99D", "ForestGreen": "#009B55", "Fuchsia": "#8C368C",
        "Goldenrod": "#FFDF42", "Gray": "#949698", "Green": "#00A64F", "GreenYellow": "#DFE674",
        "JungleGreen": "#00A99A", "Lavender": "#F49EC4", "LimeGreen": "#8DC73E", "Magenta": "#EC008C",
        "Mahogany": "#A9341F", "Maroon": "#AF3235", "Melon": "#F89E7B", "MidnightBlue": "#006795",
        "Mulberry": "#A93C93", "NavyBlue": "#006EB8", "OliveGreen": "#3C8031", "Orange": "#F58137",
        "OrangeRed": "#ED135A", "Orchid": "#AF72B0", "Peach": "#F7965A", "Periwinkle": "#7977B8",
        "PineGreen": "#008B72", "Plum": "#92268F", "ProcessBlue": "#00B0F0", "Purple": "#99479B",
        "RawSienna": "#974006", "Red": "#ED1B23", "RedOrange": "#F26035", "RedViolet": "#A1246B",
        "Rhodamine": "#EF559F", "RoyalBlue": "#0071BC", "RoyalPurple": "#613F99", "RubineRed": "#ED017D",
        "Salmon": "#F69289", "SeaGreen": "#3FBC9D", "Sepia": "#671800", "SkyBlue": "#46C5DD",
        "SpringGreen": "#C6DC67", "Tan": "#DA9D76", "TealBlue": "#00AEB3", "Thistle": "#D883B7",
        "Turquoise": "#00B4CE", "Violet": "#58429B", "VioletRed": "#EF58A0", "White": "#FFFFFF",
        "WildStrawberry": "#EE2967", "Yellow": "#FFF200", "YellowGreen": "#98CC70", "YellowOrange": "#FAA21A",
    ]

    /// CSS's named colours (CSS Color 4; the colorjs `color-name` list).
    static let css: [String: String] = [
        "aliceblue": "#F0F8FF", "antiquewhite": "#FAEBD7", "aqua": "#00FFFF", "aquamarine": "#7FFFD4",
        "azure": "#F0FFFF", "beige": "#F5F5DC", "bisque": "#FFE4C4", "black": "#000000",
        "blanchedalmond": "#FFEBCD", "blue": "#0000FF", "blueviolet": "#8A2BE2", "brown": "#A52A2A",
        "burlywood": "#DEB887", "cadetblue": "#5F9EA0", "chartreuse": "#7FFF00", "chocolate": "#D2691E",
        "coral": "#FF7F50", "cornflowerblue": "#6495ED", "cornsilk": "#FFF8DC", "crimson": "#DC143C",
        "cyan": "#00FFFF", "darkblue": "#00008B", "darkcyan": "#008B8B", "darkgoldenrod": "#B8860B",
        "darkgray": "#A9A9A9", "darkgreen": "#006400", "darkgrey": "#A9A9A9", "darkkhaki": "#BDB76B",
        "darkmagenta": "#8B008B", "darkolivegreen": "#556B2F", "darkorange": "#FF8C00", "darkorchid": "#9932CC",
        "darkred": "#8B0000", "darksalmon": "#E9967A", "darkseagreen": "#8FBC8F", "darkslateblue": "#483D8B",
        "darkslategray": "#2F4F4F", "darkslategrey": "#2F4F4F", "darkturquoise": "#00CED1", "darkviolet": "#9400D3",
        "deeppink": "#FF1493", "deepskyblue": "#00BFFF", "dimgray": "#696969", "dimgrey": "#696969",
        "dodgerblue": "#1E90FF", "firebrick": "#B22222", "floralwhite": "#FFFAF0", "forestgreen": "#228B22",
        "fuchsia": "#FF00FF", "gainsboro": "#DCDCDC", "ghostwhite": "#F8F8FF", "gold": "#FFD700",
        "goldenrod": "#DAA520", "gray": "#808080", "green": "#008000", "greenyellow": "#ADFF2F",
        "grey": "#808080", "honeydew": "#F0FFF0", "hotpink": "#FF69B4", "indianred": "#CD5C5C",
        "indigo": "#4B0082", "ivory": "#FFFFF0", "khaki": "#F0E68C", "lavender": "#E6E6FA",
        "lavenderblush": "#FFF0F5", "lawngreen": "#7CFC00", "lemonchiffon": "#FFFACD", "lightblue": "#ADD8E6",
        "lightcoral": "#F08080", "lightcyan": "#E0FFFF", "lightgoldenrodyellow": "#FAFAD2", "lightgray": "#D3D3D3",
        "lightgreen": "#90EE90", "lightgrey": "#D3D3D3", "lightpink": "#FFB6C1", "lightsalmon": "#FFA07A",
        "lightseagreen": "#20B2AA", "lightskyblue": "#87CEFA", "lightslategray": "#778899", "lightslategrey": "#778899",
        "lightsteelblue": "#B0C4DE", "lightyellow": "#FFFFE0", "lime": "#00FF00", "limegreen": "#32CD32",
        "linen": "#FAF0E6", "magenta": "#FF00FF", "maroon": "#800000", "mediumaquamarine": "#66CDAA",
        "mediumblue": "#0000CD", "mediumorchid": "#BA55D3", "mediumpurple": "#9370DB", "mediumseagreen": "#3CB371",
        "mediumslateblue": "#7B68EE", "mediumspringgreen": "#00FA9A", "mediumturquoise": "#48D1CC", "mediumvioletred": "#C71585",
        "midnightblue": "#191970", "mintcream": "#F5FFFA", "mistyrose": "#FFE4E1", "moccasin": "#FFE4B5",
        "navajowhite": "#FFDEAD", "navy": "#000080", "oldlace": "#FDF5E6", "olive": "#808000",
        "olivedrab": "#6B8E23", "orange": "#FFA500", "orangered": "#FF4500", "orchid": "#DA70D6",
        "palegoldenrod": "#EEE8AA", "palegreen": "#98FB98", "paleturquoise": "#AFEEEE", "palevioletred": "#DB7093",
        "papayawhip": "#FFEFD5", "peachpuff": "#FFDAB9", "peru": "#CD853F", "pink": "#FFC0CB",
        "plum": "#DDA0DD", "powderblue": "#B0E0E6", "purple": "#800080", "rebeccapurple": "#663399",
        "red": "#FF0000", "rosybrown": "#BC8F8F", "royalblue": "#4169E1", "saddlebrown": "#8B4513",
        "salmon": "#FA8072", "sandybrown": "#F4A460", "seagreen": "#2E8B57", "seashell": "#FFF5EE",
        "sienna": "#A0522D", "silver": "#C0C0C0", "skyblue": "#87CEEB", "slateblue": "#6A5ACD",
        "slategray": "#708090", "slategrey": "#708090", "snow": "#FFFAFA", "springgreen": "#00FF7F",
        "steelblue": "#4682B4", "tan": "#D2B48C", "teal": "#008080", "thistle": "#D8BFD8",
        "tomato": "#FF6347", "turquoise": "#40E0D0", "violet": "#EE82EE", "wheat": "#F5DEB3",
        "white": "#FFFFFF", "whitesmoke": "#F5F5F5", "yellow": "#FFFF00", "yellowgreen": "#9ACD32",
    ]
}

// MARK: - Where a `$$` formula breaks into lines (v1.17)

/// The owner's rule (2026-11-26, boards 3 and 4; rounds 6 and 7): a `$$`
/// formula that does not fit its column even at 0.7 (`minimumDisplayScale`) breaks into lines
/// by THIS rule — not the engine's own fitter, which broke between
/// juxtaposed factors (`6a^2 | b^2`), split `A =` from its matrix and broke
/// inside `aligned` cells:
/// - only at the TOP level of the formula's list: never inside anything the
///   parser keeps as one atom (a fraction, a radical, scripts — so never
///   between a large operator and its limits —, `\left…\right`, a matrix /
///   `aligned` / `cases` cell, a `\textcolor`, `\colorbox` or `\boxed`
///   group, a colour switch inside any group, an accent or a brace), nor
///   inside a `{…}` group the parser flattens into the list: a bare one, or
///   the argument of `\text{…}`, `\mathrm{…}` and the other font commands
///   (`groupedAtoms`). A colour switch of the top level (`\color{red} a + b
///   + …`) does not make the rest of the formula one atom: the breaker reads
///   the formula with those switches taken out
///   (`MathColorNames.prepare(_:separatingTopLevelSwitches:)`), and each
///   line carries the colour of its run (`MathFormula.BreakableList`);
/// - only BEFORE a relation or a binary operator, which then starts its
///   line (round 7: the TeXbook's rule for displays, and what users of
///   amsmath's `multline` and `split` write — "= …", "+ …"), by the
///   engine's own atom types after TeX's rules 5 and 6
///   (`MTMathList.finalized`, so a unary minus is no break point); never
///   before the formula's first atom (the first line never starts with an
///   operator it did not have), never between two relations (`\le =`, `:=`
///   stay together), never after an opening delimiter, punctuation or a
///   large operator, never before an operator that a closing delimiter or
///   punctuation follows or that ends the formula — and so never between
///   juxtaposed factors, nor between a large operator and its operand. A
///   continuation line that starts with a binary operator keeps its binary
///   spacing: an empty ordinary atom stands before it (TeX's `{}+`; the
///   engine makes a `+` that opens a list unary), and the line is moved
///   left by the space that atom leaves before the operator, so every
///   continuation line's operator starts at the same indent;
/// - as many lines as filling each to the wrap width gives, or one more
///   when that keeps more parentheses whole (`lineCount`, the one place
///   the count is decided), and for that number the breaks that make the
///   WIDEST line as narrow as it can be (`lines`), so the block is drawn as
///   large as it can be (its scale is the column over its widest line):
///   the 26-term sum that filling set as one full line and a short tail is
///   two halves. Relations are preferred: of the choices whose widest line
///   is within `relationSlack` (15 %) of the narrowest possible, the one
///   with the fewest breaks before binary operators — so a chain
///   `a = b = c` has its lines start at `=`, as TeX displays are set — and
///   of those the narrowest. A break inside parentheses (`(a + b)` written without
///   `\left…\right` is atoms of its own) is taken only where that many
///   lines in the wrap width cannot do without it (round 6's rule), at the
///   price of one line more at most: the chain at 285 pt is four lines that
///   keep its parentheses whole, not three that split `(a^2 + 2ab | + b^2)`.
/// The pieces between breaks are measured once (one typeset each, kept per
/// formula: `MathFormula.BreakAnalysis`); choosing is arithmetic on their
/// widths (a bisection on the widest line, each step one pass over the
/// pieces per line); past `maximumBalancedPieces` pieces the filled lines are
/// kept. When one piece is wider than a line (a matrix, a wide fraction) or
/// there is no break point, the formula does not break:
/// `MathFormula.displayLayout` shrinks it to the column.
///
/// Main thread only, like the engine (it parses).
enum MathLineBreaking {
    /// How good a break is, best last: inside parentheses (`(a + b)` as
    /// separate atoms), before a binary operator, before a relation.
    enum Rank: Int, Comparable {
        case insideParentheses, binary, relation
        static func < (a: Rank, b: Rank) -> Bool { a.rawValue < b.rawValue }
    }

    /// How much wider (a share of it) than the narrowest possible widest
    /// line a choice that breaks at more relations may be: 0.15.
    static let relationSlack: CGFloat = 0.15

    /// More pieces than this are not balanced: the filled lines are kept.
    static let maximumBalancedPieces = 128

    /// Halvings of the search for the narrowest widest line: 24, well under
    /// a thousandth of a point for any wrap width.
    static let bisections = 24

    #if DEBUG
    /// Tests: steps of `lines`' search (a work counter).
    static var partitionStepsForTesting = 0
    #endif

    /// The rank of a break before each of `points` (`breakPoints`) in `atoms`.
    static func ranks(of points: [Int], in atoms: [MTMathAtom]) -> [Rank] {
        var depth = 0
        var depthAt: [Int: Int] = [:]
        let wanted = Set(points)
        for (index, atom) in atoms.enumerated() {
            if atom.type == .open { depth += 1 }
            if atom.type == .close { depth = max(0, depth - 1) }
            if wanted.contains(index) { depthAt[index] = depth }
        }
        return points.map { point in
            if depthAt[point, default: 0] > 0 { return .insideParentheses }
            return atoms[point].type == .relation ? .relation : .binary
        }
    }

    /// The most `{…}` groups `groupedAtoms` parses to find what the parser
    /// flattens (each costs two parses of what comes before it; only bare
    /// groups and font commands' arguments that could hold a break point
    /// count), and the most top-level colour switches a formula that breaks
    /// may have; a formula with more does not break.
    static let maximumGroups = 64

    /// The indices of `atoms` (a formula's top-level list as the engine
    /// typesets it: `MTMathList.finalized`) BEFORE which a line may start
    /// (each a relation or a binary operator, which starts the line);
    /// `grouped`: indices inside a bare group but its first
    /// (`finalizedIndices`).
    static func breakPoints(in atoms: [MTMathAtom], grouped: Set<Int> = []) -> [Int] {
        func significant(_ atom: MTMathAtom) -> Bool { atom.type != .space && atom.type != .style }
        var points: [Int] = []
        var previous: MTMathAtom?
        for index in atoms.indices where significant(atoms[index]) {
            let atom = atoms[index]
            defer { previous = atom }
            guard atom.type == .relation || atom.type == .binaryOperator, let before = previous,
                  !grouped.contains(index), let next = atoms[(index + 1)...].first(where: significant)
            else { continue }
            switch before.type {
            case .relation, .binaryOperator, .open, .punctuation, .largeOperator: continue
            default: break
            }
            switch next.type {
            case .close, .punctuation: continue
            default: points.append(index)
            }
        }
        return points
    }

    /// THE rule for how many lines a formula that breaks gets (one function:
    /// the owner's board on when a formula breaks may replace only this):
    /// the count filling each line to the wrap width gives (`filling`, the
    /// fewest), or ONE more when that keeps more parentheses whole —
    /// `parentheses(n)`: the fewest breaks inside parentheses any `n` lines
    /// in the wrap width need, nil when no `n` lines fit. Never more: until
    /// round 9 the fewest breaks inside parentheses came first at any count,
    /// so eight `(a + … + f)` groups at 200 pt took 8 lines where filling
    /// takes 5. `lines` asks it for `filling` and `filling + 1` only.
    static func lineCount(filling: Int, parentheses: (Int) -> Int?) -> Int {
        guard let atFilling = parentheses(filling) else { return filling }
        if let oneMore = parentheses(filling + 1), oneMore < atFilling { return filling + 1 }
        return filling
    }

    /// The lines a formula of `widths.count` pieces (the stretches between
    /// break points, each starting with its operator but the first) breaks
    /// into, as ranges of pieces, or nil when it does not break (a single
    /// piece, or all of it on one line).
    /// - A piece wider than the wrap width widens it (round 10, B2): the
    ///   lines are filled to the widest piece, and the scale
    ///   (`BlockLayout.Math.displayScale`) shrinks the whole formula until
    ///   that piece fits its column — one type size for the formula, never
    ///   the whole of it on one shrunk line (`E=\left(a_1+…\right)^2+b_1+…`
    ///   at 400 pt was one line at 7.9 pt, at 500 pt two lines at 14). No
    ///   threshold on the column (team lead, round 10, D's own reason): the
    ///   type is min(0.7, column / widest line), continuous and never
    ///   decreasing in the width, and the lines do not change while it
    ///   scales.
    /// - A break must save at least the `indent` it costs: what stands
    ///   before the widest piece, or comes after it, stays on its line when
    ///   breaking it off would save less (`narrowestLine`) — a property of
    ///   the formula, never of the column, so it cannot flip with the width.
    /// - `widths[k]`: piece k typeset alone — a later piece as a continuation
    ///   line, with the space before its operator, `leads[k]`, which a line
    ///   starting with it does not draw; `joins[k]`: what piece k − 1 adds
    ///   when piece k follows it on a line (the engine's space after a
    ///   script); `ranks[k]`: the break before piece k (`ranks[0]` unused).
    ///   A line of pieces i…j is Σ widths + the joins between them, less
    ///   `leads[i]` and plus `indent` when i > 0 (a continuation line).
    /// - How many lines: `lineCount` (filling, or one more that keeps more
    ///   parentheses whole), and with them as few breaks inside parentheses
    ///   as that many lines in the wrap width need. For that: the narrowest
    ///   widest line (bisection, `bisections` passes); within
    ///   `relationSlack` of it, the fewest breaks before binary operators
    ///   (one pass); of those, the narrowest (bisection). Each pass costs
    ///   the pieces times the lines; past `maximumBalancedPieces` the filled
    ///   lines.
    static func lines(widths: [CGFloat], leads: [CGFloat], joins: [CGFloat], ranks: [Rank],
                      wrapWidth: CGFloat, indent: CGFloat) -> [ClosedRange<Int>]? {
        let count = widths.count
        guard count > 1, leads.count == count, joins.count == count, ranks.count == count else { return nil }
        let extent = lineExtent(widths: widths, leads: leads, joins: joins, indent: indent)
        func step() {
            #if DEBUG
            partitionStepsForTesting += 1
            #endif
        }
        // A piece no line can hold widens the lines to it (with what may not be broken off it).
        let wrapWidth = max(wrapWidth, narrowestLine(widths: widths, leads: leads, joins: joins, indent: indent))
        /// The fewest lines no wider than `bound`, each filled; nil: a piece is wider.
        func filled(_ bound: CGFloat) -> [ClosedRange<Int>]? {
            var lines: [ClosedRange<Int>] = []
            var first = 0
            while first < count {
                step()
                guard extent(first, first) <= bound else { return nil }
                var last = first
                while last + 1 < count, extent(first, last + 1) <= bound {
                    last += 1
                    step()
                }
                lines.append(first...last)
                first = last + 1
            }
            return lines
        }
        guard let greedy = filled(wrapWidth), greedy.count > 1 else { return nil }
        guard count <= maximumBalancedPieces else { return greedy }
        /// What a choice of lines costs, compared in this order: its breaks
        /// inside parentheses, its breaks before binary operators (one before
        /// a relation costs nothing).
        typealias Cost = (parentheses: Int, binary: Int)
        typealias Choice = (cost: Cost, lines: [ClosedRange<Int>])
        /// For each count of lines up to `most`, the cheapest choice of
        /// exactly that many lines no wider than `bound` (nil: none). One
        /// pass per count over the pieces: the line starts that still reach
        /// the piece are kept in a queue ordered by what they cost (a start's
        /// reach only shrinks as the line grows), each added and dropped once.
        func cheapest(_ bound: CGFloat, most: Int) -> [Choice?] {
            // No more lines than pieces.
            let deepest = min(most, count)
            // best[n][k]: pieces 0..<k in n lines; from[n][k]: where its last line starts.
            var best = [[Cost?]](repeating: [Cost?](repeating: nil, count: count + 1), count: deepest + 1)
            var from = [[Int]](repeating: [Int](repeating: 0, count: count + 1), count: deepest + 1)
            best[0][0] = (0, 0)
            for lines in 1...deepest {
                func cost(ofLineFrom first: Int) -> Cost {
                    guard let before = best[lines - 1][first] else { return (Int.max / 2, Int.max / 2) }
                    return (before.parentheses + (ranks[first] == .insideParentheses ? 1 : 0),
                            before.binary + (ranks[first] == .binary ? 1 : 0))
                }
                var queue: [Int] = []
                var head = 0
                for end in lines...count {
                    step()
                    let last = end - 1
                    // Starts for this many lines: after the pieces of the lines before.
                    if lines > 1, last >= lines - 1, best[lines - 1][last] != nil {
                        let entering = cost(ofLineFrom: last)
                        while queue.count > head, cost(ofLineFrom: queue[queue.count - 1]) >= entering { queue.removeLast() }
                        queue.append(last)
                    }
                    if lines == 1 {
                        if extent(0, last) <= bound { best[1][end] = (0, 0) }
                        continue
                    }
                    while queue.count > head, extent(queue[head], last) > bound { head += 1 }
                    if queue.count > head {
                        best[lines][end] = cost(ofLineFrom: queue[head])
                        from[lines][end] = queue[head]
                    }
                }
            }
            return (0...most).map { lines in
                guard lines > 0, lines <= deepest, let total = best[lines][count] else { return nil }
                var made: [ClosedRange<Int>] = []
                var end = count
                for line in stride(from: lines, through: 1, by: -1) {
                    let first = line == 1 ? 0 : from[line][end]
                    made.append(first...(end - 1))
                    end = first
                }
                return (total, made.reversed())
            }
        }
        /// The narrowest bound in `low…high` at which `lines` lines cost what
        /// `accepts` takes, and those lines (`bisections` halvings; `made`:
        /// what `high` gives).
        func narrowest(_ low: CGFloat, _ high: CGFloat, lines: Int, made: [ClosedRange<Int>],
                       accepts: (Cost) -> Bool) -> (bound: CGFloat, lines: [ClosedRange<Int>]) {
            var low = low, high = high, made = made
            for _ in 0..<bisections {
                let middle = (low + high) / 2
                if let choice = cheapest(middle, most: lines)[lines], accepts(choice.cost) {
                    high = middle
                    made = choice.lines
                } else {
                    low = middle
                }
            }
            return (high, made)
        }
        // 1. At the wrap width: how many lines (`lineCount`), and with them
        // as few breaks inside parentheses as can be.
        let atWrap = cheapest(wrapWidth, most: greedy.count + 1)
        let target = lineCount(filling: greedy.count) { lines in
            lines < atWrap.count ? atWrap[lines]?.cost.parentheses : nil
        }
        guard target < atWrap.count, let chosen = atWrap[target] else { return greedy }
        let parentheses = chosen.cost.parentheses
        // 2. With those, the narrowest widest line.
        let balanced = narrowest(0, wrapWidth, lines: target, made: chosen.lines) { $0.parentheses == parentheses }
        // 3. Within `relationSlack` of it, the fewest breaks before binary operators.
        let limit = min(wrapWidth, balanced.bound * (1 + relationSlack))
        guard let preferred = cheapest(limit, most: target)[target], preferred.cost.parentheses == parentheses
        else { return balanced.lines }
        // 4. Of those as cheap, the narrowest.
        return narrowest(balanced.bound, limit, lines: target, made: preferred.lines) {
            $0.parentheses == parentheses && $0.binary == preferred.cost.binary
        }.lines
    }

    /// How many `{…}` arguments a command takes, as the parser reads it
    /// (`\frac{a}{b}` two, `\fcolorbox{f}{b}{x}` three, the rest one; an
    /// optional `[…]` aside). A group after them is bare.
    static func argumentCount(of name: String) -> Int {
        switch name {
        case "frac", "dfrac", "tfrac", "cfrac", "binom", "dbinom", "tbinom", "overset", "underset", "stackrel",
             "textcolor", "colorbox":
            return 2
        case "fcolorbox", "definecolor":
            return 3
        default:
            return 1
        }
    }

    /// The narrowest the widest line of a broken formula may be (pieces as in
    /// `lines`): its widest piece on a line of its own (indented after the
    /// first), with what stands before it on the first line, and what comes
    /// after it to the end, whenever breaking that off would save less than
    /// a continuation line's `indent` — ONE rule for both ends: a break must
    /// save at least the indent it costs (team lead, round 10). A piece
    /// wider than the wrap width widens the lines to this (B2).
    /// - `A = \begin{pmatrix}…`: `A` would save nothing (`A =` is about the
    ///   indent), so the line is the whole formula: it stays one line (B2
    ///   alone put `A` by itself above `= matrix` for no larger type).
    /// - `E = \left(…\right)^2 + b_1 + …`: `E` stays with the parenthesis.
    /// - `\begin{pmatrix}…\end{pmatrix} = A`: `= A` saves about 2 em and
    ///   takes a line of its own.
    /// A property of the formula's pieces, never of the column: the lines
    /// cannot flip as the window is resized.
    static func narrowestLine(widths: [CGFloat], leads: [CGFloat], joins: [CGFloat], indent: CGFloat) -> CGFloat {
        guard !widths.isEmpty, leads.count == widths.count, joins.count == widths.count else { return 0 }
        let extent = lineExtent(widths: widths, leads: leads, joins: joins, indent: indent)
        let last = widths.count - 1
        let widest = widths.indices.max { extent($0, $0) < extent($1, $1) } ?? 0
        let alone = extent(widest, widest)
        // What stands before it: kept when breaking it off saves less than the indent.
        let first = widest > 0 && extent(0, widest) - alone < indent ? 0 : widest
        // What comes after it, on the line as it stands: the same rule.
        let end = widest < last && extent(first, last) - extent(first, widest) < indent ? last : widest
        return max(alone, extent(first, end))
    }

    /// The width of a line of pieces `first…last` (as in `lines`): Σ widths
    /// and the joins between them, less the first piece's lead and plus
    /// `indent` on a continuation line. One arithmetic for every caller — a
    /// bound made from it holds the pieces it was made from exactly (round
    /// 10: computed another way, a widened wrap came out an ulp narrower
    /// than its own piece and the formula did not break).
    static func lineExtent(widths: [CGFloat], leads: [CGFloat], joins: [CGFloat],
                           indent: CGFloat) -> (Int, Int) -> CGFloat {
        // sums[k]: pieces 0..<k with their joins (the first piece has none).
        var sums = [CGFloat](repeating: 0, count: widths.count + 1)
        for piece in widths.indices { sums[piece + 1] = sums[piece] + widths[piece] + (piece > 0 ? joins[piece] : 0) }
        return { first, last in
            sums[last + 1] - sums[first] - (first > 0 ? joins[first] + leads[first] - indent : 0)
        }
    }

    /// The top-level atoms of `latex` (prepared, `MathColorNames.prepare`;
    /// indices in the list as parsed, before `finalized`) that lie inside a
    /// `{…}` group the parser flattens into the list — a bare one, or a font
    /// command's argument (`\text{…}`, `\mathrm{…}`) — but for each group's
    /// FIRST atom (a line may start before it); nil when more than
    /// `maximumGroups` such groups could hold a break point. The group's
    /// extent is found by parsing what comes before it and what ends with it:
    /// the count of top-level atoms grows by the group's own.
    ///
    /// Only those groups are parsed and counted (round 9: every top-level `{`
    /// counted, so 33 fractions, `\frac{1}{1} + … + \frac{1}{33}`, were 66
    /// groups and never broke). Skipped, unparsed, as one atom: the
    /// arguments of a command that is neither a font command nor a symbol
    /// (`\frac{…}{…}`, `\sqrt[3]{…}`, `\hat{…}`, `\textcolor{…}{…}`,
    /// `\operatorname{…}` — one operator atom), every group that directly
    /// follows one of them or its `]`, a script's argument (`x_{12}`), and
    /// whatever lies inside `\begin…\end` or `\left…\right`. After a symbol
    /// (`\alpha {a + b}`) or a style command a `{` is bare, as the parser
    /// reads it. A group whose text has no operator character and no command
    /// (`\mathrm{d}`, `{12}`) cannot hold a break point: not parsed either.
    static func groupedAtoms(in latex: String) -> Set<Int>? {
        let bytes = Array(latex.utf8)
        var grouped = Set<Int>()
        var groups = 0
        /// How the next `{` of the top level is read: flattened into the
        /// list (bare, a font command's), one of a command's `left`
        /// arguments (`argumentCount`), a script's argument (it alone).
        enum Next: Equatable { case flattened, arguments(left: Int), script }
        var next = Next.flattened
        /// Inside a command's `[…]`: until its `]`.
        var inOptional = false
        /// Open `\begin` and `\left`: inside them nothing is the top level.
        var nesting = 0
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "\\") {
                var end = index + 1
                while end < bytes.count, isLetter(bytes[end]) { end += 1 }
                guard end > index + 1 else {
                    // A control symbol (`\{`, `\,`, `\\`): no argument.
                    if !inOptional { next = .flattened }
                    index = min(index + 2, bytes.count)
                    continue
                }
                if !inOptional {
                    let name = String(decoding: bytes[(index + 1)..<end], as: UTF8.self)
                    switch name {
                    case "begin", "left": nesting += 1
                    case "end", "right": nesting = max(0, nesting - 1)
                    default: break
                    }
                    next = MTMathAtomFactory.fontStyleWithName(name) != nil
                        || MTMathAtomFactory.atom(forLatexSymbol: name) != nil
                        ? .flattened : .arguments(left: argumentCount(of: name))
                }
                index = end
                continue
            }
            if byte == UInt8(ascii: "{") {
                guard let close = closingBrace(bytes, from: index) else { return grouped }
                if !inOptional {
                    if nesting == 0, next == .flattened, mayHoldABreak(bytes[(index + 1)..<close]) {
                        groups += 1
                        if groups > maximumGroups { return nil }
                        if let before = topLevelCount(bytes[..<index]), let through = topLevelCount(bytes[...close]),
                           through - before > 1 {
                            grouped.formUnion((before + 1)..<through)
                        }
                    }
                    // A command's next group is its next argument, as many as
                    // it takes (`\frac{a}{b}{c + d}`: the third is bare);
                    // after a script's, a font command's or a bare group, a
                    // `{` is bare.
                    if case .arguments(let left) = next, left > 1 {
                        next = .arguments(left: left - 1)
                    } else {
                        next = .flattened
                    }
                }
                index = close + 1   // the group's inside is not the top level
                continue
            }
            if inOptional {
                if byte == UInt8(ascii: "]") { inOptional = false }
            } else {
                switch byte {
                case UInt8(ascii: "^"), UInt8(ascii: "_"): next = .script
                // A command's optional argument (`\sqrt[3]{…}`): its arguments go on.
                case UInt8(ascii: "["):
                    if case .arguments = next { inOptional = true } else { next = .flattened }
                case UInt8(ascii: " "), UInt8(ascii: "\n"), UInt8(ascii: "\t"): break
                default: next = .flattened
                }
            }
            index += 1
        }
        return grouped
    }

    /// Whether the text of a group could hold a relation or a binary
    /// operator: an operator character, any command, or any character past
    /// ASCII (`≤`, `×` typed as they are).
    private static func mayHoldABreak(_ text: ArraySlice<UInt8>) -> Bool {
        text.contains { byte in
            switch byte {
            case UInt8(ascii: "+"), UInt8(ascii: "-"), UInt8(ascii: "*"), UInt8(ascii: "="), UInt8(ascii: "<"),
                 UInt8(ascii: ">"), UInt8(ascii: ":"), UInt8(ascii: "\\"): return true
            default: return byte >= 0x80
            }
        }
    }

    private static func isLetter(_ byte: UInt8) -> Bool {
        (byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z")) || (byte >= UInt8(ascii: "A") && byte <= UInt8(ascii: "Z"))
    }

    /// How many top-level atoms `slice` parses to (before `finalized`), or
    /// nil when it does not parse on its own.
    static func topLevelCount(_ slice: ArraySlice<UInt8>) -> Int? {
        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: String(decoding: slice, as: UTF8.self), error: &error),
              error == nil else { return nil }
        return list.atoms.count
    }

    /// `parsed` (indices of a list as parsed) as indices of its `finalized`
    /// atoms, which fuse runs of digits into one atom (`fusedAtoms`): a
    /// finalized atom is in when the first parsed atom it holds is (a line
    /// starting before it would start there).
    static func finalizedIndices(_ parsed: Set<Int>, in atoms: [MTMathAtom]) -> Set<Int> {
        guard !parsed.isEmpty else { return [] }
        var found = Set<Int>()
        var cursor = 0
        for (index, atom) in atoms.enumerated() {
            if parsed.contains(cursor) { found.insert(index) }
            cursor += max(1, atom.fusedAtoms.count)
        }
        return found
    }

    /// The finalized atom that starts at parsed atom `parsed` (`atoms.count`
    /// when it is the end), or nil when that falls inside one (digits fused).
    static func finalizedIndex(startingAt parsed: Int, in atoms: [MTMathAtom]) -> Int? {
        var cursor = 0
        for (index, atom) in atoms.enumerated() {
            if cursor == parsed { return index }
            if cursor > parsed { return nil }
            cursor += max(1, atom.fusedAtoms.count)
        }
        return cursor == parsed ? atoms.count : nil
    }

    /// The `}` that closes the `{` at `start` (escaped braces skipped).
    private static func closingBrace(_ bytes: [UInt8], from start: Int) -> Int? {
        var depth = 0
        var at = start
        while at < bytes.count {
            switch bytes[at] {
            case UInt8(ascii: "\\"): at += 1
            case UInt8(ascii: "{"): depth += 1
            case UInt8(ascii: "}"):
                depth -= 1
                if depth == 0 { return at }
            default: break
            }
            at += 1
        }
        return nil
    }
}

// MARK: - One formula, typeset and drawn

/// Every formula the app draws comes from here: inline attachments, `$$`
/// blocks and their row height, display formulas in quotes and alerts,
/// print and PDF. It is `MathImage.asImage()` (the engine's own entry,
/// left untouched) with two additions between typesetting and drawing:
/// - `MathColorRule` on the display tree — the colours an author wrote live
///   on the tree (`localTextColor`, `localBackgroundColor`), so that is the
///   one place where they can be judged against the page;
/// - the image is grown where the engine draws outside its own box
///   (`drawnBox`: a root's degree, a stretchy arrow), which MathImage cuts off.
/// Otherwise size, position and drawing are MathImage's line for line
/// (`MathEngineTests` compares the two pixel for pixel), so a formula
/// without colours drawn inside its box looks exactly as before.
///
/// Main thread only, like the engine (`BlockHeightMeasurer.swift`'s thread rule).
enum MathFormula {
    struct Rendered {
        /// `ceil` of the formula's width and height; drawn on demand (vector).
        /// Its `alignmentRect` is `Typeset.alignment`: what a line of text
        /// centres on its cap height (`FittingMathAttachment`).
        let image: NSImage
        /// Below the baseline (print sits the image on the baseline by it).
        let descent: CGFloat
    }

    /// `latex` typeset at `fontSize` in `textColor` for `background`, or nil
    /// when it does not parse or typeset. `labelMode` / `textAlignment` as
    /// `MathImage` takes them (display: `$$` and quote formulas; text: inline).
    static func render(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                       labelMode: MTMathUILabelMode = .display,
                       textAlignment: MTTextAlignment = .center) -> Rendered? {
        typeset(latex, fontSize: fontSize, textColor: textColor, background: background,
                labelMode: labelMode, textAlignment: textAlignment).map(rendered)
    }

    /// The image of a typeset formula: drawn on demand from its display.
    static func rendered(_ typeset: Typeset) -> Rendered {
        let display = typeset.display
        let image = NSImage(size: typeset.size, flipped: false) { _ in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            drawUpright(display, in: context)
            context.restoreGState()
            return true
        }
        image.alignmentRect = typeset.alignment
        return Rendered(image: image, descent: typeset.descent)
    }

    /// Draws `display` into `context` with the text matrix at identity,
    /// restoring the context's own after. The text matrix is NOT part of the
    /// graphics state (`saveGState` does not keep it) and the engine's glyphs
    /// (`CTLineDraw`, `CTFontDrawGlyphs`) follow it: a text field drawn
    /// before the formula into the same context (one bitmap) left it flipped
    /// and the formula came out upside down. Every formula the app draws
    /// goes through here (`rendered`, `MathFormulaView.draw`).
    /// `asPaths`: every glyph as its outline, not as text (print's formulas,
    /// `PrintedFormula`: no math glyphs in the PDF's text, no math font
    /// embedded); the screen draws text.
    static func drawUpright(_ display: MTDisplay, in context: CGContext, asPaths: Bool = false) {
        #if DEBUG
        // `MTDisplay.drawsGlyphsAsPaths` and the job's caches and forms are
        // static: drawn as paths on the main thread only.
        if asPaths { dispatchPrecondition(condition: .onQueue(.main)) }
        #endif
        let matrix = context.textMatrix
        context.textMatrix = .identity
        let drewPaths = MTDisplay.drawsGlyphsAsPaths
        MTDisplay.drawsGlyphsAsPaths = asPaths
        display.draw(context)
        MTDisplay.drawsGlyphsAsPaths = drewPaths
        context.textMatrix = matrix
    }

    /// A formula typeset, coloured and placed for its image.
    struct Typeset {
        /// What was parsed (typesetting never changes it).
        let list: MTMathList
        /// Positioned in an image of `size` (its origin is the image's).
        let display: MTMathListDisplay
        let size: CGSize
        /// Below the baseline: the engine's depth, or more where ink lies
        /// below its box (`drawnBox`).
        let descent: CGFloat
        /// The box a line of text places the formula by, in the image's
        /// coordinates: from the formula's baseline down by the ENGINE's
        /// depth, as tall as the engine's box but at least half the font size
        /// (MathImage's rule) — not the image, which also holds the ink the
        /// engine draws outside its box. An inline formula is centred on the
        /// text's cap height by this box (`FittingMathAttachment`), so a root's
        /// degree that grows the image grows it upwards and the formula's
        /// baseline stays where 1.16 put it.
        let alignment: CGRect
        /// How many lines: 1, or a `$$` formula's broken layout's
        /// (`displayLayout`), which `BlockLayout.Math.displayScale` scales
        /// differently.
        var lineCount = 1
    }

    /// The display `render` draws, coloured and placed in an image of `size`
    /// (MathImage.asImage → layoutImage, with its zero content insets; the
    /// box grown to the ink, `drawnBox`).
    static func typeset(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                        labelMode: MTMathUILabelMode = .display,
                        textAlignment: MTTextAlignment = .center) -> Typeset? {
        let style: MTLineStyle = labelMode == .display ? .display : .text
        // A formula nested deeper than the parser's stack allows fails to
        // parse (`MTMathListBuilder.maximumDepth`, a local engine edit).
        guard let list = parse(latex),
              // Nested deeper than any document needs: shown as its source,
              // never handed to the typesetter (`MathInk.maximumNesting`).
              MathInk.nestsWithinLimit(list)
        else { return nil }
        #if DEBUG
        typesetsForTesting += 1
        #endif
        guard let display = MTTypesetter.createLineForMathList(
            list, font: MathFont.latinModernFont.mtfont(size: fontSize), style: style)
        else { return nil }
        return placed(display, list: list, fontSize: fontSize, textColor: textColor, background: background,
                      textAlignment: textAlignment)
    }

    /// `display` (of `list`) with the colour rule applied, placed in an image
    /// of its own: the box is the engine's (MathImage's), grown where ink
    /// lies outside it. One formula's line (`typeset`) or a broken formula's
    /// stacked lines (`displayLayout`).
    private static func placed(_ display: MTMathListDisplay, list: MTMathList, fontSize: CGFloat,
                               textColor: NSColor, background: NSColor, textAlignment: MTTextAlignment) -> Typeset {
        applyColorRule(to: display, textColor: textColor, background: background)
        display.textColor = textColor

        let box = drawnBox(of: display)
        let size = CGSize(width: ceil(box.width), height: ceil(box.height))
        let x: CGFloat
        switch textAlignment {
        case .left: x = 0
        case .center: x = (size.width - box.width) / 2
        case .right: x = size.width - box.width
        }
        // Centred in its own image. Not MathImage's `max(height, fontSize / 2)`:
        // that pushed a formula shorter than half the font size (`\ldots`,
        // `.`, `,`, `\_`) below its image, where nothing of it was drawn.
        display.position = CGPoint(x: x - box.minX, y: (size.height - box.height) / 2 - box.minY)
        let engineBottom = display.position.y - display.descent
        let alignment = CGRect(x: 0, y: engineBottom, width: size.width,
                               height: max(display.ascent + display.descent, fontSize / 2))
        return Typeset(list: list, display: display, size: size, descent: -box.minY, alignment: alignment)
    }

    #if DEBUG
    /// Tests: formulas handed to the typesetter so far (a work counter).
    static var typesetsForTesting = 0
    #endif

    /// THE parse of a formula (`typeset`, `MathInk.drawsSomething`): the
    /// colour commands the engine's parser cannot take as written rewritten
    /// first (`\color` a switch), every colour then as `#RRGGBB`, which is
    /// all the engine reads, and a switch's spacing kept (`MathColorNames`);
    /// nil when it does not parse.
    static func parse(_ latex: String) -> MTMathList? {
        let prepared = MathColorNames.prepare(latex)
        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: prepared.latex, error: &error), error == nil
        else { return nil }
        if prepared.mentionsColor {
            MathColorNames.resolve(in: list, defined: prepared.defined)
            MathColorNames.keepOperatorsBinary(in: list)
        }
        return list
    }

    // MARK: A display formula, typeset once

    /// A display formula (display style, centred) typeset once per (latex,
    /// size, colours) and shared: a `$$` block's view (`MathFormulaView`),
    /// quote formulas, the `typesets` check and print; the measurer takes
    /// only its size (`naturalSize`, `displayGeometry`). Until 1.17 a `$$`
    /// was typeset three times per parse and again on every width change.
    /// Inline formulas are not kept: their strings are
    /// (`MeasuredBlocks.converted`).
    ///
    /// The display is shared between images, so nothing may change it after
    /// `typeset` (nothing does: the colour rule runs inside `typeset`).
    /// Main thread only, like the engine. Kept in `pictures`, its size in
    /// `geometry` (round 11).
    static func cachedDisplay(_ latex: String, fontSize: CGFloat, textColor: NSColor,
                              background: NSColor) -> Typeset? {
        let key = CacheKey(latex: latex, fontSize: fontSize, textColor: CacheKey.components(textColor),
                           background: CacheKey.components(background))
        if let hit = pictures.value(forKey: .natural(key)) as? CacheEntry { return hit.typeset }
        let made = typeset(latex, fontSize: fontSize, textColor: textColor, background: background)
        keep(CacheEntry(typeset: made), picture: .natural(key), cost: estimatedBytes(of: made))
        keep(SizeEntry(size: made?.size), geometry: .natural(key), cost: entryOverhead)
        return made
    }

    /// The size of `cachedDisplay`'s formula (nil: it does not typeset):
    /// from `geometry` when it was typeset before, so measuring needs no
    /// picture (kept again when only its picture was).
    private static func naturalSize(_ key: CacheKey, latex: String, fontSize: CGFloat, textColor: NSColor,
                                    background: NSColor) -> CGSize? {
        if let hit = geometry.value(forKey: .natural(key)) as? SizeEntry { return hit.size }
        let size = cachedDisplay(latex, fontSize: fontSize, textColor: textColor, background: background)?.size
        keep(SizeEntry(size: size), geometry: .natural(key), cost: entryOverhead)
        return size
    }

    // MARK: The formula caches (v1.17, round 11)

    /// Every formula cache lives in one of two `MathCache`s, each bounded by
    /// the bytes its entries keep alive (estimated: `estimatedBytes`,
    /// `entryOverhead`), the least recently used entries going first:
    /// - `pictures` (`pictureBudget`, 32 MiB): what is DRAWN — typeset
    ///   displays with their parsed lists (a formula on one line, a broken
    ///   formula's stacked lines) and the line breaker's atoms. A window
    ///   shows a screenful of `$$` blocks; the largest formulas a document
    ///   is likely to hold (60 terms, a 3 × 30 matrix) keep 0.2–0.5 MB each
    ///   (`bytesPerDisplay`, `bytesPerGlyph`), so 32 MiB holds every formula of several
    ///   screens of them, or hundreds of ordinary ones, with their broken
    ///   layouts — and print draws one formula after another.
    /// - `geometry` (`geometryBudget`, 16 MiB): what MEASURING needs — a
    ///   formula's size, its pieces' widths, the lines chosen per wrap width,
    ///   a stack's size; a few hundred bytes each by estimate, about 4.6 KB
    ///   for a long formula measured at ten wrap widths, so 16 MiB holds a
    ///   document of about 3 500 such formulas resized through ten buckets.
    ///   At 8 MiB it cycled past about 2 000 (2 500 formulas, the same ten
    ///   widths twice: 17 029 typesets again in the second pass, none at
    ///   16 MiB; round 11, M3). Measured, the entries hold about 1.8 times
    ///   their estimate (20.7 MB for those 2 500 formulas, estimated
    ///   11.6 MB; with the pictures, 56.7 MB in all).
    /// The measurer measures every row again at each width and reads only
    /// `geometry` (`displayGeometry`), so a document of any length resizes
    /// without its pictures: until round 11 the caches were emptied
    /// wholesale at a COUNT (512 formulas), and a longer document typeset
    /// every formula again at each width; and 500 formulas left 336 MB
    /// behind after their window closed. Both caches are emptied when the
    /// last document window closes (`ClosedDocumentCaches`) and on memory
    /// pressure (`releaseCaches`).
    static let pictureBudget = 32 << 20
    static let geometryBudget = 16 << 20
    private static let pictures = MathCache<PictureKey, Any>(costLimit: pictureBudget)
    private static let geometry = MathCache<GeometryKey, Any>(costLimit: geometryBudget)

    /// What `pictures` keeps, by kind.
    private enum PictureKey: Hashable {
        /// A formula on one line (`CacheEntry`).
        case natural(CacheKey)
        /// A broken formula's lines, stacked (`CacheEntry`).
        case stack(StackKey)
        /// The line breaker's atoms (`ListEntry`), the same at every size.
        case list(String)
    }

    /// What `geometry` keeps, by kind.
    private enum GeometryKey: Hashable {
        /// A formula's size on one line (`SizeEntry`).
        case natural(CacheKey)
        /// The lines chosen at a wrap width (`ChoiceEntry`).
        case choice(CacheKey)
        /// A stack's size and line count (`StackSizeEntry`).
        case stack(StackKey)
        /// A formula's pieces at a size (`PiecesEntry`).
        case pieces(BreakKey)
        /// Whether a formula draws something (`VerdictEntry`, `keptVerdict`).
        case verdict(String)
    }

    /// What an entry keeps alive besides its value: its node, its slot, its
    /// key's colour arrays (a key's LaTeX is the document's own string,
    /// shared, not counted).
    static let entryOverhead = 256
    /// What a typeset formula keeps alive, with its parsed list, per display
    /// in its tree (a glyph run, a fraction, a script…) and per glyph of its
    /// glyph runs — measured as what a KEPT typeset holds (malloc's bytes in
    /// use, the median of five after a first typeset, which grows the
    /// process's font caches once): about 1.0 KB per display and 270 B per
    /// glyph. 400 letters in one run hold 108 KB, 800 hold 215 KB; a 20 × 20
    /// matrix 931 KB; `\frac{a}{b}` 5 KB; the generated corpus 60–460 KB,
    /// each within 0.7–1.4 times its estimate. Until round 11, M2, glyphs
    /// were not counted (a run of 400 letters was 3.5 KB of a 108 KB
    /// picture, so the 32 MiB could hold about 500 MB), and 1.6 KB per
    /// display was measured cold, with that one-time growth in it.
    static let bytesPerDisplay = 1_000
    static let bytesPerGlyph = 270
    /// What the line breaker's atoms keep alive per byte of LaTeX: measured
    /// 11.7 MB for the 190 KB of LaTeX of 500 generated formulas, 62.
    static let listBytesPerLatexByte = 64

    /// `typeset`'s bytes as `pictures` counts them.
    static func estimatedBytes(of typeset: Typeset?) -> Int {
        guard let typeset else { return entryOverhead }
        let held = contents(of: typeset.display)
        return entryOverhead + bytesPerDisplay * held.displays + bytesPerGlyph * held.glyphs
    }

    /// The displays of `display`'s tree, itself included.
    static func displayCount(of display: MTDisplay?) -> Int { contents(of: display).displays }

    /// The glyphs of the glyph runs in `display`'s tree.
    static func glyphCount(of display: MTDisplay?) -> Int { contents(of: display).glyphs }

    /// What `display`'s tree holds: its displays, itself included, and the
    /// glyphs of its glyph runs.
    private static func contents(of display: MTDisplay?) -> (displays: Int, glyphs: Int) {
        guard let display else { return (0, 0) }
        var parts: [MTDisplay?] = []
        var glyphs = 0
        switch display {
        case let run as MTCTLineDisplay: glyphs = run.line.map { CTLineGetGlyphCount($0) } ?? 0
        case let list as MTMathListDisplay: parts = list.subDisplays
        case let fraction as MTFractionDisplay: parts = [fraction.numerator, fraction.denominator]
        case let radical as MTRadicalDisplay: parts = [radical.radicand, radical.degree]
        case let limits as MTLargeOpLimitsDisplay: parts = [limits.nucleus, limits.upperLimit, limits.lowerLimit]
        case let line as MTLineDisplay: parts = [line.inner]
        case let box as MTBoxDisplay: parts = [box.inner]
        case let stretched as MTStretchedGlyphDisplay: parts = [stretched.inner]
        case let accent as MTAccentDisplay: parts = [accent.accentee, accent.accent]
        default: break
        }
        return parts.reduce((1, glyphs)) { total, part in
            let held = contents(of: part)
            return (total.0 + held.displays, total.1 + held.glyphs)
        }
    }

    private static func keep(_ value: Any, picture key: PictureKey, cost: Int) {
        watchMemoryPressure()
        pictures.insert(value, forKey: key, cost: cost)
    }

    private static func keep(_ value: Any, geometry key: GeometryKey, cost: Int) {
        watchMemoryPressure()
        geometry.insert(value, forKey: key, cost: cost)
    }

    /// Every formula cache emptied, the colour decisions too: the last
    /// document window closed (`ClosedDocumentCaches`), or the system asked
    /// for memory (`onMemoryPressure`).
    static func releaseCaches() {
        pictures.removeAll()
        geometry.removeAll()
        MathColorRule.releaseCache()
    }

    /// What a memory-pressure event does (warning or critical).
    static let onMemoryPressure: () -> Void = { releaseCaches() }
    private static var memoryPressure: DispatchSourceMemoryPressure?

    /// The memory-pressure watch, started with the first entry kept.
    private static func watchMemoryPressure() {
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
        source.setEventHandler { onMemoryPressure() }
        source.resume()
        memoryPressure = source
    }

    /// `decide`'s answer for `latex`, kept in `geometry`:
    /// `MathInk.typesetsToSomething` is asked for every `$$` block at every
    /// parse (theme, zoom, reload), and its picture need not be kept for it.
    static func keptVerdict(_ latex: String, _ decide: () -> Bool) -> Bool {
        if let hit = geometry.value(forKey: .verdict(latex)) as? VerdictEntry { return hit.draws }
        let draws = decide()
        keep(VerdictEntry(draws: draws), geometry: .verdict(latex), cost: entryOverhead)
        return draws
    }

    #if DEBUG
    /// Tests: what the picture cache holds (estimated bytes, entries).
    static var pictureCostForTesting: Int { pictures.totalCost }
    static var pictureCountForTesting: Int { pictures.count }
    /// Tests: what the geometry cache holds (estimated bytes).
    static var geometryCostForTesting: Int { geometry.totalCost }
    /// Tests: the memory-pressure watch is on.
    static var watchesMemoryPressureForTesting: Bool { memoryPressure != nil }
    /// Tests that count typesets: every formula cache emptied, so the count
    /// does not depend on what ran before.
    static func resetCachesForTesting() {
        releaseCaches()
    }
    #endif

    private struct CacheEntry {
        /// nil: the formula does not typeset (kept too: not tried again).
        let typeset: Typeset?
    }

    private struct SizeEntry {
        /// nil: the formula does not typeset.
        let size: CGSize?
    }

    private struct ChoiceEntry {
        /// nil: the formula does not break at that wrap width.
        let lines: [ClosedRange<Int>]?
    }

    private struct StackSizeEntry {
        /// nil: the lines could not be typeset.
        let size: CGSize?
        let lineCount: Int
    }

    private struct PiecesEntry {
        /// nil: the formula cannot break.
        let pieces: Pieces?
    }

    private struct ListEntry {
        /// nil: the formula cannot break.
        let list: BreakableList?
    }

    private struct VerdictEntry {
        let draws: Bool
    }

    private struct CacheKey: Hashable {
        let latex: String
        let fontSize: CGFloat
        let textColor: [CGFloat]
        let background: [CGFloat]
        /// A broken layout's (`displayLayout`); 0 for the formula on one line.
        var wrapWidth: CGFloat = 0
        var indent: CGFloat = 0

        /// sRGB components, or the colour's description for one without them.
        static func components(_ color: NSColor) -> [CGFloat] {
            guard let srgb = color.usingColorSpace(.sRGB) else { return [-1, CGFloat(color.description.hashValue)] }
            return [srgb.redComponent, srgb.greenComponent, srgb.blueComponent, srgb.alphaComponent]
        }
    }

    // MARK: A `$$` formula in its column (v1.17)

    /// What a `$$` block draws in a column `columnWidth` wide — THE one
    /// layout of the view (`MathFormulaView`), the measurer
    /// (`MathRendering.displayBox`) and print (`PrintableMathBlockView`), all
    /// through `displayBlock`, which `BlockLayout.Math.displayFrame` scales
    /// into the column:
    /// - the formula on one line (`cachedDisplay`) when it fits at
    ///   `BlockLayout.Math.minimumDisplayScale` or more, and with no column
    ///   yet (0);
    /// - else broken into lines (`MathLineBreaking`) at the column's wrap
    ///   width (`BlockLayout.Math.wrapWidth`), each line typeset by the
    ///   engine as a display-style list, stacked (`brokenLineSpacing`,
    ///   `brokenLineGap`), the first at the left edge and the next ones with
    ///   their operator `indent` ems further right;
    ///   A piece wider than a line widens the lines to it, and
    ///   `displayFrame` shrinks the whole broken formula until it fits
    ///   (round 10, B2);
    /// - else (no break point — `aligned`, `cases`, a wide fraction —, or no
    ///   break that saves the indent it costs: a matrix after `A =`) the one
    ///   line, which `displayFrame` shrinks below the floor to the column.
    /// So nothing is ever wider than the column. The lines chosen at a wrap
    /// width, a stack's size and the pieces are kept in `geometry`, the
    /// stacked lines (by which pieces they hold) in `pictures`: a resize
    /// typesets only when the column crosses a `wrapBucket` into lines not
    /// stacked before — then only those lines — and never for a formula
    /// that fits.
    static func displayLayout(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                              columnWidth: CGFloat,
                              indent: CGFloat = BlockLayout.Math.continuationIndent) -> Typeset? {
        let key = CacheKey(latex: latex, fontSize: fontSize, textColor: CacheKey.components(textColor),
                           background: CacheKey.components(background))
        guard let size = naturalSize(key, latex: latex, fontSize: fontSize, textColor: textColor,
                                     background: background) else { return nil }
        if BlockLayout.Math.needsBreaking(formulaWidth: size.width, columnWidth: columnWidth),
           let lines = brokenChoice(key, latex: latex, fontSize: fontSize, textColor: textColor,
                                    background: background,
                                    wrapWidth: BlockLayout.Math.wrapWidth(columnWidth: columnWidth), indent: indent),
           let stacked = stackPicture(lines, latex: latex, fontSize: fontSize, textColor: textColor,
                                      background: background, indent: indent * fontSize) {
            return stacked
        }
        return cachedDisplay(latex, fontSize: fontSize, textColor: textColor, background: background)
    }

    /// `displayLayout`'s size and line count, as the measurer needs them:
    /// from `geometry` — no picture is made for a formula measured before at
    /// this size, and none for a wrap width whose lines were stacked before.
    static func displayGeometry(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                                columnWidth: CGFloat,
                                indent: CGFloat = BlockLayout.Math.continuationIndent)
        -> (size: CGSize, lineCount: Int)? {
        let key = CacheKey(latex: latex, fontSize: fontSize, textColor: CacheKey.components(textColor),
                           background: CacheKey.components(background))
        guard let size = naturalSize(key, latex: latex, fontSize: fontSize, textColor: textColor,
                                     background: background) else { return nil }
        guard BlockLayout.Math.needsBreaking(formulaWidth: size.width, columnWidth: columnWidth),
              let lines = brokenChoice(key, latex: latex, fontSize: fontSize, textColor: textColor,
                                       background: background,
                                       wrapWidth: BlockLayout.Math.wrapWidth(columnWidth: columnWidth), indent: indent),
              let stacked = stackSize(lines, latex: latex, fontSize: fontSize, textColor: textColor,
                                      background: background, indent: indent * fontSize)
        else { return (size, 1) }
        return stacked
    }

    /// The box a `$$` block is drawn in, in a column `columnWidth` wide
    /// (`displayGeometry` scaled by `BlockLayout.Math.displayFrame`): what
    /// the measurer (`MathRendering.displayBox`) and the view's size take.
    static func displayBox(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                           columnWidth: CGFloat) -> CGRect? {
        displayGeometry(latex, fontSize: fontSize, textColor: textColor, background: background,
                        columnWidth: columnWidth).map {
            BlockLayout.Math.displayFrame(formula: $0.size, isBroken: $0.lineCount > 1, columnWidth: columnWidth)
        }
    }

    /// A `$$` block in a column `columnWidth` wide: its layout
    /// (`displayLayout`) and the box it is drawn in
    /// (`BlockLayout.Math.displayFrame`, which knows whether the layout is
    /// broken) — the same box as `displayBox`. The view (`MathFormulaView`)
    /// and print (`PrintableMathBlockView`, at the printed column) draw it.
    static func displayBlock(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                             columnWidth: CGFloat) -> (layout: Typeset, box: CGRect)? {
        guard let layout = displayLayout(latex, fontSize: fontSize, textColor: textColor, background: background,
                                         columnWidth: columnWidth) else { return nil }
        return (layout, BlockLayout.Math.displayFrame(formula: layout.size, isBroken: layout.lineCount > 1,
                                                      columnWidth: columnWidth))
    }

    private struct BreakKey: Hashable {
        let latex: String
        let fontSize: CGFloat
    }

    /// A formula's top level as the line breaker reads it: its atoms with
    /// the top-level colour switches taken out, the run of each, and where a
    /// line may start (`MathLineBreaking.breakPoints`).
    struct BreakableList {
        /// The top-level atoms as the engine typesets them (`finalized`).
        let atoms: [MTMathAtom]
        /// The top-level switch run each atom is in (an index into
        /// `runColours`); nil before the first switch.
        let runs: [Int?]
        /// Each run's colour as the parser takes it: `#RRGGBB`, or "" when
        /// it is not read (drawn in the formula's colour).
        let runColours: [String]
        /// The break points: the atoms a continuation line starts at.
        let breaks: [Int]

        /// Where each piece starts in `atoms`: 0, then every break point.
        var starts: [Int] { [0] + breaks }

        /// Pieces `pieces` as one line's list: each run's atoms in a colour
        /// atom, a later run nested in the one before it (as `prepare` nests
        /// switches), so the line is drawn and spaced as inside the formula;
        /// a continuation line starts with an empty ordinary atom (TeX's
        /// `{}+`: its binary operator stays binary, `keepOperatorsBinary`
        /// does the same for a run that starts with one).
        func lineList(_ pieces: ClosedRange<Int>) -> MTMathList {
            let starts = self.starts
            let end = pieces.upperBound + 1 < starts.count ? starts[pieces.upperBound + 1] : atoms.count
            let root = MTMathList()
            if pieces.lowerBound > 0 { root.add(MTMathAtom(type: .ordinary, value: "")) }
            var target = root
            var run: Int?
            for index in starts[pieces.lowerBound]..<end {
                if let atomRun = runs[index], atomRun != run {
                    let colour = MTMathColor()
                    colour.colorString = runColours[atomRun]
                    let inner = MTMathList()
                    colour.innerList = inner
                    target.add(colour)
                    target = inner
                    run = atomRun
                }
                target.add(atoms[index])
            }
            MathColorNames.keepOperatorsBinary(in: root)
            return root
        }
    }

    /// `latex`'s top level for the line breaker, or nil when it cannot
    /// break (it does not parse that way, more than `maximumGroups` groups or
    /// top-level switches, a switch inside a number).
    static func breakableList(_ latex: String) -> BreakableList? {
        let prepared = MathColorNames.prepare(latex, separatingTopLevelSwitches: true)
        guard prepared.topLevelSwitches.count <= MathLineBreaking.maximumGroups else { return nil }
        var error: NSError?
        guard let list = MTMathListBuilder.build(fromString: prepared.latex, error: &error), error == nil
        else { return nil }
        if prepared.mentionsColor {
            MathColorNames.resolve(in: list, defined: prepared.defined)
            MathColorNames.keepOperatorsBinary(in: list)
        }
        // The engine's own types (TeX's rules 5 and 6 applied, digits fused).
        let atoms = list.finalized.atoms
        // Each switch's run starts at the atom it stood before: counted by
        // parsing what comes before it.
        var runs = [Int?](repeating: nil, count: atoms.count)
        var runColours: [String] = []
        let bytes = Array(prepared.latex.utf8)
        var runStarts: [Int] = []
        for colourSwitch in prepared.topLevelSwitches {
            guard let parsed = MathLineBreaking.topLevelCount(bytes[..<colourSwitch.offset]),
                  let first = MathLineBreaking.finalizedIndex(startingAt: parsed, in: atoms) else { return nil }
            runStarts.append(first)
            runColours.append(colourSwitch.hex ?? "")
        }
        var current: Int?
        var next = 0
        for index in atoms.indices {
            while next < runStarts.count, runStarts[next] <= index {
                current = next
                next += 1
            }
            runs[index] = current
        }
        guard let grouped = MathLineBreaking.groupedAtoms(in: prepared.latex) else { return nil }
        let breaks = MathLineBreaking.breakPoints(in: atoms,
                                                  grouped: MathLineBreaking.finalizedIndices(grouped, in: atoms))
        return BreakableList(atoms: atoms, runs: runs, runColours: runColours, breaks: breaks)
    }

    /// What `MathLineBreaking.lines` needs of a formula at a font size, its
    /// pieces measured once — one typeset per piece — and kept for every wrap
    /// width (in `geometry`).
    struct Pieces {
        let widths: [CGFloat]
        let leads: [CGFloat]
        let joins: [CGFloat]
        let ranks: [MathLineBreaking.Rank]
        /// What a line's drawn box adds to the engine's: the first piece's
        /// ink before its start, and the most any piece's ink reaches past
        /// its end (a line may end with it).
        let leftOverhang: CGFloat
        let rightOverhang: CGFloat
    }

    /// A formula's pieces with the atoms they are pieces of.
    struct BreakAnalysis {
        let list: BreakableList
        let widths: [CGFloat]
        let leads: [CGFloat]
        let joins: [CGFloat]
        let ranks: [MathLineBreaking.Rank]
        let leftOverhang: CGFloat
        let rightOverhang: CGFloat
    }

    /// `latex`'s pieces at `fontSize` and its atoms (both kept), or nil when
    /// it cannot break.
    static func breakAnalysis(_ latex: String, fontSize: CGFloat) -> BreakAnalysis? {
        guard let pieces = pieces(latex, fontSize: fontSize), let list = breakable(latex) else { return nil }
        return BreakAnalysis(list: list, widths: pieces.widths, leads: pieces.leads, joins: pieces.joins,
                             ranks: pieces.ranks, leftOverhang: pieces.leftOverhang,
                             rightOverhang: pieces.rightOverhang)
    }

    /// `latex`'s pieces at `fontSize`, kept in `geometry`.
    private static func pieces(_ latex: String, fontSize: CGFloat) -> Pieces? {
        let key = BreakKey(latex: latex, fontSize: fontSize)
        if let hit = geometry.value(forKey: .pieces(key)) as? PiecesEntry { return hit.pieces }
        let made = analyse(latex, fontSize: fontSize)
        keep(PiecesEntry(pieces: made), geometry: .pieces(key), cost: entryOverhead + 32 * (made?.widths.count ?? 0))
        return made
    }

    /// `breakableList(latex)`, kept in `pictures` (a parse, no typeset, when
    /// it was let go).
    private static func breakable(_ latex: String) -> BreakableList? {
        if let hit = pictures.value(forKey: .list(latex)) as? ListEntry { return hit.list }
        let made = breakableList(latex)
        keep(ListEntry(list: made), picture: .list(latex),
             cost: entryOverhead + listBytesPerLatexByte * latex.utf8.count)
        return made
    }

    private static func analyse(_ latex: String, fontSize: CGFloat) -> Pieces? {
        guard let list = breakable(latex), !list.breaks.isEmpty else { return nil }
        let font = MathFont.latinModernFont.mtfont(size: fontSize)
        let spaceAfterScript = font.mathTable?.spaceAfterScript ?? 0
        let muUnit = font.mathTable?.muUnit ?? fontSize / 18
        let starts = list.starts
        var widths: [CGFloat] = [], leads: [CGFloat] = [], joins: [CGFloat] = []
        var leftOverhang: CGFloat = 0, rightOverhang: CGFloat = 0
        // What the previous piece's box ends past where the next atom starts.
        var shortfall: CGFloat = 0
        for piece in starts.indices {
            guard let display = line(list.lineList(piece...piece), font: font) else { return nil }
            widths.append(display.width)
            let ink = drawnBox(of: display)
            if piece == 0 { leftOverhang = max(0, -ink.minX) }
            rightOverhang = max(rightOverhang, ink.maxX - display.width)
            leads.append(piece == 0 ? 0 : lead(of: display))
            // The engine advances past a script by its space after scripts:
            // a piece ending in one is that much wider when another follows.
            let before = list.atoms[..<starts[piece]].last { $0.type != .space && $0.type != .style }
            let afterScript = piece > 0 && before.map(endsWithScripts) == true ? spaceAfterScript : 0
            // The engine's box ends at the last atom that draws: the spaces a
            // piece ends with (`\,`, `\quad` before the next operator) are
            // drawn only when another piece follows on its line — they
            // belong to the join (round 10, M1: `a_1 \, + \, a_2 …` was
            // drawn 3.3 pt wider per join than the lines were filled for).
            let spaces = piece > 0 ? trailingSpace(of: list.atoms[starts[piece - 1]..<starts[piece]], muUnit: muUnit) : 0
            // And the engine's box of a glyph is its ink when the ink reaches
            // past its advance (an italic `z`): the next atom starts at the
            // advance, so a following piece starts that much earlier.
            joins.append(afterScript + spaces + (piece > 0 ? shortfall : 0))
            shortfall = advanceEnd(of: display) - display.width
        }
        // ranks[k]: the break before piece k (the first piece has none).
        let ranks = [MathLineBreaking.Rank.relation] + MathLineBreaking.ranks(of: list.breaks, in: list.atoms)
        return Pieces(widths: widths, leads: leads, joins: joins, ranks: ranks,
                      leftOverhang: leftOverhang, rightOverhang: rightOverhang)
    }

    /// Where the atom after `display`'s last would start: its parts' ends,
    /// a glyph run's by its advance (the engine sizes a glyph run by its
    /// ink when the ink reaches further, but advances by the advance).
    static func advanceEnd(of display: MTMathListDisplay) -> CGFloat {
        display.subDisplays.map { part in
            if let glyphs = part as? MTCTLineDisplay, let line = glyphs.line {
                return part.position.x + CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            }
            return part.position.x + part.width
        }.max() ?? 0
    }

    /// The explicit spaces (`MTMathSpace`: `\,` `\;` `\quad` `\!`, in mu)
    /// `atoms` end with, style changes between them skipped, in points.
    static func trailingSpace(of atoms: ArraySlice<MTMathAtom>, muUnit: CGFloat) -> CGFloat {
        var width: CGFloat = 0
        for atom in atoms.reversed() {
            if atom.type == .style { continue }
            guard atom.type == .space, let space = atom as? MTMathSpace else { break }
            width += space.space * muUnit
        }
        return width
    }

    /// Whether the engine lays `atom` out as a base with scripts beside it
    /// (it advances past it by the font's space after scripts): scripts
    /// other than a large operator's limits, or a colour run ending in one.
    static func endsWithScripts(_ atom: MTMathAtom) -> Bool {
        if atom.superScript != nil || atom.subScript != nil { return !((atom as? MTLargeOperator)?.limits ?? false) }
        let inner = (atom as? MTMathColor)?.innerList ?? (atom as? MTMathTextColor)?.innerList
        return inner?.atoms.last { $0.type != .space && $0.type != .style }.map(endsWithScripts) ?? false
    }

    /// The space a continuation line's empty first atom leaves before its
    /// operator: where the first thing it draws starts.
    static func lead(of display: MTMathListDisplay) -> CGFloat {
        display.subDisplays.first?.position.x ?? 0
    }

    /// The lines `latex` is broken into at `wrapWidth` (`chosenLines`), kept
    /// per wrap width in `geometry`; nil: it does not break there.
    private static func brokenChoice(_ natural: CacheKey, latex: String, fontSize: CGFloat, textColor: NSColor,
                                     background: NSColor, wrapWidth: CGFloat,
                                     indent: CGFloat) -> [ClosedRange<Int>]? {
        var key = natural
        key.wrapWidth = wrapWidth
        key.indent = indent
        if let hit = geometry.value(forKey: .choice(key)) as? ChoiceEntry { return hit.lines }
        let lines = chosenLines(latex: latex, fontSize: fontSize, textColor: textColor, background: background,
                                wrapWidth: wrapWidth, indent: indent * fontSize)
        keep(ChoiceEntry(lines: lines), geometry: .choice(key), cost: entryOverhead + 16 * (lines?.count ?? 0))
        return lines
    }

    /// `latex` broken into lines `wrapWidth` wide (`MathLineBreaking`), or
    /// nil when it cannot break there. The stacked box — the ink past the
    /// engine's box, rounded up to a whole point — is no wider than
    /// `wrapWidth`, so a broken formula is drawn at exactly
    /// `BlockLayout.Math.minimumDisplayScale` (round 10, B4: the chain's
    /// lines filled 137.1 of a 137.14 pt wrap and its box rounded up to 138,
    /// so at a 96 pt column it was drawn at 13.91 pt, not 14, and the type
    /// shrank as the column widened from 95). The lines are filled to the
    /// wrap width less what the drawn box adds (`Pieces` overhangs, the
    /// rounding); a layout still wider (a line's width is not exactly its
    /// pieces' sum) is broken again that much narrower, at most
    /// `fitAttempts` times.
    private static func chosenLines(latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor,
                                    wrapWidth: CGFloat, indent: CGFloat) -> [ClosedRange<Int>]? {
        guard let pieces = pieces(latex, fontSize: fontSize) else { return nil }
        func lines(_ bound: CGFloat) -> [ClosedRange<Int>]? {
            MathLineBreaking.lines(widths: pieces.widths, leads: pieces.leads, joins: pieces.joins,
                                   ranks: pieces.ranks, wrapWidth: bound, indent: indent)
        }
        func size(_ lines: [ClosedRange<Int>]) -> CGSize? {
            stackSize(lines, latex: latex, fontSize: fontSize, textColor: textColor, background: background,
                      indent: indent)?.size
        }
        var bound = wrapWidth.rounded(.down) - pieces.leftOverhang - pieces.rightOverhang
        var made: [ClosedRange<Int>]?
        for _ in 0..<fitAttempts {
            guard let chosen = lines(bound), chosen != made, let stacked = size(chosen) else { break }
            made = chosen
            guard stacked.width > wrapWidth else { break }
            bound -= stacked.width - wrapWidth
        }
        if let made { return made }
        // A piece wider than the room the overhangs leave: the lines at the wrap width.
        guard let chosen = lines(wrapWidth), size(chosen) != nil else { return nil }
        return chosen
    }

    /// `lines` stacked (`stackPicture`): its size and line count, kept in
    /// `geometry` by the LINES (which pieces go on which line), so a width
    /// change that keeps a formula's lines typesets nothing — every width
    /// while one piece is wider than a line (B2: the lines are filled to that
    /// piece, whatever the column), and the buckets where a formula's lines
    /// stay the same (round 10, M2: B2 re-stacked the same lines at every
    /// bucket). nil: the lines do not typeset.
    private static func stackSize(_ lines: [ClosedRange<Int>], latex: String, fontSize: CGFloat,
                                  textColor: NSColor, background: NSColor,
                                  indent: CGFloat) -> (size: CGSize, lineCount: Int)? {
        let key = StackKey(latex: latex, fontSize: fontSize, textColor: CacheKey.components(textColor),
                           background: CacheKey.components(background), indent: indent, lines: lines)
        if let hit = geometry.value(forKey: .stack(key)) as? StackSizeEntry {
            return hit.size.map { ($0, hit.lineCount) }
        }
        let made = stackPicture(lines, latex: latex, fontSize: fontSize, textColor: textColor,
                                background: background, indent: indent)
        // Kept again when only the picture was.
        keep(StackSizeEntry(size: made?.size, lineCount: made?.lineCount ?? 0), geometry: .stack(key),
             cost: entryOverhead + 16 * lines.count)
        return made.map { ($0.size, $0.lineCount) }
    }

    /// `lines` each typeset and stacked (`stack`), kept in `pictures` by the
    /// lines, their size in `geometry`.
    private static func stackPicture(_ lines: [ClosedRange<Int>], latex: String, fontSize: CGFloat,
                                     textColor: NSColor, background: NSColor, indent: CGFloat) -> Typeset? {
        let key = StackKey(latex: latex, fontSize: fontSize, textColor: CacheKey.components(textColor),
                           background: CacheKey.components(background), indent: indent, lines: lines)
        if let hit = pictures.value(forKey: .stack(key)) as? CacheEntry { return hit.typeset }
        let made = breakable(latex).flatMap { list in
            stack(lines, of: list, list: parse(latex) ?? MTMathList(), fontSize: fontSize, textColor: textColor,
                  background: background, indent: indent)
        }
        keep(CacheEntry(typeset: made), picture: .stack(key), cost: estimatedBytes(of: made))
        keep(StackSizeEntry(size: made?.size, lineCount: made?.lineCount ?? 0), geometry: .stack(key),
             cost: entryOverhead + 16 * lines.count)
        return made
    }

    private struct StackKey: Hashable {
        let latex: String
        let fontSize: CGFloat
        let textColor: [CGFloat]
        let background: [CGFloat]
        let indent: CGFloat
        let lines: [ClosedRange<Int>]
    }

    /// How many times `chosenLines` breaks a formula narrower when its box
    /// came out wider than the wrap width.
    static let fitAttempts = 3

    /// `lines` (ranges of `breakable`'s pieces) each typeset and stacked into
    /// one placed display (`list`: the formula's parse, as a layout on one
    /// line holds it).
    private static func stack(_ lines: [ClosedRange<Int>], of breakable: BreakableList, list: MTMathList,
                              fontSize: CGFloat, textColor: NSColor, background: NSColor,
                              indent: CGFloat) -> Typeset? {
        let font = MathFont.latinModernFont.mtfont(size: fontSize)
        // Each line typeset by the engine, stacked from the top: baselines
        // `brokenLineSpacing` apart, more when the ink of two lines would come
        // closer than `brokenLineGap` (the limits of a sum).
        var displays: [MTMathListDisplay] = []
        var baseline: CGFloat = 0
        var depthAbove: CGFloat = 0
        for (number, pieces) in lines.enumerated() {
            guard let display = line(breakable.lineList(pieces), font: font) else { return nil }
            let ink = drawnBox(of: display)
            if number > 0 {
                baseline -= max(BlockLayout.Math.brokenLineSpacing * fontSize,
                                depthAbove + BlockLayout.Math.brokenLineGap * fontSize + max(ink.maxY, display.ascent))
            }
            // A continuation line's operator at the indent: the space before
            // it (its empty first atom's) is not drawn.
            display.position = CGPoint(x: number == 0 ? 0 : indent - lead(of: display), y: baseline)
            depthAbove = max(-ink.minY, display.descent)
            displays.append(display)
        }
        let stacked = MTMathListDisplay(withDisplays: displays, range: NSMakeRange(0, breakable.atoms.count))
        var made = placed(stacked, list: list, fontSize: fontSize, textColor: textColor, background: background,
                          textAlignment: .left)
        made.lineCount = displays.count
        return made
    }

    /// `list` typeset as one display-style line (a work counter in tests).
    static func line(_ list: MTMathList, font: MTFont?) -> MTMathListDisplay? {
        #if DEBUG
        typesetsForTesting += 1
        #endif
        return MTTypesetter.createLineForMathList(list, font: font, style: .display)
    }

    // MARK: Nothing drawn outside the image

    /// The rectangle a formula draws in, relative to its origin (baseline
    /// left): the engine's own box (`width`, `ascent`, `descent`, what
    /// `MathImage` makes its image of), grown on any side where something
    /// draws outside it. The engine leaves out two things: the degree of a
    /// root over a short radicand (`\sqrt[3]{x}`: the 3 rose 4 pt above the
    /// box and was cut off), and a stretchy arrow wider than what it is over
    /// (`\overrightarrow{x}`: both ends cut). Both also in 1.16. A formula
    /// drawn inside its box keeps exactly MathImage's box (growth under
    /// 0.01 pt is ignored: it would only round the image up by a point).
    static func drawnBox(of display: MTDisplay) -> CGRect {
        let engine = CGRect(x: 0, y: -display.descent, width: display.width, height: display.ascent + display.descent)
        let ink = inkBounds(of: display, in: CGPoint(x: -display.position.x, y: -display.position.y))
        guard !ink.isNull else { return engine }
        let tolerance: CGFloat = 0.01
        let minX = ink.minX < engine.minX - tolerance ? ink.minX : engine.minX
        let minY = ink.minY < engine.minY - tolerance ? ink.minY : engine.minY
        let maxX = ink.maxX > engine.maxX + tolerance ? ink.maxX : engine.maxX
        let maxY = ink.maxY > engine.maxY + tolerance ? ink.maxY : engine.maxY
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    /// Where `display` draws, in the coordinates its parent draws in, moved
    /// by `offset` — each class as its `draw` places itself and its parts.
    /// Glyphs by their outlines; rules, frames and backgrounds by the box
    /// they are drawn in. `CGRect.null` when it draws nothing.
    private static func inkBounds(of display: MTDisplay, in offset: CGPoint) -> CGRect {
        let at = CGPoint(x: offset.x + display.position.x, y: offset.y + display.position.y)
        let box = CGRect(x: at.x, y: at.y - display.descent, width: display.width, height: display.ascent + display.descent)
        var ink = display.localBackgroundColor != nil ? box : CGRect.null
        switch display {
        case let line as MTCTLineDisplay:
            let glyphs = CTLineGetBoundsWithOptions(line.line, .useGlyphPathBounds)
            if !glyphs.isEmpty { ink = ink.union(glyphs.offsetBy(dx: at.x, dy: at.y)) }
        case let list as MTMathListDisplay:
            // Its parts are placed relative to the list.
            for part in list.subDisplays { ink = ink.union(inkBounds(of: part, in: at)) }
        case let glyph as MTGlyphDisplay:
            if let font = glyph.font, var code = glyph.glyph {
                var outline = CGRect.zero
                CTFontGetBoundingRectsForGlyphs(font.ctFont, .horizontal, &code, &outline, 1)
                if !outline.isEmpty {
                    let scaled = CGRect(x: outline.minX * glyph.scaleX, y: outline.minY,
                                        width: outline.width * glyph.scaleX, height: outline.height)
                    ink = ink.union(scaled.offsetBy(dx: at.x, dy: at.y - glyph.shiftDown))
                }
            }
        case let construction as MTGlyphConstructionDisplay:
            if let font = construction.font {
                for (index, var code) in construction.glyphs.prefix(construction.numGlyphs).enumerated() {
                    var outline = CGRect.zero
                    CTFontGetBoundingRectsForGlyphs(font.ctFont, .horizontal, &code, &outline, 1)
                    let place = construction.positions[index]
                    if !outline.isEmpty {
                        ink = ink.union(outline.offsetBy(dx: at.x + place.x, dy: at.y - construction.shiftDown + place.y))
                    }
                }
            }
        case let accent as MTAccentDisplay:
            // The accent glyph is placed relative to the accent display.
            ink = ink.union(box)
            if let accentee = accent.accentee { ink = ink.union(inkBounds(of: accentee, in: offset)) }
            if let mark = accent.accent { ink = ink.union(inkBounds(of: mark, in: at)) }
        case let stretched as MTStretchedGlyphDisplay:
            // Drawn across its width at `glyphShiftUp`, as tall as the glyph.
            var code = stretched.glyph
            var outline = CGRect.zero
            CTFontGetBoundingRectsForGlyphs(stretched.font.ctFont, .horizontal, &code, &outline, 1)
            ink = ink.union(box)
            if !outline.isEmpty {
                ink = ink.union(CGRect(x: at.x, y: at.y + stretched.glyphShiftUp + outline.minY,
                                       width: stretched.width, height: outline.height))
            }
            if let inner = stretched.inner { ink = ink.union(inkBounds(of: inner, in: offset)) }
        default:
            // Fractions, radicals, limits, over/underlines, frames: their
            // rules and signs lie in their box; their parts are placed in
            // the parent's coordinates.
            ink = ink.union(box)
            for part in children(of: display) { ink = ink.union(inkBounds(of: part, in: offset)) }
        }
        return ink
    }

    // MARK: The colour rule on the display tree

    /// Every colour an author wrote in the tree under `root`, as
    /// `MathColorRule.drawnColor` draws it. Must run BEFORE `root.textColor`
    /// is set: that setter hands the local colours down.
    ///
    /// It follows the engine's own hand-down: a display's `localTextColor`
    /// counts only when its parent is a list (`MTMathListDisplay.textColor`);
    /// every other parent gives its children its own colour. A
    /// `localBackgroundColor` (a `\colorbox`) is what everything inside it is
    /// drawn on: an author's colour inherited into a box is judged again,
    /// as WRITTEN, against the box; the formula's own colour there is
    /// `MathColorRule.formulaInk`. The box itself is never changed.
    static func applyColorRule(to root: MTMathListDisplay, textColor: NSColor, background: NSColor) {
        visit(root, written: nil, on: background, textColor: textColor, parentIsList: false)
    }

    /// `written`: the author's colour this display inherits, as written
    /// (nil: the formula's own colour).
    private static func visit(_ display: MTDisplay, written inherited: NSColor?, on background: NSColor,
                              textColor: NSColor, parentIsList: Bool) {
        let under = display.localBackgroundColor ?? background
        var written = inherited
        if parentIsList {
            if let own = display.localTextColor {
                written = own
                let color = MathColorRule.drawnColor(own, on: under, textColor: textColor)
                if color !== own { display.localTextColor = color }
            } else if display.localBackgroundColor != nil {
                // Text on an author's box with no colour of its own.
                if let written {
                    display.localTextColor = MathColorRule.drawnColor(written, on: under, textColor: textColor)
                } else {
                    let ink = MathColorRule.formulaInk(textColor, on: under)
                    if ink !== textColor { display.localTextColor = ink }
                }
            }
        }
        let isList = display is MTMathListDisplay
        for child in children(of: display) {
            visit(child, written: written, on: under, textColor: textColor, parentIsList: isList)
        }
    }

    /// The displays `display` draws inside itself, per display class of the
    /// engine (dc079d8). The engine has no enum of display kinds, so
    /// `MathEngineTests.testEveryDisplayClassIsKnownToTheColourRule` lists
    /// the engine's display classes at run time and fails on one that is not
    /// in `displayClasses`.
    static func children(of display: MTDisplay) -> [MTDisplay] {
        func present(_ parts: MTDisplay?...) -> [MTDisplay] { parts.compactMap { $0 } }
        switch display {
        case let list as MTMathListDisplay: return list.subDisplays
        case let fraction as MTFractionDisplay: return present(fraction.numerator, fraction.denominator)
        case let radical as MTRadicalDisplay: return present(radical.radicand, radical.degree)
        case let limits as MTLargeOpLimitsDisplay: return present(limits.nucleus, limits.upperLimit, limits.lowerLimit)
        case let line as MTLineDisplay: return present(line.inner)
        case let accent as MTAccentDisplay: return present(accent.accentee, accent.accent)
        case let box as MTBoxDisplay: return present(box.inner)
        case let stretched as MTStretchedGlyphDisplay: return present(stretched.inner)
        default:
            // Leaves: a run of glyphs (MTCTLineDisplay), one glyph or a glyph
            // construction (delimiters, big operators, the radical sign).
            return []
        }
    }

    /// Every display class `children(of:)` decides, leaves included.
    static let displayClasses: [MTDisplay.Type] = [
        MTDisplay.self, MTDisplayDS.self,
        MTMathListDisplay.self, MTFractionDisplay.self, MTRadicalDisplay.self, MTLargeOpLimitsDisplay.self,
        MTLineDisplay.self, MTAccentDisplay.self, MTBoxDisplay.self, MTStretchedGlyphDisplay.self,
        MTCTLineDisplay.self, MTGlyphDisplay.self, MTGlyphConstructionDisplay.self,
    ]
}

// MARK: - The `$$` block's formula on screen

/// What a `$$` row shows (`MathBlockView`): the formula's layout in the
/// column its row was MEASURED for (`columnWidth`, handed in by the row as
/// data: the measurer's `contentWidth`), typeset ONCE per formula, colour,
/// zoom and wrap-width bucket, and drawn at the scale of the box
/// `MathFormula.displayBlock` gives it — the measurer's own
/// (`MathRendering.displayBox`): a formula on one line scaled down when the
/// column is narrower, a broken one at `minimumDisplayScale`. Vector at
/// every scale: `draw` draws the display tree itself into the view's
/// context under a scale transform, nothing is rasterised before the scale,
/// so it is as sharp on Retina at 60 % as at 100 %.
///
/// Why the column is data and never read back from the view's width
/// (round 10, found in the window): SwiftUI rounds the view's frame to the
/// pixel grid (a box of 251.3 pt became 252 pt), and a broken formula's box
/// is narrower than its column, so a width does not identify a column: the
/// view laid out another column's lines (five instead of four) and drew
/// them scaled to its frame — larger type than measured, cut by the next
/// block. Now the row's column decides the layout and `displayScale` the
/// scale; the frame only places the drawing (centred).
///
/// Until 1.17 this was `MTMathUILabel`, which typesets again at its frame's
/// width on every layout: the measured row (typeset at width 0) and the drawn
/// formula could differ, and it could not apply `MathColorRule`.
final class MathFormulaView: NSView {
    /// The formula on one line (nil: nothing to draw).
    private(set) var typeset: MathFormula.Typeset?
    private var shown: (latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor)?
    /// The column the row was measured for (0: not laid out yet, the
    /// formula at its natural size).
    private(set) var columnWidth: CGFloat = 0

    /// Typesets only when the formula changed (a SwiftUI update of the row
    /// calls this with the same values); a new column only lays out again
    /// (from the caches) and redraws.
    func show(_ latex: String, fontSize: CGFloat, textColor: NSColor, background: NSColor, columnWidth: CGFloat) {
        let sameFormula = shown.map { $0.latex == latex && $0.fontSize == fontSize
            && Self.same($0.textColor, textColor) && Self.same($0.background, background) } ?? false
        if sameFormula, columnWidth == self.columnWidth { return }
        if !sameFormula {
            shown = (latex, fontSize, textColor, background)
            // The measurer's very formula (`MathRendering.displayFormula`).
            typeset = MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: textColor, background: background)
        }
        self.columnWidth = columnWidth
        invalidateIntrinsicContentSize()
        needsDisplay = true
    }

    /// The formula's natural size on one line.
    var naturalSize: CGSize { typeset?.size ?? .zero }

    /// The layout of this formula in a column `columnWidth` wide (the
    /// measurer's very layout; a pure query).
    func layout(inColumn columnWidth: CGFloat) -> MathFormula.Typeset? {
        guard let shown else { return nil }
        return MathFormula.displayLayout(shown.latex, fontSize: shown.fontSize, textColor: shown.textColor,
                                         background: shown.background, columnWidth: columnWidth)
    }

    /// The box of this formula in a column `columnWidth` wide
    /// (`MathFormula.displayBox`, the measurer's box; a pure query).
    func size(inColumn columnWidth: CGFloat) -> CGSize {
        guard let shown else { return .zero }
        return MathFormula.displayBox(shown.latex, fontSize: shown.fontSize, textColor: shown.textColor,
                                      background: shown.background, columnWidth: columnWidth)?.size ?? .zero
    }

    /// What the view draws: the layout of `columnWidth`, its box and the
    /// scale (`BlockLayout.Math.displayScale`, the one rule).
    var drawn: (layout: MathFormula.Typeset, box: CGRect, scale: CGFloat)? {
        guard let shown, let block = MathFormula.displayBlock(shown.latex, fontSize: shown.fontSize,
                                                              textColor: shown.textColor, background: shown.background,
                                                              columnWidth: columnWidth) else { return nil }
        let scale = BlockLayout.Math.displayScale(formulaWidth: block.layout.size.width,
                                                  isBroken: block.layout.lineCount > 1, columnWidth: columnWidth)
        return (block.layout, block.box, scale)
    }

    /// The view's size: the measured box in its row's column.
    var boxSize: CGSize { size(inColumn: columnWidth) }

    override var intrinsicContentSize: NSSize { boxSize }

    #if DEBUG
    /// Tests: what the last `draw` drew (lines, scale) — the drawing itself,
    /// not the rule it should follow.
    private(set) var lastDrawForTesting: (lineCount: Int, scale: CGFloat)?
    #endif

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        // The measured layout at the measured scale, centred in the frame
        // (which SwiftUI may have rounded to the pixel grid).
        guard let drawn, drawn.layout.size.width > 0,
              let context = NSGraphicsContext.current?.cgContext else { return }
        let layout = drawn.layout, scale = drawn.scale
        context.saveGState()
        context.translateBy(x: (bounds.width - layout.size.width * scale) / 2,
                            y: (bounds.height - layout.size.height * scale) / 2)
        context.scaleBy(x: scale, y: scale)
        MathFormula.drawUpright(layout.display, in: context)
        context.restoreGState()
        #if DEBUG
        lastDrawForTesting = (layout.lineCount, scale)
        #endif
    }

    // MARK: Accessibility

    /// A formula reads as an image labelled with its LaTeX source, so
    /// VoiceOver and accessibility dumps can tell what it is (the copy of a
    /// `$$` block writes the same source).
    override func isAccessibilityElement() -> Bool { shown != nil }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { shown?.latex }

    private static func same(_ a: NSColor, _ b: NSColor) -> Bool {
        a == b || (a.usingColorSpace(.sRGB).map { $0 == b.usingColorSpace(.sRGB) } ?? false)
    }
}

// MARK: - Math Engine Seam

extension MathRendering {
    /// The production math engine (vendored SwiftMath) behind the
    /// measurer's seam: every closure goes through `MathFormula.render`, so
    /// the colour rule holds on every path and the `$$` view draws the very
    /// image its row was measured from. Lives here rather than in
    /// `BlockHeightMeasurer.swift`, so that file stays free of the engine.
    ///
    /// `displayBox` is that formula's box in the column
    /// (`MathFormula.displayBox`: its layout's size, one line or broken past
    /// the one-line floor, scaled by `BlockLayout.Math.displayFrame`; from
    /// the geometry cache, no picture),
    /// `displayHeight` its natural height: what `MathBlockView` draws.
    static let swiftMath = MathRendering(
        inlineImage: { latex, theme, fontSize in
            inlineFormula(latex, fontSize: fontSize, color: NSColor(theme.textColor), ground: MathGround.page(theme))
        },
        displayHeight: { latex, theme, fontScale in
            displayFormula(latex, fontSize: BlockLayout.Math.fontSize * fontScale, theme: theme)?.image.size.height ?? 0
        },
        // What leaves a `$$` block with nothing to draw: a parse error, a
        // formula that parses to nothing, or one the typesetter declines
        // (`MathInk.typesetsToSomething`). No bitmap, so the check costs a
        // fraction of the `displayHeight` call that follows for the same row.
        typesets: { latex in MathInk.typesetsToSomething(latex) },
        // A formula that is link text, in the link's colour (v1.16), or one
        // not on the page (a header band, an alert: v1.17).
        inlineImageInColor: { latex, theme, fontSize, color, ground in
            inlineFormula(latex, fontSize: fontSize, color: color, ground: ground)
        },
        displayBox: { latex, theme, fontScale, columnWidth in
            MathFormula.displayBox(latex, fontSize: BlockLayout.Math.fontSize * fontScale,
                                   textColor: NSColor(theme.textColor), background: MathGround.page(theme),
                                   columnWidth: columnWidth)?.size ?? .zero
        },
        // A display formula on its own line in text — a quote's, an alert's,
        // a footnote's (v1.17, T5c): the `$$` block's layout at the line's
        // width, from the same caches (keyed by ink and ground), in the
        // text's ink (a note's) on the text's ground; nothing drawn → nil
        // (the text shows the LaTeX instead).
        displayInText: { latex, theme, fontSize, ink, ground in
            displayInText(latex, fontSize: fontSize, textColor: ink ?? NSColor(theme.textColor), ground: ground)
        }
    )

    /// One display formula on its own line in text (`DisplayMathAttachment`):
    /// its natural size, its box on a line of any width and its drawing
    /// there — the `$$` block's rule (`MathFormula.displayBox` /
    /// `displayBlock`, `BlockLayout.Math.displayScale`), drawn as
    /// `MathFormulaView` draws it. nil when nothing would be drawn (a parse
    /// error, a formula that typesets to nothing).
    static func displayInText(_ latex: String, fontSize: CGFloat, textColor: NSColor,
                              ground: NSColor) -> DisplayInText? {
        guard let natural = MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: textColor,
                                                      background: ground),
              natural.size.width > 0, natural.size.height > 0, MathInk.draws(natural.list) else { return nil }
        return DisplayInText(
            naturalSize: natural.size,
            box: { width in
                MathFormula.displayBox(latex, fontSize: fontSize, textColor: textColor, background: ground,
                                       columnWidth: width)?.size ?? natural.size
            },
            draw: { width, rect, context in
                guard let block = MathFormula.displayBlock(latex, fontSize: fontSize, textColor: textColor,
                                                           background: ground, columnWidth: width) else { return }
                let layout = block.layout
                let scale = BlockLayout.Math.displayScale(formulaWidth: layout.size.width,
                                                          isBroken: layout.lineCount > 1, columnWidth: width)
                context.saveGState()
                context.translateBy(x: rect.minX + (rect.width - layout.size.width * scale) / 2,
                                    y: rect.minY + (rect.height - layout.size.height * scale) / 2)
                context.scaleBy(x: scale, y: scale)
                MathFormula.drawUpright(layout.display, in: context)
                context.restoreGState()
            })
    }

    /// One display formula (display style, centred) in the theme's text
    /// colour on `ground` (nil: the page, `MathGround`).
    static func displayFormula(_ latex: String, fontSize: CGFloat, theme: MarkdownTheme,
                               ground: NSColor? = nil) -> MathFormula.Rendered? {
        MathFormula.cachedDisplay(latex, fontSize: fontSize, textColor: NSColor(theme.textColor),
                                  background: ground ?? MathGround.page(theme)).map(MathFormula.rendered)
    }

    /// One inline formula, text style, in `color` on `ground`; nil when
    /// nothing is drawn (an empty or spacing-only `$…$`, an accent over
    /// nothing: the italic literal, like a formula that fails).
    private static func inlineFormula(_ latex: String, fontSize: CGFloat, color: NSColor,
                                      ground: NSColor) -> NSImage? {
        guard let rendered = MathFormula.render(latex, fontSize: fontSize, textColor: color, background: ground,
                                                labelMode: .text, textAlignment: .left),
              MathInk.drawsSomething(latex, image: rendered.image) else { return nil }
        return rendered.image
    }
}
