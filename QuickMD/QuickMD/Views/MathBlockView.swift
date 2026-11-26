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
    /// The column the row was measured for (the measurer's `contentWidth`):
    /// the formula is laid out and scaled for THIS column, as data — never
    /// for a width the view infers from its own frame (`MathFormulaView`).
    let columnWidth: CGFloat

    /// Font size and padding — see `BlockLayout.Math` (shared with
    /// `BlockHeightMeasurer`).
    typealias Metrics = BlockLayout.Math

    var body: some View {
        MathFormulaRepresentable(latex: latex, fontSize: Metrics.fontSize * fontScale,
                                 textColor: NSColor(theme.textColor),
                                 background: NSColor(theme.backgroundColor), columnWidth: columnWidth)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, Metrics.verticalPadding)
    }
}

// MARK: - NSViewRepresentable Wrapper

/// Hosts `MathFormulaView` (MathFormula.swift). Its size is the formula's
/// measured box in the row's column (`MathFormulaView.boxSize`), whatever
/// SwiftUI proposes; the enclosing frame centres it.
private struct MathFormulaRepresentable: NSViewRepresentable {
    let latex: String
    let fontSize: CGFloat
    let textColor: NSColor
    let background: NSColor
    let columnWidth: CGFloat

    func makeNSView(context: Context) -> MathFormulaView {
        let view = MathFormulaView()
        view.show(latex, fontSize: fontSize, textColor: textColor, background: background, columnWidth: columnWidth)
        return view
    }

    func updateNSView(_ view: MathFormulaView, context: Context) {
        view.show(latex, fontSize: fontSize, textColor: textColor, background: background, columnWidth: columnWidth)
    }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView view: MathFormulaView, context: Context) -> CGSize? {
        view.boxSize
    }
}
