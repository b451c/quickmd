import Foundation
import CoreGraphics

// MARK: - Places (v1.17 T2a) and Go ▸ Back / Forward (T2b)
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
///
/// Where inside the block is `offset` against `blockHeight`, the block's
/// height in the layout it was read from: a zoom or another window width
/// changes the block's height, and the same line is then the same FRACTION
/// of it, not the same number of points (`offset(inBlockOfHeight:gapAbove:)`).
/// A NEGATIVE offset is in the space above the block, which is not the
/// block's: it comes from the pair of blocks and the zoom (constraint 18),
/// never from the width or the block's height — so it is a share of that
/// space (`gapAbove`), never of the block. One representation for every
/// use: Back / Forward scale it, a stored place keeps the share itself.
struct NavigationPlace: Equatable {
    let sourceLine: Int
    let signature: String
    let rowHint: Int
    /// Points below the block's top in the layout the place was read from;
    /// negative when the content top was in the space above the block.
    let offset: CGFloat
    /// The block's height (`BlockHeightTable.heights`, the space above it
    /// excluded) in that layout; 0 when not known (the offset is then kept
    /// as it is).
    let blockHeight: CGFloat
    /// The space above the block in that layout (`BlockHeightTable.spacing`,
    /// the list's pair); 0 when not known or none (the first row).
    let gapAbove: CGFloat

    init(sourceLine: Int, signature: String, rowHint: Int, offset: CGFloat, blockHeight: CGFloat = 0,
         gapAbove: CGFloat = 0) {
        self.sourceLine = sourceLine
        self.signature = signature
        self.rowHint = rowHint
        self.offset = offset
        self.blockHeight = blockHeight
        self.gapAbove = gapAbove
    }

    /// `offset` below the top of `block`, the parse's row `row` (a jump's
    /// target: its top, as the jump puts it).
    init(block: MarkdownBlock, row: Int, offset: CGFloat = 0, blockHeight: CGFloat = 0, gapAbove: CGFloat = 0) {
        self.init(sourceLine: block.sourceLine, signature: block.anchorSignature, rowHint: row, offset: offset,
                  blockHeight: blockHeight, gapAbove: gapAbove)
    }

    /// Where the place is, as a share — what a stored place keeps (T2c),
    /// with the same rule as `offset(inBlockOfHeight:gapAbove:)`:
    /// - inside the block, of the block's height (0 = its top, 1 = its
    ///   bottom);
    /// - in the space above it, of THAT space (-1 = the top of the space,
    ///   just under the block before; 0 = the block's top).
    /// Nil when the size it is a share of was not known.
    var fraction: CGFloat? {
        if offset < 0 { return gapAbove > 0 ? max(offset / gapAbove, -1) : nil }
        return blockHeight > 0 ? offset / blockHeight : nil
    }

    /// `fraction` for a place INSIDE its block (nil above it, or when the
    /// height was not known): what a landing hands the list as a share.
    var blockShare: CGFloat? {
        offset >= 0 && blockHeight > 0 ? offset / blockHeight : nil
    }

    /// The same block of the same parse as `other` (the offsets may differ).
    func isSameBlock(as other: NavigationPlace) -> Bool {
        rowHint == other.rowHint && signature == other.signature
    }

    /// The offset now, in a block that is `height` tall with `gap` above it:
    /// - inside the block (0 or more): the same fraction of the block as when
    ///   the place was read — exactly `offset` while the height is the same,
    ///   or when either height is not known;
    /// - in the space above it (negative): the same share of THAT space
    ///   (another zoom changes it; another width or block height does not),
    ///   never further up than the space now is — so never inside the block
    ///   before. Exactly `offset` when the space now is not known.
    func offset(inBlockOfHeight height: CGFloat?, gapAbove gap: CGFloat? = nil) -> CGFloat {
        if offset < 0 {
            guard let gap, gap > 0 else { return offset }
            let scaled = gapAbove > 0 && gap != gapAbove ? offset * (gap / gapAbove) : offset
            return max(scaled, -gap)
        }
        guard let height, height > 0, blockHeight > 0, height != blockHeight else { return offset }
        return offset * (height / blockHeight)
    }

