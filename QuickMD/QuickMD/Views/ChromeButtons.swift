import SwiftUI
import AppKit

// MARK: - Heading Block View (hover-to-copy section)

/// Heading with hover-to-reveal copy button that copies the section.
///
/// Since v1.11 (S-D7) the title renders through `TextBlockView` — an NSTextView
/// — so it is part of the document selection (drag, ⌘A, ⌘C), search hits are
/// painted by `applyNSSearchHighlight`, and links go through the text view's
/// delegate → `onLink`. Never `Text(...).textSelection(.enabled)`: its
/// SelectionOverlay is constraints.md bug B.
///
/// The copy button is an OVERLAY, not an HStack sibling: an HStack
/// re-negotiates an NSViewRepresentable child's width every pass (scroll-freeze
/// rule 4). The title still gives up a trailing strip
/// (`Metrics.copyButtonReservedWidth`, the same width `BlockHeightMeasurer`
/// wraps the title at), so the button never covers text. An overlay takes no
/// space, so the old HStack's first-baseline union is reproduced with explicit
/// insets — see `BlockLayout.Heading.titleGeometry` — and its horizontal
/// position (right after the title's widest line, as in v1.10) is computed
/// synchronously from the row width and the title string, never fed back from
/// the text view's layout (no async layout state — scroll-freeze rule 2).
struct HeadingBlockView: View {
    let id: String
    let level: Int
    let title: String
    let theme: MarkdownTheme
    var fontScale: CGFloat = 1.0
    /// `TextBlockView`'s cache invalidation signal (bumped per parse).
    var contentVersion: Int = 0
    let searchText: String
    let focusedOccurrence: Int?
    let onLink: (URL) -> Void
    let onCopySection: () -> Void
    /// Reading Mode: no copy button; the title keeps its reserved strip
    /// (`Metrics.titleTrailingPadding`), so nothing re-wraps.
    var isReadingMode: Bool = false
    /// The heading opens a section (`MarkdownBlock.sectionLevel`): a
    /// heading a list item owns (1.17) opens none, so it has no copy
    /// button — it would copy nothing. Its strip stays, as in Reading Mode.
    var opensSection: Bool = true
    /// A list item's heading row (`MarkdownBlock.itemHeading`: `1. # Title`,
    /// its marker in the heading's style): drawn with the title
    /// (`MarkdownRenderer.renderHeading`).
    var itemHeading: MarkdownRenderer.ItemHeadingRow? = nil
    /// Folding (v1.17): nil for a heading whose section holds nothing (no
    /// chevron at all).
    var fold: Fold? = nil
    /// How the heading is lined up in its column (`MarkdownBlock.drawnAlignment`,
    /// #68 T5): its title's lines centred or at the column's right edge, the
    /// title as wide as ever (`Metrics.titleInsets`: the row's height does
    /// not change); the chevron stays in the gutter before the column; the
    /// copy button and a folded section's hint sit right after a centred
    /// title's last line (O17), in the gutter after the column for a
    /// right-aligned one (`Metrics.copyButtonLeading(title:rowWidth:alignment:)`).
    /// Contents, anchors, folds and section copy read the parse, never this.
    var alignment: MarkdownBlock.Alignment = .natural
    @State private var isHovered = false
    @State private var hideWorkItem: DispatchWorkItem?

    #if DEBUG
    /// Offscreen pictures only (a board probe): every heading drawn as
    /// under the pointer, its controls showing.
    @MainActor static var drawsHoveredForTesting = false
    #endif

    /// Under the pointer (`isHovered`), or drawn so for a test picture.
    private var showsHover: Bool {
        #if DEBUG
        if Self.drawsHoveredForTesting { return true }
        #endif
        return isHovered
    }

    /// A heading's fold: whether its section is folded and how to flip it
    /// (`DocumentContainers.toggleFold`, the window's state).
    struct Fold {
        let isFolded: Bool
        let toggle: () -> Void
    }

    /// Copy-button spacing, icon metrics and the title/button geometry — see
    /// `BlockLayout.Heading` (shared with `BlockHeightMeasurer`, which
    /// subtracts the button from the width the title wraps at).
    typealias Metrics = BlockLayout.Heading

