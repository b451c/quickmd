import AppKit
import SwiftUI

/// On the text of a key of the keyboard (`<kbd>`, #68 T7, 1.19): its number
/// in its inline text, from 1, so two keys side by side stay two. 0 on the
/// character before a key, which only holds the air on the key's left
/// (`KeyCap.setAir`): copy takes the air off both (`DocumentCopyBuilder`).
enum KeyCapAttribute: AttributedStringKey {
    typealias Value = Int
    static let name = "qmdKeyCap"
}

extension NSAttributedString.Key {
    static let keyCap = NSAttributedString.Key(KeyCapAttribute.name)
}

/// The look of a key: its letters in the code face inside a rounded outline
/// in their own ink. Drawing only: no character is added and no line changes
/// its height. The window's; print draws a key as it draws code (`kern`).
enum KeyCap {
    /// The air between a key's letters (`size` points) and its outline's outer edge.
    static func air(_ size: CGFloat) -> CGFloat { (size * 0.27).rounded() }

    /// How far a key's outline reaches above and below its letters' baseline.
    static func rise(_ size: CGFloat) -> (above: CGFloat, below: CGFloat) { (size * 0.95, size * 0.3) }

    static func draw(_ box: CGRect, ink: NSColor, in context: CGContext) {
        let line = box.insetBy(dx: 0.5, dy: 0.5)
        guard line.width > 0, line.height > 0 else { return }
        let radius = min(box.height * 0.22, line.width / 2)
        context.saveGState()
        context.setLineWidth(1)
        context.setStrokeColor(ink.withAlphaComponent(ink.alphaComponent * 0.4).cgColor)
        context.addPath(CGPath(roundedRect: line, cornerWidth: radius, cornerHeight: radius, transform: nil))
        context.strokePath()
        context.restoreGState()
    }

    // MARK: The text

    /// Makes `text` (already in the code face) the letters of key `number`.
    /// Its ground is clear, not missing: a ground is what tells the code face
    /// from the body's where a look is derived again (`MarkdownRenderer
    /// .boldLook`, `footnoteLook`). AppKit's scope alone: print reads
    /// SwiftUI's, which keeps the code span's look.
    static func mark(_ text: inout AttributedString, number: Int) {
        text[KeyCapAttribute.self] = number
        text[AttributeScopes.AppKitAttributes.BackgroundColorAttribute.self] = .clear
    }

    /// The air around every key of `text`, by each key's own size: kerning
    /// after its last character and after the one before it. Set anew each
    /// time a look changes the sizes.
    static func setAir(in text: inout AttributedString) {
        guard !text.unicodeScalars.contains(where: PrintedText.isStrongRightToLeft) else { return setAirAsDrawn(in: &text) }
        var airs: [(end: AttributedString.Index, points: CGFloat, inKey: Bool)] = []
        var last = (key: 0, air: CGFloat(0))
        for run in text.runs {
            let key = run[KeyCapAttribute.self] ?? 0
            let size = run.appKitFont?.pointSize ?? 0
            let next = (key: key, air: key > 0 ? air(size) : 0)
            if next.key != last.key, run.range.lowerBound > text.startIndex {
                airs.append((run.range.lowerBound, last.air + next.air, last.key > 0))
            }
            last = next
        }
        if last.key > 0 { airs.append((text.endIndex, last.air, true)) }
        for air in airs {
            let start = text.characters.index(before: air.end)
            guard !text.characters[start].isNewline else { continue }
            kern(start..<air.end, by: air.points, in: &text)
            if !air.inKey { text[start..<air.end][KeyCapAttribute.self] = 0 }
        }
    }

