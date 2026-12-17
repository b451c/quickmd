import SwiftUI
import AppKit
#if DEBUG
import os
#endif

// MARK: - Code Block View
//
// Renders a fenced code block with syntax highlighting.
// Uses NSTextView (via NSViewRepresentable) instead of SwiftUI Text(AttributedString).
//
// Why NSTextView:
//  1. SwiftUI Text(AttributedString) calls NSAttributedString.replacingLineBreakModes,
//     which is exponentially expensive for box-drawing Unicode (┌│─└) common in
//     ASCII art / tree diagrams. Combined with LazyVStack create/destroy cycles
//     this caused 890MB freezes (v1.3.3 incident).
//  2. NSTextView has native line-fragment layout, no Text-AttributedString trap.
//  3. NSTextView lays the text out with TextKit, so the document selection
//     (v1.11, `SelectionController`) can map points to characters and draw
//     itself under the glyphs — SwiftUI `Text` offers neither.

#if DEBUG
// MARK: - Debug instrumentation (DEBUG builds only — stripped from Release)
//
// Console.app filter: subsystem == "pl.falami.studio.QuickMD" AND category == "CodeBlock"
// Or: log stream --predicate 'subsystem == "pl.falami.studio.QuickMD"' --level debug
private let codeLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "CodeBlock")
private let codeSignpost = OSSignposter(subsystem: "pl.falami.studio.QuickMD", category: "CodeBlock")
#endif

struct CodeBlockView: View {
    let code: String
    let language: String
    let theme: MarkdownTheme
    var fontScale: CGFloat = 1.0
    var searchText: String = ""
    var focusedOccurrence: Int? = nil
    /// The copy button's action: `MarkdownView.copyCode`, which writes what
    /// the button copies (`CopiedCode`: a shell session's commands without
    /// their prompts, else the block as it is) through `DocumentClipboard`
    /// and shows the toast in the tab that owns this block. A closure
    /// rather than a notification, because every open tab would observe a
    /// notification. Nil (previews): the text is still copied, just without
    /// a toast.
    var onCopy: ((CopiedCode.Result) -> Void)? = nil

    /// Cache of the highlighted NSAttributedString. Keyed by `cacheKey` so we
    /// only recompute when the code or theme actually changes — not on every
    /// scroll-induced body re-evaluation.
    @State private var cachedAttributed: NSAttributedString?
    @State private var cachedKey: String = ""
    @State private var isHovered = false
    @State private var justCopied = false

    /// Paddings, the language-label font size, the code font size and the copy
    /// button's metrics — see `BlockLayout.Code` (shared with
    /// `BlockHeightMeasurer`).
    typealias Metrics = BlockLayout.Code

    private var cacheKey: String {
        // theme.name + isDark + code font + language (plain text draws no
        // token colours) + a content fingerprint. isDark
        // matters because "Auto" keeps its name across light/dark palette
        // flips; the code family because Settings can change it under an
        // unchanged theme name. We use code.count + first/last chars to keep
        // the key cheap; if anyone manages a collision we just recompute.
        "\(theme.name)|\(theme.isDark)|\(theme.fonts.code ?? "")|\(fontScale)|\(language)|\(code.count)|\(code.prefix(8))…\(code.suffix(8))"
    }

