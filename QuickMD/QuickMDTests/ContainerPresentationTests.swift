import XCTest
import AppKit

/// `<details>` on the view side (`ContainerPresentation.swift`): what the
/// list shows and the cost of deep nesting.
///
/// Negative controls (each checked by breaking the code on purpose and
/// seeing the named test fail):
/// - keys made of the positional id → `testKeysAreCaptionsWithOrdinalsAndIdsStayPositional`;
/// - the per-body (quadratic) container tagging → `testTenThousandNestedDetailsCostLinearTime`.
final class ContainerPresentationTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String, fontScale: CGFloat = 1) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme, fontScale: fontScale).parse(markdown)
    }

    private func plainText(_ block: MarkdownBlock) -> String? {
        if case .text(let attr) = block.content {
            return String(attr.characters).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return nil
    }

    private func table(_ count: Int, width: CGFloat = 500) -> BlockHeightTable {
        BlockHeightTable(heights: (0..<count).map { CGFloat(10 + $0) }, kinds: Array(repeating: .exact, count: count),
                         contentWidth: width, spacingAbove: (0..<count).map { $0 == 0 ? 0 : 7 })
    }

    // MARK: - V5: nesting costs one number per block

    func testABlockStoresItsInnermostContainerAndContainersTheirParent() {
        let blocks = parse("<details>\n<summary>O</summary>\n\n<details>\n<summary>I</summary>\n\ndeep\n</details>\n\nouter\n</details>")
        XCTAssertEqual(blocks.map { plainText($0) }, ["O", "I", "deep", "outer"])
        XCTAssertEqual(blocks.map(\.container), [nil, 0, 1, 0])
        XCTAssertEqual(blocks.compactMap(\.opensContainer).map(\.parent), [nil, 0])
    }

    /// 10 000 unclosed `<details>` (100 KB): the parse and the presentation
    /// stay linear in the count.
    func testTenThousandNestedDetailsCostLinearTime() {
        func work(_ count: Int) -> (text: String, table: BlockHeightTable) {
            let text = String(repeating: "<details>\n", count: count)
            return (text, table(parse(text).count))
        }
        func run(_ input: (text: String, table: BlockHeightTable)) -> (blocks: [MarkdownBlock], shown: Int) {
            let blocks = parse(input.text)
            let shown = ContainerPresentation(blocks: blocks, table: input.table, rhythm: [], fontScale: 1,
                                              isOpen: { $0.kind.isOpenByDefault })
            return (blocks, shown.blocks.count)
        }
        // What the timed work does, at the full size.
        let full = run(work(10_000))
        XCTAssertEqual(full.blocks.compactMap(\.opensContainer).count, 10_000)
        XCTAssertEqual(full.shown, 1, "every body closed: only the outermost summary")
        XCTAssertEqual(full.blocks.last?.opensContainer?.parent, 9_998)

        let cost = CostScaling.compare(small: 1_250, limit: 24) { count in
            let input = work(count)
            return { _ = run(input) }
        }
        XCTAssertLessThan(cost.ratio, 24, cost.description)
    }

    // MARK: - Keys

    func testKeysAreCaptionsWithOrdinalsAndIdsStayPositional() {
        let blocks = parse("<details>\n<summary>Same</summary>\n</details>\n\n<details>\n<summary>Same</summary>\n</details>\n\n<details>\n</details>")
        let containers = blocks.compactMap(\.opensContainer)
        XCTAssertEqual(containers.map(\.id), [0, 1, 2])
        XCTAssertEqual(containers.map(\.key), [HTMLContainer.key(caption: "Same", ordinal: 0),
                                               HTMLContainer.key(caption: "Same", ordinal: 1),
                                               HTMLContainer.key(caption: "Details", ordinal: 0)])
        XCTAssertNotEqual(HTMLContainer.key(caption: "1:a", ordinal: 0), HTMLContainer.key(caption: "a", ordinal: 1))
    }
}
