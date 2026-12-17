import SwiftUI
import AppKit
import CoreText

// MARK: - Image rows (v1.15): a paragraph of pictures that wraps like words
//
// GitHub draws a paragraph made only of images (README badges one per line,
// `![a](x) ![b](y)`) as inline pictures: side by side, a space between them
// where the source has whitespace, wrapping onto the next line when the
// column is full, a `<br>` where the source has a hard line break, the
// pictures of a line sharing a baseline — here: bottom-aligned in the line
// (a line of pictures has no text whose descent would show the difference).
// `ImageRowView` (screen) and
// `PrintableImageRowView` (print/PDF) lay their pictures out with
// `ImageFlowLayout`; `BlockHeightMeasurer` sizes the row with the SAME line
// breaking (`BlockLayout.ImageRow.lines`), so a row whose picture sizes are
// known is measured exactly what it is drawn.
//
// Compiled into the app AND the test target (no view code beyond the Layout).

extension BlockLayout {
    enum ImageRow {
        /// Between two pictures the source separates with whitespace — a
        /// space of 14 pt body text — × zoom. None where they touch.
        static let spaceWidth: CGFloat = 4
        /// Between two lines of pictures, × zoom: GitHub's line box leaves
        /// about this much under a 20 px badge.
        static let lineSpacing: CGFloat = 4
        /// A picture whose size is not known yet — loading, failed, folder
        /// access denied — is a CHIP of its alt text at this height × zoom: a
        /// badge's height, so an offline README keeps its badge rows.
        static let placeholderSide: CGFloat = 20
        /// The chip's text, × zoom (system font, one line, truncated).
        static let chipFontSize: CGFloat = 11
        /// Text inset left and right, × zoom.
        static let chipHorizontalPadding: CGFloat = 6
        /// The slot before the text for the `photo` glyph (the single image
        /// placeholder's), or a small spinner while loading — one fixed size
        /// either way, so loading → failed never changes the chip. × zoom.
        static let chipGlyphSide: CGFloat = 12
        /// Between the glyph slot and the text, × zoom.
        static let chipGlyphSpacing: CGFloat = 3
        static let chipCornerRadius: CGFloat = 3
        /// The widest a chip gets, × zoom (never wider than the column).
        static let chipMaxWidth: CGFloat = 240

        /// What a chip shows: the alt text on one line, or "Image" without one.
        /// The view and the measurer both ask, per row: the word is looked up
        /// once per process.
        static func chipLabel(alt: String) -> String {
            let line = alt.split(whereSeparator: { $0.isNewline }).joined(separator: " ")
                .trimmingCharacters(in: .whitespaces)
            return line.isEmpty ? untitledChip : line
        }

        private static let untitledChip = L10n.tr("Image")

        static func chipFont(fontScale: CGFloat) -> NSFont {
            NSFont.systemFont(ofSize: chipFontSize * fontScale)
        }

