import XCTest
import AppKit

/// Places (`NavigationPlaces.swift`, v1.17 T2a): the one rule that finds a
/// place again (`AnchorResolver`, shared with the list's anchor restore),
/// and the proof that the Release build observes no scrolling — a place is
/// read when asked, never kept up to date.
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - the first row with the content instead of the nearest →
///   `testTheNearestRowWithTheContentWinsOverTheFirst`,
///   `testTheResolverAnswersAsTheListsRuleDid`;
/// - the hint not looked at first (the scan from row 0) →
///   `testTheHintIsOneLookWhateverTheDocumentsSize`;
/// - a scan that does not stop once no row can be nearer →
///   `testTheScanStopsOnceNoRowCanBeNearer`;
/// - a `boundsDidChangeNotification` observer outside `#if DEBUG` →
///   `testTheReleaseBuildObservesNoScrolling`.
///
/// What only the window shows (no view is in the test target): the
/// coordinator reading the place from its geometry.
final class NavigationPlacesTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, fontScale: CGFloat = 1,
                       theme: MarkdownTheme? = nil) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme ?? self.theme, fontScale: fontScale).parse(markdown)
    }

    /// What a row shows, in a word: a heading's title, a paragraph's text.
    private func label(_ block: MarkdownBlock) -> String {
        switch block.content {
        case .heading(_, let title, _): return title
        case .text(let attr): return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        default: return "<\(block.id)>"
        }
    }

    private func rows(_ label: String, in blocks: [MarkdownBlock]) -> [Int] {
        blocks.indices.filter { self.label(blocks[$0]) == label }
    }

    private func row(_ label: String, in blocks: [MarkdownBlock], file: StaticString = #filePath,
                     line: UInt = #line) -> Int {
        guard let row = rows(label, in: blocks).first else {
            XCTFail("no row \"\(label)\" in \(blocks.map(self.label))", file: file, line: line)
            return 0
        }
        return row
    }

    private func place(_ label: String, in blocks: [MarkdownBlock], offset: CGFloat = 0,
                       file: StaticString = #filePath, line: UInt = #line) -> NavigationPlace {
        let row = row(label, in: blocks, file: file, line: line)
        return NavigationPlace(block: blocks[row], row: row, offset: offset)
    }

    private static let rule = String(repeating: "\u{2500}", count: 32)

    private let document = """
        # Guide

        Intro paragraph.

        ## Install

        Step one of the install.

        ---

        ## Use

        Same words.

        ---

        Same words.

        ## Reference

        The last paragraph of the reference.
        """
    func testTheFixtureIsOneRowPerBlock() {
        XCTAssertEqual(parse(document).map(label),
                       ["Guide", "Intro paragraph.", "Install", "Step one of the install.", Self.rule, "Use",
                        "Same words.", Self.rule, "Same words.", "Reference", "The last paragraph of the reference."])
    }

    func testTheNearestRowWithTheContentWinsOverTheFirst() {
        let blocks = parse(document)
        let rules = rows(Self.rule, in: blocks)
        XCTAssertEqual(rules.count, 2)
        // The SECOND rule, read before the intro paragraph was deleted: its
        // hint now points one row past it, and the nearest rule is it, not
        // the first one.
        let second = NavigationPlace(block: blocks[rules[1]], row: rules[1], offset: 0)
        let shorter = parse(document.replacingOccurrences(of: "Intro paragraph.\n\n", with: ""))
        let shorterRules = rows(Self.rule, in: shorter)
        XCTAssertEqual(AnchorResolver.resolve(second, in: shorter), .init(row: shorterRules[1], match: .signature))
        // With rows known to be the same, the hint is taken as it is.
        XCTAssertEqual(AnchorResolver.resolve(second, in: shorter, sameRows: true), .init(row: rules[1], match: .hint))
    }

    /// The list's anchor restore asks the resolver now; before 1.17 it had
    /// its own scan (`nearestSignatureMatch`, then the first block at or
    /// after the line, then the last row). Same answers, every row of every
    /// edit, hints inside and outside the document.
    func testTheResolverAnswersAsTheListsRuleDid() {
        func oldRule(_ signature: String, _ sourceLine: Int, near row: Int, in blocks: [MarkdownBlock]) -> Int {
            var best: Int?
            var bestDistance = Int.max
            for (index, block) in blocks.enumerated() {
                if index > row, index - row >= bestDistance { break }
                guard block.anchorSignature == signature else { continue }
                let distance = abs(index - row)
                if distance < bestDistance {
                    best = index
                    bestDistance = distance
                }
            }
            return best ?? blocks.firstIndex { $0.sourceLine >= sourceLine } ?? (blocks.count - 1)
        }
        let original = parse(document)
        let edits = [
            document,
            "Added.\n\n" + document,
            document.replacingOccurrences(of: "Intro paragraph.\n\n", with: ""),
            document.replacingOccurrences(of: "Same words.", with: "Other words."),
            document.replacingOccurrences(of: "## Use\n\n", with: "## Use\n\n---\n\n"),
            "# Guide\n\nIntro paragraph.",
        ]
        var compared = 0
        for edit in edits {
            let blocks = parse(edit)
            for (row, block) in original.enumerated() {
                for hint in [row, row - 3, row + 2, original.count + 4] {
                    let new = AnchorResolver.resolve(rowHint: hint, signature: block.anchorSignature,
                                                     sourceLine: block.sourceLine, in: blocks)?.row ?? (blocks.count - 1)
                    XCTAssertEqual(new, oldRule(block.anchorSignature, block.sourceLine, near: hint, in: blocks),
                                   "row \(row) hint \(hint) in \(blocks.map(label))")
                    compared += 1
                }
            }
        }
        XCTAssertEqual(compared, edits.count * original.count * 4)
    }

    func testTheHintIsOneLookWhateverTheDocumentsSize() {
        for count in [100, 400] {
            let blocks = parse((0..<count).map { "Paragraph \($0)." }.joined(separator: "\n\n"))
            let target = count - 3
            var work = 0
            let found = AnchorResolver.resolve(rowHint: target, sourceLine: blocks[target].sourceLine, in: blocks,
                                               sameRows: false, work: &work,
                                               matches: { $0.anchorSignature == blocks[target].anchorSignature })
            XCTAssertEqual(found, .init(row: target, match: .hint))
            XCTAssertEqual(work, 1, "\(count) blocks")
        }
    }

    func testTheScanStopsOnceNoRowCanBeNearer() {
        // The block the reader was on moved 5 rows down (five paragraphs
        // added above); the scan looks at the rows up to it and stops: what
        // it costs does not grow with the document.
        var costs: [Int] = []
        for count in [100, 400] {
            let paragraphs = (0..<count).map { "Paragraph \($0)." }
            let before = parse(paragraphs.joined(separator: "\n\n"))
            let after = parse((["A.", "B.", "C.", "D.", "E."] + paragraphs).joined(separator: "\n\n"))
            let reader = 40
            var work = 0
            let signature = before[reader].anchorSignature
            let found = AnchorResolver.resolve(rowHint: reader, sourceLine: before[reader].sourceLine, in: after,
                                               sameRows: false, work: &work, matches: { $0.anchorSignature == signature })
            XCTAssertEqual(found, .init(row: reader + 5, match: .signature))
            costs.append(work)
        }
        XCTAssertEqual(costs[0], costs[1], "the same work at 100 and 400 blocks")
        XCTAssertLessThanOrEqual(costs[0], 40 + 2 * 5 + 2)
    }

    /// Release builds observe no clip-view change — no observer of the clip's
    /// bounds or of live scrolling outside `#if DEBUG` in any app source — so
    /// nothing can run per scroll frame. A place is read when asked
    /// (`DocumentReadingPosition.place`), never kept up to date.
    func testTheReleaseBuildObservesNoScrolling() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "swift" && !$0.path.contains("/SwiftMath/") }
        XCTAssertGreaterThan(files.count, 50, "the app's sources at \(sources.path)")
        let perFrame = ["boundsDidChange", "BoundsDidChange", "didLiveScroll", "DidLiveScroll"]
        var debugOnlyHits = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            // A stack of the `#if` regions the line is in: true = a DEBUG branch.
            var regions: [Bool] = []
            for (number, line) in text.components(separatedBy: "\n").enumerated() {
                let directive = line.trimmingCharacters(in: .whitespaces)
                if directive.hasPrefix("#if ") {
                    let condition = (directive.dropFirst(4).components(separatedBy: "//").first ?? "")
                        .trimmingCharacters(in: .whitespaces)
                    regions.append(condition == "DEBUG" || condition.hasPrefix("DEBUG &&"))
                    continue
                }
                if directive.hasPrefix("#elseif") || directive == "#else" {
                    if !regions.isEmpty { regions[regions.count - 1] = false }
                    continue
                }
                if directive == "#endif" {
                    _ = regions.popLast()
                    continue
                }
                guard perFrame.contains(where: { line.contains($0) }) else { continue }
                if regions.contains(true) {
                    debugOnlyHits += 1
                } else {
                    XCTFail("\(file.lastPathComponent):\(number + 1) observes scrolling in Release: \(directive)")
                }
            }
        }
        XCTAssertGreaterThan(debugOnlyHits, 0, "the DEBUG clip log is still found (the scan reads the right files)")
    }
}
