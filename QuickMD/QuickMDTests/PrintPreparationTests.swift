import XCTest
import AppKit

/// `PrintPreparation`: File ▸ Print and File ▸ Export as PDF hand the page
/// generator the same `PrintableDocument` — the light parse plus a picture
/// for every Mermaid diagram that rendered (until 1.17 Print passed none, so
/// every diagram printed as its source). The diagram renderer is injected:
/// `MermaidPDFRenderer` and the generator (MarkdownExport.swift) are not in
/// the test target, so what reaches the generator is checked here, and the
/// wiring of the two commands to `PDFExportManager.prepare` in the GUI.
@MainActor
final class PrintPreparationTests: XCTestCase {

    private static let document = """
        # Diagrams

        ```mermaid
        graph TD
          A-->B
        ```

        ```swift
        let notADiagram = 1
        ```

        <details>
        <summary>Closed section</summary>

        ```mermaid
        sequenceDiagram
          A->>B: hi
        ```

        </details>

        - an item

          ```mermaid
          graph LR
            C-->D
          ```

        ```svg
        <svg xmlns="http://www.w3.org/2000/svg" width="4" height="4"/>
        ```

        ```mermaid
        graph TD
          A-->B
        ```
        """

    private static let first = "graph TD\n  A-->B"
    private static let inDetails = "sequenceDiagram\n  A->>B: hi"
    private static let inItem = "graph LR\n  C-->D"

    /// A renderer that answers from `pictures` and records what it was asked.
    private final class FakeRenderer {
        var pictures: [String: NSImage] = [:]
        var requests: [[String]] = []

        func render(_ sources: [String]) -> [String: NSImage] {
            requests.append(sources)
            return pictures.filter { sources.contains($0.key) }
        }
    }

    private func picture() -> NSImage { NSImage(size: NSSize(width: 8, height: 8)) }

    private func diagramBlocks(_ blocks: [MarkdownBlock]) -> [(block: MarkdownBlock, source: String)] {
        blocks.compactMap { block in
            if case .mermaidDiagram(let source) = block.content { return (block, source) }
            return nil
        }
    }

    // MARK: Which blocks need a picture

    func testEveryMermaidBlockNeedsAPictureInDocumentOrder() {
        let blocks = MarkdownBlockParser(colorScheme: .light).parse(Self.document)
        XCTAssertEqual(PrintPreparation.diagramSources(in: blocks),
                       [Self.first, Self.inDetails, Self.inItem, Self.first],
                       "top level, inside a closed <details> (print shows it open), under a list item, "
                       + "and a repeat — never the swift or svg fence")
        XCTAssertEqual(PrintPreparation.diagramSources(in: MarkdownBlockParser(colorScheme: .light)
                        .parse("Text\n\n```js\nx\n```\n")), [])
    }

    // MARK: What the generator receives

    func testEveryRenderedDiagramReachesTheGenerator() async {
        let renderer = FakeRenderer()
        let pictures = [Self.first: picture(), Self.inDetails: picture(), Self.inItem: picture()]
        renderer.pictures = pictures

        let prepared = await PrintPreparation.prepare(documentText: Self.document) { renderer.render($0) }

        XCTAssertEqual(renderer.requests, [[Self.first, Self.inDetails, Self.inItem, Self.first]],
                       "one request with every diagram of the document")
        let diagrams = diagramBlocks(prepared.blocks)
        XCTAssertEqual(diagrams.count, 4)
        for diagram in diagrams {
            XCTAssertTrue(prepared.diagramImage(for: diagram.block) === pictures[diagram.source],
                          "\(diagram.source) prints as its picture")
        }
        for block in prepared.blocks where diagramBlocks([block]).isEmpty {
            XCTAssertNil(prepared.diagramImage(for: block), "only diagrams print as a diagram picture")
        }
    }

