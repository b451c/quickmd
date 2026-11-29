import AppKit
import XCTest

/// The lines a text DRAWS, as a reader sees them — never the characters that
/// make a break. Since 1.17 a hard break (`a␣␣⏎b`, `a\⏎b`, a `<br>` line) and
/// an inline `<br>` are ONE line break (T5p: `MarkdownRenderer.hardBreakJoin`
/// → the `<br>` atom), so a test of a break pins its ROLE: a new line inside
/// the same paragraph, at the text column of that paragraph. Whatever
/// character draws it, these answers stay.
///
/// Laid out as a document text view lays out its string
/// (`configureForSelfSizing`, `installDocumentSelectionLayoutManager`), at
/// a width no line of a test wraps at.
enum DrawnLines {
    struct Line: Equatable, CustomStringConvertible {
        /// The line's characters without the white space around them (an
        /// indent drawn as spaces, the break or paragraph end itself).
        let text: String
        /// Where its first visible glyph is drawn, from the text
        /// container's left edge.
        let x: CGFloat
        /// The character offset its paragraph starts at: two lines of one
        /// paragraph have the same one.
        let paragraph: Int

        var description: String { String(format: "%@ @%.1f ¶%d", text, x, paragraph) }
    }

    static let width: CGFloat = 4_000

    /// `string` in a text view, laid out.
    static func laidOut(_ string: NSAttributedString, width: CGFloat = width) -> NSTextView {
        let textView = NSTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(string)
        if let layoutManager = textView.layoutManager, let container = textView.textContainer {
            layoutManager.ensureLayout(for: container)
        }
        return textView
    }

    /// The renderer's string as a text view receives it (`\.documentText`).
    static func viewString(_ attributed: AttributedString) -> NSAttributedString {
        (try? NSAttributedString(attributed, including: \.documentText))
            ?? NSAttributedString(string: String(attributed.characters))
    }

    /// Every drawn line of `string` that shows something (a line of nothing
    /// but white space is left out).
    static func of(_ string: NSAttributedString, width: CGFloat = width) -> [Line] {
        let textView = laidOut(string, width: width)
        guard let layoutManager = textView.layoutManager else { return [] }
        let characters = string.string as NSString
        let blank = CharacterSet.whitespacesAndNewlines
        var lines: [Line] = []
        layoutManager.enumerateLineFragments(
            forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)
        ) { rect, _, _, glyphs, _ in
            let range = layoutManager.characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
            let text = characters.substring(with: range).trimmingCharacters(in: blank)
            guard !text.isEmpty else { return }
            var first = range.location
            while first < NSMaxRange(range), let scalar = Unicode.Scalar(characters.character(at: first)),
                  blank.contains(scalar) {
                first += 1
            }
            let glyph = layoutManager.glyphIndexForCharacter(at: first)
            lines.append(Line(text: text, x: rect.minX + layoutManager.location(forGlyphAt: glyph).x,
                              paragraph: characters.paragraphRange(for: NSRange(location: first, length: 0)).location))
        }
        return lines
    }

    static func of(_ attributed: AttributedString, width: CGFloat = width) -> [Line] {
        of(viewString(attributed), width: width)
    }

    /// A text block's drawn lines (none for another kind).
    static func of(_ block: MarkdownBlock?, width: CGFloat = width) -> [Line] {
        guard case .text(let attributed)? = block?.content else { return [] }
        return of(attributed, width: width)
    }

    /// The role of a line break: `lines` draw `texts`, all in ONE paragraph,
    /// every line after the first at `column` — the paragraph's text column
    /// (an item's text, a definition's); the first line's x when nil (a
    /// paragraph without a marker).
    static func assertBreaks(_ lines: [Line], _ texts: [String], column: CGFloat? = nil, _ message: String = "",
                             file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(lines.map(\.text), texts, message, file: file, line: line)
        guard lines.count == texts.count, let first = lines.first else { return }
        XCTAssertEqual(Set(lines.map(\.paragraph)).count, 1, "one paragraph: \(lines) \(message)", file: file, line: line)
        for drawn in lines.dropFirst() {
            XCTAssertEqual(drawn.x, column ?? first.x, accuracy: 0.01, "at the text column: \(drawn) \(message)",
                           file: file, line: line)
        }
    }

    /// Where the first glyph of `needle` (its first occurrence) is drawn.
    static func x(of needle: String, in string: NSAttributedString, width: CGFloat = width) -> CGFloat? {
        let found = (string.string as NSString).range(of: needle)
        guard found.location != NSNotFound else { return nil }
        let textView = laidOut(string, width: width)
        guard let layoutManager = textView.layoutManager else { return nil }
        let glyph = layoutManager.glyphIndexForCharacter(at: found.location)
        let rect = layoutManager.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
        return rect.minX + layoutManager.location(forGlyphAt: glyph).x
    }

    static func x(of needle: String, in attributed: AttributedString, width: CGFloat = width) -> CGFloat? {
        x(of: needle, in: viewString(attributed), width: width)
    }
}
