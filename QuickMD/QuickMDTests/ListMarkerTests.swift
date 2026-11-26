import XCTest
import SwiftUI
import AppKit

/// List item markers (v1.17, `ListMarker`): ONE reader answers "is this
/// line an item, which kind, where does its marker end, where does its text
/// start, is it empty?" for every reader of a marker, with a scan of the
/// line's bytes instead of the regular expressions each reader had.
///
/// Expected values come from GitHub's renderer (`gh api markdown -f
/// mode=gfm`, 2026-11-26, generic sample text) or from the readers it
/// replaced, kept here as the oracle.
final class ListMarkerTests: XCTestCase {

    // MARK: - The marker reader

    /// The readers until 1.16, kept as the oracle: `classify`'s three
    /// patterns (the task pattern on the line, `- `/`* `/`+ ` and
    /// `^([0-9]{1,9})[.)][ \t]` on the trimmed line), the drawn text after
    /// the marker, the ordered number and delimiter, `canInterruptParagraph`
    /// and `ListNesting.contentColumn(ofItem:)` as they were written.
    private enum Pre117 {
        static let task = try! NSRegularExpression(pattern: #"^([ \t]*)[-*+][ \t]+\[([ xX])\][ \t]+(.*)$"#)
        static let header = try! NSRegularExpression(pattern: MarkdownTheme.headerPattern)
        static let ordered = #"^([0-9]{1,9})[.)][ \t]"#

        static func trimmed(_ line: String) -> String {
            line.trimmingCharacters(in: MarkdownRenderer.markerWhitespace)
        }
        static func isListItem(_ line: String) -> Bool {
            if MarkdownRenderer.isBlankLine(line) { return false }
            let t = trimmed(line)
            let range = NSRange(line.startIndex..., in: line)
            if header.firstMatch(in: line, range: range) != nil { return false }
            if MarkdownRenderer.isRuleRun(t) { return false }
            if task.firstMatch(in: line, range: range) != nil { return true }
            if ["- ", "* ", "+ "].contains(where: { t.hasPrefix($0) }) { return true }
            return t.range(of: ordered, options: .regularExpression) != nil
        }
        /// What `renderLine` drew after the marker, and whether it was a task.
        static func drawn(_ line: String) -> (text: String, task: Bool?)? {
            guard isListItem(line) else { return nil }
            let range = NSRange(line.startIndex..., in: line)
            if let m = task.firstMatch(in: line, range: range),
               let check = Range(m.range(at: 2), in: line), let content = Range(m.range(at: 3), in: line) {
                return (String(line[content]), line[check] != " ")
            }
            let t = trimmed(line)
            if ["- ", "* ", "+ "].contains(where: { t.hasPrefix($0) }) { return (String(t.dropFirst(2)), nil) }
            guard let m = t.range(of: ordered, options: .regularExpression) else { return nil }
            return (String(t[m.upperBound...]), nil)
        }
        static func number(_ line: String) -> (Int, Character)? {
            let t = trimmed(line)
            guard t.range(of: ordered, options: .regularExpression) != nil else { return nil }
            let digits = t.prefix(while: { $0.isASCII && $0.isNumber })
            return (Int(digits) ?? 1, t[digits.endIndex])
        }
        static func canInterruptParagraph(_ line: String) -> Bool {
            guard isListItem(line) else { return false }
            let t = trimmed(line)
            if let marker = t.range(of: #"^[0-9]{1,9}[.)]"#, options: .regularExpression) {
                guard Int(t[marker].dropLast()) == 1 else { return false }
                return !MarkdownRenderer.isBlankLine(t[marker.upperBound...])
            }
            return !MarkdownRenderer.isBlankLine(t.dropFirst(2))
        }
        static func contentColumn(ofItem line: String) -> Int {
            var column = 0
            var index = line.startIndex
            while index < line.endIndex, line[index] == " " || line[index] == "\t" {
                column += line[index] == "\t" ? 4 - column % 4 : 1
                index = line.index(after: index)
            }
            if index < line.endIndex, "-*+".contains(line[index]) {
                column += 1
                index = line.index(after: index)
            } else {
                while index < line.endIndex, line[index].isASCII, line[index].isNumber {
                    column += 1
                    index = line.index(after: index)
                }
                if index < line.endIndex { column += 1; index = line.index(after: index) }
            }
            let markerEnd = column
            while index < line.endIndex, line[index] == " " || line[index] == "\t" {
                column += line[index] == "\t" ? 4 - column % 4 : 1
                index = line.index(after: index)
            }
            let spaces = column - markerEnd
            if index == line.endIndex || spaces > 4 { return markerEnd + 1 }
            return column
        }
    }