    func testADiagramThatFailsPrintsItsSourceAndTheRestPrints() async {
        let renderer = FakeRenderer()
        let survivor = picture()
        renderer.pictures = [Self.inDetails: survivor]   // the other two failed or timed out

        let prepared = await PrintPreparation.prepare(documentText: Self.document) { renderer.render($0) }

        let all = MarkdownBlockParser(colorScheme: .light).parse(Self.document)
        XCTAssertEqual(prepared.blocks.map(\.id), all.map(\.id), "every block still prints")
        for diagram in diagramBlocks(prepared.blocks) {
            if diagram.source == Self.inDetails {
                XCTAssertTrue(prepared.diagramImage(for: diagram.block) === survivor)
            } else {
                XCTAssertNil(prepared.diagramImage(for: diagram.block),
                             "\(diagram.source) falls back to its styled source")
            }
        }
        XCTAssertEqual(Set(prepared.diagramImages.keys), [Self.inDetails],
                       "the generator receives no picture for a failed diagram")
    }

    func testADocumentWithoutDiagramsNeverAsksTheRenderer() async {
        let renderer = FakeRenderer()
        let prepared = await PrintPreparation.prepare(documentText: "# Title\n\nText.\n") { renderer.render($0) }
        XCTAssertEqual(renderer.requests, [], "no web view for a document without diagrams")
        XCTAssertTrue(prepared.diagramImages.isEmpty)
        XCTAssertFalse(prepared.blocks.isEmpty)
    }

    /// Print stays light at 1.0 zoom with the Settings fonts: the prepared
    /// blocks are exactly what `MarkdownBlockParser(colorScheme: .light)`
    /// makes, and the dump below tells that parse from a dark and a zoomed
    /// one (compared with each other, never with stored colours or sizes).
    func testThePrintParseIsLightAtActualSize() async {
        let text = "# Title\n\nBody with a [link](https://example.com) and `code`.\n\n> Quote\n"
        let prepared = await PrintPreparation.prepare(documentText: text) { _ in [:] }

        func dump(_ blocks: [MarkdownBlock]) -> [String] {
            blocks.flatMap { block -> [String] in
                guard case .text(let attributed) = block.content,
                      let ns = try? NSAttributedString(attributed, including: \.appKit) else {
                    return ["\(block.id) \(block.content)"]
                }
                var runs: [String] = []
                ns.enumerateAttributes(in: NSRange(location: 0, length: ns.length)) { attributes, range, _ in
                    let font = attributes[.font] as? NSFont
                    let colour = (attributes[.foregroundColor] as? NSColor)?.usingColorSpace(.sRGB)
                    let rgba = colour.map { [$0.redComponent, $0.greenComponent, $0.blueComponent, $0.alphaComponent]
                        .map { String(format: "%.3f", $0) }.joined(separator: ",") } ?? "-"
                    let size = font.map { String(format: "%.2f", $0.pointSize) } ?? "-"
                    runs.append("\(block.id) \"\(ns.attributedSubstring(from: range).string)\" "
                                + "\(font?.fontName ?? "-") \(size) \(rgba)")
                }
                return runs
            }
        }

        let light = MarkdownBlockParser(colorScheme: .light).parse(text)
        let dark = MarkdownBlockParser(colorScheme: .dark).parse(text)
        let zoomed = MarkdownBlockParser(theme: MarkdownTheme.exportTheme(for: .light), fontScale: 1.5).parse(text)
        XCTAssertEqual(dump(prepared.blocks), dump(light))
        XCTAssertNotEqual(dump(light), dump(dark), "the dump sees the colour scheme")
        XCTAssertNotEqual(dump(light), dump(zoomed), "the dump sees the zoom")
    }

    // MARK: One print per window at a time

    func testASecondPrintOfTheSameWindowIsRefusedUntilTheFirstIsReady() {
        // Both objects stay alive for the whole test: a freed one's address
        // (its identity) could be reused by the next.
        let objectA = NSObject(), objectB = NSObject()
        let windowA = ObjectIdentifier(objectA), windowB = ObjectIdentifier(objectB)
        var preparing = PrintsInPreparation()

        XCTAssertTrue(preparing.begin(windowA))
        XCTAssertFalse(preparing.begin(windowA), "a second ⌘P while the diagrams render")
        XCTAssertTrue(preparing.begin(windowB), "another window prints freely")
        XCTAssertTrue(preparing.begin(nil), "no key window is a key of its own")
        XCTAssertFalse(preparing.begin(nil))

        preparing.end(windowA)
        XCTAssertTrue(preparing.begin(windowA), "the next Print once the panel is up")
        XCTAssertFalse(preparing.begin(windowB))
        withExtendedLifetime((objectA, objectB)) {}
    }
}
