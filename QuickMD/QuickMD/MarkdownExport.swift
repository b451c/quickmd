import SwiftUI
import AppKit
import os

// MARK: - Focused Value Keys (multi-window document context)
//
// A menu command's key carries a `FocusedDocumentAction` (or its argument
// variant): a weak relay and a plain command, never a closure. A closure built
// in the document view's body would capture the whole document and outlive
// its window in the menu (T10, `DocumentLifetime.swift`). Every key here is
// listed, with its value type, in `DocumentLifetimeTests`' focused-value
// registry, which reads these declarations: a new key fails there until it is
// listed as a command or as plain values.

struct FocusedDocumentTextKey: FocusedValueKey {
    typealias Value = String
}

struct FocusedSearchActionKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

struct FocusedToggleToCKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

struct FocusedCopyDocumentActionKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

struct FocusedToggleDocumentListKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

struct FocusedOpenInExternalEditorKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

/// View ▸ Reload (⌘R) and the reload pill.
struct FocusedReloadDocumentKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

struct FocusedZoomActionKey: FocusedValueKey {
    typealias Value = FocusedDocumentArgumentAction<MarkdownZoom>
}

/// ⌘⇧R — enter or leave distraction-free reading in the FOCUSED document only.
struct FocusedToggleReadingModeKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

/// Reading mode's current state, so the View menu item can read "Reading Mode" or
/// "Exit Reading Mode". A non-optional `Bool` for the same reason as
/// `FocusedExportNameKey`: the optional `focusedSceneValue(_:_:)` overload is
/// macOS 14+.
struct FocusedReadingModeStateKey: FocusedValueKey {
    typealias Value = Bool
}

/// File name (without extension) the export save panel should suggest — the
/// focused document's own name, or "document" for an untitled buffer. Published
/// as a non-optional String because the optional `focusedSceneValue(_:_:)`
/// overload is macOS 14+.
struct FocusedExportNameKey: FocusedValueKey {
    typealias Value = String
}

// `ExportDocumentLocation` (the value below) lives in PrintPreparation.swift,
// beside `ExportWindowContext`: both targets compile it, so the focused-value
// registry test can check it is plain values.

struct FocusedExportDocumentLocationKey: FocusedValueKey {
    typealias Value = ExportDocumentLocation
}

struct FocusedExportWindowContextKey: FocusedValueKey {
    typealias Value = ExportWindowContext
}

/// `SourceEditMenuState` lives in SideBySide.swift (compiled into the tests).
struct FocusedSourceEditStateKey: FocusedValueKey {
    typealias Value = SourceEditMenuState
}

/// ⌥⌘E — enter or leave Source Edit in the FOCUSED document only.
struct FocusedToggleSourceEditKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

/// ⌥⇧⌘E — Source Edit side by side with the rendered document, or back to
/// the editor only, in the FOCUSED document only.
struct FocusedToggleSideBySideKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

/// ⌘S while editing.
struct FocusedSaveSourceKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

/// File ▸ Discard Changes while editing.
struct FocusedDiscardSourceChangesKey: FocusedValueKey {
    typealias Value = FocusedDocumentAction
}

/// View ▸ Fold All Sections / Unfold All Sections, in the FOCUSED document
/// only. `FoldMenuState` lives in HeadingFolds.swift (compiled into the
/// tests).
struct FocusedFoldMenuStateKey: FocusedValueKey {
    typealias Value = FoldMenuState
}

struct FocusedFoldAllActionKey: FocusedValueKey {
    typealias Value = FocusedDocumentArgumentAction<FoldAllCommand>
}

/// Go ▸ Back / Forward (⌘[ / ⌘]), in the FOCUSED document only.
/// `NavigationMenuState` lives in NavigationPlaces.swift (compiled into the
/// tests).
struct FocusedNavigationMenuStateKey: FocusedValueKey {
    typealias Value = NavigationMenuState
}

struct FocusedNavigationActionKey: FocusedValueKey {
    typealias Value = FocusedDocumentArgumentAction<NavigationCommand>
}

extension FocusedValues {
    var navigationMenuState: NavigationMenuState? {
        get { self[FocusedNavigationMenuStateKey.self] }
        set { self[FocusedNavigationMenuStateKey.self] = newValue }
    }
    var navigationAction: FocusedDocumentArgumentAction<NavigationCommand>? {
        get { self[FocusedNavigationActionKey.self] }
        set { self[FocusedNavigationActionKey.self] = newValue }
    }
    var sourceEditState: SourceEditMenuState? {
        get { self[FocusedSourceEditStateKey.self] }
        set { self[FocusedSourceEditStateKey.self] = newValue }
    }
    var toggleSourceEditAction: FocusedDocumentAction? {
        get { self[FocusedToggleSourceEditKey.self] }
        set { self[FocusedToggleSourceEditKey.self] = newValue }
    }
    var toggleSideBySideAction: FocusedDocumentAction? {
        get { self[FocusedToggleSideBySideKey.self] }
        set { self[FocusedToggleSideBySideKey.self] = newValue }
    }
    var saveSourceAction: FocusedDocumentAction? {
        get { self[FocusedSaveSourceKey.self] }
        set { self[FocusedSaveSourceKey.self] = newValue }
    }
    var discardSourceChangesAction: FocusedDocumentAction? {
        get { self[FocusedDiscardSourceChangesKey.self] }
        set { self[FocusedDiscardSourceChangesKey.self] = newValue }
    }
    var documentText: String? {
        get { self[FocusedDocumentTextKey.self] }
        set { self[FocusedDocumentTextKey.self] = newValue }
    }
    var exportName: String? {
        get { self[FocusedExportNameKey.self] }
        set { self[FocusedExportNameKey.self] = newValue }
    }
    var exportDocumentLocation: ExportDocumentLocation? {
        get { self[FocusedExportDocumentLocationKey.self] }
        set { self[FocusedExportDocumentLocationKey.self] = newValue }
    }
    var exportWindowContext: ExportWindowContext? {
        get { self[FocusedExportWindowContextKey.self] }
        set { self[FocusedExportWindowContextKey.self] = newValue }
    }
    var searchAction: FocusedDocumentAction? {
        get { self[FocusedSearchActionKey.self] }
        set { self[FocusedSearchActionKey.self] = newValue }
    }
    var toggleToCAction: FocusedDocumentAction? {
        get { self[FocusedToggleToCKey.self] }
        set { self[FocusedToggleToCKey.self] = newValue }
    }
    var copyDocumentAction: FocusedDocumentAction? {
        get { self[FocusedCopyDocumentActionKey.self] }
        set { self[FocusedCopyDocumentActionKey.self] = newValue }
    }
    var toggleDocumentListAction: FocusedDocumentAction? {
        get { self[FocusedToggleDocumentListKey.self] }
        set { self[FocusedToggleDocumentListKey.self] = newValue }
    }
    var openInExternalEditorAction: FocusedDocumentAction? {
        get { self[FocusedOpenInExternalEditorKey.self] }
        set { self[FocusedOpenInExternalEditorKey.self] = newValue }
    }
    var reloadDocumentAction: FocusedDocumentAction? {
        get { self[FocusedReloadDocumentKey.self] }
        set { self[FocusedReloadDocumentKey.self] = newValue }
    }
    var zoomAction: FocusedDocumentArgumentAction<MarkdownZoom>? {
        get { self[FocusedZoomActionKey.self] }
        set { self[FocusedZoomActionKey.self] = newValue }
    }
    var toggleReadingModeAction: FocusedDocumentAction? {
        get { self[FocusedToggleReadingModeKey.self] }
        set { self[FocusedToggleReadingModeKey.self] = newValue }
    }
    var isReadingMode: Bool? {
        get { self[FocusedReadingModeStateKey.self] }
        set { self[FocusedReadingModeStateKey.self] = newValue }
    }
    var foldMenuState: FoldMenuState? {
        get { self[FocusedFoldMenuStateKey.self] }
        set { self[FocusedFoldMenuStateKey.self] = newValue }
    }
    var foldAllAction: FocusedDocumentArgumentAction<FoldAllCommand>? {
        get { self[FocusedFoldAllActionKey.self] }
        set { self[FocusedFoldAllActionKey.self] = newValue }
    }
}