    /// The air in a text that holds right-to-left letters. Kerning is room to
    /// the RIGHT of a glyph in both directions, so a key takes it on its
    /// rightmost character and on the one drawn to its left, which in
    /// right-to-left text is not the one before it: Core Text says the order.
    /// `item`: where the text of a right-to-left item starts, whose direction
    /// (`TextDirection.embedRightToLeft`) a key that opens it does not decide.
    /// `turned`: the line reads right to left as a whole, with the parts and
    /// keys that read left to right marked (`setAirAgain`).
    private static func setAirAsDrawn(in text: inout AttributedString, item: AttributedString.Index? = nil,
                                      turned: Bool = false) {
        let start = item ?? text.startIndex
        guard let drawn = try? NSMutableAttributedString(AttributedString(text[start...]), including: \.documentText) else { return }
        let offset = NSRange(text.startIndex..<start, in: text).length
        if item != nil {
            drawn.addAttribute(.writingDirection, value: TextDirectionAttribute.rightToLeftEmbedding,
                               range: NSRange(location: 0, length: drawn.length))
            for run in text[start...].runs where run[KeyCapAttribute.self] != nil { kern(run.range, by: 0, in: &text) }
        }
        if turned {
            let whole = NSRange(location: 0, length: drawn.length)
            drawn.enumerateAttribute(.writingDirection, in: whole) { value, range, _ in
                let own = (value as? [Int]).flatMap { $0 == TextDirectionAttribute.rightToLeftEmbedding ? nil : $0 } ?? []
                drawn.addAttribute(.writingDirection, value: TextDirectionAttribute.rightToLeftEmbedding + own, range: range)
            }
        }
        var keys = [(number: Int, air: CGFloat)](repeating: (0, 0), count: drawn.length)
        drawn.enumerateAttributes(in: NSRange(location: 0, length: drawn.length)) { attributes, range, _ in
            guard let number = attributes[.keyCap] as? Int, number > 0 else { return }
            let key = (number, air((attributes[.font] as? NSFont)?.pointSize ?? 0))
            for index in range.location..<NSMaxRange(range) { keys[index] = key }
        }
        var order: [Int] = []   // the characters, left to right
        for case let run as CTRun in CTLineGetGlyphRuns(CTLineCreateWithAttributedString(drawn)) as [AnyObject] {
            var characters = [CFIndex](repeating: 0, count: CTRunGetGlyphCount(run))
            CTRunGetStringIndices(run, CFRange(), &characters)
            order += characters
        }
        let string = drawn.string as NSString
        for (place, character) in order.enumerated() {
            let next = place + 1 < order.count ? keys[order[place + 1]] : (0, 0)
            guard keys[character].number != next.0,
                  case let whole = string.rangeOfComposedCharacterSequence(at: character),
                  let range = Range(NSRange(location: whole.location + offset, length: whole.length), in: text),
                  !text.characters[range.lowerBound].isNewline else { continue }
            kern(range, by: keys[character].air + next.1, in: &text)
            if keys[character].number == 0 { text[range][KeyCapAttribute.self] = 0 }
        }
    }

    /// The air of a line turned to the right edge (#83) once its keys read
    /// left to right (`TextDirection.embedCode`): "⌘P" was drawn "P⌘" before,
    /// so its rightmost character, which holds the air, is another one now.
    static func setAirAgain(in line: inout AttributedString) {
        for run in line.runs where run[KeyCapAttribute.self] != nil {
            kern(run.range, by: 0, in: &line)
            if run[KeyCapAttribute.self] == 0 { line[run.range][KeyCapAttribute.self] = nil }
        }
        setAirAsDrawn(in: &line, turned: true)
    }

    /// The air before a key that opens an item's text at `start`, after the
    /// marker (or the indent) only the first line has: kerning on that
    /// prefix's last character, so the outline starts where the text does.
    static func setAir(before start: AttributedString.Index, in text: inout AttributedString) {
        guard start < text.endIndex, case let key = text.runs[start], (key[KeyCapAttribute.self] ?? 0) > 0,
              let font = key.appKitFont else { return }
        guard TextDirection.firstStrong(text, inEachOf: [start..<text.endIndex]) != [true] else {
            return setAirAsDrawn(in: &text, item: start)
        }
        let last = text.characters.index(before: start)..<start
        kern(last, by: (text[last].appKit.kern ?? 0) + air(font.pointSize), in: &text)
        text[last][KeyCapAttribute.self] = 0
    }

    /// AppKit's kerning alone. SwiftUI's is written too, as none: where a
    /// text has none of its own, a `Text` (print) reads AppKit's.
    private static func kern(_ range: Range<AttributedString.Index>, by points: CGFloat, in text: inout AttributedString) {
        text[range].appKit.kern = points
        if text[range].swiftUI.kern == nil { text[range].swiftUI.kern = 0 }
    }

    /// `text` for print's own TextKit layouts (widths, line breaks, heights):
    /// print draws a key as it draws code, so its kerning is what `Text`
    /// reads, SwiftUI's, without the air (`kern`).
    static func printed(_ text: AttributedString) -> AttributedString {
        guard text.runs.contains(where: { $0[KeyCapAttribute.self] != nil }) else { return text }
        var result = text
        for run in text.runs where run[KeyCapAttribute.self] != nil {
            let own = run.swiftUI.kern ?? 0
            result[run.range].appKit.kern = own == 0 ? nil : own
            if own == 0 { result[run.range].swiftUI.kern = nil }
            result[run.range][KeyCapAttribute.self] = nil
        }
        return result
    }

    // MARK: The window

