import SwiftUI

// MARK: - Math Block View

/// Renders display math ($$...$$): the formula its row was measured from,
/// laid out for the column (`MathFormula.displayLayout`: one line, scaled
/// down to 0.7 at most; past that broken into lines by `MathLineBreaking`
/// and drawn at 0.7, or shrunk to the column when it cannot break) and
/// scaled into it (`MathFormula.displayBlock`) — one rule for the row,
/// the view and print, never wider than the column — in the theme's text
/// colour with the colours an author wrote judged against the theme's
/// background (`MathColorRule`).
struct MathBlockView: View {
    let latex: String
    let theme: MarkdownTheme
    var fontScale: CGFloat = 1.0

    /// Font size and padding — see `BlockLayout.Math` (shared with
    /// `BlockHeightMeasurer`).
    typealias Metrics = BlockLayout.Math

    var body: some View {
        MathFormulaRepresentable(latex: latex, fontSize: Metrics.fontSize * fontScale,
                                 textColor: NSColor(theme.textColor),
                                 background: NSColor(theme.backgroundColor))
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, Metrics.verticalPadding)
    }
}

// MARK: - NSViewRepresentable Wrapper

/// Hosts `MathFormulaView` (MathFormula.swift, where the tests reach it).
/// Its size is the formula's box in the proposed column
/// (`MathFormulaView.size(inColumn:)`), never wider than the column; the
/// enclosing frame centres it.
private struct MathFormulaRepresentable: NSViewRepresentable {
    let latex: String
    let fontSize: CGFloat
    let textColor: NSColor
    let background: NSColor

    func makeNSView(context: Context) -> MathFormulaView {
        let view = MathFormulaView()
        view.show(latex, fontSize: fontSize, textColor: textColor, background: background)
        return view
    }

    func updateNSView(_ view: MathFormulaView, context: Context) {
        view.show(latex, fontSize: fontSize, textColor: textColor, background: background)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MathFormulaView, context: Context) -> CGSize? {
        view.size(inColumn: proposal.width ?? view.intrinsicContentSize.width)
    }
}