// MARK: - Table Alignment Protocol

/// Column alignment for the SwiftUI table (`PrintableTableView`). The on-screen
/// table (v1.13, `TableTextBuilder`) maps the same `TextAlignment`s to paragraph
/// alignments itself.
protocol TableAlignmentProvider {
    var alignments: [TextAlignment] { get }
}

extension TableAlignmentProvider {
    /// Convert TextAlignment to SwiftUI Alignment for frame
    func alignmentFor(_ index: Int) -> Alignment {
        guard index < alignments.count else { return .leading }
        switch alignments[index] {
        case .leading: return .leading
        case .center: return .center
        case .trailing: return .trailing
        @unknown default: return .leading
        }
    }

    /// Get TextAlignment for multilineTextAlignment modifier
    func textAlignmentFor(_ index: Int) -> TextAlignment {
        guard index < alignments.count else { return .leading }
        return alignments[index]
    }
}

// MARK: - Printable Table View

/// Table view optimized for PDF export and printing
/// Uses simple HStack layout (no GeometryReader) for ImageRenderer compatibility
///
/// Cell text comes from `TableTextBuilder.printableCell`: the screen table's
/// fonts (14 pt runs, semibold header) are on the runs themselves. No `.font`
/// modifier here — it would lose to the runs' own font and only mislead.
///
/// `.properties` (front matter) prints as the screen draws it: no header band,
/// keys literal in the secondary colour (`TableTextBuilder.keyCell`), the key
/// column as wide as the widest key (capped at 40 % — `PropertiesRowLayout`,
/// which reads the width it is offered, no GeometryReader).
struct PrintableTableView: View, TableAlignmentProvider {
    let headers: [String]
    let rows: [[String]]
    let alignments: [TextAlignment]
    let style: TableStyle

    /// Cached renderer instance - created once on init
    private let renderer: MarkdownRenderer

    /// Cached theme instance for consistent colors + the user's document fonts
    private let theme = MarkdownTheme.exportTheme(for: .light)

    /// Stored column count - computed once on init for efficiency
    private let columnCount: Int

    /// Headerless tables (`| | |`) skip the header band entirely
    private let showsHeader: Bool

    /// `.properties`: the key column's natural width (widest key measured with
    /// the export font, plus the cell's horizontal paddings); nil for `.grid`.
    private let keyColumnWidth: CGFloat?

    /// The printed column the table is laid out in (see `init`).
    private let column: CGFloat

    /// The printed cells' horizontal padding (each side).
    private static let horizontalPadding: CGFloat = 8

    /// A slice of a grid table broken between rows: only its rows, its
    /// rules and corners (`PrintRhythm.TableSlice`); nil: the whole table.
    private let slice: PrintRhythm.TableSlice?

    /// `column`: the printed column the table is in — the page's, or less
    /// under the list item that owns it (`printedListIndent`). `slice`: the
    /// part a page of a long table draws (a grid table only).
    init(headers: [String], rows: [[String]], alignments: [TextAlignment], style: TableStyle,
         column: CGFloat = PrintableMath.columnWidth, slice: PrintRhythm.TableSlice? = nil) {
        self.headers = headers
        self.rows = rows
        self.alignments = alignments
        self.style = style
        self.column = column
        self.slice = style == .grid ? slice : nil
        let renderer = MarkdownRenderer(colorScheme: .light)
        self.renderer = renderer
        self.columnCount = max(headers.count, alignments.count, rows.map(\.count).max() ?? 0)
        self.showsHeader = style == .grid && headers.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        keyColumnWidth = style == .properties
            ? TableTextBuilder.printableKeyColumnWidth(keys: rows.map { $0.first ?? "" }, renderer: renderer,
                                                       horizontalPadding: Self.horizontalPadding)
            : nil
    }

    var body: some View {
        if let keyColumnWidth {
            propertiesBody(keyColumnWidth: keyColumnWidth)
        } else {
            gridBody
        }
    }

    private func propertiesBody(keyColumnWidth: CGFloat) -> some View {
        VStack(spacing: 0) {
            ForEach(Array(rows.enumerated()), id: \.offset) { rowIndex, row in
                propertiesRow(row, keyColumnWidth: keyColumnWidth)

                if rowIndex < rows.count - 1 {
                    Rectangle().fill(theme.borderColor).frame(height: PrintedTableBox.rule)
                }
            }
        }
        .modifier(PrintedTableBox(background: Color.white, border: theme.borderColor))
    }

    /// One front-matter row: the key, its divider, the value.
    private func propertiesRow(_ row: [String], keyColumnWidth: CGFloat) -> some View {
        PropertiesRowLayout(keyColumnWidth: keyColumnWidth) {
            Text(TableTextBuilder.keyCell(row.first ?? "", renderer: renderer))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.horizontalPadding)
                .padding(.vertical, 4)
            Rectangle().fill(theme.borderColor)
            Text(TableTextBuilder.valueCell(row.count > 1 ? row[1] : "", renderer: renderer))
                .foregroundColor(.black)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.horizontalPadding)
                .padding(.vertical, 4)
        }
    }

    /// The heights of the table's bands as it lays them out — the header
    /// band (nil when it shows none), then every row — for the page breaks
    /// between rows (`PrintRhythm.tableBreaks`, checked against the table's
    /// measured height).
    @MainActor
    func bandHeights() -> (header: CGFloat?, rows: [CGFloat]) {
        if let keyColumnWidth {
            return (nil, rows.map { PrintedLayout.height(of: propertiesRow($0, keyColumnWidth: keyColumnWidth),
                                                         width: column) })
        }
        return grid.bandHeights()
    }

    /// It draws a slice's rows only (a grid table given a slice); a
    /// front-matter table is drawn whole and clipped, as any block.
    var slicesByRows: Bool { slice != nil }

    /// A grid cell's text width in print (`PrintedGrid.cellTextWidth`): a
    /// formula in a cell fits this.
    private var printedCellWidth: CGFloat {
        PrintedGrid<Text>.cellTextWidth(width: column, columns: columnCount)
    }

    /// The grid (`PrintedGrid`: equal columns that add up to `column`, rules,
    /// the box), its cells the printable text of each header and row cell.
    private var gridBody: some View { grid }

    /// The whole table, or the slice's rows (equal columns: each row lays
    /// out as in the whole table).
    private var grid: some View & PrintedBands {
        PrintedGrid(columnCount: columnCount, rows: slice?.rows ?? 0..<rows.count,
                    showsHeader: slice?.showsHeader ?? showsHeader, width: column,
                    border: theme.borderColor, headerBackground: theme.headerBackgroundColor, background: .white,
                    alignment: { alignmentFor($0) }, leadingRule: slice?.leadingRule ?? false,
                    trailingRule: slice?.trailingRule ?? false, roundsTop: slice?.roundsTop ?? true,
                    roundsBottom: slice?.roundsBottom ?? true) { row, column in
            cellText(row: row, column: column)
        }
    }

    /// A cell's printable text (`row` nil: the header), formulas fitted to
    /// the cell (`printedCellWidth`).
    private func cellText(row: Int?, column index: Int) -> some View {
        let source: String
        if let row {
            source = index < rows[row].count ? rows[row][index] : ""
        } else {
            source = index < headers.count ? headers[index] : ""
        }
        return PrintableMath.text(from: TableTextBuilder.printableCell(source, isHeader: row == nil, renderer: renderer),
                                  maxWidth: printedCellWidth)
            .foregroundColor(.black)
            .multilineTextAlignment(textAlignmentFor(index))
    }
}

