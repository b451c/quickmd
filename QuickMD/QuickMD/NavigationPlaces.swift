import Foundation
import CoreGraphics

// MARK: - Places (v1.17 T2a)
//
// A PLACE is where a reader is in a document, in terms that outlive the
// parse it was read from: the block at the top of the content area and how
// far below that block's top the content top is.
//
//  * It is asked for ON DEMAND — `DocumentReadingPosition.place()`, which
//    the list's coordinator answers from its scroll geometry at that moment
//    — never published or observed per scroll. The Release build observes
//    no clip-view change, and nothing here makes it start: a reader who
//    scrolls pays nothing for Back / Forward.
//  * It is found again by `AnchorResolver`, the ONE rule the list's own
//    scroll-anchor restore uses too (`VirtualBlockList.Coordinator.restore`),
//    so a place survives a re-parse (the file changed on disk, a zoom, a
//    theme) exactly as the reader's scroll position does.
//  * It is gone to by an ORDINARY scroll request
//    (`VirtualBlockList.Anchor.offset`, `MarkdownView.requestScroll`): a
//    place inside a folded section or a closed `<details>` is revealed on
//    the way like any other jump.
//
// Compiled into the app and the test target (no view code).

/// Where the reader is, or was: a block and the content top's offset below
/// that block's top.
///
/// The block is named three ways, strongest first, because a place outlives
/// the parse it was read from: `rowHint` — its row in the PARSE (a document
/// row: never a row of the list, which leaves folded sections and closed
/// `<details>` out), `signature` — its content fingerprint
/// (`MarkdownBlock.anchorSignature`), `sourceLine` — the line it starts on.
/// Only `AnchorResolver` reads them.
struct NavigationPlace: Equatable {
    let sourceLine: Int
    let signature: String
    let rowHint: Int
    /// Points below the block's top in the layout the place was read from;
    /// negative when the content top was in the space above the block.
    let offset: CGFloat

    init(sourceLine: Int, signature: String, rowHint: Int, offset: CGFloat) {
        self.sourceLine = sourceLine
        self.signature = signature
        self.rowHint = rowHint
        self.offset = offset
    }

    /// `offset` below the top of `block`, the parse's row `row` (a jump's
    /// target: its top, as the jump puts it).
    init(block: MarkdownBlock, row: Int, offset: CGFloat = 0) {
        self.init(sourceLine: block.sourceLine, signature: block.anchorSignature, rowHint: row, offset: offset)
    }

    /// The same block of the same parse as `other` (the offsets may differ).
    func isSameBlock(as other: NavigationPlace) -> Bool {
        rowHint == other.rowHint && signature == other.signature
    }

    /// This place, its block found at the parse's row `row` now: the next
    /// lookup starts there.
    func withRowHint(_ row: Int) -> NavigationPlace {
        NavigationPlace(sourceLine: sourceLine, signature: signature, rowHint: row, offset: offset)
    }
}

// MARK: - Finding a place again

/// Finds a block again in another parse — or another set of the list's
/// rows — of the same document. The ONE rule for the list's scroll anchor
/// (`restore` after a re-parse that changed the shape), for Go ▸ Back /
/// Forward, and for whatever else stores a place (T2c: a document reopened
/// where the reader stopped hands its own `matches`, a stored hash):
///
/// 1. `sameRows` — the caller knows the rows are the ones the hint was read
///    from (the list: the same number of rows) → the hint itself.
/// 2. The block at the hint still has the place's content → the hint (the
///    same text parsed again: a zoom, a theme; an edit elsewhere that kept
///    the rows). One look, whatever the document's size.
/// 3. The NEAREST row with that content — nearest, not first: a document
///    may repeat a block (two `---`, the same short paragraph), and after an
///    edit the block is still within a few rows of where it was. One pass
///    that stops as soon as no later row can be nearer.
/// 4. The first block starting at or after the place's source line — the
///    block itself was edited.
///
/// Nil when none finds a row (no blocks, or the document now ends before
/// that line): the caller decides. The list's anchor falls back to its last
/// row; Back and Forward drop the entry rather than land somewhere else.
/// Steps 2 and 3 answer exactly what the list's pre-1.17 rule answered
/// (`nearestSignatureMatch`): the hint is the one row at distance 0.
enum AnchorResolver {
    enum Match: Equatable {
        /// Steps 1 and 2: the hint.
        case hint
        /// Step 3: the nearest row with the same content.
        case signature
        /// Step 4: the first block at or after the source line.
        case sourceLine
    }

    struct Resolution: Equatable {
        let row: Int
        let match: Match
    }

    static func resolve(_ place: NavigationPlace, in blocks: [MarkdownBlock],
                        sameRows: Bool = false) -> Resolution? {
        resolve(rowHint: place.rowHint, signature: place.signature, sourceLine: place.sourceLine,
                in: blocks, sameRows: sameRows)
    }

    static func resolve(rowHint: Int, signature: String, sourceLine: Int, in blocks: [MarkdownBlock],
                        sameRows: Bool = false) -> Resolution? {
        var work = 0
        return resolve(rowHint: rowHint, sourceLine: sourceLine, in: blocks, sameRows: sameRows, work: &work,
                       matches: { $0.anchorSignature == signature })
    }

    /// The rule with the content test as a predicate (`matches`: does this
    /// block hold the place's content). `work` counts the blocks whose
    /// content was compared (test seam: one when the hint holds, and the
    /// scan stops early).
    static func resolve(rowHint: Int, sourceLine: Int, in blocks: [MarkdownBlock], sameRows: Bool,
                        work: inout Int, matches: (MarkdownBlock) -> Bool) -> Resolution? {
        guard !blocks.isEmpty else { return nil }
        if blocks.indices.contains(rowHint) {
            if sameRows { return Resolution(row: rowHint, match: .hint) }
            work += 1
            if matches(blocks[rowHint]) { return Resolution(row: rowHint, match: .hint) }
        }
        var best: Int?
        var bestDistance = Int.max
        for (index, block) in blocks.enumerated() {
            // Past the hint, the distance only grows: nothing left can win.
            if index > rowHint, index - rowHint >= bestDistance { break }
            // Already compared above.
            if index == rowHint { continue }
            work += 1
            guard matches(block) else { continue }
            let distance = abs(index - rowHint)
            if distance < bestDistance {
                best = index
                bestDistance = distance
            }
        }
        if let best { return Resolution(row: best, match: .signature) }
        if let row = blocks.firstIndex(where: { $0.sourceLine >= sourceLine }) {
            return Resolution(row: row, match: .sourceLine)
        }
        return nil
    }
}