    /// This place, its block found at the parse's row `row` now: the next
    /// lookup starts there.
    func withRowHint(_ row: Int) -> NavigationPlace {
        NavigationPlace(sourceLine: sourceLine, signature: signature, rowHint: row, offset: offset,
                        blockHeight: blockHeight, gapAbove: gapAbove)
    }
}

// MARK: - A place inside a block whose height is still an estimate (review C6)

/// Where a scroll to a place puts the reader: points below the block's
/// top, or a share of the block's height (a place inside it), which the
/// list computes against its own, current height of the block.
enum PlaceTarget: Equatable {
    case offset(CGFloat)
    case share(CGFloat)
}

/// The rule for a share of a block whose height is only an ESTIMATE (an
/// image not loaded yet is a placeholder, a diagram not rendered yet its
/// default): the share is kept by the list's anchor and put against the
/// block's real height when the block first reports it — only while the
/// reader has not moved (the list re-places its anchor only while the
/// content top is where it put it). Before, the share became points of the
/// estimate and stayed so: a reader left far down a tall picture came back
/// near its top. One rule for a reopen and for Back / Forward.
enum PlaceShare {
    /// The offset for `share` of a block `height` tall.
    static func offset(_ share: CGFloat, inBlockOfHeight height: CGFloat) -> CGFloat {
        share * max(height, 0)
    }

    /// What the anchor keeps of `share` once placed: the share while the
    /// block's height is an estimate, nothing once it is real.
    static func kept(_ share: CGFloat, heightIsEstimate: Bool) -> CGFloat? {
        heightIsEstimate ? share : nil
    }