// MARK: - Printable Code Block View

struct PrintableCodeBlockView: View {
    let code: String
    let language: String
    /// User's document fonts (Settings) — code family for the block body.
    private let fonts = MarkdownTheme.exportTheme(for: .light).fonts

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(Color(white: 0.5))
                    .padding(.horizontal, 10)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
            }

            Text(code)
                .font(fonts.swiftUI(size: 11, monospaced: true))
                .foregroundColor(.black)
                .padding(.horizontal, 10)
                .padding(.vertical, language.isEmpty ? 10 : 6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The rounded shape is the ground's only: a clip over the text drew
        // its wrapped lines in the label's grey (K1, `PrintedTextTests`).
        .background(RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.95)))
    }
}

// MARK: - Printable Image View

/// An image in print/PDF. Same resolution and decoder as the screen
/// (`ImageSource` + `ImageLoader`), synchronously because `ImageRenderer`
/// draws now: local files and `data:` URLs decode at 2000 px (cached — the
/// export renders each block twice), remote images only if the screen already
/// has them (PDF never touches the network). No sandbox prompt from here: an
/// unreadable local file prints the placeholder.
struct PrintableImageView: View {
    let url: String
    let alt: String
    /// HTML `<img width>`; replaces the image's own width in the D4 rule.
    var width: ImageWidth? = nil
    var documentURL: URL? = nil
    /// False in an image row (`PrintableImageRowView`): its pictures have no
    /// caption, as on screen.
    var showsCaption = true
    /// The printed column the picture is in: the page's, or less under the
    /// list item that owns it (`PrintImageLayout.displayWidth`).
    var column: CGFloat = PrintableMath.columnWidth

    /// The D4 rule applies as on screen (`PrintImageLayout.displayWidth`, the
    /// page cap, the column): an image is never drawn wider than its own
    /// width, so icons stay icon-sized.
    private static let maxHeight = PrintImageLayout.maxHeight

    var body: some View {
        let source = ImageSource.resolve(url, documentURL: documentURL)
        VStack(alignment: .leading, spacing: 4) {
            if let source, let nsImage = Self.load(raw: url, source: source) {
                Image(nsImage: nsImage)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .frame(maxWidth: PrintImageLayout.displayWidth(imageWidth: nsImage.size.width, requested: width,
                                                                   column: column),
                           maxHeight: Self.maxHeight)
            } else {
                HStack {
                    Image(systemName: "photo")
                        .foregroundColor(Color(white: 0.5))
                    // Never the raw url: a `data:` payload is megabytes (#32).
                    Text(ImageLabel.errorText(alt: alt, raw: url, source: source))
                        .foregroundColor(Color(white: 0.5))
                }
                .font(.system(size: 11))
                .padding(8)
                // The rounded shape is the ground's only, never a clip over
                // the label (K1).
                .background(RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.95)))
            }

            if showsCaption && !alt.isEmpty {
                Text(alt)
                    .font(.system(size: 10))
                    .foregroundColor(Color(white: 0.5))
                    .italic()
            }
        }
    }

    /// Local files first get the folder's SAVED bookmark restored, silently:
    /// otherwise ⌘P right after launch prints every relative image the screen
    /// has not loaded yet (below the fold) as a placeholder, although access
    /// was granted in an earlier session. Never the prompting path — no
    /// NSOpenPanel from print.
    /// `@MainActor` because `PrintFolderAccess` is; called from `body` only
    /// (main actor on every SDK — older ones annotate nothing else in a View).
    @MainActor
    private static func load(raw: String, source: ImageSource) -> NSImage? {
        if case .file(let fileURL) = source {
            PrintFolderAccess.restoreSavedAccess(forParentOf: fileURL)
        }
        return ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel)
    }
}

/// An image row in print/PDF: the screen's flow (`ImageFlowLayout`, 100 %
/// zoom), each picture a `PrintableImageView` without its caption — same
/// loading (no network, no prompt) and the same placeholder for a picture
/// that cannot be shown, inline in the row.
struct PrintableImageRowView: View {
    let images: [RowImage]
    var documentURL: URL? = nil
    /// As `PrintableImageView.column`.
    var column: CGFloat = PrintableMath.columnWidth

    var body: some View {
        ImageFlowLayout(separators: images.map(\.separator), fontScale: 1) {
            ForEach(images.indices, id: \.self) { index in
                // The row's `<img width>` too, as the screen and a lone image honour it.
                PrintableImageView(url: images[index].url, alt: images[index].alt, width: images[index].width,
                                   documentURL: documentURL, showsCaption: false, column: column)
            }
        }
    }
}

/// Once per folder per session: `restoreAccess` starts a security-scoped
/// access each time it succeeds, and `PrintableImageView.body` runs twice per
/// image per export — the memo keeps that to one start per folder.
@MainActor
enum PrintFolderAccess {
    private static var attempted: Set<String> = []

    static func restoreSavedAccess(forParentOf fileURL: URL) {
        let folder = fileURL.deletingLastPathComponent()
        guard attempted.insert(folder.standardizedFileURL.path).inserted else { return }
        // A saved grant of the folder OR any folder above it (the
        // document's folder covers `images/`), never a panel.
        SandboxAccessManager.shared.restoreSavedAccess(covering: fileURL)
    }
}

// MARK: - Single Block Printable View (for per-block PDF rendering)
// NOTE: ImageRenderer uses the DEFAULT environment, not the app's, so every
// printable view sets ALL its colours explicitly rather than relying on
// colorScheme. Blocks carry no outer padding: the space between them is
// `BlockLayout.Spacing`, applied by `PDFExportManager` (`PrintRhythm`).

struct MarkdownPrintableBlockView: View {
    let block: MarkdownBlock
    /// Pre-rendered Mermaid diagrams keyed by source (MermaidPDFRenderer).
    /// Sources without an entry fall back to the styled-code representation.
    var mermaidImages: [String: NSImage] = [:]
    /// Base for relative image paths (nil for an untitled buffer).
    var documentURL: URL? = nil
    /// A page's slice of a long grid table: its rows only (`PrintRhythm.tableSlice`).
    var tableSlice: PrintRhythm.TableSlice? = nil
    private let theme = MarkdownTheme.exportTheme(for: .light)
    private let renderer = MarkdownRenderer(colorScheme: .light)

    /// A block its list item owns starts at the item's printed text
    /// (`printedListIndent`): the block is padded by it and its widths —
    /// formula fit, picture cap — come from the narrower column.
    private var listIndent: CGFloat { MarkdownRenderer.printedListIndent(block.listIndent) }

    /// The table `block` prints as (nil for any other block), whole or the
    /// `slice` a page draws: one construction for the page and for its row
    /// breaks (`PDFExportManager.generateMultiPagePDF`).
    static func printedTable(_ block: MarkdownBlock, slice: PrintRhythm.TableSlice? = nil) -> PrintableTableView? {
        guard case .table(let headers, let rows, let alignments, let style) = block.content else { return nil }
        return PrintableTableView(headers: headers, rows: rows, alignments: alignments, style: style,
                                  column: PrintableMath.columnWidth
                                      - MarkdownRenderer.printedListIndent(block.listIndent),
                                  slice: slice)
    }

