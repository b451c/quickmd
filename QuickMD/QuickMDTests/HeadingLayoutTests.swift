import XCTest
import SwiftUI
import AppKit

/// v1.11 S-D7: heading titles moved from SwiftUI `Text` (in a
/// `.firstTextBaseline` HStack with the copy button) to an NSTextView with the
/// button as an overlay. These tests pin that the move is invisible:
/// the same string and attributes, the same first-baseline alignment of the
/// button, and the same row height as the old SwiftUI heading.
///
/// The views themselves are not compiled into the test bundle, so the old
/// heading is rebuilt here from its pre-v1.11 body, and the new one from the
/// pieces `HeadingBlockView` composes: `BlockTextConverter` (the string),
/// `BlockHeightMeasurer.exactHeight` (the NSTextView's height — its parity with
/// `SelfSizingTextView` is pinned by `BlockHeightMeasurerTests`) and
/// `BlockLayout.Heading.titleGeometry` (the insets and the floor).
final class HeadingLayoutTests: XCTestCase {

    private typealias Metrics = BlockLayout.Heading

    private let levelSizes: [CGFloat] = [32, 26, 22, 18, 16, 14]

    private static let longTitle = String(repeating: "Wrapping heading words ", count: 8)
        .trimmingCharacters(in: .whitespaces)

    private func hostedHeight<V: View>(_ view: V) -> CGFloat {
        NSHostingView(rootView: view).fittingSize.height
    }

    /// The heading's copy button, built exactly as `HeadingBlockView` builds it.
    private var copyButton: some View {
        Button {} label: {
            Image(systemName: "doc.on.doc")
                .font(.system(size: Metrics.copyButtonIconFontSize))
                .foregroundColor(.secondary.opacity(0.7))
                .padding(Metrics.copyButtonIconPadding)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(0)
    }

    /// The pre-v1.11 `HeadingBlockView` body, at a fixed column width.
    private func oldHeadingHeight(_ attributed: AttributedString, width: CGFloat) -> CGFloat {
        hostedHeight(
            HStack(alignment: .firstTextBaseline, spacing: Metrics.copyButtonSpacing) {
                Text(attributed)
                copyButton
            }
            .frame(width: width)
            .fixedSize(horizontal: false, vertical: true)
        )
    }

    /// The v1.11 `HeadingBlockView` composition around a text view that sizes
    /// itself like `SelfSizingTextView` (TextKit height at the proposed width).
    private func newHeadingHeight(_ ns: NSAttributedString, firstFont: NSFont?,
                                  width: CGFloat) -> CGFloat {
        let geometry = Metrics.titleGeometry(titleFirstBaseline: Metrics.titleFirstBaseline(font: firstFont))
        return hostedHeight(
            TextKitHeightView(attributed: ns)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, Metrics.copyButtonReservedWidth)
                .padding(.top, geometry.titleTopInset)
                .frame(minHeight: geometry.minimumHeight, alignment: .top)
                .overlay(alignment: .topTrailing) {
                    copyButton.padding(.top, geometry.buttonTopInset)
                }
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
        )
    }

    private func headingString(_ title: String, level: Int, theme: MarkdownTheme,
                               fontScale: CGFloat) -> (AttributedString, NSAttributedString) {
        let rendered = MarkdownRenderer(theme: theme, fontScale: fontScale).renderHeader(title, level: level)
        let ns = BlockTextConverter.makeNSAttributedString(from: rendered, hasInlineMath: false,
                                                           theme: theme, fontScale: fontScale,
                                                           math: .none)
        return (rendered, ns)
    }

    // MARK: - String