    var body: some View {
        // The same string the selection copies: `MarkdownView.selectableText`
        // converts this exact `renderHeader` output through the same converter.
        let renderer = MarkdownRenderer(theme: theme, fontScale: fontScale)
        let headingAttr = renderer.renderHeading(title, level: level, row: itemHeading)
        // What the title's text view draws: lined up as the heading is. The
        // natural string stays the one the copy button's place, the first
        // baseline and the spoken title are read from (and cached by
        // `titleKey`, which knows no alignment): alignment moves no line
        // break and no baseline.
        let drawnAttr = BlockTextConverter.scriptRoomTitle(
            alignment == .natural ? headingAttr : MarkdownRenderer.aligned(headingAttr, alignment))
        let insets = alignment == .natural
            ? (leading: CGFloat(0), trailing: Metrics.titleTrailingPadding(isReadingMode: isReadingMode))
            : Metrics.titleInsets(alignment: alignment)
        let controlReach = Metrics.trailingControlReach(alignment: alignment)
        let headerFont = renderer.headerAppKitFont(level: level)
        // The title's first baseline from the fonts it is set in (a code
        // span is smaller, 13/14) and its formulas — the same call the
        // measurer makes.
        let firstBaseline = Metrics.titleFirstBaseline(of: headingAttr, headerFont: headerFont,
                                                       shown: { shownTitle(headingAttr) })
        let geometry = Metrics.titleGeometry(titleFirstBaseline: firstBaseline)
        // The fold chevron and hint, on the first line's capitals.
        let foldCentreY = Metrics.Fold.centreY(titleTopInset: geometry.titleTopInset,
                                               titleFirstBaseline: firstBaseline, capHeight: headerFont.capHeight)
        let showsCopyButton = opensSection && Metrics.showsCopyButton(isReadingMode: isReadingMode)
        // What the chevron is called: the heading's text as its view shows
        // it, formulas left out (as a `<details>` control speaks its caption).
        let spokenTitle = fold == nil ? "" : DocumentContainers.spokenCaption(
            shown: shownTitle(headingAttr), rendered: headingAttr, fallback: HeadingFoldChevron.untitledName)

        TextBlockView(
            blockId: id,
            attributed: drawnAttr,
            theme: theme,
            fontScale: fontScale,
            contentVersion: contentVersion,
            searchTerm: searchText,
            focusedOccurrence: focusedOccurrence,
            cacheScope: (itemHeading.map { "\(level)|\(title)|\($0.glyphs)|\($0.lead)|\($0.textX)" } ?? "\(level)|\(title)")
                + (alignment == .natural ? "" : "|\(alignment)"),
            // Formulas typeset at the heading's size (v1.15) — the
            // conversion `BlockTextConverter.headingTitle` gives the
            // measurer and the selection.
            typesetsTextKindMath: true,
            mathFontSize: renderer.headerFontSize(level: level),
            onLink: onLink
        )
        .padding(.leading, insets.leading)
        .padding(.trailing, insets.trailing)
        .padding(.top, geometry.titleTopInset)
        .frame(minHeight: geometry.minimumHeight, alignment: .top)
        .overlay {
            // The reader only reads the row width the cell already gave this
            // view; nothing here sizes the row. Its empty area is not hittable,
            // so drags on the title still reach the text view.
            if showsCopyButton {
                GeometryReader { proxy in
                    // `buttonTopInset` puts the icon's baseline on the title's first
                    // baseline, as the old `.firstTextBaseline` HStack did — on
                    // its last one after a centred title (`place.drop`).
                    let place = copyButtonPlace(rowWidth: proxy.size.width, headingAttr: headingAttr)
                    Button {
                        onCopySection()
                    } label: {
                        Image(systemName: "doc.on.doc")
                            .font(.system(size: Metrics.copyButtonIconFontSize))
                            .foregroundColor(.secondary.opacity(0.7))
                            .padding(Metrics.copyButtonIconPadding)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Copy section")
                    // The button lies on the title's text view, whose I-beam would
                    // otherwise show over the icon; re-set on every move, as the
                    // text view updates its cursor on mouse moves too.
                    .onContinuousHover { phase in
                        if case .active = phase { NSCursor.arrow.set() }
                    }
                    .opacity(showsHover ? 1 : 0)
                    .padding(.top, geometry.buttonTopInset + place.drop)
                    .padding(.leading, place.leading)
                }
            }
        }
        .overlay {
            // A folded title is followed by a quiet "⋯" in the copy
            // button's slot — the strip the title already gives up, so it
            // never covers or moves text. Under the pointer the copy button
            // takes the slot back. Drawn only: clicks and drags go through.
            if let fold, fold.isFolded {
                GeometryReader { proxy in
                    let place = copyButtonPlace(rowWidth: proxy.size.width, headingAttr: headingAttr)
                    FoldedSectionHint(theme: theme)
                        .opacity(showsHover && showsCopyButton ? 0 : 1)
                        .offset(x: place.leading, y: foldCentreY + place.drop - Metrics.Fold.hintHeight / 2)
                }
                .allowsHitTesting(false)
            }
        }
        .overlay(alignment: .topLeading) {
            // The chevron in the leading gutter, outside the column the
            // title wraps in: shown under the pointer, and ALWAYS while the
            // section is folded (a folded heading would otherwise look like
            // a heading over nothing). Also in Reading Mode: folding is
            // reading.
            if let fold {
                HeadingFoldChevron(isFolded: fold.isFolded, isShown: fold.isFolded || showsHover,
                                   title: spokenTitle, theme: theme, action: fold.toggle)
                    .offset(x: Metrics.Fold.hitLeading, y: foldCentreY - Metrics.Fold.hitHeight / 2)
            }
        }
        // The hover covers the gutter beside the title too, where the
        // chevron is: padded out into it for the hover only and back, so the
        // title's layout is untouched.
        .padding(.leading, fold == nil ? 0 : Metrics.Fold.gutterWidth)
        // An aligned heading's copy button and hint may lie in the gutter
        // after the column (`Metrics.trailingControlReach`): the hover
        // covers them the same way.
        .padding(.trailing, controlReach)
        .contentShape(Rectangle())
        .documentHover { hovering in
            hideWorkItem?.cancel()
            if hovering {
                isHovered = true
            } else {
                let work = DispatchWorkItem { isHovered = false }
                hideWorkItem = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
            }
        }
        .padding(.leading, fold == nil ? 0 : -Metrics.Fold.gutterWidth)
        .padding(.trailing, -controlReach)
    }

    /// The button's place in a row `rowWidth` wide (and a folded hint's):
    /// its leading inset right after the title's widest line at the width the
    /// title wraps at, on the first line — after its LAST line, on that line,
    /// when it is centred (`Metrics.copyButtonLeading(title:rowWidth:alignment:)`,
    /// `Metrics.copyButtonDrop`). The string is the one the title shows (the
    /// same conversion `MarkdownView.selectableText` applies to headings),
    /// unaligned: alignment moves no line break and no baseline. It is built
    /// once per layout key and laid out once per wrap width, so a hover
    /// toggle is a lookup.
    private func copyButtonPlace(rowWidth: CGFloat, headingAttr: AttributedString)
        -> (leading: CGFloat, drop: CGFloat) {
        // Right-aligned: a place in the gutter, the title's lines not needed.
        guard alignment != .right else {
            return (Metrics.copyButtonLeading(title: .init(widest: 0, last: 0, lastBaselineDrop: 0),
                                              rowWidth: rowWidth, alignment: .right), 0)
        }
        let lines = Metrics.titleLines(
            cachedAs: titleKey, wrapWidth: Metrics.titleWrapWidth(rowWidth: rowWidth)
        ) { makeTitle(headingAttr) }
        return (Metrics.copyButtonLeading(title: lines, rowWidth: rowWidth, alignment: alignment),
                Metrics.copyButtonDrop(title: lines, alignment: alignment))
    }

    private var titleKey: String {
        Metrics.titleLayoutKey(title: title, level: level, fontScale: fontScale, fonts: theme.fonts)
    }

    /// The title as its text view shows it, cached per `titleKey`.
    private func shownTitle(_ headingAttr: AttributedString) -> NSAttributedString {
        Metrics.cachedTitle(titleKey) { makeTitle(headingAttr) }
    }

    private func makeTitle(_ headingAttr: AttributedString) -> NSAttributedString {
        TextBlockView.makeMathString(from: headingAttr,
                                     mathFontSize: MarkdownRenderer(theme: theme, fontScale: fontScale)
                                        .headerFontSize(level: level),
                                     theme: theme, fontScale: fontScale)
    }
}

// MARK: - Heading fold chevron (v1.17)

/// The chevron that folds a heading's section: right when folded, down when
/// open, on an 18 pt square in the row's gutter.
///
/// - The click is the `<details>` triangle's (`DisclosureHitArea`): a press
///   gives the document the keyboard but starts no selection, Control-click
///   opens the document's menu, and a press that moves before it is released
///   folds nothing (`ignoresDrags`). Only while shown: hidden, it takes no
///   click, and the square leaves most of the margin to selection drags.
/// - It is ALWAYS in the accessibility tree, shown or not — hidden, the glyph
///   is drawn clear, never at opacity 0 (which drops it from the tree, so a
///   VoiceOver reader could not fold at all). One button named by the
///   heading's text (`title`), the section's state as its value, "Expand
///   section" / "Collapse section" as its hint, pressing toggles.
/// - Not keyboard-focusable, like every control in a document row: the
///   document list keeps the keyboard; there is no keyboard path for now.
struct HeadingFoldChevron: View {
    let isFolded: Bool
    /// Under the pointer, or folded.
    let isShown: Bool
    let title: String
    let theme: MarkdownTheme
    let action: () -> Void

