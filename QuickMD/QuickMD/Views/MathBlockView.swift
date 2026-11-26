import SwiftUI

// MARK: - Math Block View

/// Renders display math ($$...$$): the formula its row was measured from,
/// scaled down to the column when it is wider, centred
/// (`BlockLayout.Math.displayFrame`, the one rule for a `$$` formula in its
/// column — never wrapped), in the theme's text colour with the colours an
/// author wrote judged against the theme's background (`MathColorRule`).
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
/// (`MathFormulaView.size(inColumn:)`); below the scale floor it is wider
/// than the column, and the enclosing frame centres it: it overflows both
/// sides.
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