    /// A height report while the anchor holds: where it goes now. The
    /// anchored block's own report (`reportedRowIsAnchor`) with a share
    /// kept → that share of the real `height`, and the share is spent; any
    /// other report → the anchor's offset as it is, the share still kept.
    static func afterReport(offset: CGFloat, share: CGFloat?, reportedRowIsAnchor: Bool,
                            height: CGFloat) -> (offset: CGFloat, share: CGFloat?) {
        guard reportedRowIsAnchor else { return (offset, share) }
        guard let share else { return (offset, nil) }
        return (Self.offset(share, inBlockOfHeight: height), nil)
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
///    edit the block is still within a few rows of where it was. Searched
///    outward from the hint, nearest first (the lower row first at equal
///    distance), over the whole document, stopping at the first row with
///    the content: a match d rows away costs at most 2d + 1 comparisons,
///    none costs each block once.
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
    /// content was compared (test seam: one when the hint holds; 2d + 1 at
    /// most for a match d rows away). `fallsBackToSourceLine` false: step 4
    /// is skipped — a reopened document whose block is found nowhere is not
    /// that document any more (T2c G2); the list's anchor and Back / Forward
    /// keep it (the reader's own text, reloaded).
    static func resolve(rowHint: Int, sourceLine: Int, in blocks: [MarkdownBlock], sameRows: Bool,
                        fallsBackToSourceLine: Bool = true,
                        work: inout Int, matches: (MarkdownBlock) -> Bool) -> Resolution? {
        guard !blocks.isEmpty else { return nil }
        if blocks.indices.contains(rowHint) {
            if sameRows { return Resolution(row: rowHint, match: .hint) }
            work += 1
            if matches(blocks[rowHint]) { return Resolution(row: rowHint, match: .hint) }
        }
        // Outward from the hint: `below` walks down, `above` up, the nearer
        // one next (`below` at equal distance). A hint outside the document
        // starts at its nearest end. Saturating arithmetic: a hint can come
        // from stored data (review C3: a foreign `Int.max` trapped).
        var below = min(saturating(rowHint, plus: -1), blocks.count - 1)
        var above = max(saturating(rowHint, plus: 1), 0)
        while below >= 0 || above < blocks.count {
            let takeBelow = below >= 0 && (above >= blocks.count || distance(rowHint, below) <= distance(above, rowHint))
            let index = takeBelow ? below : above
            if takeBelow { below -= 1 } else { above += 1 }
            work += 1
            if matches(blocks[index]) { return Resolution(row: index, match: .signature) }
        }
        guard fallsBackToSourceLine else { return nil }
        if let row = blocks.firstIndex(where: { $0.sourceLine >= sourceLine }) {
            return Resolution(row: row, match: .sourceLine)
        }
        return nil
    }

    /// `a + b`, held at `Int.min` / `Int.max` instead of trapping.
    private static func saturating(_ a: Int, plus b: Int) -> Int {
        let (sum, overflow) = a.addingReportingOverflow(b)
        guard overflow else { return sum }
        return b > 0 ? Int.max : Int.min
    }

    /// `|a - b|`, held at `Int.max` instead of trapping.
    private static func distance(_ a: Int, _ b: Int) -> Int {
        let (difference, overflow) = a.subtractingReportingOverflow(b)
        guard !overflow else { return Int.max }
        let magnitude = difference.magnitude
        return magnitude > UInt(Int.max) ? Int.max : Int(magnitude)
    }
}

// MARK: - Go ▸ Back / Forward

/// What a Go menu command asks for (one focused action for both items).
enum NavigationCommand: Equatable {
    case back
    case forward
}

/// Go ▸ Back / Forward of one tab: the reader's jumps, oldest first.
///
/// A JUMP is a Contents click or an in-document link — to a heading, to
/// the top, a footnote reference or a note's back link (v1.17 T2d): what
/// takes the reader somewhere they did not scroll to. Not a jump: search (Find
/// never adds history, as in Safari), the landing after Source Edit, a
/// cross-document open, zoom, the list's own anchor restore, scrolling of
/// any kind.
///
/// Each entry keeps where the reader WAS when they jumped (`from`: the
/// block and the offset inside it) and where the jump took them (`to`: the
/// target's top, and for a footnote link the line inside it, `aim`). Back
/// lands on `from` — where the reader was, not the top of that block — and
/// Forward on `to`, as the jump did. Otherwise as in a
/// browser: a new jump after Back cuts the entries ahead; at most
/// `capacity` are kept, the oldest go first; a jump that would not move the
/// reader (the same block, within about a line) adds nothing.
///
/// Kept across a re-parse: a place is found again by `AnchorResolver` at the
/// moment of Back or Forward, in the parse installed then. An entry whose
/// place cannot be found any more is dropped on the way — the command goes
/// on to the next entry in its direction — and never landed on somewhere
/// else. Per tab (`MarkdownView` holds one in `@State`), forgotten at close.
struct NavigationHistory: Equatable {
    struct Jump: Equatable {
        var from: NavigationPlace
        var to: NavigationPlace
        /// A footnote link's line inside `to`'s block (the footnote list is
        /// one block): Forward aims at it again, as the jump did.
        var aim: FootnoteAim? = nil
    }

    /// The footnote jump to `aim` has landed, having moved the content top
    /// by `distance` (`VirtualBlockList`, when the jump settles). A jump
    /// that moved the reader nothing — within `stillWithin`, as `record`
    /// judges any jump — is no jump: the history is put back as it was
    /// before it was recorded (a click on a reference whose note is already
    /// in view, the same link clicked again where it left the reader).
    /// Only the jump recorded last, and only while nothing else was
    /// recorded or gone to since; Back / Forward landings record nothing.
    mutating func footnoteJumpLanded(_ aim: FootnoteAim, movedBy distance: CGFloat, stillWithin: CGFloat) {
        guard let before = beforeFootnoteJump, before.aim == aim else { return }
        beforeFootnoteJump = nil
        guard distance <= stillWithin else { return }
        jumps = before.jumps
        cursor = before.cursor
    }