    private typealias Metrics = BlockLayout.Heading.Fold

    /// The chevron's name for a heading with no text, and its hint (also
    /// its tool tip). Looked up ONCE per process: this view's body runs per
    /// heading row, again on every hover in and out, and the tool tip is an
    /// AppKit `String` (the language cannot change while the app runs).
    static let untitledName = L10n.tr("Section")
    private static let expandHint = L10n.tr("Expand section")
    private static let collapseHint = L10n.tr("Collapse section")

    var body: some View {
        let what = isFolded ? Self.expandHint : Self.collapseHint
        Image(systemName: "chevron.right")
            .font(.system(size: Metrics.glyphSize, weight: .semibold))
            .foregroundColor(isShown ? theme.secondaryTextColor : .clear)
            .rotationEffect(.degrees(isFolded ? 0 : 90))
            .frame(width: Metrics.hitWidth, height: Metrics.hitHeight)
            .overlay {
                if isShown { DisclosureHitArea(toolTip: what, ignoresDrags: true, action: action) }
            }
            // Hidden, the square is not there for the pointer at all (a drag
            // or a click beside the heading goes to the document as in 1.16);
            // VoiceOver still finds and presses it.
            .allowsHitTesting(isShown)
            .accessibilityElement()
            .accessibilityAddTraits(.isButton)
            .accessibilityLabel(title)
            .accessibilityValue(isFolded ? "collapsed" : "expanded")
            .accessibilityHint(what)
            .accessibilityAction { action() }
    }
}

/// What follows a folded heading's title: "⋯" on a capsule in the code
/// background, in the secondary text colour — the section is there, only
/// folded. Never part of the title's string (selection, copy, search and
/// the heading's id read the title alone).
struct FoldedSectionHint: View {
    let theme: MarkdownTheme