    var body: some View {
        // Show the cached highlighted string when valid; otherwise fall back to
        // a cheap plain-attributed version until `.task(id:)` finishes. The
        // highlight (5 regex passes) is NEVER computed synchronously in body —
        // the eager VStack renders every block on document open, and per-block
        // main-thread regex work was a measurable share of large-doc open time.
        let attributed = (cacheKey == cachedKey ? cachedAttributed : nil) ?? Self.plainAttributedString(code: code, theme: theme, fontScale: fontScale)

        return ZStack(alignment: .topTrailing) {
            VStack(alignment: .leading, spacing: 0) {
                if !language.isEmpty {
                    // Pinned to the height BlockHeightMeasurer predicts for it,
                    // so this row is exact rather than estimated: SwiftUI's own
                    // single-line Text height is not a documented function of
                    // NSFont metrics (see BlockLayout.singleLineHeight), and
                    // lineLimit(1) keeps a long language tag from wrapping into a
                    // second line the measurer knows nothing about.
                    Text(language)
                        .font(.system(size: Metrics.languageLabelFontSize * fontScale,
                                      weight: .medium, design: .monospaced))
                        .foregroundColor(theme.secondaryTextColor)
                        .lineLimit(1)
                        .frame(height: Metrics.languageLabelHeight(fontScale: fontScale))
                        .padding(.horizontal, Metrics.horizontalPadding)
                        .padding(.top, Metrics.languageLabelTopPadding)
                        .padding(.bottom, Metrics.languageLabelBottomPadding)
                }

                CodeTextView(
                    attributed: attributed,
                    searchTerm: searchText,
                    focusedOccurrence: focusedOccurrence
                )
                .padding(.horizontal, Metrics.horizontalPadding)
                .padding(.vertical, language.isEmpty ? Metrics.verticalPaddingWithoutLanguage
                                                     : Metrics.verticalPaddingWithLanguage)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(theme.codeBackgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: Metrics.cornerRadius))

            // Hover-to-reveal copy button — the single most common action on a
            // code block in documentation. It stays in the hierarchy when
            // hidden (only `.opacity` changes), so it is a floor under the
            // block's height: see `BlockLayout.Code.copyButtonFloorHeight`,
            // which BlockHeightMeasurer applies from these same constants.
            Button {
                // Only this button copies commands without prompts;
                // select + ⌘C and Copy Markdown keep the source.
                let copied = CopiedCode.text(for: code, language: language)
                if let onCopy {
                    onCopy(copied)
                } else {
                    DocumentClipboard.write(plain: copied.text, rtf: nil)
                }
                // The checkmark stays: it is the feedback AT the button, the
                // toast is the one every copy action shares.
                justCopied = true
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
                    justCopied = false
                }
            } label: {
                Image(systemName: justCopied ? "checkmark" : "doc.on.doc")
                    .font(.system(size: Metrics.copyButtonIconFontSize))
                    .foregroundColor(justCopied ? .green : .secondary)
                    .padding(Metrics.copyButtonIconPadding)
                    .background(theme.backgroundColor.opacity(0.85))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .focusable(false)
            .help("Copy code")
            .accessibilityLabel("Copy code")
            .opacity(isHovered || justCopied ? 1 : 0)
            .padding(Metrics.copyButtonOuterPadding)
        }
        .documentHover { hovering in
            isHovered = hovering
        }
        .task(id: cacheKey) {
            // Compute (or recompute on theme/code change) off the main thread,
            // once per (code, theme) tuple — not per body eval.
            let key = cacheKey
            let code = self.code
            let language = self.language
            let theme = self.theme
            let fontScale = self.fontScale
            let boxed = await Task.detached(priority: .userInitiated) {
                SendableAttributedString(value: Self.computeHighlightedAttributedString(
                    code: code, language: language, theme: theme, fontScale: fontScale))
            }.value
            // The task is cancelled when cacheKey changes (zoom, theme, content).
            // Without this guard a superseded highlight can land last and stick.
            guard !Task.isCancelled else { return }
            cachedAttributed = boxed.value
            cachedKey = key
        }
    }

    // MARK: - Attributed String Construction

    /// Base font + text color only — cheap enough for body while the real
    /// highlight is being computed in the background task. Built by
    /// `BlockTextConverter` because `BlockHeightMeasurer` lays out this exact
    /// string to size the row (the highlight only changes colours).
    nonisolated static func plainAttributedString(code: String, theme: MarkdownTheme, fontScale: CGFloat) -> NSAttributedString {
        BlockTextConverter.plainCode(code, theme: theme, fontScale: fontScale)
    }