        /// The chip's frame: its label's width (CoreText, thread-safe — the
        /// measurer runs off-main) plus the insets, the glyph slot and a 2 pt allowance for
        /// SwiftUI's own text width, capped; `placeholderSide` tall. The view
        /// FRAMES the chip with this, so the measurer's row is exact.
        static func chipSize(alt: String, fontScale: CGFloat, contentWidth: CGFloat) -> CGSize {
            let label = NSAttributedString(string: chipLabel(alt: alt),
                                           attributes: [.font: chipFont(fontScale: fontScale)])
            let line = CTLineCreateWithAttributedString(label)
            let text = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))
            let width = (text + 2).rounded(.up) + (2 * chipHorizontalPadding + chipGlyphSide + chipGlyphSpacing) * fontScale
            let cap = min(clampedWidth(contentWidth), chipMaxWidth * fontScale)
            return CGSize(width: min(width, cap), height: placeholderSide * fontScale)
        }

        /// One line of the row: the pictures in `range`, `height` the
        /// tallest of them.
        struct Line: Equatable {
            let range: Range<Int>
            let height: CGFloat
        }

        static func gap(before separator: RowImage.Separator, fontScale: CGFloat) -> CGFloat {
            separator == .space ? spaceWidth * fontScale : 0
        }

        /// Greedy line breaking, like words: a picture goes on the current
        /// line if it fits after the gap its separator asks for, else it
        /// starts the next one; a `.lineBreak` always starts one. A picture
        /// wider than the line gets a line of its own (pictures are capped
        /// at the column by `ImageBlock.pictureSize`, placeholders by the
        /// proposal, so that only happens below the cap's rounding).
        /// `gap`: what stands between two pictures whatever their separator
        /// says, but a `.lineBreak` (a captioned row's columns,
        /// `captionedColumnGap`); nil: the separator's (`gap(before:)`).
        static func lines(sizes: [CGSize], separators: [RowImage.Separator], width: CGFloat,
                          fontScale: CGFloat, gap fixedGap: CGFloat? = nil) -> [Line] {
            var lines: [Line] = []
            var start = 0
            var x: CGFloat = 0
            var height: CGFloat = 0
            for (index, size) in sizes.enumerated() {
                let separator = index < separators.count ? separators[index] : .space
                if index > start {
                    let next = x + (fixedGap ?? gap(before: separator, fontScale: fontScale)) + size.width
                    if separator == .lineBreak || next > width + 0.5 {
                        lines.append(Line(range: start..<index, height: height))
                        start = index
                        x = size.width
                        height = size.height
                        continue
                    }
                    x = next
                    height = max(height, size.height)
                } else {
                    x = size.width
                    height = size.height
                }
            }
            if start < sizes.count { lines.append(Line(range: start..<sizes.count, height: height)) }
            return lines
        }

        /// The pictures' height: every line's tallest picture plus
        /// `lineSpacing` between lines (no padding — the row's is
        /// `Document.imageOuterVerticalPadding`, as an image block's).
        static func height(of lines: [Line], fontScale: CGFloat) -> CGFloat {
            guard !lines.isEmpty else { return 0 }
            return lines.reduce(0) { $0 + $1.height } + CGFloat(lines.count - 1) * lineSpacing * fontScale
        }

        /// Where a line `lineWidth` wide starts in a row `width` wide lined
        /// up as `alignment` (#68 T5): 0 for natural, half the room left for
        /// centred, all of it for right. Never negative: a line wider than
        /// the row (the few frames of a live resize before the next measure)
        /// starts at the leading edge, as a natural one.
        static func lineOffset(lineWidth: CGFloat, in width: CGFloat,
                               alignment: MarkdownBlock.Alignment) -> CGFloat {
            let room = max(0, width - lineWidth)
            switch alignment {
            case .natural: return 0
            case .center: return room / 2
            case .right: return room
            }
        }

        /// The size a picture is drawn at in a row: its picture size
        /// (`ImageBlock.pictureSize` — natural size × zoom, or the HTML
        /// `width`, capped at the column: the single image's rule) once
        /// known, else its chip.
        static func itemSize(imageSize: CGSize?, htmlWidth: ImageWidth? = nil, alt: String, fontScale: CGFloat,
                             contentWidth: CGFloat) -> CGSize {
            guard let imageSize, imageSize.width > 0, imageSize.height > 0 else {
                return chipSize(alt: alt, fontScale: fontScale, contentWidth: contentWidth)
            }
            return ImageBlock.pictureSize(imageSize: imageSize, htmlWidth: htmlWidth, fontScale: fontScale,
                                          contentWidth: contentWidth)
        }

        /// The row as the measurer sizes it: the pictures it knows the size
        /// of (`imageSizes`, by url as written), chips for the rest, broken into lines at `contentWidth`, plus the row's
        /// vertical padding. Exact once every size is known; the row is
        /// `.reported`, so a picture that arrives (or fails) corrects it.
        /// `captions`: the pictures' captions as the window draws them
        /// (`captionStrings`), empty for a row without any — measured as
        /// `ImageFlowLayout` lays them out (`captionedColumns`).
        static func rowHeight(images: [RowImage], imageSizes: [NSString: CGSize], fontScale: CGFloat,
                              contentWidth: CGFloat, captions: [NSAttributedString?] = []) -> CGFloat {
            let sizes = images.map {
                itemSize(imageSize: imageSizes[$0.url as NSString], htmlWidth: $0.width, alt: $0.alt,
                         fontScale: fontScale, contentWidth: contentWidth)
            }
            if captions.contains(where: { $0 != nil }) {
                let columns = captionedColumns(sizes: sizes, captions: captions, fontScale: fontScale,
                                               contentWidth: contentWidth)
                let lines = captionedLines(columns, separators: images.map(\.separator),
                                           width: clampedWidth(contentWidth), fontScale: fontScale)
                return captionedHeight(of: lines, fontScale: fontScale) + 2 * Document.imageOuterVerticalPadding
            }
            let lines = lines(sizes: sizes, separators: images.map(\.separator),
                              width: clampedWidth(contentWidth), fontScale: fontScale)
            return height(of: lines, fontScale: fontScale) + 2 * Document.imageOuterVerticalPadding
        }

        // MARK: Captions under the pictures (1.18, O28)
        //
        // A README's table row of pictures with a row of captions under it
        // (`MarkdownBlockParser.captionRow`): each picture stands in a
        // COLUMN, its caption under it, wrapped to the column's width and
        // lined up in it as its cell said (centred by default). The columns
        // flow like the pictures of any row — side by side, wrapping onto
        // the next line when the column of the page is full — and a line's
        // pictures stand on one line at the bottom of its picture band, its
        // captions start on one line under it. A row without a caption is
        // laid out as it always was (none of this is asked).

        /// Picture to caption, × zoom: close enough that the caption reads
        /// as its picture's, a little more than a line's leading.
        static let captionSpacing: CGFloat = 6
        /// Between two columns side by side, × zoom: two centred captions
        /// never read as one line of text (a space's width is 4).
        static let captionedColumnGap: CGFloat = 16
        /// Between two lines of a captioned row that wrapped, × zoom: the
        /// pictures below are clearly not the captions' above (a picture
        /// row's lines are 4 apart).
        static let captionedLineSpacing: CGFloat = 20
        /// The narrowest a caption is wrapped to, × zoom. Under a picture
        /// narrower than this (a badge, an icon) the column widens to the
        /// caption's own width, up to this, so a caption of two or three
        /// words stays on one line and a long one wraps in whole words,
        /// never a word or a letter per line under a 20 pt picture: 120 pt
        /// holds about 16 characters of 14 pt body text. A picture wider
        /// than its caption keeps its width; the column is never wider than
        /// the page's.
        static let captionMinimumWidth: CGFloat = 120

        /// `captionSpacing` and `captionedLineSpacing` at `fontScale`, in
        /// whole points — measured and placed with the same value. The host
        /// puts a caption at a whole point, so a fractional gap (6 × 0.8 =
        /// 4.8) drew every wrapped line of a captioned row 0.2 pt lower
        /// than it was measured (207 pt drawn for 206.4 measured over three
        /// lines at zoom 0.8). Whole at 100 %: nothing changes there.
        static func captionGap(fontScale: CGFloat) -> CGFloat { (captionSpacing * fontScale).rounded() }
        static func captionedLineGap(fontScale: CGFloat) -> CGFloat { (captionedLineSpacing * fontScale).rounded() }

        /// A picture's column: the picture's width, or the caption's own
        /// (`unwrappedWidth`, rounded up plus a point so it is never wrapped
        /// by rounding) when that is wider — up to `captionMinimumWidth` —
        /// never wider than the page's column.
        static func columnWidth(picture: CGFloat, caption: CGFloat?, fontScale: CGFloat,
                                contentWidth: CGFloat) -> CGFloat {
            guard let caption else { return picture }
            let wanted = max(picture, min(caption.rounded(.up) + 1, captionMinimumWidth * fontScale))
            return min(wanted, max(picture, clampedWidth(contentWidth)))
        }

        /// One picture of a captioned row: its column's width, the picture's
        /// size, its caption's height at that width (0: no caption).
        struct Column: Equatable {
            let width: CGFloat
            let picture: CGSize
            let caption: CGFloat
        }

        /// One line of a captioned row: the columns in `range`, the band its
        /// pictures stand in (the tallest), its height with its captions.
        struct CaptionedLine: Equatable {
            let range: Range<Int>
            let pictureBand: CGFloat
            let height: CGFloat
        }

        /// The columns of pictures of `sizes` with `captions` (nil: none),
        /// each caption laid out as its text view lays it out
        /// (`BlockHeightMeasurer.unwrappedWidth`, `exactHeight`).
        static func captionedColumns(sizes: [CGSize], captions: [NSAttributedString?], fontScale: CGFloat,
                                     contentWidth: CGFloat) -> [Column] {
            sizes.enumerated().map { index, size in
                guard index < captions.count, let caption = captions[index] else {
                    return Column(width: size.width, picture: size, caption: 0)
                }
                let width = columnWidth(picture: size.width, caption: BlockHeightMeasurer.unwrappedWidth(text: caption),
                                        fontScale: fontScale, contentWidth: contentWidth)
                return Column(width: width, picture: size,
                              caption: BlockHeightMeasurer.exactHeight(text: caption, width: width))
            }
        }

        /// The columns broken into lines as pictures are (`lines`), the gap
        /// between two columns `captionedColumnGap`; each line's pictures
        /// bottom-aligned in its band, its captions `captionSpacing` under it.
        static func captionedLines(_ columns: [Column], separators: [RowImage.Separator], width: CGFloat,
                                   fontScale: CGFloat) -> [CaptionedLine] {
            let lines = lines(sizes: columns.map { CGSize(width: $0.width, height: 0) }, separators: separators,
                              width: width, fontScale: fontScale, gap: captionedColumnGap * fontScale)
            return lines.map { line in
                let band = line.range.map { columns[$0].picture.height }.max() ?? 0
                let caption = line.range.map { columns[$0].caption }.max() ?? 0
                return CaptionedLine(range: line.range, pictureBand: band,
                                     height: band + (caption > 0 ? captionGap(fontScale: fontScale) + caption : 0))
            }
        }

        /// A captioned row's height: its lines, `captionedLineSpacing` apart.
        static func captionedHeight(of lines: [CaptionedLine], fontScale: CGFloat) -> CGFloat {
            guard !lines.isEmpty else { return 0 }
            return lines.reduce(0) { $0 + $1.height } + CGFloat(lines.count - 1) * captionedLineGap(fontScale: fontScale)
        }

        /// A line of columns' width: the columns and the gaps between them.
        static func captionedLineWidth(_ line: CaptionedLine, columns: [Column], fontScale: CGFloat) -> CGFloat {
            line.range.reduce(CGFloat(0)) { $0 + columns[$1].width }
                + CGFloat(max(0, line.range.count - 1)) * captionedColumnGap * fontScale
        }

        /// The captions of a row as the window draws them: each picture's
        /// caption text through the text views' converter (no formula: the
        /// parser folds none), nil where a picture has none; empty for a row
        /// without any — the measurer and `ImageRowView` ask the same.
        static func captionStrings(_ images: [RowImage], theme: MarkdownTheme, fontScale: CGFloat) -> [NSAttributedString?] {
            guard images.contains(where: { $0.caption != nil }) else { return [] }
            return images.map { image in
                image.caption.map {
                    BlockTextConverter.makeNSAttributedString(from: $0.text, hasInlineMath: false, theme: theme,
                                                              fontScale: fontScale, math: .none)
                }
            }
        }
    }
}