    /// Where Back or Forward lands: the parse's row and the offset below
    /// its block's top.
    struct Landing: Equatable {
        let row: Int
        /// The offset in the layout shown now.
        let offset: CGFloat
        /// For a place inside its block whose height was known: that share
        /// of the block (`NavigationPlace.fraction`), which the list puts
        /// against its own height of the block — and keeps while that height
        /// is an estimate (review C6, `PlaceShare`). Nil above the block.
        var share: CGFloat? = nil
        /// Forward to a footnote link's target: aim at that line of the
        /// block (`VirtualBlockList.Anchor.footnote`), not at its top.
        var aim: FootnoteAim? = nil

        /// What the scroll request carries.
        var target: PlaceTarget { share.map { .share($0) } ?? .offset(offset) }
    }

    static let capacity = 50

    private(set) var jumps: [Jump] = []
    /// `jumps[..<cursor]` are behind the reader (Back), `jumps[cursor...]`
    /// ahead (Forward).
    private(set) var cursor = 0

    /// The history as it was before the footnote jump now on its way was
    /// recorded (`record`), until it lands (`footnoteJumpLanded`) or
    /// anything else is recorded or gone to.
    private struct BeforeFootnoteJump: Equatable {
        let aim: FootnoteAim
        let jumps: [Jump]
        let cursor: Int
    }
    private var beforeFootnoteJump: BeforeFootnoteJump?

    var canGoBack: Bool { cursor > 0 }
    var canGoForward: Bool { cursor < jumps.count }

    /// About one line of body text at `fontScale` (14 pt type sets a line of
    /// about 17 pt): how far a jump may move the reader and still count as
    /// not moving them.
    static func oneLine(fontScale: CGFloat) -> CGFloat {
        BlockLayout.Spacing.unit(fontScale: fontScale) * 1.25
    }

    /// A jump from `origin` to `target`. False — nothing recorded, nothing
    /// cut — when the jump would not move the reader: the same block, and
    /// the target within `stillWithin` (about one line) of where they are —
    /// the heading clicked in Contents is the one at the top. A link to the
    /// top from deep inside a tall first block (front matter, a long code
    /// block) does move them: that is a jump, and Back returns into it. So
    /// does a click on a heading while the content top is in the wider
    /// space above it (more than about a line above its top): the jump
    /// moves the reader by that much, and Back puts them back — kept, on
    /// purpose, as the one rule. A footnote link (`aim`) is judged by
    /// where it LANDS: its target is a line inside the block, known only
    /// once the block is laid out (from note 2 to note 9 of the one
    /// footnote list is a jump; a note already on screen at the end of a
    /// short document is none). It is recorded now and put back if it lands
    /// having moved the reader nothing (`footnoteJumpLanded`).
    @discardableResult
    mutating func record(from origin: NavigationPlace, to target: NavigationPlace,
                         stillWithin: CGFloat = NavigationHistory.oneLine(fontScale: 1),
                         aim: FootnoteAim? = nil) -> Bool {
        if aim == nil, origin.isSameBlock(as: target), abs(origin.offset - target.offset) <= stillWithin {
            return false
        }
        beforeFootnoteJump = aim.map { BeforeFootnoteJump(aim: $0, jumps: jumps, cursor: cursor) }
        jumps.removeSubrange(cursor...)
        jumps.append(Jump(from: origin, to: target, aim: aim))
        if jumps.count > Self.capacity { jumps.removeFirst(jumps.count - Self.capacity) }
        cursor = jumps.count
        return true
    }

