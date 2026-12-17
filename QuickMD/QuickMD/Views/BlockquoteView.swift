import SwiftUI

// MARK: - Blockquote View

/// Renders a blockquote block with left border indicator and nested level support.
/// The quote body renders through TextBlockView (NSTextView) — native selection
/// across the whole quote and LazyVStack-safe (no SwiftUI SelectionOverlay).
struct BlockquoteView: View {
    let blockId: String
    let content: String
    let level: Int
    /// How far the row is moved in under the list item that owns the quote
    /// (`BlockLayout.ListInset`, 0 at the margin): the quote's own indent is
    /// what is left of its 16 pt (`Quote.leadingInset(listInset:)`), so the
    /// bar starts at the item's text.
    var listInset: CGFloat = 0
    let theme: MarkdownTheme
    var fontScale: CGFloat = 1.0
    var contentVersion: Int = 0
    var searchText: String = ""
    var focusedOccurrence: Int? = nil
    /// The body's converted string, already built off-main by
    /// `BlockHeightMeasurer` — forwarded straight to `TextBlockView` (D12).
    /// `nil` for rows the current measured table does not cover (see
    /// `TextBlockView.preconverted`), which then convert on demand.
    var preconverted: NSAttributedString? = nil
    let onLink: (URL) -> Void

    /// Cached renderer - created once per view
    private let renderer: MarkdownRenderer

    init(blockId: String, content: String, level: Int, listInset: CGFloat = 0, theme: MarkdownTheme,
         fontScale: CGFloat = 1.0, contentVersion: Int = 0,
         searchText: String = "", focusedOccurrence: Int? = nil,
         preconverted: NSAttributedString? = nil,
         onLink: @escaping (URL) -> Void) {
        self.blockId = blockId
        self.content = content
        self.level = level
        self.listInset = listInset
        self.theme = theme
        self.fontScale = fontScale
        self.contentVersion = contentVersion
        self.searchText = searchText
        self.focusedOccurrence = focusedOccurrence
        self.preconverted = preconverted
        self.onLink = onLink
        self.renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)
    }

    /// Bar width + gap per nesting level, quote indent, vertical padding — see
    /// `BlockLayout.Quote` (shared with `BlockHeightMeasurer`).
    typealias Metrics = BlockLayout.Quote

    var body: some View {
        // The quote body is the layout root; the level bars are an overlay,
        // not HStack siblings. An HStack re-negotiates its NSViewRepresentable
        // child's width with ideal/min/max proposals on every pass, which is
        // exactly the kind of width churn the self-sizing text view should not
        // see (during the 1.8.0 scroll-freeze investigation, demo.md never
        // looped once its blockquotes were removed). Text and bars keep the
        // old geometry: 16 pt indent, then (3 pt bar + 8 pt gap) per level —
        // under a list item, the item's text x instead of the 16 pt.
        TextBlockView(
            blockId: blockId,
            attributed: renderedContent(),
            theme: theme,
            fontScale: fontScale,
            contentVersion: contentVersion,
            searchTerm: searchText,
            focusedOccurrence: focusedOccurrence,
            preconverted: preconverted,
            typesetsTextKindMath: true,
            onLink: onLink
        )
        .padding(.leading, CGFloat(level) * (Metrics.barWidth + Metrics.barGap))
        .overlay(alignment: .leading) {
            HStack(spacing: Metrics.barGap) {
                ForEach(0..<level, id: \.self) { _ in
                    RoundedRectangle(cornerRadius: 1.5)
                        .fill(theme.blockquoteColor.opacity(0.5))
                        .frame(width: Metrics.barWidth)
                }
            }
        }
        .padding(.leading, Metrics.leadingInset(listInset: listInset))
        .padding(.vertical, Metrics.verticalPadding)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One attributed string for the whole quote body — see
    /// `MarkdownRenderer.renderQuotedBody` (shared with the alert view and the
    /// height measurer) — rendered only when the measurer has not built the
    /// string: `TextBlockView` reads `attributed` only without `preconverted`,
    /// and this body runs on the main thread on every update of the row (it
    /// comes into view, a search keystroke, ⌘G). A long quote's render is
    /// hundreds of milliseconds; a paragraph's string is stored in its block.
    private func renderedContent() -> AttributedString {
        preconverted == nil ? renderer.renderQuotedBody(content, tables: .carrier) : AttributedString()
    }
}