// MARK: - Print sizes

/// An image's width in print/PDF (`PrintableImageView`, also each picture of
/// `PrintableImageRowView`): the D4 rule with the page column cap and no
/// zoom — an HTML `<img width>` wins over the image's own width, a picture
/// is never wider than itself. Here, not in MarkdownExport, so it is tested.
enum PrintImageLayout {
    /// Page column cap.
    static let maxWidth: CGFloat = 500
    static let maxHeight: CGFloat = 700

    /// `column`: the printed column the picture is in — the page's, or less
    /// under the list item that owns it (`MarkdownRenderer.printedListIndent`):
    /// the cap is never wider than the column, and a `width="50%"` is half
    /// of that cap, as on screen (`ImageBlock.displayWidth` of the block's
    /// column). The page's column is wider than `maxWidth`, so outside a
    /// list nothing changes.
    static func displayWidth(imageWidth: CGFloat, requested: ImageWidth?,
                             column: CGFloat = .greatestFiniteMagnitude) -> CGFloat {
        let cap = max(1, min(maxWidth, column))
        if let requested { return requested.displayWidth(cap: cap, fontScale: 1) }
        guard imageWidth > 0 else { return cap }
        return min(cap, imageWidth)
    }
}

// MARK: - Flow layout

/// Lays out an image row's pictures (one subview per `RowImage`, in order)
/// with `BlockLayout.ImageRow.lines`: left to right, wrapping at
/// `wrapWidth` (or the proposed width), each line's pictures bottom-aligned.
/// Every subview is offered that width and takes its own size.
///
/// On screen `wrapWidth` is the MEASURED `contentWidth` — the width the
/// measurer broke the lines at and the pictures are sized for — not the live
/// cell width: during a live resize the cell is wider or narrower for a few
/// frames until the next measure lands, and wrapping at it would rewrap and
/// report a new row height on every frame. Print passes nil (the page).
///
/// `alignment` (#68 T5 / T6: `MarkdownBlock.drawnAlignment`) places each
/// line at that side of the bounds — centred or at the right edge, a wrapped
/// second line too — and changes nothing else: the lines break, size and
/// stack exactly as for a natural row, so the measured height holds at every
/// alignment and a natural row is placed as it always was.
///
/// `captions` (1.18, O28): a row whose pictures have captions has TWO
/// subviews per picture, in order — the picture, then its caption (an empty
/// view where it has none), so VoiceOver reads each picture and then its
/// caption — laid out in columns (`BlockLayout.ImageRow.captionedLines`):
/// the picture centred in its column, bottom-aligned in its line's band, the
/// caption under it, as wide as the column. On screen the captions' metrics
/// are the measurer's own functions over the strings their text views show
/// (`.measured`), each caption PLACED at that size — measured is drawn by
/// construction; print asks its `Text` subviews (`.asked`).
struct ImageFlowLayout: Layout {
    let separators: [RowImage.Separator]
    let fontScale: CGFloat
    var wrapWidth: CGFloat? = nil
    var alignment: MarkdownBlock.Alignment = .natural
    var captions: Captions? = nil