    /// The title view shows — and the selection copies — `renderHeader`'s
    /// output converted for AppKit: same characters, bold everywhere, the
    /// heading font on the text, a colour on every character, links kept,
    /// `$…$` literal. Since 1.15 (policy B, `emphasisKeepsContentLook`) a
    /// code span stays monospaced at 13/14 of the heading size and italic
    /// stays italic (before, every character had the heading font).
    func testHeadingStringIsRenderHeaderConvertedForAppKit() {
        let titles = ["Plain title", "Title with **bold** and *italic*", "Title with `code`",
                      "See [the docs](https://example.com/docs)", "Energy $E = mc^2$ literal"]
        for dark in [false, true] {
            let theme = MarkdownTheme.cached(for: dark ? .dark : .light)
            for scale in [1.0, 1.5] as [CGFloat] {
                for level in 1...6 {
                    for title in titles {
                        let (rendered, ns) = headingString(title, level: level, theme: theme, fontScale: scale)
                        let context = "H\(level) @\(scale) dark=\(dark) '\(title)'"
                        // The font the view aligns the copy button to.
                        let headerFont = MarkdownRenderer(theme: theme, fontScale: scale)
                            .headerAppKitFont(level: level)
                        let direct = try? NSAttributedString(rendered, including: \.appKit)
                        XCTAssertEqual(ns, direct, context)
                        XCTAssertEqual(ns.string, String(rendered.characters), context)
                        XCTAssertGreaterThan(ns.length, 0, context)

                        let expectedSize = levelSizes[level - 1] * scale
                        for index in 0..<ns.length {
                            guard let font = ns.attribute(.font, at: index, effectiveRange: nil) as? NSFont else {
                                XCTFail("\(context): no font at \(index)")
                                break
                            }
                            let isCode = ns.attribute(.backgroundColor, at: index, effectiveRange: nil) != nil
                            let traits = font.fontDescriptor.symbolicTraits
                            XCTAssertEqual(font.pointSize, expectedSize * (isCode ? 13.0 / 14.0 : 1), accuracy: 0.01, context)
                            XCTAssertEqual(traits.contains(.monoSpace), isCode, "\(context): face at \(index)")
                            if !isCode && !traits.contains(.italic) {
                                XCTAssertEqual(font, headerFont, "\(context): font at \(index)")
                            }
                            XCTAssertTrue(traits.contains(.bold), context)
                            XCTAssertNotNil(ns.attribute(.foregroundColor, at: index, effectiveRange: nil),
                                            "\(context): no AppKit colour at \(index)")
                            XCTAssertNil(ns.attribute(.attachment, at: index, effectiveRange: nil), context)
                        }
                        if title.contains("](") {
                            var hasLink = false
                            ns.enumerateAttribute(.link, in: NSRange(location: 0, length: ns.length)) { value, _, _ in
                                if value != nil { hasLink = true }
                            }
                            XCTAssertTrue(hasLink, "\(context): link lost in conversion")
                        }
                        if title.contains("$") {
                            XCTAssertTrue(ns.string.contains("$E = mc^2$"), context)
                        }
                    }
                }
            }
        }
    }

    // MARK: - Geometry

    /// `copyButtonBaselineOffset` is the real button's first baseline: hosted
    /// next to a 100 pt baseline-less view on a shared first baseline, the
    /// union is `100 + (height − baseline)`.
    func testCopyButtonBaselineMatchesTheRealButton() {
        let union = hostedHeight(
            HStack(alignment: .firstTextBaseline, spacing: 0) {
                Color.clear.frame(width: 1, height: 100)
                copyButton
            }
        )
        let buttonHeight = hostedHeight(copyButton)
        XCTAssertEqual(buttonHeight, Metrics.copyButtonHeight, accuracy: 1)
        XCTAssertEqual(100 + buttonHeight - union, Metrics.copyButtonBaselineOffset, accuracy: 0.5)
    }

    /// `titleFirstBaseline(font:)` is where TextKit really puts the first
    /// baseline of a heading's text view, for every level, zoom step and a
    /// few families (the button aligns to it).
    func testTitleFirstBaselineIsTextKitsFirstLineBaseline() {
        for family in [nil, "Georgia", "Helvetica Neue", "Avenir Next"] as [String?] {
            let fonts = DocumentFonts(body: family, code: nil)
            for scale in [0.8, 1.0, 1.25, 1.5, 2.0] as [CGFloat] {
                for size in levelSizes {
                    var attributed = AttributedString(Self.longTitle)
                    attributed.setDualFont(size: size * scale, bold: true, fonts: fonts)
                    let ns = BlockTextConverter.makeNSAttributedString(
                        from: attributed, hasInlineMath: false,
                        theme: MarkdownTheme.cached(for: .light), fontScale: scale, math: .none)
                    let storage = NSTextStorage(attributedString: ns)
                    let layoutManager = NSLayoutManager()
                    storage.addLayoutManager(layoutManager)
                    let container = NSTextContainer(size: NSSize(width: 300, height: CGFloat.greatestFiniteMagnitude))
                    container.lineFragmentPadding = 0
                    layoutManager.addTextContainer(container)
                    layoutManager.ensureLayout(for: container)
                    let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                    let laidOut = fragment.minY + layoutManager.location(forGlyphAt: 0).y
                    let font = fonts.appKit(size: size * scale, weight: .bold)
                    XCTAssertEqual(Metrics.titleFirstBaseline(font: font), laidOut,
                                   accuracy: 0.01, "\(family ?? "system") \(size)pt @\(scale)")
                }
            }
        }
    }