    /// Full syntax highlight (`BlockTextConverter.highlightedCode`; a
    /// plain-text language such as ```` ```text ```` gets no token colours).
    /// Static + nonisolated so the detached task can run it off the main
    /// actor, capturing plain values (code + theme), not the view.
    nonisolated static func computeHighlightedAttributedString(code: String, language: String,
                                                               theme: MarkdownTheme, fontScale: CGFloat) -> NSAttributedString {
        #if DEBUG
        let signpostID = codeSignpost.makeSignpostID()
        let state = codeSignpost.beginInterval("compute", id: signpostID, "lines=\(code.split(separator: "\n").count)")
        defer { codeSignpost.endInterval("compute", state) }
        #endif
        let result = BlockTextConverter.highlightedCode(code, language: language, theme: theme, fontScale: fontScale)
        #if DEBUG
        codeLog.debug("compute: \(code.count) chars, theme=\(theme.name, privacy: .public)")
        #endif
        return result
    }
}

/// Transfer box for a freshly built, no-longer-mutated NSAttributedString
/// crossing from the highlight task back to the main actor. Single ownership
/// hand-off — safe despite NSAttributedString not being Sendable.
private struct SendableAttributedString: @unchecked Sendable {
    let value: NSAttributedString
}

// MARK: - NSTextView Wrapper

/// Self-sizing, read-only NSTextView wrapper. Its height is answered
/// synchronously from `sizeThatFits` (see `SelfSizingTextView.measuredHeight`),
/// never round-tripped through SwiftUI state. Search highlighting is applied via
/// `temporaryAttributes` on the layout manager (no rebuild of the text storage).
private struct CodeTextView: NSViewRepresentable {
    let attributed: NSAttributedString
    let searchTerm: String
    let focusedOccurrence: Int?

    func makeNSView(context: Context) -> SelfSizingTextView {
        #if DEBUG
        let signpostID = codeSignpost.makeSignpostID()
        let state = codeSignpost.beginInterval("makeNSView", id: signpostID)
        defer { codeSignpost.endInterval("makeNSView", state) }
        #endif

        let textView = SelfSizingTextView()
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        #if DEBUG
        codeLog.debug("makeNSView: created NSTextView, attr length=\(attributed.length)")
        #endif
        return textView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelfSizingTextView, context: Context) -> CGSize? {
        nsView.size(fitting: proposal)
    }

    func updateNSView(_ textView: SelfSizingTextView, context: Context) {
        #if DEBUG
        let signpostID = codeSignpost.makeSignpostID()
        let state = codeSignpost.beginInterval("updateNSView", id: signpostID, "len=\(attributed.length) search=\(searchTerm.isEmpty ? "no" : "yes")")
        defer { codeSignpost.endInterval("updateNSView", state) }
        #endif

        // Identity-equal NSAttributedString instances mean nothing has changed —
        // skip ALL work (this is the common path during scroll-induced body evals
        // when the cached attributed string is reused across renders).
        let storageRef = textView.textStorage
        let textChanged = (textView.cachedAttributed !== attributed)

        if textChanged {
            #if DEBUG
            codeLog.debug("updateNSView: text CHANGED — full setAttributedString")
            #endif
            storageRef?.setAttributedString(attributed)
            textView.cachedAttributed = attributed
            textView.invalidateMeasurement()
        }

        // Search highlight only re-applied when the term or focused-occurrence changed.
        let searchChanged = (textView.lastSearchTerm != searchTerm) ||
                            (textView.lastFocusedOccurrence != focusedOccurrence)
        if textChanged || searchChanged {
            applyNSSearchHighlight(in: textView, term: searchTerm, focusedOccurrence: focusedOccurrence)
            textView.lastSearchTerm = searchTerm
            textView.lastFocusedOccurrence = focusedOccurrence
        }

        // After the string: the async highlight replaces it with one of the
        // same characters, and the document selection must be redrawn on it.
        textView.attachSelection(context.environment.blockSelection)
    }

    static func dismantleNSView(_ textView: SelfSizingTextView, coordinator: ()) {
        textView.detachSelection()
    }

    // Search highlighting shared with TextBlockView — see applyNSSearchHighlight
    // in Views/TextBlockView.swift.
}

// MARK: - Self-Sizing NSTextView