    /// How a captioned row knows its captions' sizes.
    enum Captions {
        /// The window: per picture the string its caption's text view shows
        /// (`BlockLayout.ImageRow.captionStrings`), nil where it has none.
        case measured([NSAttributedString?])
        /// Print: per picture whether it has a caption; its subview is asked
        /// its width unconstrained and its height at its column's width.
        case asked([Bool])

        var count: Int {
            switch self {
            case .measured(let strings): return strings.count
            case .asked(let flags): return flags.count
            }
        }
    }

    /// The captions' unwrapped widths and their heights per width — TextKit
    /// layouts, kept while the strings are the same ones (`===`).
    final class Cache {
        fileprivate var strings: [NSAttributedString?] = []
        fileprivate var unwrapped: [CGFloat?] = []
        fileprivate var heights: [Int: [CGFloat: CGFloat]] = [:]
    }

    func makeCache(subviews: Subviews) -> Cache { Cache() }

    private func arrangement(width proposed: CGFloat, subviews: Subviews)
        -> (sizes: [CGSize], lines: [BlockLayout.ImageRow.Line]) {
        let width = wrapWidth ?? proposed
        let offer = ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
        let sizes = subviews.map { $0.sizeThatFits(offer) }
        let lines = BlockLayout.ImageRow.lines(sizes: sizes, separators: separators, width: width,
                                               fontScale: fontScale)
        return (sizes, lines)
    }

