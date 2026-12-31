import AppKit
import SwiftUI
import XCTest

/// Keys of the keyboard (`<kbd>`, #68 T7, 1.19): their letters in an outline
/// (`KeyCap`). What the outline may never change is pinned against the twin
/// text written with `<code>`, the look a key had before: the characters, the
/// lines' heights, a copy, print.
final class KeyCapTests: XCTestCase {

    private func theme(_ spacing: BodySpacing = .compact) -> MarkdownTheme {
        MarkdownTheme.cached(for: .light).withSpacing(spacing)
    }

    private func inline(_ markdown: String) -> AttributedString { MarkdownRenderer(theme: theme()).renderInline(markdown) }

    /// `markdown`'s text rows as the window shows them.
    private func shown(_ markdown: String, _ spacing: BodySpacing = .compact) -> [NSAttributedString] {
        let theme = theme(spacing)
        return MarkdownBlockParser(theme: theme).parse(markdown).compactMap { block in
            let text: AttributedString
            switch block.content {
            case .text(let attributed): text = attributed
            case .heading(let level, let title, _):
                text = MarkdownRenderer(theme: theme).renderHeading(title, level: level, row: block.itemHeading)
            default: return nil
            }
            return BlockTextConverter.makeNSAttributedString(from: text, hasInlineMath: false, theme: theme, fontScale: 1,
                                                             math: Self.math)
        }
    }

    private static let math = MathRendering(inlineImage: { _, _, _ in NSImage(size: NSSize(width: 24, height: 12)) },
                                            displayHeight: { _, _, _ in 40 })

    /// The twin with a code span's tags.
    private func asCode(_ markdown: String) -> String { markdown.replacingOccurrences(of: "kbd>", with: "code>") }

    /// The keys of `text`, by their characters.
    private func keys(_ text: AttributedString) -> [String] {
        text.runs[KeyCapAttribute.self].compactMap { value, range in (value ?? 0) > 0 ? String(text[range].characters) : nil }
    }

    // MARK: The text

    private static let document = """
    ## Press <kbd>Cmd</kbd> + <kbd>K</kbd> to search

    Press <kbd>Cmd</kbd> + <kbd>Shift</kbd> + <kbd>P</kbd>, or <kbd>Page Up</kbd>.

    <kbd>Esc</kbd> closes it.

    - <kbd>Tab</kbd> moves on
    - hold <kbd>Option</kbd>
      1. <kbd>⌘</kbd><kbd>C</kbd> copies

    Term
    : <kbd>Ctrl</kbd> is a key

    | Keys | |
    |---|---|
    | <kbd>Cmd</kbd> + <kbd>C</kbd> | copy |

    > Leave with <kbd>Ctrl</kbd> + <kbd>D</kbd>.

    > [!TIP]
    > <kbd>Space</kbd> scrolls.
    """

    /// Each pair is one key of its own, also side by side and with other
    /// marks inside; a pair around pairs is none (HTML's way to write a
    /// combination): its own text stays on the code chip. No character is
    /// added.
    func testEveryPairIsAKeyOfItsOwn() {
        for (markdown, expected) in [
            ("a <kbd>Cmd</kbd> + <kbd>C</kbd> b", ["Cmd", "C"]),
            ("<kbd>⌘</kbd><kbd>C</kbd>", ["⌘", "C"]),
            ("<kbd>**Page** Up</kbd> `x`", ["Page Up"]),
            ("<kbd><kbd>Ctrl</kbd>+<kbd>C</kbd></kbd> d", ["Ctrl", "C"]),
            ("<kbd></kbd> nothing, `code`", []),
        ] {
            let text = inline(markdown)
            XCTAssertEqual(keys(text), expected, markdown)
            XCTAssertEqual(String(text.characters), String(inline(asCode(markdown)).characters), markdown)
        }
        let combination = inline("<kbd><kbd>Ctrl</kbd>+<kbd>C</kbd></kbd>")
        let onChip = combination.runs.filter { $0.appKit.backgroundColor != .clear }.map { String(combination[$0.range].characters) }
        XCTAssertEqual(onChip, ["+"])
    }

