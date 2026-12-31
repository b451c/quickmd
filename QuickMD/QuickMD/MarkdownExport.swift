import SwiftUI
import AppKit
import os

// MARK: - Focused Value Keys (multi-window document context)
//
// A menu command's key carries a `FocusedDocumentAction` (or its argument
// variant): a weak relay and a plain command, never a closure. A closure built
// in the document view's body would capture the whole document and outlive
// its window in the menu (`DocumentLifetime.swift`). Every key here is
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
/// which reads the width it is offered, no GeometryReader). A
/// `.headerlessGrid` (O29) prints as the window draws it too: a grid with no
/// header band, its first column as wide as its widest cell (same cap).
///
/// Colours: the cells' runs from the options' theme (the renderer), the
/// outline, rules, header band and background from its palette.
struct PrintableTableView: View, TableAlignmentProvider {
    let headers: [String]
    let rows: [[String]]
    let alignments: [TextAlignment]
    let style: TableStyle

    /// Cached renderer instance - created once on init
    private let renderer: MarkdownRenderer

    /// The export's colours (`ExportOptions.palette`).
    private let palette: PrintPalette

    /// Stored column count - computed once on init for efficiency
    private let columnCount: Int

    /// Headerless tables (`| | |`) skip the header band entirely
    private let showsHeader: Bool

    /// `.properties`: the key column's natural width (widest key measured with
    /// the export font, plus the cell's horizontal paddings); nil for `.grid`.
    private let keyColumnWidth: CGFloat?

    /// `.headerlessGrid` (O29): the first column's natural width (its widest
    /// printable cell in the export font, plus the paddings), as the window
    /// fits it; nil: equal columns.
    private let firstColumnWidth: CGFloat?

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
         options: ExportOptions, column: CGFloat = PrintableMath.columnWidth,
         slice: PrintRhythm.TableSlice? = nil) {
        self.headers = headers
        self.rows = rows
        self.alignments = alignments
        self.style = style
        self.column = column
        self.slice = style.hasGridCells ? slice : nil
        self.palette = options.palette
        let renderer = MarkdownRenderer(theme: options.theme)
        self.renderer = renderer
        self.columnCount = max(headers.count, alignments.count, rows.map(\.count).max() ?? 0)
        self.showsHeader = style == .grid && headers.contains { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
        keyColumnWidth = style == .properties
            ? TableTextBuilder.printableKeyColumnWidth(keys: rows.map { $0.first ?? "" }, renderer: renderer,
                                                       horizontalPadding: Self.horizontalPadding)
            : nil
        firstColumnWidth = style == .headerlessGrid && columnCount > 1
            ? TableTextBuilder.printableFirstColumnWidth(cells: rows.map { $0.first ?? "" }, renderer: renderer,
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
                    Rectangle().fill(palette.tableBorder).frame(height: PrintedTableBox.rule)
                }
            }
        }
        .modifier(PrintedTableBox(background: palette.tableBackground, border: palette.tableBorder))
    }

    /// One front-matter row: the key, its divider, the value.
    private func propertiesRow(_ row: [String], keyColumnWidth: CGFloat) -> some View {
        PropertiesRowLayout(keyColumnWidth: keyColumnWidth) {
            // Both cells in the window's line box (`PrintedLines`), as the
            // window's table lays them out.
            PrintedLines(TableTextBuilder.keyCell(row.first ?? "", renderer: renderer))
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, Self.horizontalPadding)
                .padding(.vertical, 4)
            Rectangle().fill(palette.tableBorder)
            PrintedLines(TableTextBuilder.valueCell(row.count > 1 ? row[1] : "", renderer: renderer))
                .foregroundColor(palette.text)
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

    /// Each grid column's text width in print (`PrintedGrid.cellTextWidths`):
    /// a formula in a cell fits its column's.
    private var printedCellWidths: [CGFloat] {
        PrintedGrid<Text>.cellTextWidths(width: column, columns: columnCount, firstColumn: firstColumnWidth)
    }

    /// The grid (`PrintedGrid`: equal columns that add up to `column`, rules,
    /// the box), its cells the printable text of each header and row cell.
    private var gridBody: some View { grid }

    /// The whole table, or the slice's rows (equal columns: each row lays
    /// out as in the whole table).
    private var grid: some View & PrintedBands {
        PrintedGrid(columnCount: columnCount, rows: slice?.rows ?? 0..<rows.count,
                    showsHeader: slice?.showsHeader ?? showsHeader, width: column,
                    border: palette.tableBorder, headerBackground: palette.tableHeaderBackground,
                    background: palette.tableBackground,
                    alignment: { alignmentFor($0) }, leadingRule: slice?.leadingRule ?? false,
                    trailingRule: slice?.trailingRule ?? false, roundsTop: slice?.roundsTop ?? true,
                    roundsBottom: slice?.roundsBottom ?? true,
                    topAlignedRows: slice?.topAlignedRows ?? [], airBelowHeader: slice?.air ?? 0,
                    firstColumn: firstColumnWidth) { row, column in
            cellText(row: row, column: column)
        }
    }

    /// A cell's printable text (`row` nil: the header), formulas fitted to
    /// the cell's column (`printedCellWidths`).
    private func cellText(row: Int?, column index: Int) -> some View {
        let source: String
        if let row {
            source = index < rows[row].count ? rows[row][index] : ""
        } else {
            source = index < headers.count ? headers[index] : ""
        }
        // A cell's lines after a hard break read as the window's do. One
        // `Text` in SwiftUI's own box, as before 1.17: the row's other cells
        // are centred beside it, and a cell in the window's box (taller) or
        // printed a `Text` per line put one of them between its lines in
        // PDFKit's reading order — its link found no text of its own in order
        // and lost its annotation, a copy read the row out of order
        // (micromatch's options table, rows noextglob and posix).
        let cell = PrintedText.naturalLines(TableTextBuilder.printableCell(source, isHeader: row == nil,
                                                                           renderer: renderer))
        let widths = printedCellWidths
        return PrintableMath.text(from: cell, palette: palette, maxWidth: widths[min(index, widths.count - 1)],
                                  ground: row == nil ? palette.formulaTableHeader : nil, inWindowsBox: false)
            .foregroundColor(palette.text)
            .multilineTextAlignment(textAlignmentFor(index))
    }
}

// MARK: - Printable Code Block View

/// A code block in print/PDF: the options' code font, the code text and box
/// in the palette's code roles, every number `BlockLayout.PrintedCode`'s —
/// the same view prints a quote's fenced block, without a label
/// (`PrintedQuotedCodeBlock`). Its tokens are coloured as on screen (v1.17):
/// `ink` is the block's printed ink (`PrintedCode.ink`; a quote's
/// fenced block is its quote's box `box`), made just before the block is
/// measured and held as long as its renderer; nil — a plain block, a
/// diagram's fallback — prints the code as before. The code keeps its
/// ideal height (`fixedSize`): inside a quote's stack SwiftUI shortened it
/// by a fraction of a point in one layout, and a `Text` a fraction short
/// drops its last line behind an ellipsis (`PrintCutTests`); a block of
/// its own already has its ideal height, so this changes nothing there.
struct PrintableCodeBlockView: View {
    typealias Metrics = BlockLayout.PrintedCode
    let code: String
    let language: String
    let options: ExportOptions
    var ink: PrintedCodeInk? = nil
    /// Which of the ink's boxes this code is (a quote's fenced block,
    /// `PrintedQuoteLine.code`); a code block is box 0.
    var box = 0

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if !language.isEmpty {
                Text(language)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundColor(options.palette.secondaryText)
                    .padding(.horizontal, Metrics.horizontalPadding)
                    .padding(.top, 6)
                    .padding(.bottom, 2)
            }

            PrintedCode.codeText(code, colours: ink?.colours(ofBox: box), options: options)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, Metrics.horizontalPadding)
                .padding(.vertical, language.isEmpty ? Metrics.verticalPadding : Metrics.verticalPaddingUnderLanguage)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        // The rounded shape is the ground's only: a clip over the text drew
        // its wrapped lines in the label's grey (`PrintedTextTests`).
        .background(RoundedRectangle(cornerRadius: Metrics.cornerRadius).fill(options.palette.codeBackground))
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
    /// The placeholder's and the caption's colours (`ExportOptions.palette`).
    let palette: PrintPalette
    /// How the picture and its caption are lined up in the column, as in the
    /// window (`MarkdownBlock.drawnAlignment`, #68 T6); natural in a row
    /// (the row lines up its lines, `PrintableImageRowView`).
    var alignment: MarkdownBlock.Alignment = .natural

    /// The image width rule applies as on screen (`PrintImageLayout.displayWidth`, the
    /// page cap, the column): an image is never drawn wider than its own
    /// width, so icons stay icon-sized.
    private static let maxHeight = PrintImageLayout.maxHeight

    var body: some View {
        let source = ImageSource.resolve(url, documentURL: documentURL)
        VStack(alignment: alignment.horizontal, spacing: 4) {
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
                        .foregroundColor(palette.secondaryText)
                    // Never the raw url: a `data:` payload is megabytes (#32).
                    Text(ImageLabel.errorText(alt: alt, raw: url, source: source))
                        .foregroundColor(palette.secondaryText)
                }
                .font(.system(size: 11))
                .padding(8)
                // The rounded shape is the ground's only, never a clip over
                // the label.
                .background(RoundedRectangle(cornerRadius: 4).fill(palette.codeBackground))
            }

            if showsCaption && !alt.isEmpty {
                Text(alt)
                    .font(.system(size: 10))
                    .foregroundColor(palette.secondaryText)
                    .italic()
            }
        }
        .printedAligned(alignment, column: column)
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
    /// As `PrintableImageView.palette`.
    let palette: PrintPalette
    /// As the window's row (`ImageRowView.alignment`): each line of pictures
    /// at that side of the column, broken where a natural row breaks.
    var alignment: MarkdownBlock.Alignment = .natural

    var body: some View {
        // Captions under the pictures (1.18, O28): each a printed paragraph's
        // lines, under its picture as in the window (`ImageFlowLayout`'s
        // columns), lined up as its cell said; a row without one: as before.
        let captioned = images.contains { $0.caption != nil }
        ImageFlowLayout(separators: images.map(\.separator), fontScale: 1, alignment: alignment,
                        captions: captioned ? .asked(images.map { $0.caption != nil }) : nil) {
            ForEach(images.indices, id: \.self) { index in
                // The row's `<img width>` too, as the screen and a lone image honour it.
                PrintableImageView(url: images[index].url, alt: images[index].alt, width: images[index].width,
                                   documentURL: documentURL, showsCaption: false, column: column,
                                   palette: palette)
                if captioned {
                    if let caption = images[index].caption {
                        // One `Text` (no `column`), lined up by the frame the
                        // layout gives it: its picture's column, never the
                        // page's. Not `PrintedTextBlock`: it prints a centred
                        // paragraph in a frame as wide as the page's column
                        // (`printedAligned`), which no layout can narrow.
                        PrintableMath.text(from: PrintedText.naturalLines(caption.text), palette: palette,
                                           maxWidth: column, column: nil)
                        .foregroundColor(palette.text)
                        .multilineTextAlignment(caption.alignment.textAlignment)
                        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: caption.alignment.horizontal,
                                                                         vertical: .top))
                    } else {
                        Color.clear.frame(width: 0, height: 0)
                    }
                }
            }
        }
        // Lined up in the column itself (the flow places its lines in its
        // bounds); natural: as before.
        .printedAligned(alignment, column: column)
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
// NOTE: ImageRenderer uses the DEFAULT environment, not the app's (light,
// whatever the app's appearance), so every printable view takes ALL its
// colours from the export's options (`ExportOptions`: the theme for the runs,
// the palette for what the views draw themselves), and the page generator
// renders every block under `options.colorScheme` so the Auto palettes'
// system colours resolve on the page's side. Blocks carry no outer padding:
// the space between them is `BlockLayout.Spacing`, applied by
// `PDFExportManager` (`PrintRhythm`).