    /// The columns and lines of a captioned row `proposed` wide (the
    /// measured `wrapWidth` on screen): pictures asked as in `arrangement`,
    /// captions as `captions` says.
    private func columns(width proposed: CGFloat, subviews: Subviews, captions: Captions, cache: Cache)
        -> (columns: [BlockLayout.ImageRow.Column], lines: [BlockLayout.ImageRow.CaptionedLine]) {
        typealias Row = BlockLayout.ImageRow
        let width = wrapWidth ?? proposed
        let offer = ProposedViewSize(width: width.isFinite ? width : nil, height: nil)
        let count = min(captions.count, subviews.count / 2)
        if case .measured(let strings) = captions,
           strings.count != cache.strings.count || zip(strings, cache.strings).contains(where: { $0 !== $1 }) {
            cache.strings = strings
            cache.unwrapped = strings.map { $0.map(BlockHeightMeasurer.unwrappedWidth(text:)) }
            cache.heights = [:]
        }
        let column = width.isFinite ? width : .greatestFiniteMagnitude
        let columns: [Row.Column] = (0..<count).map { index in
            let picture = subviews[2 * index].sizeThatFits(offer)
            let caption = subviews[2 * index + 1]
            switch captions {
            case .measured(let strings):
                guard let string = strings[index], let unwrapped = cache.unwrapped[index] else {
                    return Row.Column(width: picture.width, picture: picture, caption: 0)
                }
                let wide = Row.columnWidth(picture: picture.width, caption: unwrapped, fontScale: fontScale,
                                           contentWidth: column)
                if let known = cache.heights[index]?[wide] {
                    return Row.Column(width: wide, picture: picture, caption: known)
                }
                let height = BlockHeightMeasurer.exactHeight(text: string, width: wide)
                cache.heights[index, default: [:]][wide] = height
                return Row.Column(width: wide, picture: picture, caption: height)
            case .asked(let flags):
                guard flags[index] else { return Row.Column(width: picture.width, picture: picture, caption: 0) }
                let wide = Row.columnWidth(picture: picture.width, caption: caption.sizeThatFits(.unspecified).width,
                                           fontScale: fontScale, contentWidth: column)
                let height = caption.sizeThatFits(ProposedViewSize(width: wide, height: nil)).height
                return Row.Column(width: wide, picture: picture, caption: height)
            }
        }
        let lines = Row.captionedLines(columns, separators: Array(separators.prefix(count)), width: width,
                                       fontScale: fontScale)
        return (columns, lines)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) -> CGSize {
        let width = proposal.width ?? .infinity
        if let captions {
            let (columns, lines) = columns(width: width, subviews: subviews, captions: captions, cache: cache)
            let height = BlockLayout.ImageRow.captionedHeight(of: lines, fontScale: fontScale)
            if width.isFinite { return CGSize(width: width, height: height) }
            let widest = lines.map {
                BlockLayout.ImageRow.captionedLineWidth($0, columns: columns, fontScale: fontScale)
            }.max() ?? 0
            return CGSize(width: widest, height: height)
        }
        let (sizes, lines) = arrangement(width: width, subviews: subviews)
        let height = BlockLayout.ImageRow.height(of: lines, fontScale: fontScale)
        if width.isFinite { return CGSize(width: width, height: height) }
        // Unconstrained (an ideal-size query): the widest line.
        let widest = lines.map { lineWidth($0, sizes: sizes) }.max() ?? 0
        return CGSize(width: widest, height: height)
    }