    var body: some View {
        Group {
            switch block.content {
            case .text(let attributedString):
                if block.opensContainer != nil {
                    // A `<details>` summary (`PrintedContainerSummary`):
                    // print shows every container open, the marker on the
                    // middle of the caption's first-line capitals.
                    PrintedContainerSummary(
                        caption: PrintableMath.text(from: HTMLBlockSyntax.removingToggleLinks(attributedString)),
                        captionFont: PrintedContainerSummary.captionFont(
                            of: attributedString, fallback: theme.fonts.appKit(size: BlockLayout.Spacing.bodySize)))
                } else {
                    PrintableMath.text(from: attributedString)
                        .foregroundColor(.black)
                }

            case .table:
                if let table = Self.printedTable(block, slice: tableSlice) { table }

            case .codeBlock(let code, let language):
                PrintableCodeBlockView(code: code, language: language)

            case .image(let url, let alt, let width, _):
                PrintableImageView(url: url, alt: alt, width: width, documentURL: documentURL,
                                   column: PrintableMath.columnWidth - listIndent)

            case .imageRow(let images):
                PrintableImageRowView(images: images, documentURL: documentURL,
                                      column: PrintableMath.columnWidth - listIndent)

            case .blockquote(let content, let level):
                PrintableBlockquoteView(content: content, level: level, listIndent: listIndent)

            case .alert(let kind, let content):
                PrintableAlertView(kind: kind, content: content, listIndent: listIndent)

            case .heading(let level, let title, _):
                // Formulas typeset at the heading's size, as on screen (v1.15).
                PrintableMath.text(from: renderer.renderHeader(title, level: level),
                                   fontSize: renderer.headerFontSize(level: level))
                    .foregroundColor(.black)

            case .mathBlock(let latex):
                PrintableMathBlockView(latex: latex)

            case .mermaidDiagram(let source):
                if let image = mermaidImages[source] {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                } else {
                    // Graceful degradation: styled code block (no snapshot
                    // available within the render budget, or render failed)
                    PrintableCodeBlockView(code: source, language: "mermaid")
                }

            case .svgImage(let source):
                PrintableSVGView(source: source)
            }
        }
        // Print draws item text through SwiftUI `Text`, without the
        // on-screen gutter: the block lines up with that text there.
        .padding(.leading, listIndent)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.white)
    }
}

// MARK: - Printable SVG View

/// A fenced ```svg block in print/PDF: the same native NSImage decode as on
/// screen (a plain SwiftUI `Image`, so `ImageRenderer` draws it — no
/// representable involved), at its declared size capped to the page column;
/// undecodable markup degrades to the styled code block like Mermaid does.
struct PrintableSVGView: View {
    let source: String

    var body: some View {
        if let image = SVGImageDecoder.decode(source) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: image.size.width)
        } else {
            PrintableCodeBlockView(code: source, language: "svg")
        }
    }
}

// MARK: - Printable Blockquote View

struct PrintableBlockquoteView: View {
    let content: String
    let level: Int
    /// The printed indent of the list item that owns the quote
    /// (`printedListIndent`): the block is padded by it, the body is that
    /// much narrower.
    var listIndent: CGFloat = 0
    private let renderer = MarkdownRenderer(colorScheme: .light)