struct MarkdownPrintableBlockView: View {
    let block: MarkdownBlock
    /// Pre-rendered Mermaid diagrams keyed by source (MermaidPDFRenderer).
    /// Sources without an entry fall back to the styled-code representation.
    var mermaidImages: [String: NSImage] = [:]
    /// Base for relative image paths (nil for an untitled buffer).
    var documentURL: URL? = nil
    /// The look: the theme the blocks were parsed in and its palette.
    let options: ExportOptions
    /// A code block's printed ink (`PrintedCode.ink`, made for this block
    /// just before it is measured): nil prints its code as before.
    var codeInk: PrintedCodeInk? = nil
    /// A page's slice of a long grid table: its rows only (`PrintRhythm.tableSlice`).
    var tableSlice: PrintRhythm.TableSlice? = nil
    private var theme: MarkdownTheme { options.theme }
    private var palette: PrintPalette { options.palette }
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: options.theme) }

    /// A block its list item owns starts at the item's text, as in the
    /// window (`printedListIndent`): the block is padded by it and its
    /// widths — formula fit, picture cap — come from the narrower column.
    private var listIndent: CGFloat { MarkdownRenderer.printedListIndent(block.listIndent) }

    /// The table `block` prints as (nil for any other block), whole or the
    /// `slice` a page draws, in the export's look (`options`: its fonts set
    /// the bands' heights): one construction for the page, its row breaks
    /// and its line cuts (`PDFExportManager.generateMultiPagePDF`).
    static func printedTable(_ block: MarkdownBlock, options: ExportOptions,
                             slice: PrintRhythm.TableSlice? = nil) -> PrintableTableView? {
        guard case .table(let headers, let rows, let alignments, let style) = block.content else { return nil }
        return PrintableTableView(headers: headers, rows: rows, alignments: alignments, style: style,
                                  options: options,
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
                        caption: PrintableMath.text(
                            from: PrintedText.naturalLines(HTMLBlockSyntax.removingToggleLinks(attributedString)),
                            palette: palette),
                        captionFont: PrintedContainerSummary.captionFont(
                            of: attributedString, fallback: theme.fonts.appKit(size: BlockLayout.Spacing.bodySize)),
                        color: palette.text)
                } else if BlockTextConverter.containsDisplayMath(attributedString) {
                    // The footnote list with display formulas (v1.17).
                    PrintableTextWithFormulas(attributed: attributedString, palette: palette,
                                              column: PrintableMath.columnWidth - listIndent)
                } else {
                    // A list hangs as in the window (`PrintedText`); prose
                    // is its one `Text`, as before.
                    PrintedTextBlock(attributed: attributedString, column: PrintableMath.columnWidth - listIndent) {
                        PrintableMath.text(from: $0, palette: palette, maxWidth: $1, column: $1)
                    }
                    .foregroundColor(palette.text)
                }

            case .table:
                if let table = Self.printedTable(block, options: options, slice: tableSlice) { table }

            case .codeBlock(let code, let language):
                PrintableCodeBlockView(code: code, language: language, options: options, ink: codeInk)

            case .image(let url, let alt, let width, _):
                PrintableImageView(url: url, alt: alt, width: width, documentURL: documentURL,
                                   column: PrintableMath.columnWidth - listIndent, palette: palette,
                                   alignment: block.drawnAlignment)

            case .imageRow(let images):
                PrintableImageRowView(images: images, documentURL: documentURL,
                                      column: PrintableMath.columnWidth - listIndent, palette: palette,
                                      alignment: block.drawnAlignment)

            case .blockquote(let content, let level):
                PrintableBlockquoteView(content: content, level: level, options: options, listIndent: listIndent,
                                        codeInk: codeInk)

            case .alert(let kind, let content):
                PrintableAlertView(kind: kind, content: content, options: options, listIndent: listIndent,
                                   codeInk: codeInk)

            case .heading(let level, let title, _):
                // Formulas typeset at the heading's size, as on screen (v1.15).
                let renderer = renderer
                if block.itemHeading != nil {
                    // An item's heading row hangs as its list does
                    // (`PrintedText`): its marker in the list's marker
                    // column, every line of its title at the row's text.
                    PrintedTextBlock(attributed: renderer.renderHeading(title, level: level, row: block.itemHeading),
                                     column: PrintableMath.columnWidth - listIndent) {
                        PrintableMath.text(from: $0, palette: palette, fontSize: renderer.headerFontSize(level: level),
                                           maxWidth: $1, column: $1)
                    }
                    .foregroundColor(palette.text)
                } else {
                    // Its lines after a hard break read as the window's do.
                    // Lined up as the window draws it (`drawnAlignment`): its
                    // lines centred on the column or ending at its edge.
                    PrintableMath.text(from: PrintedText.naturalLines(renderer.renderHeading(title, level: level,
                                                                                             row: nil)),
                                       palette: palette, fontSize: renderer.headerFontSize(level: level),
                                       column: PrintableMath.columnWidth - listIndent)
                        .foregroundColor(palette.text)
                        .printedAligned(block.drawnAlignment, column: PrintableMath.columnWidth - listIndent)
                }

            case .mathBlock(let latex):
                PrintableMathBlockView(latex: latex, palette: palette, column: PrintableMath.columnWidth - listIndent)

            case .mermaidDiagram(let source):
                if let image = mermaidImages[source] {
                    Image(nsImage: image)
                        .resizable()
                        .aspectRatio(contentMode: .fit)
                        .frame(maxWidth: .infinity)
                } else {
                    // Graceful degradation: styled code block (no snapshot
                    // available within the render budget, or render failed)
                    PrintableCodeBlockView(code: source, language: "mermaid", options: options)
                }

            case .svgImage(let source):
                PrintableSVGView(source: source, options: options)
            }
        }
        // A block an item owns starts at the item's text, where the window
        // draws it and where print draws it too (`printedListIndent`).
        .padding(block.isInRightToLeftList ? .trailing : .leading, listIndent)
        .frame(maxWidth: .infinity, alignment: block.isInRightToLeftList ? .trailing : .leading)
        .background(palette.blockBackground)
    }
}

// MARK: - Printable SVG View

/// A fenced ```svg block in print/PDF: the same native NSImage decode as on
/// screen (a plain SwiftUI `Image`, so `ImageRenderer` draws it — no
/// representable involved), at its declared size capped to the page column;
/// undecodable markup degrades to the styled code block like Mermaid does.
struct PrintableSVGView: View {
    let source: String
    /// For the fallback code block.
    let options: ExportOptions

    var body: some View {
        if let image = SVGImageDecoder.decode(source) {
            Image(nsImage: image)
                .resizable()
                .aspectRatio(contentMode: .fit)
                .frame(maxWidth: image.size.width)
        } else {
            PrintableCodeBlockView(code: source, language: "svg", options: options)
        }
    }
}

// MARK: - Printable Blockquote View