/// Read-only NSTextView whose height is a pure function of the proposed width,
/// answered synchronously from the wrapper's `sizeThatFits` via
/// `size(fitting:)`. Used by `CodeTextView` and `BlockTextView`, and subclassed
/// by `TableTextView` (v1.13), which overrides only the two hooks below
/// (`layoutHeight`, `selectionCharacterIndex`) so a table row shares every
/// piece of the selection plumbing with the text rows.
///
/// Measurement runs on a *second* layout manager attached to the same text
/// storage (`measuring`, built by `addMeasuringStack`), never on the display container: the
/// display container keeps AppKit's default `widthTracksTextView`, so it always
/// wraps at the frame SwiftUI gave us, and a proposal probe at some other width
/// can neither reflow the visible text nor leave the container at a stale
/// width. Same storage + same padding ⇒ both managers wrap identically, so the
/// measured height is exactly the drawn height.
///
/// SwiftUI owns the frame: `isVerticallyResizable` is off so the text view
/// never re-sizes itself after layout (an AppKit-side frame change would
/// invalidate the SwiftUI host, which reassigns the frame, and the two
/// ping-pong at 100 % CPU).
///
/// History: until 1.8.0 the height travelled the other way — `layout()`
/// measured the text and pushed it into SwiftUI `@State` (`.frame(height:)`)
/// on the next runloop turn, so every freshly created block changed size after
/// appearing. See constraints.md ("Block heights are synchronous").
class SelfSizingTextView: DocumentCellTextView {
    /// Identity reference to the last-applied attributed string. Lets the wrapper
    /// short-circuit `updateNSView` work when SwiftUI hands us the same instance.
    var cachedAttributed: NSAttributedString?
    /// Last applied search term + focused occurrence. Lets us skip
    /// `applySearchHighlight` when neither changed.
    var lastSearchTerm: String = ""
    var lastFocusedOccurrence: Int?

    private var measuredWidth: CGFloat = -1
    private var measuredHeight: CGFloat = 0

    /// The measuring stack on this view's text storage, made on the first
    /// measurement (`addMeasuringStack`, BlockHeightMeasurer.swift, where the
    /// parity tests reach it).
    private lazy var measuring = addMeasuringStack()

    // One-time setup lives on NSTextView as `configureForSelfSizing()`
    // (BlockHeightMeasurer.swift) so the parity tests can reproduce a block's
    // text layout with the identical configuration.

    /// Forget the cached measurement (call after the text storage changed).
    func invalidateMeasurement() { measuredWidth = -1 }

    /// Height of the current text laid out at `width`, cached per width.
    ///
    /// `BlockHeightMeasurer.exactHeight` reproduces these four lines on a
    /// standalone stack; the two MUST agree to the point (pinned by
    /// `BlockHeightMeasurerTests`).
    func measuredHeight(forWidth width: CGFloat) -> CGFloat {
        if abs(width - measuredWidth) < 0.5 { return measuredHeight }
        let (lm, container) = measuring
        container.containerSize = NSSize(width: width, height: CGFloat.greatestFiniteMagnitude)
        lm.ensureLayout(for: container)
        measuredHeight = layoutHeight(layoutManager: lm, container: container)
        measuredWidth = width
        return measuredHeight
    }

    /// The height of the laid-out text in `container`: `ceil(usedRect)`, or
    /// for a quote's body ending in a table (v1.18) the table's rule — the
    /// measurer's function (`TableTextBuilder.textHeight`). Overridden by
    /// `TableTextView`, whose string ends in an extra line fragment that is
    /// not part of the table (`TableTextBuilder.tableHeight`).
    func layoutHeight(layoutManager: NSLayoutManager, container: NSTextContainer) -> CGFloat {
        TableTextBuilder.textHeight(layoutManager: layoutManager, container: container)
    }

    /// `sizeThatFits` implementation shared by both wrappers. A concrete width
    /// proposal is measured; an unspecified/zero/infinite width (LazyVStack's
    /// estimate queries) returns the last measurement so the estimate never
    /// reflows the text at a bogus width — or nil (SwiftUI default) before the
    /// first real layout.
    func size(fitting proposal: ProposedViewSize) -> CGSize? {
        if let width = proposal.width, width.isFinite, width > 0 {
            return CGSize(width: width, height: measuredHeight(forWidth: width))
        }
        return measuredWidth > 0 ? CGSize(width: measuredWidth, height: measuredHeight) : nil
    }