    var body: some View {
        HStack(spacing: 0) {
            // Gray left border bars for each nesting level
            ForEach(0..<level, id: \.self) { _ in
                Rectangle()
                    .fill(Color.gray.opacity(0.4))
                    .frame(width: 3)
                    .padding(.trailing, 8)
            }

            // Same soft-break pre-pass as the on-screen BlockquoteView, so a
            // quote written one sentence per line prints as one paragraph.
            // Display formulas (v1.15) are the screen's: `quotedBodyLines`.
            VStack(alignment: .leading, spacing: 4) {
                let lines = MarkdownRenderer.quotedBodyLines(content)
                ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                    switch line {
                    case .blank:
                        Text(" ").font(renderer.theme.fonts.swiftUI(size: 12))
                    case .text(let text):
                        PrintableMath.text(from: renderer.renderInline(text),
                                           maxWidth: PrintableQuotedFormula.bodyWidth(level: level,
                                                                                     listIndent: listIndent))
                            .font(renderer.theme.fonts.swiftUI(size: 12, italic: true))
                            .foregroundColor(Color(white: 0.3))
                    case .displayMath(let latex):
                        PrintableQuotedFormula(latex: latex,
                                               maxWidth: PrintableQuotedFormula.bodyWidth(level: level,
                                                                                         listIndent: listIndent),
                                               followsDisplay: MarkdownRenderer.isDisplayMath(lines, before: index))
                    }
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // The rounded shape is the ground's only: a clip over the text
        // printed a quote under a list item white (K1, `PrintedTextTests`).
        .background(RoundedRectangle(cornerRadius: 4).fill(Color(white: 0.96)))
    }
}

// MARK: - Printable Alert View

/// GFM alert for PDF/print — always the light-palette accent, white-page safe.
struct PrintableAlertView: View {
    let kind: AlertKind
    let content: String
    /// As `PrintableBlockquoteView.listIndent`.
    var listIndent: CGFloat = 0
    private let renderer = MarkdownRenderer(colorScheme: .light)

    private var accent: Color { kind.accentColor(isDark: false) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                Image(systemName: kind.symbolName)
                    .font(.system(size: 11, weight: .semibold))
                Text(kind.title)
                    .font(renderer.theme.fonts.swiftUI(size: 12, weight: .semibold))
            }
            .foregroundColor(accent)

            // Soft breaks joined first — mirrors AlertBlockView on screen
            // (display formulas too, `quotedBodyLines`).
            let lines = MarkdownRenderer.quotedBodyLines(content)
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                switch line {
                case .blank:
                    Text(" ").font(renderer.theme.fonts.swiftUI(size: 12))
                case .text(let text):
                    PrintableMath.text(from: renderer.renderInline(text),
                                       maxWidth: PrintableQuotedFormula.bodyWidth(level: 0, listIndent: listIndent))
                        .font(renderer.theme.fonts.swiftUI(size: 12))
                        .foregroundColor(Color(white: 0.2))
                case .displayMath(let latex):
                    PrintableQuotedFormula(latex: latex,
                                           maxWidth: PrintableQuotedFormula.bodyWidth(level: 0, listIndent: listIndent),
                                           followsDisplay: MarkdownRenderer.isDisplayMath(lines, before: index))
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The tint and the bar, rounded together inside the ground: a clip
        // over the text printed its lines after the first in the accent (K1,
        // `PrintedTextTests`). The bar lies in the padding, under no text.
        .background {
            ZStack(alignment: .leading) {
                Rectangle().fill(accent.opacity(0.06))
                Rectangle().fill(accent).frame(width: 3)
            }
            .clipShape(RoundedRectangle(cornerRadius: 4))
        }
    }
}

// MARK: - PDF Export Manager

@MainActor
class PDFExportManager {

    private static let logger = Logger(subsystem: "pl.falami.studio.QuickMD", category: "PDFExport")

    // US Letter dimensions in points
    static let pageWidth: CGFloat = 612
    static let pageHeight: CGFloat = 792
    static let margin: CGFloat = 40
    static let contentWidth: CGFloat = pageWidth - (margin * 2)  // 532
    static let contentHeight: CGFloat = pageHeight - (margin * 2) // 712

    /// Windows whose export is in progress: save panel, diagrams, write.
    private static var exporting = PrintsInPreparation()
    /// The "Preparing diagrams…" toast of each export waiting for diagrams.
    private static var waitingToasts: [ObjectIdentifier?: WaitingToast] = [:]
    /// The save panel of each export still choosing its file.
    private static var savePanels: [ObjectIdentifier?: NSSavePanel] = [:]

    /// `context`: the focused window's live state (`ExportWindowContext`).
    /// The text is read again when the save panel closes — it can stay up
    /// for minutes, during a reload or a Source Edit save — and that text is
    /// written to the file the reader chose, whatever happens after (a Source
    /// Edit session, the window closing): as in 1.16, a confirmed export always
    /// writes its file. While diagrams render the window shows "Preparing
    /// diagrams…" (`WaitingToast`).
    static func exportToPDF(documentText: String, suggestedName: String = "document",
                            documentURL: URL? = nil, context: ExportWindowContext? = nil) {
        guard !documentText.isEmpty else {
            showError("No document content to export")
            return
        }
        // One export per window at a time, as Print: from the command until
        // the PDF is written or the panel is cancelled. A second one shows
        // what the first waits for (`PrintsInPreparation.secondRequest`).
        let target = ExportTarget(context: context)
        let key = target.key
        guard exporting.begin(key) else {
            switch PrintsInPreparation.secondRequest(savePanelIsUp: savePanels[key] != nil,
                                                     waitingForDiagrams: waitingToasts[key]?.isWaiting == true) {
            case .showSavePanel: savePanels[key]?.makeKeyAndOrderFront(nil)
            case .showWaitingToast: waitingToasts[key]?.showNow()
            case .beep: NSSound.beep()
            }
            return
        }

        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.pdf]
        savePanel.nameFieldStringValue = "\(suggestedName).pdf"
        savePanel.title = "Export as PDF"
        savePanel.message = "Choose a location to save the PDF"
        savePanels[key] = savePanel

        savePanel.begin { response in
            let url = response == .OK ? savePanel.url : nil

            Task { @MainActor in
                savePanels[key] = nil
                defer { exporting.end(key) }
                guard let url else { return }
                let text = PrintPreparation.startingText(captured: documentText, window: target.state())
                let toast = target.waitingToast()
                waitingToasts[key] = toast
                defer { waitingToasts[key] = nil }
                toast.begin()
                let document = await Self.prepare(documentText: text)
                toast.end()
                guard let pdfData = Self.generateMultiPagePDF(document, documentURL: documentURL) else {
                    Self.showError("Failed to generate PDF")
                    return
                }
                do {
                    try pdfData.write(to: url)
                } catch {
                    Self.showError("Failed to save PDF: \(error.localizedDescription)")
                }
            }
        }
    }

    struct BlockSegment {
        let block: MarkdownBlock
        let size: CGSize
        let sliceOffset: CGFloat
        let sliceHeight: CGFloat
        /// The block's top this tall is drawn first (a continued table's
        /// header band); 0 for none.
        let head: CGFloat
    }

    struct PlacedSegment {
        let segment: BlockSegment
        let yOffset: CGFloat
    }

    /// The blocks and diagram pictures for Print AND Export as PDF — one path
    /// (`PrintPreparation`), so both draw the same diagrams. Diagrams come
    /// from the cached inline snapshot or an offscreen web view; whatever
    /// fails within the time budget keeps the styled-code fallback, so
    /// neither command stalls on it.
    static func prepare(documentText: String) async -> PrintableDocument {
        await PrintPreparation.prepare(documentText: documentText) { sources in
            await MermaidPDFRenderer.renderAll(sources: sources, width: contentWidth)
        }
    }

    /// `documentURL` is the base for relative image paths (nil = untitled).
    static func generateMultiPagePDF(_ document: PrintableDocument, documentURL: URL? = nil) -> Data? {
        // The 2000 px image tier serves this export's two render passes only.
        defer { ImageLoader.clearPrintCache() }
        guard !document.blocks.isEmpty else {
            logger.error("No blocks parsed from document")
            return nil
        }
        let mermaidImages = document.diagramImages

        // A display formula SwiftMath cannot typeset prints as the same
        // ```latex code block the screen shows (MarkdownView's parse task makes
        // the identical substitution). Main actor: the engine is main-only.
        let blocks = MathRendering.swiftMath.substitutingUntypesettableMath(in: document.blocks)

        // Measure each block's size in points: laid out, nothing drawn
        // (`PrintedLayout.size`). Never a bitmap to learn a size — one of a
        // long table is hundreds of MB, and when it could not be made the
        // block was left out of the PDF (K4) — and never a block left out: a
        // size that cannot be had fails the export, never a shorter PDF.
        // A table is measured by its bands (`PrintRhythm.tableHeight`): the
        // grid is never laid out whole to learn its height (V2), and a long
        // one is drawn by rows from the same bands.
        // A block taller than a page also gets where it may be cut between
        // its lines (`PrintedLineCuts`, V3): no word on two pages.
        var measuredBlocks: [(block: MarkdownBlock, size: CGSize)] = []
        var bandsByBlock: [MarkdownBlock.ID: (header: CGFloat?, rows: [CGFloat])] = [:]
        var lineCutsByBlock: [MarkdownBlock.ID: [PrintRhythm.LineCut]] = [:]

        for block in blocks {
            if let table = MarkdownPrintableBlockView.printedTable(block) {
                let bands = table.bandHeights()
                // A band always has its padding: 0 is a band the renderer
                // gave no layout for — the export fails, as for any block.
                guard bands.rows.allSatisfy({ $0 > 0 }), (bands.header ?? 1) > 0 else {
                    logger.error("Failed to measure a table: the export stops")
                    return nil
                }
                bandsByBlock[block.id] = bands
                measuredBlocks.append((block: block, size: CGSize(
                    width: contentWidth,
                    height: PrintRhythm.tableHeight(header: bands.header, rows: bands.rows,
                                                    rule: PrintedTableBox.rule))))
                continue
            }
            let blockView = MarkdownPrintableBlockView(block: block, mermaidImages: mermaidImages,
                                                       documentURL: documentURL)
                .frame(width: contentWidth)
                .fixedSize(horizontal: false, vertical: true)

            guard let measured = PrintedLayout.measure(blockView, cutsPast: contentHeight) else {
                logger.error("Failed to measure a block: the export stops")
                return nil
            }

            measuredBlocks.append((block: block, size: measured.size))
            if !measured.lineCuts.isEmpty { lineCutsByBlock[block.id] = measured.lineCuts }
        }

        guard !measuredBlocks.isEmpty else {
            logger.error("Failed to measure any blocks")
            return nil
        }

        // The screen's vertical rhythm (`BlockLayout.Spacing`), from the edges
        // of the PRINTED views, at 1.0 zoom — print never follows the window's.
        let printRenderer = MarkdownRenderer(colorScheme: .light)
        let rhythm = measuredBlocks.map { measured in
            PrintRhythm.row(for: measured.block, renderer: printRenderer, width: contentWidth,
                            diagramIsPicture: document.diagramImage(for: measured.block) != nil)
        }
        let spacing = BlockLayout.Spacing.column(rhythm, fontScale: 1)

        // Paginate: a block taller than a page is sliced; only its first slice
        // has the block's space above it, and a heading never ends a page
        // without the start of the block after it (`PrintRhythm.paginate`).
        // A table taller than a page breaks between rows, its header band
        // repeated on each page it continues on (`PrintRhythm.tableBreaks`);
        // its bands are kept to draw each page's rows only.
        var tableBands: [MarkdownBlock.ID: (header: CGFloat?, rows: [CGFloat])] = [:]
        let slices = PrintRhythm.paginate(
            measuredBlocks.enumerated().map { index, measured in
                let isHeading: Bool
                if case .heading = measured.block.content { isHeading = true } else { isHeading = false }
                var block = PrintRhythm.Block(height: measured.size.height, spacingAbove: spacing[index],
                                              keepsWithNext: isHeading)
                block.lineCuts = lineCutsByBlock[measured.block.id] ?? []
                if measured.size.height > contentHeight,
                   let bands = bandsByBlock[measured.block.id],
                   let breaks = PrintRhythm.tableBreaks(header: bands.header, rows: bands.rows,
                                                        rule: PrintedTableBox.rule, total: measured.size.height) {
                    block.cuts = breaks.cuts
                    block.cutOverlap = breaks.cutOverlap
                    block.repeatedHead = breaks.repeatedHead
                    block.lineCuts = rowLineCuts(of: measured.block, bands: bands,
                                                 room: contentHeight - breaks.repeatedHead - PrintedTableBox.rule)
                    tableBands[measured.block.id] = bands
                }
                return block
            },
            pageHeight: contentHeight)
        var pages: [[PlacedSegment]] = [[]]
        for slice in slices {
            while pages.count <= slice.page { pages.append([]) }
            let measured = measuredBlocks[slice.block]
            pages[slice.page].append(PlacedSegment(
                segment: BlockSegment(block: measured.block, size: measured.size,
                                      sliceOffset: slice.offset, sliceHeight: slice.height, head: slice.head),
                yOffset: slice.y))
        }

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        guard let consumer = CGDataConsumer(data: pdfData),
              let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox, nil) else {
            logger.error("Failed to create PDF context")
            return nil
        }

        // Render each page to the PDF context. Every placed segment is drawn:
        // a renderer that hands no drawing fails the export, never a page with
        // a block missing (K4).
        let placedCount = pages.reduce(0) { $0 + $1.count }
        var drawnCount = 0
        for pageSegments in pages {
            pdfContext.beginPDFPage(nil)

            // Draw white background
            pdfContext.setFillColor(red: 1, green: 1, blue: 1, alpha: 1)
            pdfContext.fill(CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight))

            // Draw each placed segment using the vector renderer
            for placed in pageSegments {
                let segment = placed.segment
                // A page's slice of a long table: a table of its rows only,
                // head + slice tall, rounded only at the table's real ends
                // (H2 of the T3h review). Drawn whole, clipped only to its own
                // frame as every block is (the box's outer half-stroke stays
                // off the margin, as on every other table) — never a slice
                // cut out of the whole table.
                if let bands = tableBands[segment.block.id],
                   let tableSlice = PrintRhythm.tableSlice(offset: segment.sliceOffset, height: segment.sliceHeight,
                                                           head: segment.head, header: bands.header,
                                                           rows: bands.rows, rule: PrintedTableBox.rule),
                   MarkdownPrintableBlockView.printedTable(segment.block, slice: tableSlice)?.slicesByRows == true {
                    let sliceView = MarkdownPrintableBlockView(block: segment.block, mermaidImages: mermaidImages,
                                                               documentURL: documentURL, tableSlice: tableSlice)
                        .frame(width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                    ImageRenderer(content: sliceView).render { size, renderInContext in
                        drawnCount += 1
                        pdfContext.saveGState()
                        let bottom = pageHeight - margin - placed.yOffset - size.height
                        pdfContext.clip(to: CGRect(x: margin, y: bottom, width: contentWidth, height: size.height))
                        pdfContext.translateBy(x: margin, y: bottom)
                        renderInContext(pdfContext)
                        pdfContext.restoreGState()
                    }
                    continue
                }
                let blockView = MarkdownPrintableBlockView(block: segment.block, mermaidImages: mermaidImages,
                                                           documentURL: documentURL)
                    .frame(width: contentWidth)
                    .fixedSize(horizontal: false, vertical: true)

                let renderer = ImageRenderer(content: blockView)
                renderer.render { size, renderInContext in
                    drawnCount += 1
                    // A continued table: its header band first, at the slice's top.
                    if segment.head > 0 {
                        pdfContext.saveGState()
                        let headY = pageHeight - margin - placed.yOffset - segment.head
                        pdfContext.clip(to: CGRect(x: margin, y: headY, width: contentWidth, height: segment.head))
                        pdfContext.translateBy(x: margin, y: pageHeight - margin - placed.yOffset - size.height)
                        renderInContext(pdfContext)
                        pdfContext.restoreGState()
                    }
                    let sliceTop = placed.yOffset + segment.head

                    pdfContext.saveGState()

                    // Calculate drawing position and clip bounds in PDF coordinates
                    let pdfY = pageHeight - margin - sliceTop - segment.sliceHeight
                    let clipRect = CGRect(x: margin, y: pdfY, width: contentWidth, height: segment.sliceHeight)
                    pdfContext.clip(to: clipRect)

                    // Translate the context so the SwiftUI view draws upright (ImageRenderer handles vertical flip internally)
                    let translationY = pageHeight - margin - sliceTop - size.height + segment.sliceOffset
                    pdfContext.translateBy(x: margin, y: translationY)

                    // Draw the view vector commands directly into the PDF context
                    renderInContext(pdfContext)

                    pdfContext.restoreGState()
                }
            }

            pdfContext.endPDFPage()
        }

        pdfContext.closePDF()
        guard drawnCount == placedCount else {
            logger.error("Drew \(drawnCount) of \(placedCount) blocks: the export stops")
            return nil
        }
        return pdfData as Data
    }