    /// The air is each key's own size: a heading's is wider than a
    /// paragraph's; the character before a key holds the air on its left.
    func testAKeysAirFollowsItsSize() throws {
        let renderer = MarkdownRenderer(theme: theme())
        for text in [inline("a <kbd>K</kbd> b"), renderer.renderHeader("a <kbd>K</kbd> b", level: 1)] {
            let key = try XCTUnwrap(text.runs.first { ($0[KeyCapAttribute.self] ?? 0) > 0 })
            let air = KeyCap.air(try XCTUnwrap(key.appKit.font).pointSize)
            XCTAssertEqual(key.appKit.kern, air)
            let before = text.characters.index(before: key.range.lowerBound)
            XCTAssertEqual(text.runs[before].appKit.kern, air)
            XCTAssertEqual(text.runs[before][KeyCapAttribute.self], 0)
        }
        XCTAssertGreaterThan(KeyCap.air(30), KeyCap.air(13))
    }

    /// Kerning is room to a glyph's right in both directions: in
    /// right-to-left text the air left of a key is on the character after it,
    /// also in an item a key opens; two keys side by side keep theirs apart.
    func testAKeyInRightToLeftTextHasItsAirOnBothSides() throws {
        func aired(_ text: AttributedString) -> [String] {
            text.runs.compactMap { run in (run.appKit.kern ?? 0) > 0 ? String(text[run.range].characters) : nil }
        }
        let text = inline("שלום <kbd>Cmd</kbd> עולם")
        XCTAssertEqual(aired(text), ["d", " "])
        let before = try XCTUnwrap(text.characters.firstIndex(of: " "))
        XCTAssertNil(text[before..<text.characters.index(after: before)].appKit.kern)
        XCTAssertEqual(aired(inline("שלום <kbd>⌘</kbd><kbd>K</kbd>")), ["⌘", "K"])
        let item = shown("- <kbd>Ctrl</kbd> + <kbd>C</kbd> העתק")[0]
        let after = (item.string as NSString).range(of: " ה").location
        XCTAssertEqual(item.attribute(.kern, at: after, effectiveRange: nil) as? CGFloat, KeyCap.air(13))
    }

    /// In a line turned to the right edge (#83) a key reads left to right, so
    /// "⌘P" keeps its signs in place and its air is right of the "P" and
    /// left of the "⌘": in a paragraph, a title, a Hebrew item and an English
    /// one. The marker of an item a key opens keeps no air of its own.
    func testAKeyOfSignsInATurnedLineHasItsAirAtItsDrawnEnds() throws {
        func aired(_ text: NSAttributedString) -> [String] {
            var found: [String] = []
            text.enumerateAttribute(.kern, in: NSRange(location: 0, length: text.length)) { value, range, _ in
                if let kern = value as? CGFloat, kern > 0 { found += (text.string as NSString).substring(with: range).map(String.init) }
            }
            return found
        }
        XCTAssertEqual(aired(shown("לחצו <kbd>⌘P</kbd> כדי")[0]), ["P", " "])
        XCTAssertEqual(aired(shown("# קיצור <kbd>⌘P</kbd> כאן")[0]), ["P", " "])
        XCTAssertEqual(aired(shown("- לחצו <kbd>⌘P</kbd> כדי")[0]), ["P", " "])
        XCTAssertEqual(aired(shown("- <kbd>⌘P</kbd> פותח")[0]), ["P", " "])
        let english = shown("- שלום\n- Press <kbd>⌘P</kbd> now\n- <kbd>⌘P</kbd> prints")[0]
        XCTAssertEqual(aired(english), [" ", "P", "P"])
    }