    private typealias Metrics = BlockLayout.Heading.Fold

    var body: some View {
        Image(systemName: "ellipsis")
            .font(.system(size: Metrics.hintGlyphSize, weight: .bold))
            .foregroundColor(theme.secondaryTextColor)
            .frame(width: Metrics.hintWidth, height: Metrics.hintHeight)
            .background(theme.codeBackgroundColor, in: Capsule())
            .accessibilityHidden(true)
    }
}

// MARK: - Shared hover-expand capsule

/// How a chrome pill decides whether to show its label.
///
/// `.local` — the pill tracks the pointer itself (Tip Jar).
/// `.cluster` — a parent `chromeHoverCluster()` reports whether the pointer
/// is inside the group. A pill expands only once the pointer has actually
/// touched it, and every touched pill stays expanded until the pointer
/// leaves the whole group. Growing only the pill under the pointer keeps
/// that pill under the pointer (capsules grow leftward from a trailing
/// anchor); holding siblings open means nothing jumps back while the
/// pointer travels between them.
/// `.fixed` — never expands and applies no hover feedback of its own. Menu
/// labels on macOS render once and ignore later state changes (opacity,
/// conditional text), so the host applies hover feedback outside the label
/// (see `SupportButton`).
private enum ChromeExpansionSource: Equatable {
    case local
    case cluster(active: Bool)
    case fixed
}

private struct ChromeExpansionSourceKey: EnvironmentKey {
    static let defaultValue: ChromeExpansionSource = .local
}

private extension EnvironmentValues {
    var chromeExpansionSource: ChromeExpansionSource {
        get { self[ChromeExpansionSourceKey.self] }
        set { self[ChromeExpansionSourceKey.self] = newValue }
    }
}

/// Pointer tracking for one hover region. Cancels an in-flight collapse on
/// re-entry and on disappear so a late timer cannot mutate a gone view.
private struct ChromeHoverTracking: ViewModifier {
    @Binding var hover: ChromeHoverState
    @State private var collapseWork: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onHover { hovering in
                collapseWork?.cancel()
                collapseWork = nil
                var next = hover
                if hovering {
                    next.pointerEntered()
                    hover = next
                } else {
                    let generation = next.pointerExited()
                    hover = next
                    let work = DispatchWorkItem {
                        var collapsed = hover
                        collapsed.applyScheduledCollapse(generation: generation)
                        hover = collapsed
                    }
                    collapseWork = work
                    DispatchQueue.main.asyncAfter(
                        deadline: .now() + ChromeHoverState.collapseDelay,
                        execute: work
                    )
                }
            }
            .onDisappear {
                collapseWork?.cancel()
                collapseWork = nil
            }
    }
}