    /// Where a table may be cut inside a row taller than `room` (V3): the
    /// gaps between lines that every cell of the row has (`PrintedLineCuts`
    /// of the row drawn alone, or of a key-value table drawn whole), as
    /// offsets from the table's top. Other rows are never cut.
    private static func rowLineCuts(of block: MarkdownBlock, bands: (header: CGFloat?, rows: [CGFloat]),
                                    room: CGFloat) -> [PrintRhythm.LineCut] {
        let rule = PrintedTableBox.rule
        var cuts: [PrintRhythm.LineCut] = []
        var whole: [PrintRhythm.LineCut]?
        var top = bands.header.map { $0 + rule } ?? 0
        for (index, height) in bands.rows.enumerated() {
            defer { top += height + rule }
            guard height > room else { continue }
            let alone = PrintRhythm.TableSlice(rows: index..<(index + 1), showsHeader: false, leadingRule: false,
                                               trailingRule: false, roundsTop: false, roundsBottom: false)
            if MarkdownPrintableBlockView.printedTable(block, slice: alone)?.slicesByRows == true {
                let row = MarkdownPrintableBlockView(block: block, tableSlice: alone)
                    .frame(width: contentWidth)
                    .fixedSize(horizontal: false, vertical: true)
                cuts += (PrintedLayout.measure(row, cutsPast: 0)?.lineCuts ?? []).map { $0.shifted(by: top) }
            } else {
                if whole == nil {
                    let table = MarkdownPrintableBlockView(block: block)
                        .frame(width: contentWidth)
                        .fixedSize(horizontal: false, vertical: true)
                    whole = PrintedLayout.measure(table, cutsPast: 0)?.lineCuts ?? []
                }
                cuts += (whole ?? []).filter { $0.end > top && $0.start < top + height }
            }
        }
        return cuts
    }

    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Export Error"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

// MARK: - Print Manager (uses PDFDocument.printOperation for reliable printing)

import PDFKit

@MainActor
class PrintManager {

    /// Windows whose print is being prepared.
    private static var preparing = PrintsInPreparation()
    /// The "Preparing diagrams…" toast of each print being prepared.
    private static var waitingToasts: [ObjectIdentifier?: WaitingToast] = [:]