    // MARK: - Document selection (v1.11 S-D4 / S-D5 / S-D6)
    //
    // The selection belongs to the DOCUMENT (`SelectionController`), not to this
    // view: one selection spans many rows, and a row's text view is created and
    // destroyed with its table cell. So this view never owns a native selection
    // — its `selectedRange` stays empty, it refuses first responder (the table
    // is the document's responder for ⌘C/⌘A), and it draws whatever part of
    // the document selection falls inside it. A native selection would render
    // grey in every view but the one first responder, and would vanish with
    // the view on cell reuse.

    /// Set while this view is registered with a document's controller. Weak:
    /// the coordinator owns the controller, a recycled view must not keep it.
    private(set) weak var selectionController: SelectionController?
    /// The block this view displays, as registered with the controller.
    private(set) var selectionBlockId: String?

    /// The part of `textStorage` the document selection covers, or nil. Set by
    /// the controller; drawing reads it in `drawBackground(in:)`.
    var selectionCoveredRange: NSRange? {
        didSet {
            guard selectionCoveredRange != oldValue else { return }
            (layoutManager as? DocumentSelectionLayoutManager)?.selectionCoveredRange = selectionCoveredRange
            needsDisplay = true
        }
    }

    /// Where the selection runs on through a cut at this view's edges (set
    /// by the controller with the covered range; `SelectionRows.joins`).
    var selectionJoins: SelectionJoins = [] {
        didSet {
            guard selectionJoins != oldValue else { return }
            (layoutManager as? DocumentSelectionLayoutManager)?.selectionJoins = selectionJoins
            needsDisplay = true
        }
    }


    /// UTF-16 length of the displayed string — the row length the selection's
    /// offsets index into.
    var selectionTextLength: Int { textStorage?.length ?? 0 }

    /// The selection's hit-test hook (v1.13 TS-D6): the insertion index for
    /// `point`, in view coordinates. TextKit's own answer for text rows;
    /// `TableTextView` confines it to the cell under the point.
    func selectionCharacterIndex(at point: NSPoint) -> Int {
        // In a table of a quote's body (v1.18): confined to the cell, as in
        // a table row.
        quotedTableCharacterIndex(at: point) ?? characterIndexForInsertion(at: point)
    }

    /// Join (or move to) the document selection named by the environment the
    /// hosting cell injects. Called from every `updateNSView` — i.e. after
    /// creation, after every string replacement (zoom, theme, the async code
    /// highlight, cell reuse) — and ALWAYS re-reads the covered range, which is
    /// what makes the highlight survive all of those.
    func attachSelection(_ context: BlockSelectionContext?) {
        let controller = context?.controller
        let blockId = context?.blockId
        if controller !== selectionController || blockId != selectionBlockId {
            detachSelection()
            if let controller, let blockId {
                selectionController = controller
                selectionBlockId = blockId
                controller.register(self, blockId: blockId)
            }
        }
        selectionCoveredRange = selectionController?.coveredRange(for: self)
        selectionJoins = selectionController?.selectionJoins(for: self) ?? []
    }

    /// Follow the document named by the environment without joining its
    /// selection: a picture's caption in a row (1.18, O28). Its clicks go
    /// to the controller and it refuses first responder, as every text view
    /// of the document; it is registered for no block — the row is
    /// selected whole (`SelectionRows.isAtomic`) and tints itself, so a
    /// view registered for it would make the row draw no selection — and
    /// the controller finds it for a click on a link
    /// (`SelectionController.followingTextView`).
    func followSelection(_ context: BlockSelectionContext?) {
        if selectionBlockId != nil { detachSelection() }
        selectionController = context?.controller
        selectionCoveredRange = nil
        selectionJoins = []
    }

    /// Leave the document selection (the representable is being dismantled).
    func detachSelection() {
        if let controller = selectionController, let blockId = selectionBlockId {
            controller.unregister(self, blockId: blockId)
        }
        selectionController = nil
        selectionBlockId = nil
        selectionCoveredRange = nil
        selectionJoins = []
    }

