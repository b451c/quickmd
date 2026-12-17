import SwiftUI
import AppKit

// `BlockHeightCache` lives in BlockHeightMeasurer.swift, next to the
// measurer that reads it (and the tests, which compile that file).

// MARK: - Shared NSTextView Search Highlight

// `applyNSSearchHighlight` (used by every NSTextView-hosted block) lives in
// DocumentSearch.swift, next to the matcher `DocumentSearch` counts with.

// MARK: - Text Block View

/// NSTextView-backed rendering for text-bearing blocks (paragraphs, headings,
/// blockquote bodies, the footnote block). Replaces SwiftUI
/// `Text(...).textSelection(.enabled)`, whose internal SelectionOverlay made
/// LazyVStack unusable (constraints.md, bug B). NSTextView gives TextKit
/// geometry for the document-wide selection (v1.11 — the selection itself is
/// owned by `SelectionController`, not by this view), native link handling,
/// and — unlike SwiftUI Text — renders NSTextAttachment, so inline math embeds
/// directly.
struct TextBlockView: View {
    let blockId: String
    let attributed: AttributedString
    var hasInlineMath: Bool = false
    let theme: MarkdownTheme
    var fontScale: CGFloat = 1.0
    /// Bumped by MarkdownView every time a parse produces new blocks. This is
    /// the cache-invalidation signal — see `cacheKey`.
    var contentVersion: Int = 0
    var searchTerm: String = ""
    var focusedOccurrence: Int? = nil
    /// The converted string, already built off-main by `BlockHeightMeasurer`
    /// (it has to build it to measure the row anyway — v1.9 D12). When present
    /// we skip `makeNSAttributedString` entirely, on first render and on every
    /// cell reuse. `nil` for a row whose block is not in the current measured
    /// table — `VirtualBlockList` keeps rendering the PREVIOUS generation's
    /// blocks until the new parse and its height table land together, and
    /// those rows fall back to converting once and caching it in `cachedNS`.
    /// That fallback is load-bearing, not a leftover: without it text blocks
    /// go blank in that window.
    var preconverted: NSAttributedString? = nil
    /// Extra component of the `cachedNS` key, for callers that are never
    /// `preconverted` and whose block id does not pin the content within one
    /// version. Headings: ids are positional (`heading-3`), and in the window
    /// described above a cell can render the PREVIOUS parse's `heading-3` under
    /// the NEW version — keyed on version + id alone, that stale title would
    /// then be a cache hit once the new blocks land. Empty for every other
    /// caller (their `preconverted` string wins over the cache anyway).
    var cacheScope: String = ""
    /// Quote and alert bodies, heading titles (v1.15): the string is converted
    /// by `BlockTextConverter.makeMathString` (formulas found line by line,
    /// display formulas included; `hasInlineMath` is not consulted), with
    /// inline formulas at `mathFontSize` (nil = body size). Paragraphs keep
    /// the parse's `hasInlineMath` flag.
    var typesetsTextKindMath: Bool = false
    var mathFontSize: CGFloat? = nil
    /// What the formulas are drawn on when it is not the page (an alert's
    /// tint, `MathGround`) — as the measurer's string has them.
    var mathGround: NSColor? = nil
    let onLink: (URL) -> Void
    /// The tooltip of a `<details>` summary's toggle link
    /// (`HTMLBlockSyntax.toggleURL`): "Expand" / "Collapse", from the view
    /// that knows the state. Nil, or nil for the URL: no tooltip, never the
    /// internal URL. Other links keep the text view's own.
    var toggleToolTip: ((URL) -> String?)? = nil

    @State private var cachedNS: NSAttributedString?
    @State private var cachedKey: String = ""

    init(blockId: String, attributed: AttributedString, hasInlineMath: Bool = false,
         theme: MarkdownTheme, fontScale: CGFloat = 1.0, contentVersion: Int = 0,
         searchTerm: String = "", focusedOccurrence: Int? = nil,
         preconverted: NSAttributedString? = nil,
         cacheScope: String = "",
         typesetsTextKindMath: Bool = false,
         mathFontSize: CGFloat? = nil,
         mathGround: NSColor? = nil,
         onLink: @escaping (URL) -> Void,
         toggleToolTip: ((URL) -> String?)? = nil) {
        self.blockId = blockId
        self.attributed = attributed
        self.hasInlineMath = hasInlineMath
        self.theme = theme
        self.fontScale = fontScale
        self.contentVersion = contentVersion
        self.searchTerm = searchTerm
        self.focusedOccurrence = focusedOccurrence
        self.preconverted = preconverted
        self.cacheScope = cacheScope
        self.typesetsTextKindMath = typesetsTextKindMath
        self.mathFontSize = mathFontSize
        self.mathGround = mathGround
        self.onLink = onLink
        self.toggleToolTip = toggleToolTip
    }