    /// A line's width: its pictures and the gaps between them.
    private func lineWidth(_ line: BlockLayout.ImageRow.Line, sizes: [CGSize]) -> CGFloat {
        line.range.reduce(CGFloat(0)) { x, index in
            x + (index > line.range.lowerBound
                 ? BlockLayout.ImageRow.gap(before: separators[safe: index], fontScale: fontScale) : 0)
                + sizes[index].width
        }
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout Cache) {
        if let captions {
            placeColumns(in: bounds, subviews: subviews, captions: captions, cache: cache)
            return
        }
        let (sizes, lines) = arrangement(width: bounds.width, subviews: subviews)
        var y = bounds.minY
        for line in lines {
            var x = bounds.minX
            if alignment != .natural {
                x += BlockLayout.ImageRow.lineOffset(lineWidth: lineWidth(line, sizes: sizes),
                                                     in: bounds.width, alignment: alignment)
            }
            for index in line.range {
                if index > line.range.lowerBound {
                    x += BlockLayout.ImageRow.gap(before: separators[safe: index], fontScale: fontScale)
                }
                let size = sizes[index]
                subviews[index].place(at: CGPoint(x: x, y: y + line.height - size.height), anchor: .topLeading,
                                      proposal: ProposedViewSize(size))
                x += size.width
            }
            y += line.height + BlockLayout.ImageRow.lineSpacing * fontScale
        }
    }