/// Shared hover for a group of pills. Independent per-button expansion
/// shifts siblings and makes the pointer miss the other control; the
/// cluster keeps every touched pill open while the pointer is inside the
/// group (see `ChromeExpansionSource.cluster`).
struct ChromeHoverCluster: ViewModifier {
    @State private var hover = ChromeHoverState()

    func body(content: Content) -> some View {
        content
            // Grow the hover bounds (gap + 4pt slop) without shifting layout.
            // onHover tracks layout bounds, not contentShape, so padding is
            // what actually keeps the pointer "inside" while crossing pills.
            .padding(4)
            .contentShape(Rectangle())
            .environment(\.chromeExpansionSource, .cluster(active: hover.isExpanded))
            .modifier(ChromeHoverTracking(hover: $hover))
            .padding(-4)
    }
}

extension View {
    func chromeHoverCluster() -> some View {
        modifier(ChromeHoverCluster())
    }
}

/// Visual capsule used by every document-chrome pill. Expansion comes from
/// a parent cluster when present, otherwise from local hover.
struct ChromePillLabel<Icon: View>: View {
    let theme: MarkdownTheme
    /// A key, not a String: the literal at each pill is what SwiftUI looks
    /// up and what the compiler extracts into the catalog (a String would
    /// be shown as it is, in English, in every language).
    let title: LocalizedStringKey
    var tint: Color = .secondary
    @ViewBuilder var icon: () -> Icon

    @Environment(\.chromeExpansionSource) private var expansionSource
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var localHover = ChromeHoverState()
    /// Cluster mode: the pointer has been over THIS pill since the cluster
    /// became active. Reset when the cluster deactivates.
    @State private var touched = false

    private var expanded: Bool {
        switch expansionSource {
        case .local: return localHover.isExpanded
        case .cluster(let active): return active && touched
        case .fixed: return false
        }
    }