    /// Since 1.15 a title's code span is monospaced at 13/14 of the heading
    /// size, so the copy button aligns to the baseline of the fonts the title
    /// is really set in (`titleFirstBaseline(of:headerFont:)`): it equals
    /// TextKit's laid-out first baseline for code-only, mixed and plain
    /// titles, and a plain title gives exactly the heading font's value as
    /// before (review 2, N2).
    func testTitleFirstBaselineFollowsTheFontsOfTheTitle() {
        let theme = MarkdownTheme.cached(for: .light)
        for scale in [1.0, 1.5] as [CGFloat] {
            let renderer = MarkdownRenderer(theme: theme, fontScale: scale)
            for level in [1, 3, 6] {
                let headerFont = renderer.headerAppKitFont(level: level)
                for title in ["`make`", "Use `make` now", "Plain title", "*Italic* and `code`"] {
                    let attributed = renderer.renderHeader(title, level: level)
                    let ns = BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: false,
                                                                       theme: theme, fontScale: scale, math: .none)
                    let storage = NSTextStorage(attributedString: ns)
                    let layoutManager = NSLayoutManager()
                    storage.addLayoutManager(layoutManager)
                    let container = NSTextContainer(size: NSSize(width: 2000, height: CGFloat.greatestFiniteMagnitude))
                    container.lineFragmentPadding = 0
                    layoutManager.addTextContainer(container)
                    layoutManager.ensureLayout(for: container)
                    let fragment = layoutManager.lineFragmentRect(forGlyphAt: 0, effectiveRange: nil)
                    let laidOut = fragment.minY + layoutManager.location(forGlyphAt: 0).y
                    let computed = Metrics.titleFirstBaseline(of: attributed, headerFont: headerFont)
                    XCTAssertEqual(computed, laidOut, accuracy: 0.01, "H\(level) @\(scale) \(title)")
                    if title == "Plain title" {
                        XCTAssertEqual(computed, Metrics.titleFirstBaseline(font: headerFont), "unchanged")
                    }
                }
                XCTAssertLessThan(Metrics.titleFirstBaseline(of: renderer.renderHeader("`make`", level: level),
                                                             headerFont: headerFont),
                                  Metrics.titleFirstBaseline(font: headerFont), "a code-only title sits higher")
            }
        }
    }

    func testTitleGeometryReproducesTheBaselineUnion() {
        let b = Metrics.copyButtonBaselineOffset
        // Large title: the button moves down, the title stays at the top.
        let large = Metrics.titleGeometry(titleFirstBaseline: b + 15)
        XCTAssertEqual(large, .init(titleTopInset: 0, buttonTopInset: 15,
                                    minimumHeight: 15 + Metrics.copyButtonHeight))
        // Small title: the title moves down, the button stays at the top.
        let small = Metrics.titleGeometry(titleFirstBaseline: b - 2)
        XCTAssertEqual(small, .init(titleTopInset: 2, buttonTopInset: 0,
                                    minimumHeight: Metrics.copyButtonHeight))
        // No title font: no insets at all.
        XCTAssertEqual(Metrics.titleGeometry(titleFirstBaseline: Metrics.titleFirstBaseline(font: nil)),
                       .init(titleTopInset: 0, buttonTopInset: 0, minimumHeight: Metrics.copyButtonHeight))
    }

    // MARK: - Row height: new NSTextView heading vs old SwiftUI heading

    /// The `.reported` heading row must not change height with the move.
    ///
    /// Single-line titles (the common case, and the only case where the
    /// copy button decides the height): identical to the point, H1–H6, 100 %
    /// and 150 %, light and dark, at a narrow column, the reading-mode column
    /// and a wide one.
    ///
    /// Wrapping titles: the title is now laid out by TextKit — like every
    /// paragraph — and at a few point sizes of the system font SwiftUI's line
    /// height is 1 pt taller than TextKit's (16 pt = H5 at 100 %, 21 pt = H6
    /// at 150 %; measured: there is no closed form for SwiftUI's rule). Those
    /// rows are therefore up to 1 pt PER LINE shorter than before; everywhere
    /// else they match within 1 pt. The tolerance below is derived per font
    /// from that measured line-height difference, so any other drift fails.
    func testHeadingRowHeightMatchesTheSwiftUIHeading() {
        let widths: [CGFloat] = [260, 720, 1000]
        for dark in [false, true] {
            let theme = MarkdownTheme.cached(for: dark ? .dark : .light)
            for scale in [1.0, 1.5] as [CGFloat] {
                for level in 1...6 {
                    for title in ["Heading", Self.longTitle] {
                        let (rendered, ns) = headingString(title, level: level, theme: theme, fontScale: scale)
                        let font = MarkdownRenderer(theme: theme, fontScale: scale).headerAppKitFont(level: level)
                        for width in widths {
                            let old = oldHeadingHeight(rendered, width: width)
                            let new = newHeadingHeight(ns, firstFont: font, width: width)
                            let textWidth = width - Metrics.copyButtonReservedWidth
                            let lines = lineCount(ns, width: textWidth)
                            let context = "H\(level) @\(scale) dark=\(dark) w=\(width) lines=\(lines): old \(old) new \(new)"
                            if lines == 1 {
                                XCTAssertEqual(new, old, accuracy: 1, context)
                            } else {
                                let perLine = swiftUILineExcess(font)
                                XCTAssertEqual(new, old, accuracy: 1 + perLine * CGFloat(lines), context)
                                XCTAssertLessThanOrEqual(new, old + 1, context)
                            }
                        }
                    }
                }
            }
        }
    }

    // MARK: - Reading Mode: no copy button, same strip

    /// The `HeadingBlockView` composition in a given mode, from the same
    /// `Metrics` decisions the view takes (the view is not compiled here).
    private func modeHeadingHeight(_ ns: NSAttributedString, firstFont: NSFont?, width: CGFloat,
                                   isReadingMode: Bool) -> CGFloat {
        let geometry = Metrics.titleGeometry(titleFirstBaseline: Metrics.titleFirstBaseline(font: firstFont))
        return hostedHeight(
            TextKitHeightView(attributed: ns)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, Metrics.titleTrailingPadding(isReadingMode: isReadingMode))
                .padding(.top, geometry.titleTopInset)
                .frame(minHeight: geometry.minimumHeight, alignment: .top)
                .overlay(alignment: .topTrailing) {
                    if Metrics.showsCopyButton(isReadingMode: isReadingMode) {
                        copyButton.padding(.top, geometry.buttonTopInset)
                    }
                }
                .frame(width: width)
                .fixedSize(horizontal: false, vertical: true)
        )
    }

    /// Reading Mode hides the copy icon but keeps its reserved strip: the
    /// title wraps at the same width, so the heading's height — the view's and
    /// the measurer's — is identical in both modes, and toggling the mode
    /// never re-wraps a heading.
    func testReadingModeHidesTheCopyButtonButKeepsTheHeadingHeight() {
        XCTAssertTrue(Metrics.showsCopyButton(isReadingMode: false))
        XCTAssertFalse(Metrics.showsCopyButton(isReadingMode: true), "no copy icon in Reading Mode")
        XCTAssertEqual(Metrics.titleTrailingPadding(isReadingMode: true), Metrics.copyButtonReservedWidth)
        XCTAssertEqual(Metrics.titleTrailingPadding(isReadingMode: false), Metrics.copyButtonReservedWidth)

        let theme = MarkdownTheme.cached(for: .light)
        let markdown = "# Heading\n## \(Self.longTitle)\n###### \(Self.longTitle)"
        let blocks = MarkdownBlockParser(theme: theme).parse(markdown)
        for width: CGFloat in [260, 720] {
            let measured = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: 1,
                                                       contentWidth: width, math: nil).table.heights
            for (index, block) in blocks.enumerated() {
                guard case .heading(let level, let title, _) = block.content else { return XCTFail("heading") }
                let (_, ns) = headingString(title, level: level, theme: theme, fontScale: 1)
                let font = MarkdownRenderer(theme: theme).headerAppKitFont(level: level)
                let standard = modeHeadingHeight(ns, firstFont: font, width: width, isReadingMode: false)
                let reading = modeHeadingHeight(ns, firstFont: font, width: width, isReadingMode: true)
                XCTAssertEqual(reading, standard, "H\(level) w=\(width): the view's height")
                // The measurer has no mode input: its height is the one row
                // height for both, and it still matches the view.
                XCTAssertEqual(measured[index], standard, accuracy: 1 + 2 * CGFloat(lineCount(ns, width: width)),
                               "H\(level) w=\(width): measurer vs view")
            }
        }
    }

    // MARK: - Copy button: right after the title (as in v1.10)

    func testCopyButtonLeadingFollowsTheTitleAndStopsAtTheEdge() {
        let s = Metrics.copyButtonSpacing
        let w = Metrics.copyButtonWidth
        XCTAssertEqual(Metrics.copyButtonLeading(titleUsedWidth: 0, rowWidth: 300), s)
        XCTAssertEqual(Metrics.copyButtonLeading(titleUsedWidth: 120, rowWidth: 300), 120 + s)
        // A title that fills its wrap width: the button sits at the trailing
        // edge, where it was in v1.11–1.13.
        let full = Metrics.titleWrapWidth(rowWidth: 300)
        XCTAssertEqual(full, 300 - Metrics.copyButtonReservedWidth)
        XCTAssertEqual(Metrics.copyButtonLeading(titleUsedWidth: full, rowWidth: 300), 300 - w)
        // Never past the edge, never negative.
        XCTAssertEqual(Metrics.copyButtonLeading(titleUsedWidth: 500, rowWidth: 300), 300 - w)
        XCTAssertEqual(Metrics.copyButtonLeading(titleUsedWidth: 10, rowWidth: w - 5), 0)
    }

    /// Real heading strings, H1–H6, 100 % / 150 %, a narrow column and the
    /// reading-mode one: the button's leading edge is the widest laid-out
    /// line + spacing — cross-checked against `usedRect(for:)` of a separate
    /// TextKit stack and, for single lines, CoreText's typographic width —
    /// and a wrapped title keeps it inside the row.
    func testCopyButtonSitsAfterTheTitlesWidestLine() {
        let titles = ["Heading", "Title with `code` and [a link](https://example.com)",
                      "Emoji \u{1F680} heading", Self.longTitle]
        var singleLines = 0
        var wrapped = 0
        for fonts in [DocumentFonts.system, DocumentFonts(body: "Georgia", code: nil)] {
            var theme = MarkdownTheme.cached(for: .light)
            theme.fonts = fonts
            for scale in [1.0, 1.5] as [CGFloat] {
                for level in 1...6 {
                    for title in titles {
                        let (_, ns) = headingString(title, level: level, theme: theme, fontScale: scale)
                        for width in [300, 700] as [CGFloat] {
                            let wrapWidth = Metrics.titleWrapWidth(rowWidth: width)
                            let used = Metrics.titleUsedWidth(ns, wrapWidth: wrapWidth)
                            let leading = Metrics.copyButtonLeading(titleUsedWidth: used, rowWidth: width)
                            let lines = lineCount(ns, width: wrapWidth)
                            let context = "H\(level) @\(scale) \(fonts) w=\(width) lines=\(lines) '\(title)'"

                            XCTAssertEqual(used, independentUsedWidth(ns, width: wrapWidth), accuracy: 1, context)
                            XCTAssertLessThanOrEqual(used, wrapWidth, context)
                            XCTAssertLessThanOrEqual(leading, width - Metrics.copyButtonWidth, context)
                            if lines == 1 {
                                singleLines += 1
                                let line = CTLineCreateWithAttributedString(ns)
                                let typographic = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
                                XCTAssertEqual(used, typographic, accuracy: 1, context)
                                XCTAssertEqual(leading, used + Metrics.copyButtonSpacing, context)
                            } else {
                                wrapped += 1
                                XCTAssertEqual(leading, min(used + Metrics.copyButtonSpacing,
                                                            width - Metrics.copyButtonWidth), context)
                                // After the widest line, i.e. well into the row.
                                XCTAssertGreaterThan(leading, wrapWidth / 2, context)
                            }
                        }
                    }
                }
            }
        }
        XCTAssertGreaterThan(singleLines, 0)
        XCTAssertGreaterThan(wrapped, 0)
    }

    /// The cached lookup the view uses returns the uncached answer, builds the
    /// string once per key — a new wrap width (a resize step) re-lays it out
    /// without converting it again — and keys the width on the wrap width.
    func testCachedTitleUsedWidthMatchesAndBuildsOnce() {
        let (_, ns) = headingString("Cached heading", level: 2,
                                    theme: MarkdownTheme.cached(for: .light), fontScale: 1)
        let key = "test|\(UUID().uuidString)"
        var builds = 0
        let make: () -> NSAttributedString = { builds += 1; return ns }
        let first = Metrics.titleUsedWidth(cachedAs: key, wrapWidth: 400, makeTitle: make)
        let second = Metrics.titleUsedWidth(cachedAs: key, wrapWidth: 400, makeTitle: make)
        XCTAssertEqual(first, Metrics.titleUsedWidth(ns, wrapWidth: 400))
        XCTAssertEqual(second, first)
        XCTAssertEqual(builds, 1)
        let narrow = Metrics.titleUsedWidth(cachedAs: key, wrapWidth: 60, makeTitle: make)
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(narrow, Metrics.titleUsedWidth(ns, wrapWidth: 60))
        XCTAssertLessThan(narrow, first)
    }

    /// #68 T2: a title's line holding a script is laid out with the line
    /// rule its text view has, so a centred two-line title's last baseline
    /// (where its copy button sits) is one plain line below the first.
    func testATitleLineWithAScriptDropsOnePlainLine() {
        let theme = MarkdownTheme.cached(for: .light)
        let (_, plain) = headingString("Word one<br>Word two", level: 2, theme: theme, fontScale: 1)
        // Lowered on the first line, raised on the second: both would move the second baseline down.
        let (_, scripted) = headingString("H<sub>2</sub>O one<br>The 2<sup>nd</sup> two", level: 2, theme: theme,
                                          fontScale: 1)
        let pitch = Metrics.titleLines(plain, wrapWidth: 2000).lastBaselineDrop
        XCTAssertGreaterThan(pitch, 0, "two lines")
        XCTAssertEqual(Metrics.titleLines(scripted, wrapWidth: 2000).lastBaselineDrop, pitch, accuracy: 0.01)
    }

    /// The title's lines behind the same caches (O17's centred button reads
    /// the last one): cached == uncached, one string per key; one line = its
    /// widest, no drop; wrapped, the last line is its own (shorter here) and
    /// its baseline one line below.
    func testCachedTitleLinesMatchAndTheLastLineIsItsOwn() {
        let (_, ns) = headingString("A heading that wraps once at the narrow width x", level: 2,
                                    theme: MarkdownTheme.cached(for: .light), fontScale: 1)
        let key = "test|\(UUID().uuidString)"
        var builds = 0
        let make: () -> NSAttributedString = { builds += 1; return ns }
        let wide = Metrics.titleLines(cachedAs: key, wrapWidth: 2000, makeTitle: make)
        XCTAssertEqual(wide, Metrics.titleLines(ns, wrapWidth: 2000))
        XCTAssertEqual(wide.widest, ceil(wide.last))
        XCTAssertEqual(wide.lastBaselineDrop, 0)
        XCTAssertEqual(wide.widest, Metrics.titleUsedWidth(cachedAs: key, wrapWidth: 2000, makeTitle: make))
        let wrapWidth = wide.widest * 0.6
        let narrow = Metrics.titleLines(cachedAs: key, wrapWidth: wrapWidth, makeTitle: make)
        XCTAssertEqual(builds, 1)
        XCTAssertEqual(narrow, Metrics.titleLines(ns, wrapWidth: wrapWidth))
        XCTAssertEqual(lineCount(ns, width: wrapWidth), 2)
        XCTAssertLessThan(narrow.last, narrow.widest)
        XCTAssertGreaterThan(narrow.lastBaselineDrop, 0)
        XCTAssertEqual(narrow.widest, Metrics.titleUsedWidth(ns, wrapWidth: wrapWidth))
    }

    /// The layout key holds exactly what decides the title's width: inputs
    /// that only colour it (light/dark theme) or re-parse it share an entry;
    /// a different title, level, zoom or font family does not.
    func testTitleLayoutKeySharesOnlyWidthIrrelevantInputs() {
        let title = "Key heading \(UUID().uuidString)"
        let light = MarkdownTheme.cached(for: .light)
        let dark = MarkdownTheme.cached(for: .dark)
        func key(_ title: String, _ level: Int, _ scale: CGFloat, _ theme: MarkdownTheme) -> String {
            Metrics.titleLayoutKey(title: title, level: level, fontScale: scale, fonts: theme.fonts)
        }
        var builds = 0
        func lookup(_ key: String, _ theme: MarkdownTheme, _ level: Int, _ scale: CGFloat,
                    _ title: String) -> CGFloat {
            Metrics.titleUsedWidth(cachedAs: key, wrapWidth: 500) {
                builds += 1
                return headingString(title, level: level, theme: theme, fontScale: scale).1
            }
        }

        let base = lookup(key(title, 2, 1, light), light, 2, 1, title)
        XCTAssertEqual(builds, 1)
        // Dark theme: other colours, same key, same entry, no rebuild.
        XCTAssertEqual(key(title, 2, 1, dark), key(title, 2, 1, light))
        XCTAssertEqual(lookup(key(title, 2, 1, dark), dark, 2, 1, title), base)
        XCTAssertEqual(builds, 1)

        var georgia = light
        georgia.fonts = DocumentFonts(body: "Georgia", code: nil)
        var mono = light
        mono.fonts = DocumentFonts(body: nil, code: "Menlo")
        let changed: [(String, MarkdownTheme, Int, CGFloat, String)] = [
            ("title", light, 2, 1, title + " longer"),
            ("level", light, 1, 1, title),
            ("scale", light, 2, 1.5, title),
            ("body font", georgia, 2, 1, title),
            ("code font", mono, 2, 1, title),
        ]
        var keys: Set<String> = [key(title, 2, 1, light)]
        for (name, theme, level, scale, changedTitle) in changed {
            let changedKey = key(changedTitle, level, scale, theme)
            XCTAssertTrue(keys.insert(changedKey).inserted, "\(name) must change the key")
            let before = builds
            let width = lookup(changedKey, theme, level, scale, changedTitle)
            XCTAssertEqual(builds, before + 1, "\(name) must not reuse the entry")
            XCTAssertEqual(width, Metrics.titleUsedWidth(
                headingString(changedTitle, level: level, theme: theme, fontScale: scale).1,
                wrapWidth: 500), name)
        }
    }

    /// The widest line as a fresh TextKit stack's `usedRect(for:)` reports it.
    private func independentUsedWidth(_ ns: NSAttributedString, width: CGFloat) -> CGFloat {
        let storage = NSTextStorage(attributedString: ns)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        return layoutManager.usedRect(for: container).maxX
    }

    /// Lines TextKit breaks `ns` into at `width`.
    private func lineCount(_ ns: NSAttributedString, width: CGFloat) -> Int {
        let storage = NSTextStorage(attributedString: ns)
        let layoutManager = NSLayoutManager()
        storage.addLayoutManager(layoutManager)
        let container = NSTextContainer(size: NSSize(width: width, height: CGFloat.greatestFiniteMagnitude))
        container.lineFragmentPadding = 0
        layoutManager.addTextContainer(container)
        layoutManager.ensureLayout(for: container)
        var lines = 0
        layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) { _, _, _, _, _ in
            lines += 1
        }
        return lines
    }

    /// How much taller one SwiftUI `Text` line is than one TextKit line in
    /// the heading's font (0 at most sizes, 1 at a few), measured over ten
    /// hard-broken lines.
    private func swiftUILineExcess(_ font: NSFont) -> CGFloat {
        let tenLines = Array(repeating: "Line", count: 10).joined(separator: "\n")
        let swiftUI = hostedHeight(Text(tenLines).font(Font(font as CTFont)).fixedSize())
        let ns = NSAttributedString(string: tenLines, attributes: [.font: font])
        let textKit = BlockHeightMeasurer.exactHeight(text: ns, width: 10_000)
        return max(0, ceil((swiftUI - textKit) / 10))
    }
}

/// A text view that sizes itself the way `SelfSizingTextView` does: TextKit's
/// height for the string at the proposed width.
private struct TextKitHeightView: NSViewRepresentable {
    let attributed: NSAttributedString

    func makeNSView(context: Context) -> NSTextView {
        let textView = NSTextView()
        textView.configureForSelfSizing()
        textView.textStorage?.setAttributedString(attributed)
        return textView
    }

    func updateNSView(_ nsView: NSTextView, context: Context) {}

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        return CGSize(width: width, height: BlockHeightMeasurer.exactHeight(text: attributed, width: width))
    }
}
