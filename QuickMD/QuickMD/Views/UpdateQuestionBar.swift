#if !APPSTORE
import SwiftUI

/// The one question about weekly update checks (`UpdateCheck`): a quiet bar
/// under the document, in the layout and not over it, so no text is covered
/// and none moves (the list only ends higher). Not while Source Edit shows,
/// nor in Reading Mode entered by hand (`ReadingMode.isQuiet`); it waits for
/// the window to be the reader's again.
struct UpdateQuestionBar: View {
    @ObservedObject var check: UpdateCheck = .shared
    let theme: MarkdownTheme
    let isWaiting: Bool

    var body: some View {
        if check.isAsking && !isWaiting {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 12) {
                    // Beside the text, or under it in a narrow window.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) { question; Spacer(minLength: 0); answers }
                        VStack(alignment: .leading, spacing: 8) { question; answers }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button { check.setWeekly(false) } label: {
                        Image(systemName: "xmark").font(.system(size: 10, weight: .medium))
                            .foregroundColor(theme.secondaryTextColor)
                    }
                    .buttonStyle(.plain)
                    .help("Close")
                    .accessibilityLabel("Close")
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
            }
            .background(theme.codeBackgroundColor)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("update-question")
            .onAppear { check.questionShown() }
        }
    }

    private var question: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Check for new versions once a week?")
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(theme.textColor)
            Text("QuickMD asks GitHub only for the latest version number. You can change this in Settings.")
                .font(.system(size: 11))
                .foregroundColor(theme.secondaryTextColor)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var answers: some View {
        HStack(spacing: 8) {
            Button("Check Weekly") { check.setWeekly(true) }
            Button("Don't Check") { check.setWeekly(false) }
        }
        .controlSize(.small)
        .fixedSize()
    }
}
#endif