    /// The same blocks and diagram pictures as Export as PDF
    /// (`PDFExportManager.prepare`), then PDFKit's print panel on the
    /// document window the command came from (`ExportTarget`: the focused
    /// scene's window, never a panel). A diagram a light window already
    /// showed at 100 % is a cached snapshot, any other renders offscreen
    /// (`MermaidPDFRenderer`: at most 8 s per diagram, 20 s per document);
    /// meanwhile the app stays usable and, after `WaitingToast.delay`, the
    /// window says "Preparing diagrams…".
    ///
    /// When the pages are ready the window decides (`PrintPreparation.next`):
    /// closed or in Source Edit → no panel; its text changed → prepared again
    /// (at most 3 times); not the reader's window right now (not key, not
    /// visible, not its group's selected tab; a sheet, an app-modal panel, a
    /// menu) → the job WAITS until it is (`WindowWake`: window events, never a
    /// timer), never taking the keyboard; the reader typing (a key press
    /// made after the command or the window's return, less than
    /// `typingQuiet` ago; at most `maximumTypingPause` in all) → a short
    /// pause first, so the panel never lands under a Return meant for
    /// something else — the ⌘P press itself never counts, so a document
    /// without diagrams prints at once; pages that waited more than
    /// `maximumWaitForWindow` → dropped when the wait wakes. Closing the
    /// window cancels the job: no more offscreen renders, no panel.
    ///
    /// One print per window (`PrintsInPreparation`) from ⌘P until the print
    /// operation ends (`PrintSlot`: AppKit's didRun, or the sheet ending on
    /// the window; a drop and a close free it too). The slot is held at
    /// most: the preparations (≤ 3, each within the 20 s diagram budget) +
    /// the wait for the window (until its next event; a job older than 5 min
    /// is dropped then) + the print panel. That cannot lock the reader out: a
    /// second ⌘P needs the window to be key, and the moment it is the waiting
    /// job presents or is dropped. What could still hold it: a print
    /// operation that neither calls didRun nor ends a sheet on the window —
    /// held then until the window closes.
    static func printDocument(documentText: String, documentURL: URL? = nil,
                              context: ExportWindowContext? = nil) {
        guard !documentText.isEmpty else { return }
        let target = ExportTarget(context: context)
        let key = target.key
        guard preparing.begin(key) else {
            switch PrintsInPreparation.secondRequest(savePanelIsUp: false,
                                                     waitingForDiagrams: waitingToasts[key]?.isWaiting == true) {
            case .showWaitingToast: waitingToasts[key]?.showNow()
            case .showSavePanel, .beep: NSSound.beep()
            }
            return
        }
        let slot = PrintSlot(release: { preparing.end(key) })
        let toast = target.waitingToast()
        waitingToasts[key] = toast
        let job = Task { @MainActor in
            let document = await PrintPreparation.preparePrint(
                text: documentText, window: { target.state() }, toast: toast,
                now: { PrintPreparation.monotonicSeconds() },
                prepare: { await PDFExportManager.prepare(documentText: $0) },
                waitForWindow: { await WindowWake.wait(for: target.window) },
                // A cancelled sleep returns at once; the loop then ends (it
                // checks the task), so this never spins.
                pause: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) })
            if waitingToasts[key] === toast { waitingToasts[key] = nil }
            guard let document, !Task.isCancelled, !target.isClosed else {
                slot.end()
                return
            }
            // On its window (the reader's by now); nil = no document window:
            // the app-modal panel, as before.
            present(document, documentURL: documentURL, on: target.window, slot: slot)
        }
        // Closing the window ends its job at once: the offscreen renders stop,
        // no panel, the slot is free.
        target.onClose {
            job.cancel()
            slot.end()
        }
    }

    /// The slot ends once the print operation is over (printed or
    /// cancelled), or right away when there is none.
    private static func present(_ document: PrintableDocument, documentURL: URL?, on window: NSWindow?,
                                slot: PrintSlot) {
        // Use the same multi-page PDF generation as export
        guard let pdfData = PDFExportManager.generateMultiPagePDF(document, documentURL: documentURL) else {
            slot.end()
            showError("Failed to render document for printing")
            return
        }

        // Create PDFDocument from data
        guard let pdfDocument = PDFDocument(data: pdfData) else {
            slot.end()
            showError("Failed to create PDF for printing")
            return
        }

        // Use PDFDocument's native print operation
        guard let printInfo = NSPrintInfo.shared.copy() as? NSPrintInfo else {
            slot.end()
            return
        }
        printInfo.horizontalPagination = .fit
        printInfo.verticalPagination = .fit
        printInfo.isHorizontallyCentered = true
        printInfo.topMargin = 0
        printInfo.bottomMargin = 0
        printInfo.leftMargin = 0
        printInfo.rightMargin = 0

        guard let printOperation = pdfDocument.printOperation(
            for: printInfo,
            scalingMode: .pageScaleNone,
            autoRotate: false
        ) else {
            slot.end()
            showError("Failed to create print operation")
            return
        }

        printOperation.showsPrintPanel = true
        printOperation.showsProgressPanel = true
        // The window ⌘P came from — the reader's window by now (`next`
        // waited for it), never one they are not in.
        if let window {
            // Before the sheet begins: no other sheet is on the window (`next`
            // checked), so the next sheet end on it is this panel's.
            slot.presented(on: window)
            printOperation.runModal(for: window, delegate: slot,
                                    didRun: #selector(PrintSlot.printOperationDidRun(_:success:contextInfo:)),
                                    contextInfo: nil)
        } else {
            printOperation.run()
            slot.end()
        }
    }

    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = "Print Error"
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}

/// The document window a Print or an Export came from, and how to read it
/// when the diagrams are ready (`PrintPreparation.WindowState`).
@MainActor
struct ExportTarget {
    let window: NSWindow?
    let context: ExportWindowContext?
    private let closeWatch: WindowCloseWatch
    private let secondsSinceKeyPress: (NSWindow?) -> TimeInterval

    /// `secondsSinceKeyPress`: since the last key press delivered to the
    /// window (`KeyPressRecorder`).
    init(context: ExportWindowContext?,
         secondsSinceKeyPress: @escaping (NSWindow?) -> TimeInterval = {
             KeyPressRecorder.shared.secondsSinceKeyPress(in: $0)
         }) {
        // The focused scene's own window; else the main or key window if it
        // is a document window — never a panel that happens to be key.
        let window = PrintPreparation.documentWindow(focused: context?.window(), main: NSApp.mainWindow,
                                                     key: NSApp.keyWindow,
                                                     documentWindows: WindowTabbing.documentWindows)
        self.window = window
        self.context = context
        self.closeWatch = WindowCloseWatch(window)
        self.secondsSinceKeyPress = secondsSinceKeyPress
    }

    /// One job per window at a time (`PrintsInPreparation`); nil = no window.
    var key: ObjectIdentifier? { window.map(ObjectIdentifier.init) }

    var isClosed: Bool { closeWatch.didClose }

    /// Runs once when the window closes.
    func onClose(_ action: @escaping () -> Void) {
        closeWatch.onClose = action
    }

    /// "Preparing diagrams…" in this window's toast while a job waits; its
    /// own id, so two jobs of the window never clear each other's. Nothing is
    /// written once the window closed.
    func waitingToast() -> WaitingToast {
        let context = context
        let closeWatch = closeWatch
        let id = UUID()
        return WaitingToast(setShown: { shown in
            guard !closeWatch.didClose else { return }
            context?.setWaiting(id, shown)
        })
    }

    /// The window now: closed, editing (its own session — not a path
    /// lookup, which a rename would fool), its text, whether the reader sees
    /// it and may type into it — the decision is `WindowState.isReadersWindow`
    /// — and how long ago a key press reached it. We never make it key.
    func state() -> PrintPreparation.WindowState {
        let isClosed = closeWatch.didClose
        return PrintPreparation.WindowState(
            isClosed: isClosed,
            isEditing: !isClosed && (context?.isEditing() ?? false),
            currentText: isClosed ? nil : context?.currentText(),
            isKey: window?.isKeyWindow ?? true,
            isVisible: window?.isVisible ?? true,
            isSelectedTab: window.map { window in window.tabGroup.map { $0.selectedWindow === window } ?? true }
                ?? true,
            hasSheet: window?.attachedSheet != nil,
            isAppBusy: NSApp.modalWindow != nil || RunLoop.main.currentMode == .eventTracking,
            secondsSinceKeyPress: secondsSinceKeyPress(window))
    }
}


// MARK: - Math in print / PDF

/// `ImageRenderer` (vector PDF, print) draws any `NSViewRepresentable` as a
/// yellow "unsupported" placeholder, so the printable views must never host
/// `MTMathUILabel`; and SwiftUI `Text` drops `NSTextAttachment`, so inline math
/// cannot ride the attachment the on-screen `NSTextView` uses either. Both go
/// through `MathImage` → SwiftUI `Image` instead: display math as a centred
/// image block, inline math as `Text(Image)` runs interpolated into the
/// paragraph, sitting on the text baseline.
enum PrintableMath {
    static func displayImage(_ latex: String) -> NSImage? {
        var mathImage = MathImage(latex: latex, fontSize: BlockLayout.Math.fontSize, textColor: .black)
        let (error, image, _) = mathImage.asImage()
        return error == nil ? image : nil
    }