    /// The table is the document's first responder while a controller is
    /// attached (S-D4); a text view taking focus would split ⌘C/⌘A between
    /// two responders. Without a controller (none today, but e.g. a future
    /// standalone use) the view behaves like any selectable NSTextView.
    override var acceptsFirstResponder: Bool {
        selectionController == nil ? super.acceptsFirstResponder : false
    }

    override func mouseDown(with event: NSEvent) {
        guard let controller = selectionController else {
            super.mouseDown(with: event)
            return
        }
        // ONE tracking loop for the whole document, hit-testing through the
        // table — never through `self`, which may be recycled mid-drag.
        controller.mouseDown(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let controller = selectionController else {
            super.rightMouseDown(with: event)
            return
        }
        // Not `super`: NSTextView's right-click adjusts its own selection and
        // offers the editing menu (Fonts, Spelling, Substitutions…).
        NSMenu.popUpContextMenu(controller.contextMenu(for: event), with: event, for: self)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        guard let controller = selectionController else { return super.menu(for: event) }
        return controller.contextMenu(for: event)
    }

    /// The document selection is painted UNDER the text, like a native
    /// selection, and under the search highlights: those are layout-manager
    /// temporary attributes, which NSTextView draws after this method returns
    /// (`applyNSSearchHighlight` needs no change and still wins visually).
    /// A quote's code boxes (1.17) go under the selection.
    /// A quote's tables (v1.18) go under the selection too.
    override func drawBackground(in rect: NSRect) {
        super.drawBackground(in: rect)
        let layoutManager = layoutManager as? DocumentSelectionLayoutManager
        layoutManager?.drawQuotedCodeBoxes(in: rect, of: self)
        drawQuotedTableGrounds(quotedTables(around: rect), in: rect)
        layoutManager?.drawSelection(in: rect, of: self)
    }

    /// A quote's tables (v1.18): their corners clipped, their rules and
    /// outlines over the text (`drawQuotedTables`, where the tests reach
    /// it; a string without one draws as before after one lookup).
    override func draw(_ dirtyRect: NSRect) {
        drawQuotedTables(in: dirtyRect) { super.draw(dirtyRect) }
    }

    // Accessibility reports the DOCUMENT selection's part in this view, so
    // VoiceOver and AX-driven tests see what is highlighted (the native
    // `selectedRange` is always empty here).

    override func accessibilitySelectedText() -> String? {
        guard selectionController != nil else { return super.accessibilitySelectedText() }
        guard let covered = selectionCoveredRange, NSMaxRange(covered) <= selectionTextLength,
              let storage = textStorage else { return "" }
        return (storage.string as NSString).substring(with: covered)
    }

    override func accessibilitySelectedTextRange() -> NSRange {
        guard selectionController != nil else { return super.accessibilitySelectedTextRange() }
        return selectionCoveredRange ?? NSRange(location: 0, length: 0)
    }

    override func accessibilitySelectedTextRanges() -> [NSValue]? {
        guard selectionController != nil else { return super.accessibilitySelectedTextRanges() }
        return [NSValue(range: accessibilitySelectedTextRange())]
    }

    /// An AX client (VoiceOver, an automation tool) setting the selection here
    /// selects that range of THIS row in the document selection — never the
    /// native one, which would draw grey and be invisible to ⌘C.
    override func setAccessibilitySelectedTextRange(_ range: NSRange) {
        guard let controller = selectionController else {
            super.setAccessibilitySelectedTextRange(range)
            return
        }
        controller.select(range, in: self)
    }

    override func setAccessibilitySelectedTextRanges(_ ranges: [NSValue]?) {
        guard let controller = selectionController else {
            super.setAccessibilitySelectedTextRanges(ranges)
            return
        }
        // One document selection is contiguous: the first range wins.
        controller.select(ranges?.first?.rangeValue ?? NSRange(location: 0, length: 0), in: self)
    }
}

/// Find's jump into a picture's caption reads the focused occurrence back
/// (`RowCaptionMatch`).
extension SelfSizingTextView: SearchFocusHolding {}