    /// Keyed on `contentVersion`, NOT on a theme/scale/length fingerprint.
    /// `attributed` is rebuilt by the parse for every theme, colour-scheme and
    /// zoom change, and a font-size-only change leaves the character count
    /// identical — so any content-blind key reports a false hit and pins the
    /// previous render (that is what made zoom lag one step behind). The
    /// version counter changes exactly when a new `attributed` arrives.
    private var cacheKey: String {
        "\(contentVersion)|\(blockId)|\(cacheScope)"
    }

    var body: some View {
        let ns = preconverted
            ?? (cacheKey == cachedKey ? cachedNS : nil)
            ?? (typesetsTextKindMath
                ? Self.makeMathString(from: attributed, mathFontSize: mathFontSize, theme: theme,
                                      fontScale: fontScale, ground: mathGround)
                : Self.makeNSAttributedString(
                    from: attributed, hasInlineMath: hasInlineMath, theme: theme, fontScale: fontScale))

        // Height comes from BlockTextView.sizeThatFits (synchronous, per width) —
        // no state round-trip, so lazy re-creation can't jump or oscillate.
        BlockTextView(
            attributed: ns,
            searchTerm: searchTerm,
            focusedOccurrence: focusedOccurrence,
            onLink: onLink,
            toggleToolTip: toggleToolTip
        )
        .frame(maxWidth: .infinity, alignment: .leading)
        .task(id: cacheKey) {
            // Nothing to cache when the string was handed to us already built —
            // and skipping the @State write avoids a pointless re-render per cell.
            guard preconverted == nil else { return }
            let key = cacheKey
            cachedNS = ns
            cachedKey = key
        }
    }

    // MARK: - AttributedString → NSAttributedString

    /// Converts the renderer's dual-scope AttributedString into an
    /// NSAttributedString, with inline `$...$` math embedded as
    /// `NSTextAttachment` images.
    ///
    /// The implementation lives in `BlockTextConverter` (BlockHeightMeasurer.swift)
    /// because `BlockHeightMeasurer` sizes a row by laying out this exact string;
    /// this wrapper just binds the production math engine.
    nonisolated static func makeNSAttributedString(from attributed: AttributedString,
                                                   hasInlineMath: Bool,
                                                   theme: MarkdownTheme,
                                                   fontScale: CGFloat) -> NSAttributedString {
        BlockTextConverter.makeNSAttributedString(from: attributed, hasInlineMath: hasInlineMath,
                                                  theme: theme, fontScale: fontScale,
                                                  math: .swiftMath)
    }

    /// `BlockTextConverter.makeMathString` with the production math engine —
    /// quote and alert bodies, heading titles (v1.15). Main thread only (the
    /// engine's rule), not actor-isolated for the same reason as
    /// `makeNSAttributedString` (the heading's copy-button helper calls it).
    nonisolated static func makeMathString(from attributed: AttributedString, mathFontSize: CGFloat?,
                               theme: MarkdownTheme, fontScale: CGFloat,
                               ground: NSColor? = nil) -> NSAttributedString {
        BlockTextConverter.makeMathString(from: attributed, mathFontSize: mathFontSize, theme: theme,
                                          fontScale: fontScale, ground: ground, math: .swiftMath)
    }
}

// MARK: - NSTextView Wrapper

/// Read-only, self-sizing NSTextView for one block. Reuses `SelfSizingTextView`
/// (CodeBlockView.swift) for synchronous height measurement and update
/// short-circuiting.
private struct BlockTextView: NSViewRepresentable {
    let attributed: NSAttributedString
    let searchTerm: String
    let focusedOccurrence: Int?
    let onLink: (URL) -> Void
    var toggleToolTip: ((URL) -> String?)? = nil
    /// False for a picture's caption (`RowCaptionView`): it follows the
    /// document without joining its selection (`followSelection`).
    var joinsSelection = true