    /// Print's own layouts (a table's first column, a paragraph broken line
    /// by line, a row's height) read a key as code too: no air.
    @MainActor
    func testPrintLaysAKeyOutAsCode() throws {
        let line = "<kbd>Cmd</kbd> + <kbd>⇧</kbd><kbd>K</kbd>"
        let renderer = MarkdownRenderer(theme: theme())
        XCTAssertEqual(TableTextBuilder.printableFirstColumnWidth(cells: [line], renderer: renderer, horizontalPadding: 8),
                       TableTextBuilder.printableFirstColumnWidth(cells: [asCode(line)], renderer: renderer, horizontalPadding: 8))
        XCTAssertEqual(PrintedText.measured(inline(line)).size().width, PrintedText.measured(inline(asCode(line))).size().width)
        let long = Array(repeating: line, count: 6).joined(separator: " or ")
        for column in stride(from: CGFloat(120), through: 500, by: 20) {
            let key = try XCTUnwrap(TextKitParagraph([.text(inline(long))], column: column))
            let code = try XCTUnwrap(TextKitParagraph([.text(inline(asCode(long)))], column: column))
            XCTAssertEqual(key.lines.count, code.lines.count, "\(column)")
        }
    }

    /// Print is a `Text`: every row with keys is the twin's picture. (A
    /// `Text` reads AppKit's kerning where SwiftUI's is missing, so the
    /// attributes alone do not tell.) Within 2 of 255: the letters' edges
    /// round differently where a run is cut in two.
    @MainActor
    func testAKeyPrintsAsCode() throws {
        func pictures(_ markdown: String) throws -> [Data] {
            try MarkdownBlockParser(theme: theme()).parse(markdown).compactMap { block in
                let text: AttributedString
                switch block.content {
                case .text(let attributed): text = attributed
                case .heading(let level, let title, _):
                    text = MarkdownRenderer(theme: theme()).renderHeading(title, level: level, row: block.itemHeading)
                default: return nil
                }
                let renderer = ImageRenderer(content: Text(text).frame(width: 300, alignment: .leading))
                renderer.scale = 2
                return Self.bytes(NSBitmapImageRep(cgImage: try XCTUnwrap(renderer.cgImage)))
            }
        }
        let markdown = Self.document + "\n\n- # <kbd>F1</kbd> in an item"
        func same(_ one: [Data], _ other: [Data]) -> [Bool] {
            zip(one, other).map { a, b in a.count == b.count && zip(a, b).allSatisfy { abs(Int($0) - Int($1)) <= 2 } }
        }
        let keys = try pictures(markdown), code = try pictures(asCode(markdown))
        XCTAssertGreaterThan(keys.count, 5)
        XCTAssertEqual(keys.count, code.count)
        XCTAssertEqual(same(keys, code), keys.map { _ in true })
        XCTAssertEqual(same(keys, try pictures(markdown.replacingOccurrences(of: "kbd>", with: "u>"))), keys.map { _ in false })
    }