    /// `color`: a formula that is link text prints in the link's colour
    /// (v1.16, as on screen); black otherwise.
    static func inlineImage(_ latex: String, fontSize: CGFloat = 14,
                            color: NSColor = .black) -> (image: NSImage, descent: CGFloat)? {
        var mathImage = MathImage(latex: latex, fontSize: fontSize, textColor: color,
                                  labelMode: .text, textAlignment: .left)
        let (error, image, info) = mathImage.asImage()
        // Nothing drawn: the italic literal, as on screen (`MathInk`).
        guard error == nil, let image, MathInk.drawsSomething(latex, image: image) else { return nil }
        return (image, info?.descent ?? 0)
    }

    /// The paragraph as SwiftUI `Text`, with every `$…$` segment replaced by its
    /// rendered image (or an italic literal when it does not typeset). Same
    /// segmentation as `BlockTextConverter.makeNSAttributedString`, so screen and
    /// PDF agree on what is math. `fontSize`: the text around the formulas
    /// (a heading passes its own, v1.15).
    /// The printed column (`PDFExportManager.contentWidth`: US Letter less
    /// two 40 pt margins), the widest any printed formula may be.
    static let columnWidth: CGFloat = 532

    /// The screen's fit rule (`FittingMathAttachment`) on a printed formula
    /// `maxWidth` may hold: as is, scaled down to fit, or — below half its
    /// size — nil (the caller prints the source).
    static func fitted(_ image: NSImage, maxWidth: CGFloat) -> NSImage? {
        guard image.size.width > maxWidth else { return image }
        guard !FittingMathAttachment.showsSource(width: image.size.width, availableWidth: maxWidth) else { return nil }
        let scaled = image.copy() as? NSImage ?? image
        scaled.size = NSSize(width: maxWidth, height: image.size.height * maxWidth / image.size.width)
        return scaled
    }

    /// `maxWidth`: the printed width of the text the formulas sit in (a
    /// table cell's, a quote body's; the column by default).
    static func text(from attributed: AttributedString, fontSize: CGFloat = 14,
                     maxWidth: CGFloat = columnWidth) -> Text {
        guard BlockTextConverter.containsInlineMath(attributed) else { return Text(attributed) }

        var result = Text("")
        var index = attributed.startIndex
        for piece in InlineMathSegmenter.pieces(of: attributed) {
            switch piece.segment {
            case .text:
                if let end = attributed.characters.index(index, offsetBy: piece.length,
                                                         limitedBy: attributed.endIndex) {
                    result = result + Text(AttributedString(attributed[index..<end]))
                    index = end
                }
            case .math(let latex):
                // A formula in link text takes the link's colour, as on
                // screen (v1.16). The underline stays the screen's: SwiftUI
                // `Text` draws none under an image.
                var linkColor: Color?
                if let end = attributed.characters.index(index, offsetBy: piece.length,
                                                         limitedBy: attributed.endIndex) {
                    if let run = attributed[index..<end].runs.first, run.link != nil {
                        linkColor = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                    }
                    index = end
                }
                if let rendered = inlineImage(latex, fontSize: fontSize,
                                              color: linkColor.map { NSColor($0) } ?? .black),
                   let image = fitted(rendered.image, maxWidth: maxWidth) {
                    // Sit the image on the baseline: its own descent goes below.
                    let descent = rendered.descent * image.size.height / rendered.image.size.height
                    result = result + Text(Image(nsImage: image)).baselineOffset(-descent)
                } else if let linkColor {
                    // The source, link-coloured and underlined like the
                    // screen's fallback (`inlineFallback(link:)`).
                    result = result + Text(latex).italic().foregroundColor(linkColor).underline()
                } else {
                    result = result + Text(latex).italic()
                }
            }
        }
        return result
    }
}

/// A display formula inside a printed quote or alert body (v1.15): centred
/// like `PrintableMathBlockView`, with the same `Math.verticalPadding` the
/// screen gives it as paragraph spacing; the LaTeX in monospace when it does
/// not typeset.
struct PrintableQuotedFormula: View {
    let latex: String
    /// The body's printed width (`PrintableQuotedFormula.bodyWidth`).
    let maxWidth: CGFloat
    /// Right after another display formula: one padding between them, as
    /// on screen (the body's `VStack` spacing of 4 is taken back).
    var followsDisplay = false

    /// A quote's (or alert's, level 0) body width in print: the column less
    /// the box's 2 × 12 padding and 3 + 8 per level bar, and less the
    /// printed indent of the list item that owns the block.
    static func bodyWidth(level: Int, listIndent: CGFloat = 0) -> CGFloat {
        PrintableMath.columnWidth - listIndent - 24 - CGFloat(level) * 11
    }

    var body: some View {
        if let typeset = PrintableMath.displayImage(latex),
           let image = PrintableMath.fitted(typeset, maxWidth: maxWidth) {
            // Never wider than the body: scaled down to fit, never below 50 %
            // — then the source, as on screen (`FittingMathAttachment`).
            Image(nsImage: image)
                .frame(maxWidth: .infinity, alignment: .center)
                // The screen's paragraph spacing around it (`Math.verticalPadding`).
                .padding(.top, followsDisplay ? -4 : BlockLayout.Math.verticalPadding)
                .padding(.bottom, BlockLayout.Math.verticalPadding)
        } else {
            // The source, at most `FittingMathAttachment.maximumSourceLines`
            // lines, as on screen.
            Text(latex)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(.black)
                .lineLimit(FittingMathAttachment.maximumSourceLines)
        }
    }
}

/// Display math for print / PDF (see `PrintableMath`). Falls back to the
/// LaTeX source in monospace when SwiftMath cannot typeset it.
struct PrintableMathBlockView: View {
    let latex: String

    var body: some View {
        Group {
            if let image = PrintableMath.displayImage(latex) {
                Image(nsImage: image)
                    .frame(maxWidth: .infinity, alignment: .center)
            } else {
                Text(latex)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(.black)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.vertical, BlockLayout.Math.verticalPadding)
    }
}

// MARK: - Menu Commands

struct ExportPDFCommand: View {
    @FocusedValue(\.documentText) private var documentText
    @FocusedValue(\.exportName) private var exportName
    @FocusedValue(\.exportDocumentLocation) private var documentLocation
    @FocusedValue(\.sourceEditState) private var sourceEditState
    @FocusedValue(\.exportWindowContext) private var windowContext

    var body: some View {
        Button("Export as PDF\u{2026}") {
            if let text = documentText {
                PDFExportManager.exportToPDF(documentText: text, suggestedName: exportName ?? "document",
                                             documentURL: documentLocation?.url, context: windowContext)
            }
        }
        // While editing the export would be of the saved text, not the screen
        // (side by side included: the preview shows the buffer).
        .disabled((documentText?.isEmpty ?? true) || sourceEditState?.allowsSavedTextCommands == false)
        .keyboardShortcut("e", modifiers: [.command, .shift])
    }
}

struct PrintCommand: View {
    @FocusedValue(\.documentText) private var documentText
    @FocusedValue(\.exportDocumentLocation) private var documentLocation
    @FocusedValue(\.sourceEditState) private var sourceEditState
    @FocusedValue(\.exportWindowContext) private var windowContext

    var body: some View {
        Button("Print\u{2026}") {
            if let text = documentText {
                PrintManager.printDocument(documentText: text, documentURL: documentLocation?.url,
                                           context: windowContext)
            }
        }
        .disabled((documentText?.isEmpty ?? true) || sourceEditState?.allowsSavedTextCommands == false)
        .keyboardShortcut("p", modifiers: .command)
    }
}