    var body: some View {
        HStack(spacing: 4) {
            icon()
            if expanded {
                Text(title)
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .padding(.horizontal, expanded ? 10 : 6)
        .padding(.vertical, 4)
        .background(theme.codeBackgroundColor.opacity(expanded ? 0.9 : 0.6))
        .clipShape(Capsule())
        .contentShape(Capsule())
        .foregroundColor(tint)
        .opacity(ownsHoverFeedback && !expanded ? 0.5 : 1.0)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: expanded)
        .modifier(ChromePillTracking(source: expansionSource, localHover: $localHover, touched: $touched))
    }

    /// `.fixed` pills leave dimming/brightening to their host.
    private var ownsHoverFeedback: Bool { expansionSource != .fixed }
}

/// Per-mode pointer tracking for `ChromePillLabel`.
private struct ChromePillTracking: ViewModifier {
    let source: ChromeExpansionSource
    @Binding var localHover: ChromeHoverState
    @Binding var touched: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        switch source {
        case .local:
            content.modifier(ChromeHoverTracking(hover: $localHover))
        case .cluster(let active):
            content
                .onHover { hovering in
                    if hovering { touched = true }
                }
                .onChange(of: active) { isActive in
                    if !isActive { touched = false }
                }
        case .fixed:
            content
        }
    }
}

/// Button-wrapped chrome pill. Keeps a stable accessibility name even
/// when the visible label is collapsed.
struct ChromePill<Icon: View>: View {
    let theme: MarkdownTheme
    /// Keys, as in `ChromePillLabel`: title, tool tip and accessibility
    /// label are looked up by SwiftUI from the literals at the call sites.
    let title: LocalizedStringKey
    let help: LocalizedStringKey
    var tint: Color = .secondary
    let action: () -> Void
    @ViewBuilder var icon: () -> Icon

    var body: some View {
        Button(action: action) {
            ChromePillLabel(theme: theme, title: title, tint: tint, icon: icon)
        }
        .buttonStyle(.plain)
        .focusable(false)
        .help(help)
        .accessibilityLabel(title)
    }
}

// MARK: - Zoom Indicator / Reset Pill

/// Shown in the top-right cluster only while the document is zoomed away from
/// the Settings default (`fontScale != defaultScale`): the collapsed pill reads
/// the current level ("120%"), hovering reveals "Reset zoom", clicking resets
/// to the default — the same thing ⌘0 does. The pill answers "how far did I
/// zoom, and how do I get back?" without a permanent HUD.
struct ZoomResetButton: View {
    let theme: MarkdownTheme
    let fontScale: Double
    /// Where a reset goes (Settings ▸ Fonts ▸ Default zoom); named in the help.
    let defaultScale: Double
    let action: () -> Void

    private var percentText: String { ZoomText.percent(fontScale) }

    var body: some View {
        ChromePill(theme: theme, title: "Reset zoom",
                   help: "Reset zoom to \(ZoomText.percent(defaultScale)) (⌘0)", action: action) {
            Text(percentText)
                .font(.system(size: 11, weight: .medium, design: .monospaced))
        }
        .accessibilityValue(percentText)
    }
}

// MARK: - Copy Source Button

/// Subtle top-right button to copy the entire raw markdown
struct CopySourceButton: View {
    let theme: MarkdownTheme
    let action: () -> Void

    var body: some View {
        ChromePill(theme: theme, title: "Copy source", help: "Copy source", action: action) {
            Image(systemName: "doc.on.doc")
                .font(.system(size: 11))
        }
    }
}

// MARK: - Reload Button

/// Top-right button: re-read the document from disk (⌘R).
struct ReloadDocumentButton: View {
    let theme: MarkdownTheme
    let action: () -> Void

    var body: some View {
        ChromePill(theme: theme, title: "Reload", help: "Reload from disk (⌘R)", action: action) {
            Image(systemName: "arrow.clockwise")
                .font(.system(size: 11))
        }
        .accessibilityIdentifier("reload-document")
    }
}

// MARK: - Edit Source Button