    /// A copy — plain and rich — is the twin's: neither the air nor the mark.
    func testACopyIsTheCodeSpansCopy() throws {
        func copy(_ markdown: String) throws -> (plain: String, rtf: Data) {
            let output = DocumentCopyBuilder.build(shown(markdown).map { SelectionPiece.text($0) })
            output.rtf.enumerateAttributes(in: NSRange(location: 0, length: output.rtf.length)) { attributes, _, _ in
                XCTAssertNil(attributes[.keyCap])
                XCTAssertNil(attributes[.kern])
            }
            return (output.plain, try output.rtf.data(from: NSRange(location: 0, length: output.rtf.length),
                                                      documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]))
        }
        let keys = try copy(Self.document), code = try copy(asCode(Self.document))
        XCTAssertTrue(keys.plain.contains("Press Cmd + Shift + P, or Page Up."))
        XCTAssertEqual(keys.plain, code.plain)
        XCTAssertEqual(keys.rtf, code.rtf)
    }

    // MARK: The lines

    /// Every row — heading, paragraph, items, a definition, a table, a quote,
    /// an alert — is as tall as its twin.
    func testNoRowChangesItsHeight() {
        for spacing in [BodySpacing.comfortable, .compact] {
            for zoom in [1, 1.5] as [CGFloat] {
                let theme = theme(spacing)
                func heights(_ markdown: String) -> [CGFloat] {
                    let blocks = MarkdownBlockParser(theme: theme, fontScale: zoom).parse(markdown)
                    let table = BlockHeightMeasurer.measure(blocks: blocks, theme: theme, fontScale: zoom, contentWidth: 1200,
                                                            imageSizes: [:], math: Self.math).table
                    return blocks.indices.map { table.rowHeight($0) }
                }
                let keys = heights(Self.document)
                XCTAssertGreaterThan(keys.count, 6)
                XCTAssertEqual(keys, heights(asCode(Self.document)), "\(spacing) @\(zoom)")
            }
        }
    }

    /// A line that starts with a key moves right by the key's air — its
    /// first line and a wrapped one — so the outline starts where the other
    /// lines' text does; it wraps where it did, and no letter goes past the
    /// column's edge: a line with less room left moves by that. An item's key starts
    /// where the other items' text does.
    func testALineStartingWithAKeyLeavesRoomForItsOutline() throws {
        let words = "<kbd>Down</kbd> scrolls " + String(repeating: "and <kbd>Page</kbd> <kbd>End</kbd> turn ", count: 12)
        let string = try XCTUnwrap(shown(words).first)
        var moved = 0, tight = 0
        for width in stride(from: 150, through: 420, by: 3) as StrideThrough<CGFloat> {
            let manager = try XCTUnwrap(DrawnLines.laidOut(string, width: width).layoutManager)
            let bare = NSMutableAttributedString(attributedString: string)
            bare.removeAttribute(.keyCap, range: NSRange(location: 0, length: bare.length))
            let plain = try XCTUnwrap(DrawnLines.laidOut(bare, width: width).layoutManager)
            func lines(_ manager: NSLayoutManager) -> [(glyphs: NSRange, used: NSRect, fragment: NSRect)] {
                var lines: [(NSRange, NSRect, NSRect)] = []
                manager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs)) {
                    fragment, used, _, glyphs, _ in lines.append((glyphs, used, fragment))
                }
                return lines
            }
            let keyed = lines(manager), twin = lines(plain)
            XCTAssertEqual(keyed.map(\.glyphs), twin.map(\.glyphs), "the same breaks at \(width)")
            XCTAssertEqual(keyed.map(\.fragment.height), twin.map(\.fragment.height))
            for (line, before) in zip(keyed, twin) {
                let isKey = (string.attribute(.keyCap, at: line.glyphs.location, effectiveRange: nil) as? Int ?? 0) > 0
                // What is left after the last letter: a space may hang out.
                let seen = KeyCap.withoutEndSpace(line.glyphs, in: string.string as NSString)
                let left = width - (NSMaxRange(seen) < NSMaxRange(line.glyphs)
                                    ? plain.location(forGlyphAt: NSMaxRange(seen)).x : before.used.maxX)
                XCTAssertEqual(line.used.minX, isKey ? min(4, left) : 0, accuracy: 0.01, "at \(width)")
                XCTAssertLessThanOrEqual(line.used.maxX, width + 0.01)
                if isKey { if left < 4 { tight += 1 } else { moved += 1 } }
            }
        }
        XCTAssertGreaterThan(moved, 50)
        XCTAssertGreaterThan(tight, 5)

        let items = DrawnLines.of(try XCTUnwrap(shown("- <kbd>Tab</kbd> x\n- Tab x").first))
        XCTAssertEqual(items.count, 2)
        let manager = try XCTUnwrap(DrawnLines.laidOut(try XCTUnwrap(shown("- <kbd>Tab</kbd> x\n- Tab x").first)).layoutManager)
        let characters = try XCTUnwrap(manager.textStorage?.string) as NSString
        let key = characters.range(of: "Tab"), text = characters.range(of: "Tab", options: .backwards)
        XCTAssertEqual(manager.location(forGlyphAt: key.location).x - 4, manager.location(forGlyphAt: text.location).x,
                       accuracy: 0.01)
    }

    /// Only a text with a key pays for keys: any other has no line rule, and
    /// drawing a background asks no further.
    func testATextWithoutAKeyHasNoLineRule() throws {
        XCTAssertFalse(TaskBoxLine.needsRule(try XCTUnwrap(shown("a `b` <code>c</code>").first)))
        XCTAssertTrue(TaskBoxLine.needsRule(try XCTUnwrap(shown("a <kbd>b</kbd>").first)))
    }

    // MARK: The drawing

    /// Where the outlines of `string` are drawn: the pixels that differ from
    /// the same text without its marks, as a picture of the view and rects
    /// of the letters.
    @MainActor
    private func outlines(_ string: NSAttributedString, scale: CGFloat, select: Bool = false)
        -> (view: NSTextView, differs: (Int, Int) -> Bool, wide: Int, high: Int) {
        func picture(_ string: NSAttributedString) -> (NSTextView, Data, NSBitmapImageRep) {
            let view = DrawnLines.laidOut(string, width: 400)
            view.drawsBackground = true
            view.backgroundColor = .white
            view.frame = NSRect(x: 0, y: 0, width: 400,
                                height: ceil(view.layoutManager!.usedRect(for: view.textContainer!).height))
            if select { view.setSelectedRange(NSRange(location: 0, length: string.length)) }
            let bitmap = Self.bitmap(view.bounds, scale: scale)
            NSAppearance(named: .aqua)!.performAsCurrentDrawingAppearance { view.cacheDisplay(in: view.bounds, to: bitmap) }
            return (view, Self.bytes(bitmap), bitmap)
        }
        let bare = NSMutableAttributedString(attributedString: string)
        bare.removeAttribute(.keyCap, range: NSRange(location: 0, length: bare.length))
        let (view, keyed, bitmap) = picture(string), plain = picture(bare).1
        let row = bitmap.bytesPerRow
        return (view, { x, y in
            let at = y * row + x * 4
            return keyed[at..<at + 4] != plain[at..<at + 4]
        }, bitmap.pixelsWide, bitmap.pixelsHigh)
    }

    private static func bitmap(_ rect: NSRect, scale: CGFloat) -> NSBitmapImageRep {
        let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(rect.width * scale),
                                      pixelsHigh: Int(rect.height * scale), bitsPerSample: 8, samplesPerPixel: 4,
                                      hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                      bytesPerRow: Int(rect.width * scale) * 4, bitsPerPixel: 32)!
        bitmap.size = rect.size
        return bitmap
    }

    private static func bytes(_ bitmap: NSBitmapImageRep) -> Data {
        Data(bytes: bitmap.bitmapData!, count: bitmap.bytesPerRow * bitmap.pixelsHigh)
    }

    /// Two keys side by side and one after text: an outline each, from the
    /// air before its letters to the air after them, inside its line; the
    /// same under a selection. At 1x and 2x its sides are one point wide.
    @MainActor
    func testEachKeyIsDrawnInItsOutline() throws {
        let string = try XCTUnwrap(shown("Press <kbd>⌘</kbd><kbd>Cmd</kbd> or <kbd>Page</kbd> now", .comfortable).first)
        for scale in [1, 2] as [CGFloat] {
            for select in [false, true] {
                let (view, differs, wide, high) = outlines(string, scale: scale, select: select)
                let manager = try XCTUnwrap(view.layoutManager)
                let baseline = manager.location(forGlyphAt: 0).y
                // The middle row of the letters: only sides are met there.
                let middle = Int((baseline - 4) * scale)
                let columns = (0..<wide).filter { differs($0, middle) }
                var sides: [CGFloat] = []
                for word in ["⌘", "Cmd", "Page"] {
                    let range = (string.string as NSString).range(of: word)
                    let box = manager.boundingRect(forGlyphRange: range, in: view.textContainer!)
                    let kern = string.attribute(.kern, at: NSMaxRange(range) - 1, effectiveRange: nil) as? CGFloat ?? 0
                    sides += [box.minX - 4, box.maxX - (kern - 4) - 1]
                }
                let expected = sides.flatMap { side in
                    (0..<Int(scale)).map { Int((side * scale).rounded()) + $0 }
                }
                XCTAssertEqual(columns.count, 6 * Int(scale), "\(scale)x select \(select)")
                for (column, side) in zip(columns, expected) {
                    XCTAssertEqual(Double(column), Double(side), accuracy: 1, "\(scale)x select \(select)")
                }
                // Over the text's rows: a top and a bottom line, both drawn.
                let x = Int((manager.boundingRect(forGlyphRange: (string.string as NSString).range(of: "Page"),
                                                  in: view.textContainer!).midX) * scale)
                let rows = (0..<high).filter { differs(x, $0) }
                XCTAssertEqual(rows.count, 2 * Int(scale))
                XCTAssertEqual(rows.map { CGFloat($0) / scale }.first ?? 0, baseline - 13 * 0.95, accuracy: 1)
                XCTAssertEqual(rows.map { CGFloat($0) / scale }.last ?? 0, baseline + 13 * 0.3 - 1, accuracy: 1)
            }
        }
    }

    /// A key the line breaks has an outline on each line, which ends at that
    /// line's last letter: "Page" and "Down" are as wide.
    @MainActor
    func testABrokenKeyIsOutlinedOnEachLine() throws {
        let string = try XCTUnwrap(shown("<kbd>Page Down</kbd>", .comfortable).first)
        let view = DrawnLines.laidOut(string, width: 60)
        let manager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
        let used = manager.usedRect(for: view.textContainer!)
        let bitmap = Self.bitmap(NSRect(x: 0, y: 0, width: 60, height: ceil(used.height)), scale: 1)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        manager.drawKeyCaps(forGlyphRange: NSRange(location: 0, length: manager.numberOfGlyphs), at: .zero)
        NSGraphicsContext.restoreGraphicsState()
        // Upside down (no flipped view here), the same for both lines.
        let bytes = Self.bytes(bitmap), line = Int(used.height / 2)
        let sides = [line / 2, line + line / 2].map { y in
            (0..<60).filter { bytes[y * bitmap.bytesPerRow + $0 * 4 + 3] != 0 }
        }
        XCTAssertEqual(sides[0].count, 2)
        XCTAssertEqual(sides[0], sides[1])
        XCTAssertLessThan(try XCTUnwrap(sides[0].last), 42)
    }

    /// A part of the view drawn alone (a scroll, a changed selection) shows
    /// what the whole shows there, also from the middle of a key on.
    @MainActor
    func testAPartDrawnAloneShowsWhatTheWholeShows() throws {
        let string = try XCTUnwrap(shown("Press <kbd>Page Down</kbd> and <kbd>Page Up</kbd> " + String(repeating: "more ", count: 20),
                                         .comfortable).first)
        let view = DrawnLines.laidOut(string, width: 200)
        view.drawsBackground = true
        view.backgroundColor = .white
        view.frame = NSRect(x: 0, y: 0, width: 200,
                            height: ceil(view.layoutManager!.usedRect(for: view.textContainer!).height))
        let manager = try XCTUnwrap(view.layoutManager as? DocumentSelectionLayoutManager)
        /// The outlines drawn for `glyphs` alone.
        func drawn(_ glyphs: NSRange) -> Data {
            let bitmap = Self.bitmap(view.bounds, scale: 2)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            manager.drawKeyCaps(forGlyphRange: glyphs, at: .zero)
            NSGraphicsContext.restoreGraphicsState()
            return Self.bytes(bitmap)
        }
        let key = (string.string as NSString).range(of: "Page Down")
        let whole = drawn(key)
        XCTAssertTrue(whole.contains { $0 != 0 })
        XCTAssertEqual(drawn(NSRange(location: key.location + 6, length: 2)), whole)
    }
}