    /// A jump to the top of block `targetId` of `blocks` (the installed
    /// parse) — or, for a footnote link, to the line `aim` names inside it —
    /// from where `position` says the reader is. The place is asked for
    /// once, and only for a target this parse has; nil (a window that is
    /// not laid out has no place) records nothing. `fontScale`: the zoom the
    /// parse is shown at (one line of it is "not moving").
    @discardableResult
    mutating func recordJump(toBlock targetId: String, in blocks: [MarkdownBlock],
                             from position: DocumentReadingPosition, fontScale: CGFloat,
                             aim: FootnoteAim? = nil) -> Bool {
        guard let row = blocks.firstIndex(where: { $0.id == targetId }),
              let origin = position.place() else { return false }
        return record(from: origin, to: NavigationPlace(block: blocks[row], row: row),
                      stillWithin: Self.oneLine(fontScale: fontScale), aim: aim)
    }

    /// Back or Forward in `blocks` (the installed parse): where to land, or
    /// nil when no entry in that direction can be found any more (those
    /// that cannot are dropped on the way). `blockHeight` / `gapAbove`: the
    /// height of a parse row and the space above it in the layout shown now
    /// (nil: not measured yet) — after a zoom or a width change the landing
    /// is the same fraction of the block as the place was, so the reader is
    /// back on the same line of a tall block, and a place in the space
    /// above a block stays in that space
    /// (`NavigationPlace.offset(inBlockOfHeight:gapAbove:)`).
    mutating func go(_ command: NavigationCommand, in blocks: [MarkdownBlock],
                     blockHeight: (Int) -> CGFloat? = { _ in nil },
                     gapAbove: (Int) -> CGFloat? = { _ in nil }) -> Landing? {
        beforeFootnoteJump = nil
        switch command {
        case .back:
            while cursor > 0 {
                let index = cursor - 1
                cursor = index
                guard let found = AnchorResolver.resolve(jumps[index].from, in: blocks) else {
                    jumps.remove(at: index)
                    continue
                }
                jumps[index].from = jumps[index].from.withRowHint(found.row)
                return Landing(row: found.row,
                               offset: jumps[index].from.offset(inBlockOfHeight: blockHeight(found.row),
                                                                gapAbove: gapAbove(found.row)),
                               share: jumps[index].from.blockShare)
            }
        case .forward:
            while cursor < jumps.count {
                let index = cursor
                guard let found = AnchorResolver.resolve(jumps[index].to, in: blocks) else {
                    jumps.remove(at: index)
                    continue
                }
                jumps[index].to = jumps[index].to.withRowHint(found.row)
                cursor = index + 1
                return Landing(row: found.row,
                               offset: jumps[index].to.offset(inBlockOfHeight: blockHeight(found.row),
                                                                gapAbove: gapAbove(found.row)),
                               share: jumps[index].to.blockShare, aim: jumps[index].aim)
            }
        }
        return nil
    }
}

/// Go ▸ Back / Forward as the focused document's menu sees them — pure, so
/// the rules are tested without a menu. Non-optional and `Equatable` for
/// the same reason as `SourceEditMenuState`.
///
/// Both off while Source Edit is active, side by side included, with the
/// history kept for when it ends: the editor has the keyboard (⌘[ / ⌘]
/// reach it), and a Back that moved only the preview half would part it
/// from the editor's text. Jumps made meanwhile are not recorded either
/// (`MarkdownView.recordJump`).
///
/// Both off, too, while something covers the whole document
/// (`isCovered`: the picture / diagram preview, the one full-window cover
/// besides the editor): a Back would scroll a document the reader cannot
/// see. No jump can be made under it (the document is disabled), and the
/// history is kept.
struct NavigationMenuState: Equatable {
    let canGoBack: Bool
    let canGoForward: Bool

    init(history: NavigationHistory, isEditing: Bool, isCovered: Bool) {
        let listShows = !isEditing && !isCovered
        canGoBack = listShows && history.canGoBack
        canGoForward = listShows && history.canGoForward
    }

    func allows(_ command: NavigationCommand) -> Bool {
        switch command {
        case .back: return canGoBack
        case .forward: return canGoForward
        }
    }

    static let off = NavigationMenuState(history: NavigationHistory(), isEditing: false, isCovered: false)
}