    /// How far a window's line that starts with a key moves right, so the
    /// key's outline starts where the other lines' text does (the line rule,
    /// `TaskBoxLine`): its air, or what the line has left after its last
    /// letter. Not in a table's cell, whose padding holds the outline.
    static func roomAtLineStart(in text: NSAttributedString, line: NSRange, fragment: NSRect, used: NSRect) -> CGFloat {
        guard line.length > 0, line.location < text.length,
              (text.attribute(.keyCap, at: line.location, effectiveRange: nil) as? Int ?? 0) > 0,
              let font = text.attribute(.font, at: line.location, effectiveRange: nil) as? NSFont else { return 0 }
        let style = text.attribute(.paragraphStyle, at: line.location, effectiveRange: nil) as? NSParagraphStyle
        guard style?.textBlocks.isEmpty ?? true else { return 0 }
        let wanted = air(font.pointSize) - (used.minX - fragment.minX)
        var end = used.maxX
        if fragment.maxX - end < wanted {
            // A wrapped line's last space may go past the edge: nobody sees it.
            let seen = withoutEndSpace(line, in: text.string as NSString)
            if seen.length < line.length, !text.containsAttachments(in: seen) {
                let letters = CTLineCreateWithAttributedString(text.attributedSubstring(from: seen))
                end = min(end, used.minX + CTLineGetTypographicBounds(letters, nil, nil, nil))
            }
        }
        return max(min(wanted, fragment.maxX - end), 0)
    }

    /// `range` of `text` without the white space at its end.
    static func withoutEndSpace(_ range: NSRange, in text: NSString) -> NSRange {
        let last = text.rangeOfCharacter(from: .whitespacesAndNewlines.inverted, options: .backwards, range: range)
        return NSRange(location: range.location, length: last.location == NSNotFound ? 0 : NSMaxRange(last) - range.location)
    }
}

extension DocumentSelectionLayoutManager {
    /// The outlines of the keys among `glyphs`: over their grounds, the
    /// selection and a Find match, under the letters. A text without a key
    /// pays one check: it has no line rule (`TaskBoxLine.marks`).
    func drawKeyCaps(forGlyphRange glyphs: NSRange, at origin: NSPoint) {
        guard delegate != nil, let storage = textStorage, let context = NSGraphicsContext.current?.cgContext else { return }
        let drawn = characterRange(forGlyphRange: glyphs, actualGlyphRange: nil)
        storage.enumerateAttribute(.keyCap, in: drawn) { value, part, _ in
            guard let number = value as? Int, number > 0,
                  let font = storage.attribute(.font, at: part.location, effectiveRange: nil) as? NSFont else { return }
            let ink = storage.attribute(.foregroundColor, at: part.location, effectiveRange: nil) as? NSColor ?? .textColor
            var key = NSRange()   // the whole key, whatever part of it is drawn
            _ = storage.attribute(.keyCap, at: part.location, longestEffectiveRange: &key,
                                  in: NSRange(location: 0, length: storage.length))
            // Its rightmost character holds the next key's air too, when that
            // one follows at once.
            let air = KeyCap.air(font.pointSize), rise = KeyCap.rise(font.pointSize)
            var spare: CGFloat = 0
            storage.enumerateAttribute(.kern, in: key) { kern, _, _ in spare = max(spare, (kern as? CGFloat ?? 0) - air) }
            let end = NSMaxRange(key)
            key = glyphRange(forCharacterRange: key, actualCharacterRange: nil)
            var glyph = key.location
            while glyph < NSMaxRange(key) {
                var line = NSRange()
                let fragment = lineFragmentRect(forGlyphAt: glyph, effectiveRange: &line, withoutAdditionalLayout: true)
                    .offsetBy(dx: origin.x, dy: origin.y)
                let baseline = fragment.minY + location(forGlyphAt: glyph).y
                // A key the line breaks ends at its last letter there.
                var piece = characterRange(forGlyphRange: NSIntersectionRange(key, line), actualGlyphRange: nil)
                let broken = NSMaxRange(piece) < end
                if broken { piece = KeyCap.withoutEndSpace(piece, in: storage.string as NSString) }
                let letters = glyphRange(forCharacterRange: piece, actualCharacterRange: nil)
                for rect in lineGlyphRects(forGlyphRange: letters, origin: origin).rects {
                    // Inside the line (the text ends with the last one), on
                    // whole device pixels: a sharp line at 1x too.
                    let left = max(rect.minX - air, origin.x)
                    let right = min(rect.maxX + (broken ? air : -spare), fragment.maxX)
                    let top = max(baseline - rise.above, fragment.minY)
                    let box = context.convertToDeviceSpace(
                        CGRect(x: left, y: top, width: right - left,
                               height: min(baseline + rise.below, fragment.maxY) - top))
                    let x = box.minX.rounded(), y = box.minY.rounded()
                    KeyCap.draw(context.convertToUserSpace(CGRect(x: x, y: y, width: box.maxX.rounded() - x,
                                                                  height: box.maxY.rounded() - y)), ink: ink, in: context)
                }
                glyph = NSMaxRange(line)
            }
        }
    }
}