/// Top-right pencil button — fixes the source in place (Source Edit, ⌥⌘E).
/// Since v1.12 the pencil means "edit HERE". The handoff to another
/// application has NO pill of its own (the user's call, 2026-10-05: two edit
/// buttons side by side were one too many) — it stays on ⌘E and in the File
/// menu. One of the three ways into Source Edit, with File ▸ Edit Source and
/// the shortcut.
///
/// Holding Option over it turns it into "Side by Side" (⌥⇧⌘E), like an
/// alternate menu item: the pill shows the two-column icon and an
/// Option-click enters Source Edit side by side. Only while the pointer is
/// over THIS pill: the `flagsChanged` monitor exists only then (Option-letters
/// typed elsewhere — ą, ę on a Polish keyboard — relabel nothing, in no tab),
/// and the label resets when the app or a window resigns, where no hover exit
/// arrives. A chrome pill, outside the document rows: a plain `.onHover` is
/// right here (constraints "Block hover buttons").
struct EditSourceButton: View {
    let theme: MarkdownTheme
    /// The pill's own window: only ITS resigning key resets the label. Weak:
    /// this view lives in the graph the window owns.
    let window: WeakWindowRef
    let action: () -> Void
    let sideBySideAction: () -> Void

    @State private var isOptionDown = false
    @State private var flagsMonitor: Any?

    var body: some View {
        ChromePill(
            theme: theme,
            title: isOptionDown ? "Side by Side" : "Edit",
            help: "Edit source (⌥⌘E) · Option-click to edit side by side (⌥⇧⌘E)",
            action: {
                // The flags at the click, not the last flagsChanged seen.
                NSEvent.modifierFlags.contains(.option) ? sideBySideAction() : action()
            }
        ) {
            Image(systemName: isOptionDown ? "rectangle.split.2x1" : "pencil")
                .font(.system(size: 11))
        }
        .accessibilityIdentifier("source-edit")
        .onHover { hovering in
            if hovering { startWatchingOption() } else { stopWatchingOption() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in
            stopWatchingOption()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { note in
            guard let resigned = note.object as? NSWindow, resigned === window.window else { return }
            stopWatchingOption()
        }
        .onDisappear { stopWatchingOption() }
    }

    @MainActor
    private func startWatchingOption() {
        isOptionDown = NSEvent.modifierFlags.contains(.option)
        guard flagsMonitor == nil else { return }
        flagsMonitor = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged) { event in
            isOptionDown = event.modifierFlags.contains(.option)
            return event
        }
    }

    @MainActor
    private func stopWatchingOption() {
        if let flagsMonitor { NSEvent.removeMonitor(flagsMonitor) }
        flagsMonitor = nil
        if isOptionDown { isOptionDown = false }
    }
}

// MARK: - Source Edit Pills (Side by Side / Save / Done)

/// The whole cluster while Source Edit shows (S-D12) — also in Reading Mode,
/// where the cluster is otherwise hidden: a mode you could only leave by
/// shortcut is not acceptable. Save is dimmed and inert while there is
/// nothing to save, but stays in place so Done never shifts under the pointer.
struct SourceSaveButton: View {
    let theme: MarkdownTheme
    let isEnabled: Bool
    let action: () -> Void

    var body: some View {
        ChromePill(theme: theme, title: "Save", help: "Save (⌘S)", action: action) {
            Image(systemName: "square.and.arrow.down")
                .font(.system(size: 11))
        }
        .disabled(!isEnabled)
        .opacity(isEnabled ? 1 : 0.5)
        .accessibilityIdentifier("source-save")
    }
}

/// Side by side on or off: the editor left, the rendered document right
/// (per tab). Never called "Split": Split View is the macOS window feature.
struct SourceSideBySideButton: View {
    let theme: MarkdownTheme
    let isSideBySide: Bool
    let action: () -> Void

    var body: some View {
        ChromePill(theme: theme, title: isSideBySide ? "Editor Only" : "Side by Side",
                   help: isSideBySide ? "Show the editor only (⌥⇧⌘E)"
                                      : "Show the rendered document beside the editor (⌥⇧⌘E)",
                   action: action) {
            Image(systemName: isSideBySide ? "rectangle" : "rectangle.split.2x1")
                .font(.system(size: 11))
        }
        .accessibilityIdentifier("source-side-by-side")
    }
}

struct SourceDoneButton: View {
    let theme: MarkdownTheme
    let action: () -> Void