struct PrintableBlockquoteView: View {
    let content: String
    let level: Int
    /// The theme the body renders in and the palette's quote roles.
    let options: ExportOptions
    /// The printed indent of the list item that owns the quote
    /// (`printedListIndent`): the block is padded by it, the body is that
    /// much narrower.
    var listIndent: CGFloat = 0
    /// Its fenced blocks' printed ink (`PrintedCode.ink`): nil prints them
    /// plain.
    var codeInk: PrintedCodeInk? = nil
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: options.theme) }

    var body: some View {
        if options.palette.quoteBox {
            boxed
        } else {
            asInTheWindow
        }
    }

    /// Print's own quote (the standard look): bars and text in a box.
    private var boxed: some View {
        HStack(spacing: 0) {
            // Left border bars for each nesting level
            ForEach(0..<level, id: \.self) { _ in
                Rectangle()
                    .fill(options.palette.quoteBar)
                    .frame(width: 3)
                    .padding(.trailing, 8)
            }

            quoteBody(maxWidth: PrintableQuotedFormula.bodyWidth(level: level, listIndent: listIndent))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        // The rounded shape is the ground's only: a clip over the text
        // printed a quote under a list item white (`PrintedTextTests`).
        .background(RoundedRectangle(cornerRadius: 4).fill(options.palette.quoteBackground))
    }

    /// The quote as the window draws it (`BlockquoteView`, a themed
    /// export): no box, the bars an overlay along the body, the window's
    /// indent (under a list item: the item's text x) and vertical padding.
    private var asInTheWindow: some View {
        typealias Metrics = BlockLayout.Quote
        return quoteBody(maxWidth: PrintableQuotedFormula.bodyWidth(level: level, listIndent: listIndent,
                                                                    boxed: false))
            .padding(.leading, CGFloat(level) * (Metrics.barWidth + Metrics.barGap))
            .overlay(alignment: .leading) {
                HStack(spacing: Metrics.barGap) {
                    ForEach(0..<level, id: \.self) { _ in
                        RoundedRectangle(cornerRadius: 1.5)
                            .fill(options.palette.quoteBar)
                            .frame(width: Metrics.barWidth)
                    }
                }
            }
            .padding(.leading, Metrics.printedLeadingInset(printedListIndent: listIndent))
            .padding(.vertical, Metrics.verticalPadding)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Same soft-break pre-pass as the on-screen BlockquoteView, so a quote
    /// written one sentence per line prints as one paragraph. Display
    /// formulas (v1.15) and list lines (1.17) are the screen's:
    /// `printedQuotedBody` decides every drawn line, in the options' theme;
    /// consecutive lines (a list, the lines a hard break separates) are
    /// stacked as one run, one line height apart (`PrintedText.quoteRuns`),
    /// a list line hanging as in the window (`PrintedTextBlock`), each
    /// formula in an item fitted to the item's text. `maxWidth`: the body's
    /// printed width.
    private func quoteBody(maxWidth: CGFloat) -> some View {
        let renderer = renderer
        let palette = options.palette
        // The gap between the body's runs: the one the printed air of its
        // headings, formulas and blank lines takes off (`printedRunGap`).
        return VStack(alignment: .leading, spacing: BlockLayout.QuotedHeading.printedRunGap) {
            ForEach(Array(PrintedText.quoteRuns(renderer.printedQuotedBody(content)).enumerated()),
                    id: \.offset) { _, line in
                switch line {
                case .blank:
                    // The paragraph break: the window's share of print's
                    // text size, whatever the theme's font; no width
                    // of its own (the box stays as wide as its text).
                    Color.clear.frame(width: 0, height: BlockLayout.QuotedHeading.printedParagraphBreak)
                case .text(let text):
                    PrintedTextBlock(attributed: text, column: maxWidth) {
                        PrintableMath.text(from: $0, palette: palette, maxWidth: $1, column: $1)
                    }
                    .font(renderer.theme.fonts.swiftUI(size: 12))
                    .foregroundColor(palette.quoteText)
                case .heading(let text, let level):
                    // A heading (1.17): its own look, the window's air
                    // around it at print's size.
                    PrintedTextBlock(attributed: text, column: maxWidth) {
                        PrintableMath.text(from: $0, palette: palette, fontSize: renderer.headerFontSize(level: level),
                                           maxWidth: $1)
                    }
                    .foregroundColor(palette.text)
                    .padding(.top, BlockLayout.QuotedHeading.printedPadding(of: text).top)
                    .padding(.bottom, BlockLayout.QuotedHeading.printedPadding(of: text).bottom)
                case .formula(let latex, let top, let bottom, let indent):
                    // Under a list item: in the item's printed column (v1.17).
                    PrintableQuotedFormula(latex: latex, palette: options.palette, maxWidth: maxWidth - indent,
                                           topPadding: top, bottomPadding: bottom)
                        .padding(.leading, indent)
                case .code(let code, let indent, let box):
                    // A fenced block (1.17): printed as a code block, no label.
                    PrintedQuotedCodeBlock(code: code, indent: indent, options: options, ink: codeInk, box: box)
                case .table(let headers, let rows, let alignments, let style, let indent):
                    // A table (v1.18): printed as a table block, in the body's column.
                    PrintedQuotedTable(headers: headers, rows: rows, alignments: alignments, style: style,
                                       indent: indent, column: maxWidth, options: options)
                }
            }
        }
    }
}

// MARK: - Printable Alert View

/// GFM alert for PDF/print — GitHub's accent on the palette's side: the
/// light one on the standard white page, the dark one in a dark theme
/// (`PrintPalette.alertAccent`).
struct PrintableAlertView: View {
    let kind: AlertKind
    let content: String
    /// The theme the body renders in and the palette's alert roles.
    let options: ExportOptions
    /// As `PrintableBlockquoteView.listIndent`.
    var listIndent: CGFloat = 0
    /// As `PrintableBlockquoteView.codeInk`.
    var codeInk: PrintedCodeInk? = nil
    private var renderer: MarkdownRenderer { MarkdownRenderer(theme: options.theme) }

    private var accent: Color { options.palette.alertAccent(kind) }
    /// What its formulas are printed on: the tint over the page.
    private var ground: NSColor { options.palette.formulaAlert(kind) }

    /// The title row's sizes on paper (the window's are 13 and 14).
    static let iconSize: CGFloat = 11
    static let titleSize: CGFloat = 12

    /// The title row's height: the window's rule (`Alert.titleRowHeight`)
    /// at print's sizes, the row's minimum. SwiftUI's own row of a face
    /// whose line TextKit makes taller is shorter than the window's (12 pt
    /// semibold: Palatino 14 against 16, Hiragino Sans 14 against 18, so
    /// the body sat 2 and 4 pt closer under the title than in the window);
    /// where they agree — the system face and Helvetica: 15 and 14 — nothing
    /// moves.
    static func titleRowHeight(fonts: DocumentFonts) -> CGFloat {
        max(BlockLayout.singleLineHeight(for: fonts.appKit(size: titleSize, weight: .semibold)),
            BlockLayout.singleLineHeight(for: NSFont.systemFont(ofSize: iconSize, weight: .semibold)))
    }

    /// The icon and the title, at least `titleRowHeight` tall, centred in it
    /// as the window centres them in its pinned row.
    static func titleRow(_ kind: AlertKind, fonts: DocumentFonts) -> some View {
        HStack(spacing: 5) {
            Image(systemName: kind.symbolName)
                .font(.system(size: iconSize, weight: .semibold))
            Text(kind.title)
                .font(fonts.swiftUI(size: titleSize, weight: .semibold))
        }
        .frame(minHeight: titleRowHeight(fonts: fonts))
    }

    var body: some View {
        let renderer = renderer
        let palette = options.palette
        // As a quote's body: the runs' gap is `printedRunGap`.
        VStack(alignment: .leading, spacing: BlockLayout.QuotedHeading.printedRunGap) {
            Self.titleRow(kind, fonts: renderer.theme.fonts)
                .foregroundColor(options.palette.alertTitle(kind))

            // Soft breaks joined first — mirrors AlertBlockView on screen
            // (display formulas and, 1.17, list lines too: every drawn line
            // is `printedQuotedBody`'s; consecutive lines one run, a list
            // hanging, as in a quote: `PrintedText.quoteRuns`).
            ForEach(Array(PrintedText.quoteRuns(renderer.printedQuotedBody(content)).enumerated()),
                    id: \.offset) { _, line in
                switch line {
                case .blank:
                    // The paragraph break: the window's share of print's
                    // text size, whatever the theme's font; no width
                    // of its own (the box stays as wide as its text).
                    Color.clear.frame(width: 0, height: BlockLayout.QuotedHeading.printedParagraphBreak)
                case .text(let text):
                    PrintedTextBlock(attributed: text,
                                     column: PrintableQuotedFormula.bodyWidth(level: 0, listIndent: listIndent)) {
                        PrintableMath.text(from: $0, palette: palette, maxWidth: $1, ground: ground, column: $1)
                    }
                    .font(renderer.theme.fonts.swiftUI(size: 12))
                    .foregroundColor(palette.alertText)
                case .heading(let text, let level):
                    // A heading (1.17): its own look, the window's air
                    // around it at print's size.
                    PrintedTextBlock(attributed: text,
                                     column: PrintableQuotedFormula.bodyWidth(level: 0, listIndent: listIndent)) {
                        PrintableMath.text(from: $0, palette: palette, fontSize: renderer.headerFontSize(level: level),
                                           maxWidth: $1, ground: ground)
                    }
                    .foregroundColor(palette.alertText)
                    .padding(.top, BlockLayout.QuotedHeading.printedPadding(of: text).top)
                    .padding(.bottom, BlockLayout.QuotedHeading.printedPadding(of: text).bottom)
                case .formula(let latex, let top, let bottom, let indent):
                    // Under a list item: in the item's printed column (v1.17).
                    PrintableQuotedFormula(latex: latex, palette: options.palette,
                                           maxWidth: PrintableQuotedFormula.bodyWidth(level: 0, listIndent: listIndent)
                                               - indent,
                                           topPadding: top, bottomPadding: bottom,
                                           ground: ground)
                        .padding(.leading, indent)
                case .code(let code, let indent, let box):
                    // A fenced block (1.17): printed as a code block, no label.
                    PrintedQuotedCodeBlock(code: code, indent: indent, options: options, ink: codeInk, box: box)
                case .table(let headers, let rows, let alignments, let style, let indent):
                    // A table (v1.18): printed as a table block, in the body's column.
                    PrintedQuotedTable(headers: headers, rows: rows, alignments: alignments, style: style,
                                       indent: indent,
                                       column: PrintableQuotedFormula.bodyWidth(level: 0, listIndent: listIndent),
                                       options: options)
                }
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        // The tint and the bar, rounded together inside the ground: a clip
        // over the text printed its lines after the first in the accent
        // (`PrintedTextTests`). The bar lies in the padding, under no text.
        .background {
            ZStack(alignment: .leading) {
                Rectangle().fill(accent.opacity(BlockLayout.Alert.tintOpacity))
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
    ///
    /// The look (`ExportOptions`) is the save panel's choice
    /// (`ExportPanelChoices`, its accessory): the standard light print look,
    /// or the theme the window shows. The pages are prepared from the moment
    /// the panel opens, in the choices at the command, and again at Save when
    /// the reader changed them (or the window's theme changed) meanwhile.
    static func exportToPDF(documentText: String, suggestedName: String = "document",
                            documentURL: URL? = nil, context: ExportWindowContext? = nil) {
        guard !documentText.isEmpty else {
            showError(L10n.tr("No document content to export"))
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

        // The panel's choices (`ExportPanelChoices`): as the reader last saved
        // them, for the theme the window shows at the command. The pages are
        // prepared in those from the moment the panel opens; Save
        // prepares again when the choices or the theme changed meanwhile.
        let themeAtCommand = context?.theme()
        let choicesAtCommand = ExportPanelChoices.atCommand(windowTheme: themeAtCommand)
        let accessory = ExportPanelAccessory(choices: choicesAtCommand)
        let savePanel = NSSavePanel()
        savePanel.allowedContentTypes = [.pdf]
        savePanel.nameFieldStringValue = "\(suggestedName).pdf"
        savePanel.title = L10n.tr("Export as PDF")
        savePanel.message = L10n.tr("Choose a location to save the PDF")
        savePanel.accessoryView = accessory?.view
        savePanels[key] = savePanel
        // The box names the theme the window shows:
        // a theme switched while the panel is up re-titles it, so the box and
        // the export at Save name the same theme. The theme is a setting
        // (`selectedTheme`), so a defaults change is the moment to look.
        accessory?.onResize = { [weak savePanel] in
            savePanel?.accessoryView = nil
            savePanel?.accessoryView = accessory?.view
        }
        let themeWatch = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification,
                                                                object: nil, queue: .main) { _ in
            Task { @MainActor in accessory?.windowShows(target.context?.theme()) }
        }
        // The pages are prepared while the reader picks a place: from
        // the moment the panel opens, with the text and choices at the command.
        let early = EarlyExportPreparation(text: documentText,
                                           options: choicesAtCommand.options(windowTheme: themeAtCommand)) {
            await Self.prepare(documentText: $0, options: $1)
        }

        savePanel.begin { response in
            let url = response == .OK ? savePanel.url : nil
            NotificationCenter.default.removeObserver(themeWatch)

            Task { @MainActor in
                savePanels[key] = nil
                defer { exporting.end(key) }
                // Save: the text the window has now. Cancel: nil, and the
                // ONE call below stops the early work (its renders, its page).
                let text = url.map { _ in PrintPreparation.startingText(captured: documentText, window: target.state()) }
                let toast = text == nil ? nil : target.waitingToast()
                if let toast {
                    waitingToasts[key] = toast
                    toast.begin()
                }
                defer { waitingToasts[key] = nil }
                // The boxes as the reader left them: remembered on Save only;
                // the theme the window shows now (the command's if it closed).
                let choices = accessory?.choices ?? choicesAtCommand
                choices.panelEnded(saving: url != nil)
                let options = choices.options(windowTheme: target.context?.theme() ?? themeAtCommand,
                                              title: url.map(ExportOptions.title(forSavedFile:)))
                let pages = await early.pages(afterPanelSaving: text, options: options)
                toast?.end()
                guard let url, let document = pages else { return }
                guard let pdfData = Self.generateMultiPagePDF(document, documentURL: documentURL) else {
                    Self.showError(L10n.tr("Failed to generate PDF"))
                    return
                }
                do {
                    try pdfData.write(to: url)
                } catch {
                    Self.showError(L10n.tr("Failed to save PDF: \(error.localizedDescription)"))
                    return
                }
                if let message = DiagramPictures.outOfTimeMessage(count: document.diagramsOutOfTime, exported: true) {
                    target.showMessage(message)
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
    /// from the cached inline snapshot or an offscreen web view, in the
    /// options' Mermaid theme; whatever fails within the time budget keeps
    /// the styled-code fallback, so neither command stalls on it.
    static func prepare(documentText: String, options: ExportOptions) async -> PrintableDocument {
        await PrintPreparation.prepare(documentText: documentText, options: options) { sources in
            await MermaidPDFRenderer.renderAll(sources: sources, width: contentWidth, isDark: options.isDark)
        }
    }

    /// `documentURL` is the base for relative image paths (nil = untitled).
    /// The look is the document's own (`PrintableDocument.options`, the one
    /// its blocks were parsed with): every block view takes its theme and
    /// palette, renders under its colour scheme, and the page fill — the
    /// whole media box, margins included — is the palette's page. With
    /// `options.pageNumbers` each page gets its number in the bottom margin
    /// (`PageNumbers`); with `options.outline` the PDF gets the headings as
    /// its outline (`PDFOutlinePlan`, `PDFOutlineWriter`), and
    /// `options.title` as its title. Neither moves a block: both read the
    /// pagination, neither feeds it. Formulas print as outlines
    /// (`PrintedFormula`), one print job: a glyph's outline is made once.
    static func generateMultiPagePDF(_ document: PrintableDocument, documentURL: URL? = nil) -> Data? {
        PrintedFormula.job { generatePages(document, documentURL: documentURL) }
    }

    private static func generatePages(_ document: PrintableDocument, documentURL: URL?) -> Data? {
        // The 2000 px image tier serves this export's renders only.
        defer { ImageLoader.clearPrintCache() }
        guard !document.blocks.isEmpty else {
            logger.error("No blocks parsed from document")
            return nil
        }
        let mermaidImages = document.diagramImages
        let options = document.options

        // A display formula SwiftMath cannot typeset prints as the same
        // ```latex code block the screen shows (MarkdownView's parse task makes
        // the identical substitution). Main actor: the engine is main-only.
        let blocks = MathRendering.swiftMath.substitutingUntypesettableMath(in: document.blocks)

        let pdfData = NSMutableData()
        var mediaBox = CGRect(x: 0, y: 0, width: pageWidth, height: pageHeight)

        guard let consumer = CGDataConsumer(data: pdfData),
              let pdfContext = CGContext(consumer: consumer, mediaBox: &mediaBox,
                                         PDFOutlineWriter.auxiliaryInfo(title: options.title)) else {
            logger.error("Failed to create PDF context")
            return nil
        }
        // A formula's glyphs: each written once as a form, placed at every use.
        PrintedFormula.printsGlyphForms(into: pdfContext)

        // The screen's vertical rhythm (`BlockLayout.Spacing`), from the edges
        // of the PRINTED views, at 1.0 zoom — print never follows the window's
        // (the options' theme: its fonts set the headings' ink).
        let printRenderer = MarkdownRenderer(theme: options.theme)

        // One pass, block by block: each block is
        // measured, placed (`PrintRhythm.Paginator`), and every page the
        // placing made final is drawn at once — with the renderer that
        // measured its blocks: a block is laid out once per export, a block
        // taller than a page once for all its slices (a renderer per drawing
        // laid each block out again: a short one twice, a tall one once per
        // page, and the export of lists and notes cost up to 2.6 times
        // 1.16's). A block's renderer lives from its measure to the page
        // that draws its last slice, so the export holds a page's renderers,
        // never the document's (kept for every block, a 1 800-block list held
        // 319 MB). Nothing it keeps outlives the export.
        var measuredBlocks: [(block: MarkdownBlock, size: CGSize)] = []
        measuredBlocks.reserveCapacity(blocks.count)
        // A table taller than a page: its bands, to draw each page's rows only.
        var tableBands: [MarkdownBlock.ID: (header: CGFloat?, rows: [CGFloat], tall: Set<Int>)] = [:]
        // By measured index; a table has none (measured by its bands).
        var renderers: [Int: ImageRenderer<AnyView>] = [:]
        // Where a measured block's formulas landed (by measured index,
        // only for a block with one: `PrintedFormula.Overlay`); they go with
        // its renderer. A table's are found by each renderer that draws it.
        var formulas: [Int: PrintedFormula.Overlay] = [:]
        var paginator = PrintRhythm.Paginator(pageHeight: contentHeight, capacity: blocks.count)
        var previousRow: BlockLayout.Spacing.Row?
        // `paginator.slices` before this one are drawn; so are the pages
        // before `drawnPages`.
        var drawnSlices = 0
        var drawnPages = 0
        // Every placed segment is drawn, and every header band drawn alone
        // over one: a renderer that hands no drawing (or a formula not found
        // in it) fails the export, never a page with a block or a table's
        // header missing.
        var placedCount = 0
        var drawnCount = 0
        // Links that work in the PDF (Export as PDF only): what each block
        // that draws one draws, found before any page is drawn
        // (`PrintedLinkPlan`: a jump may go back to a page already drawn).
        let linkPlan = options.links
            ? PrintedLinkPlan(blocks: blocks, renderer: printRenderer, documentURL: documentURL)
            : nil
        // A block's links and destinations, located on its first drawn slice
        // (by measured index); they go with its renderer.
        var located: [Int: PrintedLinks.Located] = [:]
        // The destinations written so far (each once).
        var writtenDestinations: Set<String> = []
        // Where each destination found inside a block was written: its page
        // and its line's top below the content area's top — a quoted
        // heading's bookmark opens there (`PDFOutlinePlan.plan`, 1.17).
        var foundPlaces: [String: (page: Int, y: CGFloat)] = [:]
        /// Writes the links a slice's render shows: `links` (located once
        /// per block, or per page of a long table) moved by `offset`, cut to
        /// `clip`; the destinations it shows too.
        func writeLinks(_ links: PrintedLinks.Located, offset: CGPoint, clip: CGRect) {
            PrintedLinks.annotate(links.links, in: pdfContext, offset: offset, clip: clip)
            PrintedLinks.writeSpots(links.spots, in: pdfContext, offset: offset, clip: clip, pageHeight: pageHeight,
                                    written: &writtenDestinations) { name, top in
                foundPlaces[name] = (drawnPages, pageHeight - margin - top)
            }
        }
        /// The destinations a block writes that it did not find (`spots`: a
        /// note or a first reference it could not place; any on a long
        /// table's pages): at its top, on its first slice — a jump lands.
        func writeBlockTopDestinations(slice: PrintRhythm.Slice, at top: CGPoint, spots: [PrintedLinks.Spot] = []) {
            guard slice.offset == 0,
                  let names = linkPlan?.blocks[measuredBlocks[slice.block].block.id]?.destinations else { return }
            for name in names.subtracting(spots.map(\.name)).subtracting(writtenDestinations).sorted() {
                writtenDestinations.insert(name)
                pdfContext.addDestination(name as CFString, at: top)
            }
        }

        /// Draws the next page: its slices, then its number. `pagesAtLeast`:
        /// what the document is known to have — all of it at its end, and a
        /// page drawn before the last block's makes two at least, which
        /// `PageNumbers.shows` (more than one page) numbers as the whole
        /// count would.
        func drawPage(pagesAtLeast: Int) {
            // Begun in the page colour over the whole media box, margins
            // included: a dark page must have no white frame (white in the
            // standard look).
            options.beginPage(pdfContext, mediaBox: mediaBox)

            // The formulas of this page's blocks that are not found yet
            // (every block with one but a block taller than a page, found when
            // it was measured): found now, its blocks drawn onto one scratch
            // document (`PrintedFormula.locate`), before any of them is drawn.
            var unfound: [(renderer: ImageRenderer<AnyView>, formulas: PrintedFormula.Overlay)] = []
            for slice in paginator.slices[drawnSlices...] {
                guard slice.page == drawnPages else { break }
                if let blockFormulas = formulas[slice.block], !blockFormulas.isFound,
                   !unfound.contains(where: { $0.formulas === blockFormulas }),
                   let renderer = renderers[slice.block] {
                    unfound.append((renderer, blockFormulas))
                }
            }
            PrintedFormula.locate(unfound)

            // Draw each placed segment using the vector renderer
            while drawnSlices < paginator.slices.count, paginator.slices[drawnSlices].page == drawnPages {
                let slice = paginator.slices[drawnSlices]
                drawnSlices += 1
                placedCount += 1
                let measured = measuredBlocks[slice.block]
                let segment = BlockSegment(block: measured.block, size: measured.size, sliceOffset: slice.offset,
                                           sliceHeight: slice.height, head: slice.head)
                let placed = PlacedSegment(segment: segment, yOffset: slice.y)
                // A block a jump goes to: its named destination, written with
                // the page its top is on (where its bookmark opens).
                let blockTop = CGPoint(x: 0, y: PDFOutlineWriter.destinationTop(
                    blockTop: placed.yOffset, pageHeight: pageHeight, topMargin: margin))
                if slice.offset == 0, linkPlan?.jumpTargets.contains(segment.block.id) == true {
                    pdfContext.addDestination(PrintedLinks.destinationName(segment.block.id) as CFString, at: blockTop)
                }
                // Each segment's renders in an autorelease pool of their own
                // (see the measuring below): drained before the next segment.
                autoreleasepool {
                    #if DEBUG
                    PrintedLayout.renderStarts()
                    #endif
                    // A page's slice of a long table: a table of its rows only,
                    // head + slice tall, rounded only at the table's real ends.
                    // Drawn whole, clipped only to its own
                    // frame as every block is (the box's outer half-stroke stays
                    // off the margin, as on every other table) — never a slice
                    // cut out of the whole table. In the export's look, as every
                    // block (`printedBlock`).
                    if let bands = tableBands[segment.block.id],
                       let tableSlice = PrintRhythm.tableSlice(offset: segment.sliceOffset, height: segment.sliceHeight,
                                                               head: segment.head, header: bands.header,
                                                               rows: bands.rows, rule: PrintedTableBox.rule)?
                        .topAligning(bands.tall),
                       MarkdownPrintableBlockView.printedTable(segment.block, options: options,
                                                               slice: tableSlice)?.slicesByRows == true {
                        let sliceView = options.printedBlock(MarkdownPrintableBlockView(
                            block: segment.block, mermaidImages: mermaidImages, documentURL: documentURL,
                            options: options, tableSlice: tableSlice), width: contentWidth)
                        #if DEBUG
                        PrintedLayout.drawingRenderers.record()
                        #endif
                        // Its cells' formulas found on this render (`PrintedFormula.render`).
                        PrintedFormula.render(ImageRenderer(content: sliceView), formulas: nil) {
                            size, draw, bare, scratch in
                            drawnCount += 1
                            pdfContext.saveGState()
                            let bottom = pageHeight - margin - placed.yOffset - size.height
                            pdfContext.clip(to: CGRect(x: margin, y: bottom, width: contentWidth, height: size.height))
                            pdfContext.translateBy(x: margin, y: bottom)
                            draw(pdfContext)
                            pdfContext.restoreGState()
                            // Its links: this page's rows (and its header band),
                            // read from this page's own view — the page its
                            // formulas were found on, when it has one.
                            if let rowLinks = linkPlan?.blocks[segment.block.id]?.restricted(to: tableSlice) {
                                writeLinks(scratch.map { PrintedLinks.locate(rowLinks, on: $0) }
                                               ?? PrintedLinks.locate(rowLinks, size: size, draw: bare),
                                           offset: CGPoint(x: margin, y: bottom),
                                           clip: CGRect(x: margin, y: bottom, width: contentWidth, height: size.height))
                            }
                        }
                        writeBlockTopDestinations(slice: slice, at: blockTop)
                        return
                    }
                    // A slice that starts or ends inside a row taller than a page
                    // (cut between its lines): a table of the rows it touches,
                    // under the header band drawn alone when it repeats — never
                    // the whole table, clipped.
                    if let bands = tableBands[segment.block.id],
                       let rowSlice = PrintRhythm.rowSlice(offset: segment.sliceOffset, height: segment.sliceHeight,
                                                           head: segment.head, header: bands.header, rows: bands.rows,
                                                           rule: PrintedTableBox.rule),
                       MarkdownPrintableBlockView.printedTable(segment.block, options: options,
                                                               slice: rowSlice.rows)?.slicesByRows == true {
                        let rows = rowSlice.rows.topAligning(bands.tall)
                        // A closure, not a local function: it keeps the main
                        // actor (`contentWidth`) inside the pool's closure.
                        let view = { (slice: PrintRhythm.TableSlice) in
                            options.printedBlock(MarkdownPrintableBlockView(
                                block: segment.block, mermaidImages: mermaidImages, documentURL: documentURL,
                                options: options, tableSlice: slice), width: contentWidth)
                        }
                        #if DEBUG
                        PrintedLayout.drawingRenderers.record()
                        #endif
                        if let header = rowSlice.header {
                            // A drawing of its own, counted as one: its formula
                            // not found fails the export as a block's does.
                            placedCount += 1
                            PrintedFormula.render(ImageRenderer(content: view(header)), formulas: nil) {
                                size, draw, bare, scratch in
                                drawnCount += 1
                                pdfContext.saveGState()
                                let headY = pageHeight - margin - placed.yOffset - segment.head
                                let headClip = CGRect(x: margin, y: headY, width: contentWidth, height: segment.head)
                                pdfContext.clip(to: headClip)
                                let origin = CGPoint(x: margin, y: pageHeight - margin - placed.yOffset - size.height)
                                pdfContext.translateBy(x: origin.x, y: origin.y)
                                draw(pdfContext)
                                pdfContext.restoreGState()
                                // The header band's links, read from its own view.
                                if let headerLinks = linkPlan?.blocks[segment.block.id]?.restricted(to: header) {
                                    writeLinks(scratch.map { PrintedLinks.locate(headerLinks, on: $0) }
                                                   ?? PrintedLinks.locate(headerLinks, size: size, draw: bare),
                                               offset: origin, clip: headClip)
                                }
                            }
                        }
                        PrintedFormula.render(ImageRenderer(content: view(rows)), formulas: nil) {
                            size, draw, bare, scratch in
                            drawnCount += 1
                            let top = placed.yOffset + segment.head
                            PrintRhythm.drawSegment(in: pdfContext, pageHeight: pageHeight, margin: margin,
                                                    contentWidth: contentWidth, yOffset: top,
                                                    viewHeight: size.height, sliceOffset: rowSlice.offset,
                                                    sliceHeight: segment.sliceHeight, inkMayLeaveFrame: false) {
                                draw($0)
                            }
                            // The rows' links, read from this page's view of them.
                            if let rowLinks = linkPlan?.blocks[segment.block.id]?.restricted(to: rows) {
                                writeLinks(scratch.map { PrintedLinks.locate(rowLinks, on: $0) }
                                               ?? PrintedLinks.locate(rowLinks, size: size, draw: bare),
                                           offset: CGPoint(x: margin, y: pageHeight - margin - top - size.height
                                                            + rowSlice.offset),
                                           clip: PrintRhythm.segmentClip(
                                            pageHeight: pageHeight, margin: margin, contentWidth: contentWidth,
                                            yOffset: top, viewHeight: size.height, sliceOffset: rowSlice.offset,
                                            sliceHeight: segment.sliceHeight, inkMayLeaveFrame: false))
                            }
                        }
                        writeBlockTopDestinations(slice: slice, at: blockTop)
                        return
                    }
                    // Any other block, or slice of one: drawn by the renderer
                    // that measured it. A table (measured by its bands) gets
                    // one here; one broken between rows that gets here (a
                    // slice in a header band taller than a page) is drawn
                    // whole, its rows taller than a page from the top as their
                    // cuts were read (centred
                    // here, a short cell's first lines were drawn on no page).
                    let renderer = renderers[slice.block] ?? {
                        #if DEBUG
                        PrintedLayout.drawingRenderers.record()
                        #endif
                        let wholeTable = tableBands[segment.block.id].map { bands in
                            PrintRhythm.TableSlice(rows: 0..<bands.rows.count, showsHeader: bands.header != nil,
                                                   leadingRule: false, trailingRule: false, roundsTop: true,
                                                   roundsBottom: true, topAlignedRows: bands.tall)
                        }
                        return ImageRenderer(content: AnyView(options.printedBlock(MarkdownPrintableBlockView(
                            block: segment.block, mermaidImages: mermaidImages, documentURL: documentURL,
                            options: options, tableSlice: wholeTable), width: contentWidth)))
                    }()
                    // Its formulas drawn over it where its measure found
                    // them (a table's: found on this render; `PrintedFormula.render`).
                    PrintedFormula.render(renderer, formulas: formulas[slice.block]) { size, draw, bare, scratch in
                        drawnCount += 1
                        // The view's vector commands straight into the PDF page: a
                        // slice keeps its slice's clip (the cut is the page break,
                        // between lines), a table or a box its frame; only
                        // bare text printed whole may reach `textInkAllowance` past
                        // its frame. (A continued table's header band is drawn by
                        // the two table paths above: no slice with one gets here.)
                        PrintRhythm.drawSegment(in: pdfContext, pageHeight: pageHeight, margin: margin,
                                                contentWidth: contentWidth, yOffset: placed.yOffset + segment.head,
                                                viewHeight: size.height, sliceOffset: segment.sliceOffset,
                                                sliceHeight: segment.sliceHeight,
                                                inkMayLeaveFrame: PrintRhythm.inkMayLeaveFrame(segment.block)) {
                            draw($0)
                        }
                        // Its links: read from the same render drawn alone
                        // (`PrintedLinks.locate`, once per block — on the page
                        // its formulas were found on, when it has one),
                        // annotated where this slice shows them — its frame (a
                        // link is text inside it; the descenders' allowance is
                        // ink, never a link's room).
                        if let blockLinks = linkPlan?.blocks[segment.block.id] {
                            let links = located[slice.block]
                                ?? scratch.map { PrintedLinks.locate(blockLinks, on: $0) }
                                ?? PrintedLinks.locate(blockLinks, size: size, draw: bare)
                            located[slice.block] = links
                            let top = placed.yOffset + segment.head
                            writeLinks(links, offset: CGPoint(x: margin, y: pageHeight - margin - top - size.height
                                                                + segment.sliceOffset),
                                       clip: PrintRhythm.segmentClip(
                                        pageHeight: pageHeight, margin: margin, contentWidth: contentWidth,
                                        yOffset: top, viewHeight: size.height, sliceOffset: segment.sliceOffset,
                                        sliceHeight: segment.sliceHeight, inkMayLeaveFrame: false))
                            writeBlockTopDestinations(slice: slice, at: blockTop, spots: links.spots)
                        }
                    }
                }
            }

            // After the blocks, outside their clips, in the bottom margin.
            if options.pageNumbers && PageNumbers.shows(pageCount: pagesAtLeast) {
                PageNumbers.draw(page: drawnPages, in: pdfContext, options: options, pageWidth: pageWidth,
                                 bottomMargin: margin)
            }

            pdfContext.endPDFPage()
            drawnPages += 1
            // Slices come in block order: a block before the next slice's is
            // drawn whole, and its renderer goes.
            let next = drawnSlices < paginator.slices.count ? paginator.slices[drawnSlices].block : Int.max
            renderers = renderers.filter { $0.key >= next }
            formulas = formulas.filter { $0.key >= next }
            located = located.filter { $0.key >= next }
        }

        // Measure each block's size in points: laid out, nothing drawn
        // (`PrintedLayout.measureKeepingRenderer`). Never a bitmap to learn a
        // size — one of a long table is hundreds of MB, and when it could not
        // be made the block was left out of the PDF — and never a block
        // left out: a size that cannot be had fails the export, never a
        // shorter PDF. A table is measured by its bands
        // (`PrintRhythm.tableHeight`): the grid is never laid out whole to
        // learn its height, and a long one is drawn by rows from the
        // same bands. A block taller than a page also gets where it may be
        // cut between its lines (`PrintedLineCuts`): no word on two pages.
        for block in blocks {
            // Each block's renders in an autorelease pool of their own: a
            // render leaves its CoreText objects (lines, runs, typesetter
            // caches) in the pool, and nothing else drains it before the
            // export ends — memory grew as blocks x lines (t9: a 5 000-line
            // quote passed 2 GB; drained, it ends at 233 MB).
            let placedBlock: PrintRhythm.Block? = autoreleasepool {
                #if DEBUG
                PrintedLayout.renderStarts()
                #endif
                let size: CGSize
                var lineCuts: [PrintRhythm.LineCut] = []
                var bands: (header: CGFloat?, rows: [CGFloat])?
                if let table = MarkdownPrintableBlockView.printedTable(block, options: options) {
                    let tableBands = table.bandHeights()
                    // A band always has its padding: 0 is a band the renderer
                    // gave no layout for — the export fails, as for any block.
                    guard tableBands.rows.allSatisfy({ $0 > 0 }), (tableBands.header ?? 1) > 0 else {
                        logger.error("Failed to measure a table: the export stops")
                        return nil
                    }
                    bands = tableBands
                    size = CGSize(width: contentWidth,
                                  height: PrintRhythm.tableHeight(header: tableBands.header, rows: tableBands.rows,
                                                                  rule: PrintedTableBox.rule))
                } else {
                    // A code block's printed ink is made now, for this
                    // block alone, and held by its view: it lives as long as
                    // the renderer that measures and draws the block, which
                    // goes with the block's last page — never the whole
                    // document's coloured strings at once.
                    let blockView = options.printedBlock(MarkdownPrintableBlockView(
                        block: block, mermaidImages: mermaidImages, documentURL: documentURL, options: options,
                        codeInk: PrintedCode.ink(for: block, options: options)),
                                                         width: contentWidth)
                    guard let measured = PrintedLayout.measureKeepingRenderer(blockView, cutsPast: contentHeight) else {
                        logger.error("Failed to measure a block: the export stops")
                        return nil
                    }
                    size = measured.size
                    lineCuts = measured.lineCuts
                    renderers[measuredBlocks.count] = measured.renderer
                    formulas[measuredBlocks.count] = measured.formulas
                    #if DEBUG
                    PrintedLayout.keptRenderers.saw(renderers.count)
                    #endif
                }
                measuredBlocks.append((block: block, size: size))

                // Its place in the rhythm: the space above it follows from
                // the block before it alone (`BlockLayout.Spacing.above`).
                let row = PrintRhythm.row(for: block, renderer: printRenderer, width: contentWidth,
                                          diagramIsPicture: document.diagramImage(for: block) != nil,
                                          quoteBox: options.palette.quoteBox)
                let spacingAbove = BlockLayout.Spacing.above(row, after: previousRow, fontScale: 1)
                previousRow = row

                // A block taller than a page is sliced; only its first slice
                // has the block's space above it, and a heading never ends a
                // page without the start of the block after it
                // (`PrintRhythm.paginate`). A table taller than a page breaks
                // between rows, its header band repeated on each page it
                // continues on (`PrintRhythm.tableBreaks`).
                let isHeading: Bool
                if case .heading = block.content { isHeading = true } else { isHeading = false }
                var placed = PrintRhythm.Block(height: size.height, spacingAbove: spacingAbove,
                                               keepsWithNext: isHeading)
                placed.lineCuts = lineCuts
                if size.height > contentHeight, let bands,
                   let breaks = PrintRhythm.tableBreaks(header: bands.header, rows: bands.rows,
                                                        rule: PrintedTableBox.rule, total: size.height) {
                    placed.cuts = breaks.cuts
                    placed.cutOverlap = breaks.cutOverlap
                    placed.repeatedHead = breaks.repeatedHead
                    // Rows taller than a page (F): cut between their lines,
                    // their cells from the top (E).
                    let tall = PrintRhythm.rowsTallerThanAPage(rows: bands.rows, head: breaks.repeatedHead,
                                                               rule: PrintedTableBox.rule, pageHeight: contentHeight)
                    placed.lineCuts = rowLineCuts(of: block, options: options, bands: bands, tall: tall)
                    placed.prefersCleanLineCuts = true
                    // A page that continues a row between its lines: the
                    // rule under the header and the row's air above the line.
                    placed.rowContinuationHead = PrintedTableBox.rule + PrintedGrid<Text>.rowVerticalPadding
                    tableBands[block.id] = (bands.header, bands.rows, tall)
                }
                return placed
            }
            // A size that cannot be had: no PDF (the pages drawn so far go too).
            guard let placedBlock else {
                pdfContext.closePDF()
                return nil
            }
            paginator.add(placedBlock)
            // Every page before the one this block ends on is final: drawn now.
            while drawnPages < paginator.page { drawPage(pagesAtLeast: paginator.page + 1) }
        }

        // The rest: the last block's pages.
        let pageCount = (paginator.slices.last?.page ?? 0) + 1
        while drawnPages < pageCount { drawPage(pagesAtLeast: pageCount) }

        // The outline, from where the pagination put the headings: through the
        // MEASURED blocks (a block whose measure failed is not printed, so
        // slice indices are not the parse's). Neither it nor the page numbers
        // move a block: both read the pagination, neither feeds it.
        let outline = options.outline
            ? PDFOutlinePlan.plan(headings: PDFOutlinePlan.headings(of: blocks, renderer: printRenderer),
                                  measuredIDs: measuredBlocks.map(\.block.id), slices: paginator.slices,
                                  found: foundPlaces)
            : []
        PDFOutlineWriter.write(outline, to: pdfContext, pageHeight: pageHeight, topMargin: margin)
        pdfContext.closePDF()
        guard drawnCount == placedCount else {
            logger.error("Drew \(drawnCount) of \(placedCount) block drawings: the export stops")
            return nil
        }
        return pdfData as Data
    }

    /// Where a table may be cut inside its `tall` rows (taller than a
    /// page: `PrintRhythm.rowsTallerThanAPage`): the gaps between lines that
    /// every cell of the row has (`PrintedLineCuts` of the row drawn alone,
    /// its cells from the top as print draws it, or of a key-value table
    /// drawn whole), as offsets from the table's top. Other rows are never
    /// cut.
    private static func rowLineCuts(of block: MarkdownBlock, options: ExportOptions,
                                    bands: (header: CGFloat?, rows: [CGFloat]),
                                    tall: Set<Int>) -> [PrintRhythm.LineCut] {
        let rule = PrintedTableBox.rule
        var cuts: [PrintRhythm.LineCut] = []
        var whole: [PrintRhythm.LineCut]?
        var top = bands.header.map { $0 + rule } ?? 0
        for (index, height) in bands.rows.enumerated() {
            defer { top += height + rule }
            guard tall.contains(index) else { continue }
            let alone = PrintRhythm.TableSlice(rows: index..<(index + 1), showsHeader: false, leadingRule: false,
                                               trailingRule: false, roundsTop: false, roundsBottom: false,
                                               topAlignedRows: [index])
            if MarkdownPrintableBlockView.printedTable(block, options: options, slice: alone)?.slicesByRows == true {
                let row = options.printedBlock(MarkdownPrintableBlockView(block: block, options: options,
                                                                          tableSlice: alone), width: contentWidth)
                cuts += (PrintedLayout.measure(row, cutsPast: 0)?.lineCuts ?? []).map { $0.shifted(by: top) }
            } else {
                if whole == nil {
                    let table = options.printedBlock(MarkdownPrintableBlockView(block: block, options: options),
                                                     width: contentWidth)
                    whole = PrintedLayout.measure(table, cutsPast: 0)?.lineCuts ?? []
                }
                cuts += (whole ?? []).filter { $0.end > top && $0.start < top + height }
            }
        }
        return cuts
    }

    private static func showError(_ message: String) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Export Error")
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("OK"))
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
        // Print's look is `PrintPreparation.preparePrint`'s to decide
        // (`ExportOptions.forPrint`: always the standard one).
        let job = Task { @MainActor in
            let document = await PrintPreparation.preparePrint(
                text: documentText, window: { target.state() }, toast: toast,
                now: { PrintPreparation.monotonicSeconds() },
                prepare: PDFExportManager.prepare(documentText:options:),
                waitForWindow: { await WindowWake.wait(for: target.window) },
                // A cancelled sleep returns at once; the loop then ends (it
                // checks the task), so this never spins.
                pause: { seconds in try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) })
            if waitingToasts[key] === toast { waitingToasts[key] = nil }
            guard let document, !Task.isCancelled, !target.isClosed else {
                slot.end()
                return
            }
            // Diagrams that print as code only for lack of time: said in the
            // window, under the panel.
            if let message = DiagramPictures.outOfTimeMessage(count: document.diagramsOutOfTime, exported: false) {
                target.showMessage(message)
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
            showError(L10n.tr("Failed to render document for printing"))
            return
        }

        // Create PDFDocument from data
        guard let pdfDocument = PDFDocument(data: pdfData) else {
            slot.end()
            showError(L10n.tr("Failed to create PDF for printing"))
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
            showError(L10n.tr("Failed to create print operation"))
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
        alert.messageText = L10n.tr("Print Error")
        alert.informativeText = message
        alert.alertStyle = .warning
        alert.addButton(withTitle: L10n.tr("OK"))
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

    /// A message in the window's toast (`DiagramPictures.outOfTimeMessage`);
    /// nothing once the window closed.
    func showMessage(_ message: String, for seconds: TimeInterval = DiagramPictures.outOfTimeMessageDuration) {
        guard !closeWatch.didClose else { return }
        context?.showMessage(message, seconds)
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
/// an AppKit view; and SwiftUI `Text` drops `NSTextAttachment`, so inline math
/// cannot ride the attachment the on-screen `NSTextView` uses either. Both are
/// typeset by `MathFormula` (the screen's entry, with its colour rule) and
/// printed as OUTLINES (v1.17, `PrintedFormula`): display math as a centred
/// image (`PrintedFormula.display`), inline math as `Text(Image)` runs
/// interpolated into the paragraph, sitting on the text baseline — each image
/// a transparent placeholder of the formula's size, the formula drawn over it
/// by the page generator (`PrintedFormula.inline`, `.render`). Print is black
/// on white paper (`background`), so an author's white prints black
/// (`MathColorRule`).
enum PrintableMath {
    /// The printed column (`PDFExportManager.contentWidth`: US Letter less
    /// two 40 pt margins), the widest any printed formula may be.
    static let columnWidth: CGFloat = 532

    /// The paragraph as SwiftUI `Text`, with every `$…$` segment replaced by its
    /// formula (`PrintedFormula.inline`: a placeholder the formula is drawn
    /// over; or an italic literal when it does not typeset). Same
    /// segmentation as `BlockTextConverter.makeNSAttributedString`, so screen and
    /// PDF agree on what is math. `fontSize`: the text around the formulas
    /// (a heading passes its own, v1.15).
    /// `maxWidth`: the printed width of the text the formulas sit in (a
    /// table cell's, a quote body's; the column by default). `palette`: the
    /// export's (`ExportOptions.palette`) — formula ink, and the side a
    /// link's colour resolves on. `fontSize`: the formulas' size; nil = the
    /// size of the text each stands in, as on screen
    /// (`BlockTextConverter.inlineFormulaSize`: 14, a note's 12). `ground`:
    /// what the formulas are printed on (`MathGround`: an author's colour
    /// too faint on it gets a readable shade); nil = the page
    /// (`PrintPalette.formulaPage`).
    /// The `Text` comes in the window's line box of its font
    /// (`PrintedLines`, 1.17): every printed kind of text but code passes here;
    /// `inWindowsBox` false keeps SwiftUI's own box, as before (a table cell),
    /// and so does text in a script written without spaces.
    /// `column`: the width the text is printed in, when it is known; a
    /// paragraph whose lines one box cannot give (inline code in Helvetica,
    /// a formula, a borrowed glyph) then prints line by line as TextKit
    /// breaks it there (`PrintedLines.windowLines`, 1.17); nil keeps one `Text`.
    static func text(from source: AttributedString, palette: PrintPalette, fontSize: CGFloat? = nil,
                     maxWidth: CGFloat = columnWidth, ground: NSColor? = nil,
                     column: CGFloat? = nil, inWindowsBox: Bool = true) -> PrintedLines {
        let ground = ground ?? palette.formulaPage
        // A `<br>` line in an item or a definition starts where a hard
        // break's does (`MarkdownRenderer.printedLines`): `Text` has no hang.
        // A footnote reference is plain text on paper (`FootnoteLinks.onPaper`).
        let attributed = PrintedText.codeEmbedded(FootnoteLinks.onPaper(MarkdownRenderer.printedLines(source)))
        let measured = inWindowsBox ? PrintedLineBox.measured(attributed) : nil
        let dominant = measured?.dominant
        var face = measured?.lines
        // A sub- or superscript (#68 T2) prints line by line, as a formula
        // does: SwiftUI makes a line holding a raised or lowered run taller
        // than its face's (the system face at 14 pt: 20 against the
        // window's 17), where the window's line rule keeps the face's pitch.
        let (holdsMath, holdsScript) = BlockTextConverter.mathAndScripts(attributed)
        // A script written without spaces keeps SwiftUI's own box, as before
        // 1.17: with more room between its lines (the window's box, or a
        // `Text` per line) PDFKit ends a line at every wrap, and a copy or a
        // search breaks inside its words ("漢字⏎かな漢字"). A face whose box is
        // `none` (the system face) is printed line by line only for a formula
        // (1.18): only then is it looked for there, so a paragraph without
        // one reads its scalars no more than in 1.17.
        if let lines = face, lines.box != .none || holdsMath || holdsScript,
           attributed.unicodeScalars.contains(where: PrintedText.isWrittenWithoutSpaces) {
            face = nil
        }
        let box = face?.box ?? .none
        guard holdsMath else {
            return PrintedLines.windowLines(of: [.text(attributed)], in: attributed, dominant: dominant, face: face,
                                            column: column, holdsAScript: holdsScript)
                ?? PrintedLines(Text(attributed), box: box)
        }

        var result = Text("")
        // The same pieces for a paragraph printed line by line: `result` is
        // left as it was built before (one `Text`: no column, right-to-left
        // script, a soft hyphen, a table cell, a script written without
        // spaces — `PrintedLines.windowLines`). A typeset formula is a
        // `.picture` part: that alone sends the system face line by line.
        var parts: [PrintedLines.Part] = []
        var index = attributed.startIndex
        var holdsRightToLeft: Bool?   // read once, for a source (`printedSource`)
        let pieces = InlineMathSegmenter.pieces(of: attributed)
        var leads: PrintedSourceLeads?   // read once, for a source in right-to-left text
        // What every linked formula reads of the paragraph around it: one
        // pass for all of them, on the first (1.18).
        var surroundings: PrintedFormula.LinkUnderline.Surroundings?
        for (number, piece) in pieces.enumerated() {
            switch piece.segment {
            case .text:
                if let end = attributed.characters.index(index, offsetBy: piece.length,
                                                         limitedBy: attributed.endIndex) {
                    let slice = AttributedString(attributed[index..<end])
                    result = result + Text(slice)
                    parts.append(.text(slice))
                    index = end
                }
            case .math(let latex):
                // A formula in link text takes the link's colour, as on
                // screen (v1.16), and the link's underline (v1.17): SwiftUI
                // `Text` underlines no image, so the page draws it
                // (`PrintedFormula.LinkUnderline`), as the window does.
                var linkColor: Color?
                var textSize: CGFloat?
                // A note's formula: the note's ink (`FormulaTextInkAttribute`),
                // as on screen; a link's colour still comes first.
                var textInk: Color?
                var underline: PrintedFormula.LinkUnderline?
                var link: URL?
                if let end = attributed.characters.index(index, offsetBy: piece.length,
                                                         limitedBy: attributed.endIndex) {
                    if let run = attributed[index..<end].runs.first {
                        link = run.link
                        if link != nil {
                            linkColor = run[AttributeScopes.SwiftUIAttributes.ForegroundColorAttribute.self]
                            let around = surroundings ?? PrintedFormula.LinkUnderline.Surroundings(attributed)
                            surroundings = around
                            underline = PrintedFormula.LinkUnderline(run: run, in: attributed, from: index, to: end,
                                                                    palette: palette, surroundings: around)
                        }
                        textSize = run[FormulaTextSizeAttribute.self]
                        textInk = BlockTextConverter.printedInk(of: run)
                    }
                    index = end
                }
                let fontSize = fontSize ?? BlockTextConverter.inlineFormulaSize(textSize: textSize, fontScale: 1)
                if let printed = PrintedFormula.inline(latex, fontSize: fontSize, underline: underline, link: link,
                                                       color: (linkColor ?? textInk).map { palette.nsColor($0) }
                                                           ?? palette.mathText,
                                                       background: ground, maxWidth: maxWidth) {
                    // Sit the placeholder on the baseline: its own descent
                    // goes below. The formula is drawn over it as outlines.
                    result = result + Text(Image(nsImage: printed.image)).baselineOffset(-printed.descent)
                    let image = printed.image
                    let window = FittingMathAttachment.bounds(
                        for: image.size, capHeight: palette.fonts.appKit(size: fontSize).capHeight,
                        availableWidth: .greatestFiniteMagnitude,
                        alignment: image.alignmentRect.isEmpty ? CGRect(origin: .zero, size: image.size)
                            : image.alignmentRect)
                    // A line printed line by line is the window's line, grown
                    // only by what its DRAWN picture needs above or below.
                    // The page draws the picture on its own baseline
                    // (`descent` below), not centred on the cap height as the
                    // window lays it out: with the window's box alone a deep
                    // formula reached into the next line's words and a tall
                    // superscript stack into the previous line's descenders.
                    // So TextKit measures the window's box united with the
                    // drawn one; where the window's box holds the picture
                    // the line stays the window's.
                    let drawn = CGRect(x: 0, y: -printed.descent, width: image.size.width,
                                       height: image.size.height)
                    parts.append(.picture(image, descent: printed.descent, window: window.union(drawn)))
                } else {
                    // In the window's font: the theme's italic at the
                    // formula's size (`inlineFallback`), so a line ends
                    // where the window's does — `Text`'s own was the 13 pt
                    // system italic, wider or narrower than the window's.
                    var printed = Self.printedSource(latex, in: attributed, holdsRightToLeft: &holdsRightToLeft)
                    if holdsRightToLeft == true {
                        if leads == nil { leads = PrintedSourceLeads(pieces) }
                        if leads?.opensRightToLeft(number) == true { printed = "\u{200F}" + printed }
                    }
                    let source = Text(printed)
                        .font(palette.fonts.swiftUI(size: fontSize, italic: true))
                    if let linkColor {
                        // Link-coloured and underlined like the screen's
                        // fallback (`inlineFallback(link:)`).
                        result = result + source.foregroundColor(linkColor).underline()
                    } else if let textInk {
                        result = result + source.foregroundColor(textInk)
                    } else {
                        result = result + source
                    }
                    // The same source as characters with both fonts, for
                    // TextKit to break and a line `Text` to draw.
                    var characters = AttributedString(printed)
                    characters.setDualFont(size: fontSize, italic: true, fonts: palette.fonts)
                    if let ink = linkColor ?? textInk { characters.swiftUI.foregroundColor = ink }
                    if linkColor != nil { characters.swiftUI.underlineStyle = .single }
                    parts.append(.text(characters))
                }
            }
        }
        return PrintedLines.windowLines(of: parts, in: attributed, dominant: dominant, face: face, column: column,
                                        holdsAScript: holdsScript)
            ?? PrintedLines(result, box: box)
    }

    /// The source of a formula that does not typeset (`latex`, in
    /// `attributed`) as `text(from:)` prints it: LaTeX, left to right
    /// wherever it stands. In text that holds right-to-left script
    /// (`holdsRightToLeft`: read once per text) it is wrapped in a
    /// left-to-right EMBEDDING (U+202A…U+202C), the window's own
    /// (`BlockTextConverter.makeNSAttributedString`, `asSource`): it reads
    /// left to right inside and stands for its neighbours as the window's
    /// does — a left-to-right edge on each side, so digits, spaces and words
    /// beside it take the window's order. An isolate
    /// was neutral to them: "- ١٢٣ $\foo{a}$ `שלום` hello" printed
    /// "שלום \foo{a} ١٢٣" against the window's "١٢٣ \foo{a} שלום", "שלום
    /// $\foo{a}$ hello." its "hello" left of the source. It is still NEUTRAL
    /// for its paragraph's direction, as a typeset formula is:
    /// where it would be the first strong letter
    /// of a right-to-left `Text` paragraph a right-to-left mark goes first
    /// (`PrintedSourceLeads`), as the window's (`leadingSourcesAreNeutral`)
    /// — "$\foo{a}$ שלום עולם." reads right to left like "$y^2$ שלום עולם.".
    private static func printedSource(_ latex: String, in attributed: AttributedString,
                                      holdsRightToLeft: inout Bool?) -> String {
        if holdsRightToLeft == nil {
            holdsRightToLeft = String(attributed.characters).unicodeScalars.contains(where: PrintedText.isStrongRightToLeft)
        }
        guard holdsRightToLeft == true else { return latex }
        return "\u{202A}" + latex + "\u{202C}"
    }
}

/// The window's rule that a formula's source is NEUTRAL for its paragraph's
/// direction (`BlockTextConverter.leadingSourcesAreNeutral`), on paper: a
/// printed `Text` paragraph (between newlines; a `Text` reads hard breaks
/// inside one) takes the direction of its first strong character outside
/// isolates (`PrintedText.FirstStrongScan`), and a printed source is an
/// embedding whose letters count (`PrintableMath.printedSource`). So the
/// formulas that come before every strong character of their paragraph —
/// outside isolates (`PrintedText.directed` and `naturalLines` give an
/// isolate its direction; a mark they put first is strong) and outside
/// formulas — LEAD it, and the first of them printed as its source opens
/// it with a right-to-left mark when the paragraph's first strong letter
/// outside formulas is right to left. A typeset formula is a picture: no
/// mark. Read once per text, in one pass over its pieces' text.
struct PrintedSourceLeads {
    /// Per piece: the paragraph a leading formula leads, when its first
    /// strong letter outside formulas is right to left.
    private var rightToLeftLead: [Int: Int] = [:]
    /// The paragraphs a source already opened.
    private var opened: Set<Int> = []

    init(_ pieces: [InlineMathSegmenter.Piece]) {
        var paragraph = 0
        var scan = PrintedText.FirstStrongScan()
        var decided = false       // a strong character outside isolates in this paragraph
        var isolates = 0
        var leading: [Int] = []   // the paragraph's formulas before its first strong character
        for (number, piece) in pieces.enumerated() {
            switch piece.segment {
            case .math:
                if !decided && isolates == 0 { leading.append(number) }
            case .text(let text):
                for scalar in text.unicodeScalars {
                    switch scalar {
                    case "\n", "\u{2029}":
                        paragraph += 1
                        scan = PrintedText.FirstStrongScan()
                        decided = false
                        isolates = 0
                        leading = []
                        continue
                    case "\u{2066}", "\u{2067}", "\u{2068}": isolates += 1
                    case "\u{2069}": isolates = max(0, isolates - 1)
                    default: break
                    }
                    guard !decided, let rightToLeft = scan.feed(scalar) else { continue }
                    decided = true
                    if rightToLeft { for formula in leading { rightToLeftLead[formula] = paragraph } }
                    leading = []
                }
            }
        }
    }

    /// Whether the source of formula `piece` (printed: it did not typeset)
    /// opens its paragraph with a right-to-left mark: the first source
    /// printed among the formulas that lead a right-to-left paragraph.
    mutating func opensRightToLeft(_ piece: Int) -> Bool {
        guard let paragraph = rightToLeftLead[piece], !opened.contains(paragraph) else { return false }
        opened.insert(paragraph)
        return true
    }
}

/// A display formula inside a printed quote or alert body (v1.15): the
/// `$$` block's rule at the body's printed width (`PrintableMathBlockView`;
/// v1.17: broken into lines when it does not fit at 0.7, as on screen —
/// `DisplayMathAttachment` — where 1.15/1.16 shrank it to 50 % and then
/// printed its source), centred, with the air the screen gives it as
/// paragraph spacing at print's size (1.17: the quote's paragraph
/// break, `PrintedQuoteLine.formula`); the LaTeX in monospace when nothing
/// would be drawn (the screen's test, `MathRendering.displayInText`).
struct PrintableQuotedFormula: View {
    let latex: String
    /// The export's colours: formula ink, the source's text colour.
    let palette: PrintPalette
    /// The body's printed width (`PrintableQuotedFormula.bodyWidth`).
    let maxWidth: CGFloat
    /// Its padding above and below (`PrintedQuoteLine.formula`: the
    /// window's air on paper, the body's `VStack` spacing of 4 counted).
    var topPadding: CGFloat
    var bottomPadding: CGFloat
    /// What it is printed on: an alert's tint; nil = the page
    /// (`PrintPalette.formulaPage`).
    var ground: NSColor? = nil

    /// A quote's (or alert's, level 0) body width in print: the column less
    /// the box's 2 × 12 padding — or, for a quote drawn as in the window
    /// (`boxed` false), the window's indent — and 3 + 8 per level bar, and
    /// less the printed indent of the list item that owns the block.
    static func bodyWidth(level: Int, listIndent: CGFloat = 0, boxed: Bool = true) -> CGFloat {
        let inset = boxed ? 24 : BlockLayout.Quote.printedLeadingInset(printedListIndent: listIndent)
        return PrintableMath.columnWidth - listIndent - inset - CGFloat(level) * 11
    }

    var body: some View {
        if palette.drawsDisplayFormula(latex, ground: ground) {
            // The screen's paragraph spacing around it, on paper.
            PrintableMathBlockView(latex: latex, palette: palette, column: maxWidth, ground: ground,
                                   topPadding: topPadding, bottomPadding: bottomPadding)
        } else {
            // The source, at most `FittingMathAttachment.maximumSourceLines`
            // lines, as on screen — with the screen's air.
            Text(latex)
                .font(.system(size: 12, design: .monospaced))
                .foregroundColor(palette.text)
                .lineLimit(FittingMathAttachment.maximumSourceLines)
                .padding(.top, topPadding)
                .padding(.bottom, bottomPadding)
        }
    }
}

/// Display math for print / PDF (see `PrintableMath`). Falls back to the
/// LaTeX source in monospace when SwiftMath cannot typeset it. Laid out and
/// placed by the screen's rule against the printed column
/// (`MathFormula.displayBlock`): scaled down to fit on one line, to 0.7 at
/// most; past that broken into lines drawn at 0.7, or shrunk to the column
/// when it cannot break; centred — never wider than the column, so never
/// drawn into the page margin and never cut.
struct PrintableMathBlockView: View {
    let latex: String
    /// As `PrintableQuotedFormula.palette`: the formula's ink, on the page.
    let palette: PrintPalette
    /// The printed column: the page's, or under a list item the item's
    /// (`PrintableBlockView` pads the block by the item's indent).
    var column: CGFloat = PrintableMath.columnWidth
    /// The `$$` block's size; a footnote's display formula is smaller, as
    /// on screen (`BlockTextConverter.displayFormulaSize`, v1.17).
    var fontSize: CGFloat = BlockLayout.Math.fontSize
    /// What it is printed on: an alert's tint (its colours are judged
    /// against it, `MathColorRule`); nil = the page (`PrintPalette.formulaPage`).
    var ground: NSColor? = nil
    /// The ink of the text it stands in (a note's, `FormulaTextInkAttribute`:
    /// the note's colour, as on screen); nil = the palette's formula ink.
    var ink: Color? = nil
    /// Right after another display formula in a footnote or a quote: one
    /// padding between them, as on screen (the caller's stack spacing taken
    /// into account).
    var topPadding: CGFloat = BlockLayout.Math.verticalPadding
    /// Below it: the `$$` block's air; a quote's formula passes its own
    /// (`PrintableQuotedFormula`).
    var bottomPadding: CGFloat = BlockLayout.Math.verticalPadding

    var body: some View {
        Group {
            if let block = palette.displayFormula(latex, fontSize: fontSize, ink: ink.map { palette.nsColor($0) },
                                                  ground: ground, column: column) {
                // Release's image of it as a placeholder, at its layout's scale
                // in its box, the formula drawn over it as outlines (`PrintedFormula`).
                PrintedFormula.display(block.layout, size: PrintedFormula.blockSize(block.layout, box: block.box),
                                       key: PrintedFormula.FormulaKey(
                                        latex: latex, size: fontSize,
                                        ink: ink.map { palette.nsColor($0) } ?? palette.mathText,
                                        ground: ground ?? palette.formulaPage, column: column))
                    .frame(width: column, height: block.box.height)
            } else {
                Text(latex)
                    .font(.system(size: 13, design: .monospaced))
                    .foregroundColor(ink ?? palette.text)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.top, topPadding)
        .padding(.bottom, bottomPadding)
    }
}

/// A printed text block with display formula lines — the footnote list
/// (v1.17): its runs of text lines hanging as in the window
/// (`PrintedTextBlock`), each display formula on a line of its own, centred
/// by the `$$` block's rule (`PrintableMathBlockView`) in its line's column
/// — a note's hanging column, as the window fits and centres it — at the
/// size the screen gives it (`PrintedFormulaTextBlock`,
/// `PrintedText.formulaPieces`). `Text` cannot hold a centred line, so the
/// block is a stack; a block without one prints as before.
struct PrintableTextWithFormulas: View {
    let attributed: AttributedString
    /// The export's colours (`ExportOptions.palette`): the text's, the
    /// formulas' ink and page.
    let palette: PrintPalette
    var column: CGFloat = PrintableMath.columnWidth

    var body: some View {
        PrintedFormulaTextBlock(attributed: attributed, column: column) {
            PrintableMath.text(from: $0, palette: palette, maxWidth: $1, column: $1)
        } formula: { formula, width in
            PrintableMathBlockView(latex: formula.latex, palette: palette, column: width, fontSize: formula.fontSize,
                                   ink: formula.ink,
                                   topPadding: formula.followsDisplay ? 0 : BlockLayout.Math.verticalPadding)
        }
        .foregroundColor(palette.text)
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