    /// A captioned row's columns placed: each line at its side of the
    /// bounds, each picture centred in its column at the bottom of the
    /// line's band, its caption under it at the column's width and the
    /// height it was measured at.
    private func placeColumns(in bounds: CGRect, subviews: Subviews, captions: Captions, cache: Cache) {
        typealias Row = BlockLayout.ImageRow
        let (columns, lines) = columns(width: bounds.width, subviews: subviews, captions: captions, cache: cache)
        let gap = Row.captionedColumnGap * fontScale
        var y = bounds.minY
        for line in lines {
            var x = bounds.minX
            if alignment != .natural {
                x += Row.lineOffset(lineWidth: Row.captionedLineWidth(line, columns: columns, fontScale: fontScale),
                                    in: bounds.width, alignment: alignment)
            }
            for index in line.range {
                if index > line.range.lowerBound { x += gap }
                let column = columns[index]
                subviews[2 * index].place(
                    at: CGPoint(x: x + (column.width - column.picture.width) / 2,
                                y: y + line.pictureBand - column.picture.height),
                    anchor: .topLeading, proposal: ProposedViewSize(column.picture))
                subviews[2 * index + 1].place(
                    at: CGPoint(x: x, y: y + line.pictureBand + Row.captionGap(fontScale: fontScale)),
                    anchor: .topLeading, proposal: ProposedViewSize(width: column.width, height: column.caption))
                x += column.width
            }
            y += line.height + Row.captionedLineGap(fontScale: fontScale)
        }
        // A subview past the row's pictures (none is made) is out of sight.
        for index in (2 * columns.count)..<subviews.count {
            subviews[index].place(at: CGPoint(x: bounds.minX, y: bounds.minY), anchor: .topLeading, proposal: .zero)
        }
    }
}

private extension Array where Element == RowImage.Separator {
    /// A missing separator (more subviews than separators) reads as a space.
    subscript(safe index: Int) -> RowImage.Separator { index < count ? self[index] : .space }
}