    var body: some View {
        ChromePill(theme: theme, title: "Done", help: "Done editing (Esc)", action: action) {
            Image(systemName: "checkmark")
                .font(.system(size: 11))
        }
        .accessibilityIdentifier("source-done")
    }
}

// MARK: - Tip Jar Button (App Store version)

#if APPSTORE
struct TipJarButton: View {
    let theme: MarkdownTheme
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        ChromePill(
            theme: theme,
            title: "Tip Jar",
            help: "Support QuickMD",
            tint: .pink,
            action: { openWindow(id: "tip-jar") }
        ) {
            Image(systemName: "heart.fill")
                .font(.system(size: 11))
        }
    }
}
#endif

// MARK: - Support Button (GitHub version)

#if !APPSTORE
struct SupportButton: View {
    let theme: MarkdownTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = ChromeHoverState()

    var body: some View {
        Menu {
            Button {
                NSWorkspace.shared.open(AppURLs.website)
            } label: {
                Label("Visit qmd.app", systemImage: "globe")
            }
            Divider()
            Button {
                NSWorkspace.shared.open(AppURLs.buyMeCoffee)
            } label: {
                Label("Buy Me a Coffee", systemImage: "cup.and.saucer.fill")
            }
            Button {
                NSWorkspace.shared.open(AppURLs.kofi)
            } label: {
                Label("Ko-fi", systemImage: "heart.fill")
            }
        } label: {
            // Menu labels render once on macOS and ignore later state changes,
            // so the label is `.fixed` and hover feedback lives on the Menu.
            ChromePillLabel(theme: theme, title: "Support") {
                Text("☕")
                    .font(.system(size: 12))
            }
            .environment(\.chromeExpansionSource, .fixed)
        }
        .menuStyle(.button)
        // Like ChromePill: with keyboard navigation on (System Settings ▸
        // Keyboard), a clicked pop-up button keeps focus and AppKit draws a
        // blue ring around the pill over the document.
        .focusable(false)
        .opacity(hover.isExpanded ? 1.0 : 0.5)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: hover.isExpanded)
        .modifier(ChromeHoverTracking(hover: $hover))
        .help("Support QuickMD development")
        .accessibilityLabel("Support")
    }
}

// MARK: - New Version Mark (GitHub version)

/// "↓ 1.20" beside the Support pill, or alone in its corner in a window opened
/// in Reading Mode, while a newer version is known (`UpdateCheck`). Under the pointer it says what it is and grows a close
/// button, at the far end from the pointer (the pill grows to the left), that
/// puts it away until the version after. A click opens the download page.
struct UpdateMark: View {
    @ObservedObject var check: UpdateCheck = .shared
    let theme: MarkdownTheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hover = ChromeHoverState()

    var body: some View {
        if let version = check.markedVersion {
            HStack(spacing: 6) {
                if hover.isExpanded {
                    Button { check.hideMark() } label: {
                        Image(systemName: "xmark").font(.system(size: 9, weight: .semibold))
                    }
                    .help("Hide until the next version")
                }
                Button { check.openUpdate() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.down.circle")
                        if hover.isExpanded { Text("New version \(version)") } else { Text(verbatim: version) }
                    }
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("New version \(version)")
                .accessibilityAction(named: "Hide until the next version") { check.hideMark() }
            }
            .buttonStyle(.plain)
            .focusable(false)
            .font(.system(size: 11, weight: .medium))
            .foregroundColor(.secondary)
            .padding(.horizontal, hover.isExpanded ? 10 : 6)
            .padding(.vertical, 4)
            .background(theme.codeBackgroundColor.opacity(hover.isExpanded ? 0.9 : 0.6), in: Capsule())
            .opacity(hover.isExpanded ? 1 : 0.7)
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: hover.isExpanded)
            .modifier(ChromeHoverTracking(hover: $hover))
        }
    }
}
#endif