    /// The one reader answers as the pre-1.17 readers did for EVERY string
    /// of up to five characters over `-` `*` `1` `0` `.` `)` space tab `[`
    /// `]` `x` (177 155 strings) and a list of longer ones: whether a line is
    /// an item, the text it draws (as `renderLine` sees it: soft-break
    /// joined, trailing white space gone), the number and delimiter, whether
    /// it may interrupt a paragraph, and its content column.
    func testTheMarkerReaderAnswersAsThePre117ReadersDid() {
        let alphabet: [Character] = ["-", "*", "1", "0", ".", ")", " ", "\t", "[", "]", "x"]
        var strings = [""]
        var level = [""]
        for _ in 1...5 {
            level = level.flatMap { prefix in alphabet.map { prefix + String($0) } }
            strings += level
        }
        strings += ["+ x", "007. a", "1234567890. a", "999999999. a", "# x", "#\tx", "\u{00A0}- a", "1.\u{00A0}a",
                    "١. a", "- [X] y", "-\t[x]\tz", "  * [ ]  two  ", "  10) ten", "-  - x", "- [ ]a", "\t\t1. a"]
        var checked = 0
        for s in strings {
            let line = String(s.reversed().drop(while: { $0 == " " || $0 == "\t" }).reversed())
            XCTAssertEqual(MarkdownRenderer.isListItem(s), Pre117.isListItem(s), s.debugDescription)
            XCTAssertEqual(MarkdownRenderer.canInterruptParagraph(s), Pre117.canInterruptParagraph(s),
                           s.debugDescription)
            // A line ListNesting reads as an item: the same content column.
            if Pre117.isListItem(s) {
                XCTAssertEqual(ListNesting.contentColumn(ofItem: s), Pre117.contentColumn(ofItem: s), s.debugDescription)
            }
            // A line `renderLine` drew as an item (soft-break joined, so
            // without trailing white space): the same text, task and number.
            guard Pre117.isListItem(line), let marker = MarkdownRenderer.listMarker(line) else { continue }
            checked += 1
            let drawn = MarkdownRenderer.drawnItem(line, markers: [marker])
            let old = Pre117.drawn(line)
            XCTAssertEqual(drawn.text, old?.text, s.debugDescription)
            XCTAssertEqual(drawn.task, old?.task, s.debugDescription)
            if case .ordered(let number, let delimiter) = marker.kind {
                XCTAssertEqual(number, Pre117.number(line)?.0, s.debugDescription)
                XCTAssertEqual(delimiter, Pre117.number(line)?.1, s.debugDescription)
            } else {
                XCTAssertNil(Pre117.number(line), s.debugDescription)
            }
        }
        XCTAssertEqual(strings.count, 177_172)
        XCTAssertGreaterThan(checked, 4_000)
    }

    /// A marker is followed by a space, a tab or the end of the line; the
    /// white space around it is spaces and tabs only, the digits ASCII and
    /// at most nine (GitHub: `<p>-x</p>`, `<p>1234567890. a</p>`,
    /// `<p>١. a</p>`, `<p> - a</p>` after a no-break space).
    func testWhatIsAMarker() throws {
        for line in ["-", "- ", "-\t", "*", "+", "1.", "1)", "999999999.", "  - a", "\t1. a", "-\tx"] {
            XCTAssertNotNil(ListMarker.read(line), line.debugDescription)
        }
        for line in ["-x", "1.x", "1234567890. a", "١. a", "\u{00A0}- a", "1.\u{00A0}a", "a. b", ".", ""] {
            XCTAssertNil(ListMarker.read(line), line.debugDescription)
        }
        let empty = try XCTUnwrap(ListMarker.read("  1.  "))
        XCTAssertTrue(empty.isEmpty)
        XCTAssertEqual(empty.column, 2)
        XCTAssertEqual(empty.contentColumn, 5)     // marker end + 1 (CommonMark)
        XCTAssertEqual(empty.kind, .ordered(number: 1, delimiter: "."))
        let item = try XCTUnwrap(ListMarker.read("007) seven"))
        XCTAssertEqual(item.kind, .ordered(number: 7, delimiter: ")"))
        XCTAssertFalse(item.isEmpty)
        XCTAssertEqual(item.contentColumn, 5)
        // A rule is no item, before any marker reading.
        XCTAssertNil(MarkdownRenderer.listMarker("- - -"))
        XCTAssertNil(MarkdownRenderer.listMarker(" * * * "))
    }
}