    func makeCoordinator() -> TextViewLinkDelegate { TextViewLinkDelegate(onLink: onLink) }

    func makeNSView(context: Context) -> SelfSizingTextView {
        let textView = SelfSizingTextView()
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.delegate = context.coordinator
        // Keep the renderer's link color/underline — only add the pointer cursor.
        // (NSTextView's default linkTextAttributes would repaint links blue.)
        textView.linkTextAttributes = [.cursor: NSCursor.pointingHand]
        return textView
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SelfSizingTextView, context: Context) -> CGSize? {
        nsView.size(fitting: proposal)
    }

    func updateNSView(_ textView: SelfSizingTextView, context: Context) {
        context.coordinator.onLink = onLink
        context.coordinator.toggleToolTip = toggleToolTip

        let textChanged = (textView.cachedAttributed !== attributed)
        if textChanged {
            textView.textStorage?.setAttributedString(attributed)
            textView.cachedAttributed = attributed
            textView.invalidateMeasurement()
        }

        let searchChanged = (textView.lastSearchTerm != searchTerm) ||
                            (textView.lastFocusedOccurrence != focusedOccurrence)
        if textChanged || searchChanged {
            applyNSSearchHighlight(in: textView, term: searchTerm, focusedOccurrence: focusedOccurrence)
            textView.lastSearchTerm = searchTerm
            textView.lastFocusedOccurrence = focusedOccurrence
        }

        // The row's block id comes from the hosting cell's environment, not
        // from a parameter: any text view inside a cell joins the document
        // selection the same way (paragraphs, quote/alert bodies, heading
        // titles).
        if joinsSelection {
            textView.attachSelection(context.environment.blockSelection)
        } else {
            textView.followSelection(context.environment.blockSelection)
        }
    }

    static func dismantleNSView(_ textView: SelfSizingTextView, coordinator: TextViewLinkDelegate) {
        textView.detachSelection()
    }
}

// MARK: - A picture's caption (1.18, O28)

/// The caption under a picture of a row (`ImageRowView`): the text view a
/// paragraph is drawn in — its links click (`SelectionController`'s click
/// on a following text view), Find highlights its matches — placed by the
/// row's layout at the size it measured. Part of its row: the row is
/// selected and copied whole (`SelectionRows`), so the caption joins no
/// selection of its own (`SelfSizingTextView.followSelection`).
struct RowCaptionView: View {
    let attributed: NSAttributedString
    let searchTerm: String
    let focusedOccurrence: Int?
    let onLink: (URL) -> Void

    var body: some View {
        BlockTextView(attributed: attributed, searchTerm: searchTerm, focusedOccurrence: focusedOccurrence,
                      onLink: onLink, joinsSelection: false)
    }
}

// MARK: - Link delegate

/// The delegate of every NSTextView-backed row (text, headings, quote and alert
/// bodies, tables): a link click — the document selection's click-through
/// (`SelectionController` → `clicked(onLink:at:)`) — goes to `onLink`, i.e.
/// `MarkdownView.handleLinkActivation`.
final class TextViewLinkDelegate: NSObject, NSTextViewDelegate {
    var onLink: (URL) -> Void
    /// `TextBlockView.toggleToolTip`.
    var toggleToolTip: ((URL) -> String?)?

    init(onLink: @escaping (URL) -> Void) { self.onLink = onLink }

    func textView(_ textView: NSTextView, clickedOnLink link: Any, at charIndex: Int) -> Bool {
        if let url = link as? URL {
            onLink(url)
            return true
        }
        if let string = link as? String, let url = URL(string: string) {
            onLink(url)
            return true
        }
        return false
    }

    /// A `<details>` summary's toggle link says what a click does, not its
    /// internal URL (`HTMLBlockSyntax.toggleURL`).
    func textView(_ view: NSTextView, willDisplayToolTip tooltip: String,
                  forCharacterAt characterIndex: Int) -> String? {
        guard let storage = view.textStorage, characterIndex < storage.length,
              let url = HTMLBlockSyntax.url(fromLink: storage.attribute(.link, at: characterIndex, effectiveRange: nil)),
              HTMLBlockSyntax.toggledContainer(url) != nil else { return tooltip }
        return toggleToolTip?(url)
    }
}
