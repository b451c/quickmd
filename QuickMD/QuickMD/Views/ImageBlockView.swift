import SwiftUI
import AppKit

// MARK: - Image Block View

/// Renders a markdown image from any source `ImageSource` understands:
/// - Remote URLs (http://, https://)
/// - Local absolute paths (/path/to/image.png) and file:// URLs
/// - Relative paths (./images/photo.png) - resolved relative to document location
/// - Inline `data:image/...` URLs (#32)
///
/// Every source goes through `ImageLoader`: decoded off the main thread,
/// downsampled to max 1200 px, and cached, so a row re-created by cell reuse
/// starts from the cached bitmap at its real height.
///
/// The picture itself is a `PictureView` (shared with the pictures of an
/// image row, `ImageRowView`); this view adds the alt-text caption under it.
struct ImageBlockView: View {
    let url: String
    let alt: String
    /// HTML `<img width>` (nil for Markdown images) — see `ImageWidth`.
    let width: ImageWidth?
    /// The picture is a link (`[![alt](img)](url)`): a click follows it.
    let link: URL?
    let theme: MarkdownTheme
    let documentURL: URL?
    let fontScale: CGFloat
    let contentWidth: CGFloat
    /// Where the image's size goes once it is known, so every later measure
    /// computes this row instead of starting it at the loading view.
    let heightCache: BlockHeightCache?
    var onEnlarge: (GraphicPreview) -> Void = { _ in }
    /// `MarkdownView.handleLinkActivation` — the text links' handler.
    var onLink: (URL) -> Void = { _ in }
    /// How the picture and its caption are lined up in the column
    /// (`MarkdownBlock.drawnAlignment`, #68 T5).
    let alignment: MarkdownBlock.Alignment

    init(url: String, alt: String, width: ImageWidth? = nil, link: URL? = nil, theme: MarkdownTheme,
         documentURL: URL?, fontScale: CGFloat, contentWidth: CGFloat, heightCache: BlockHeightCache? = nil,
         alignment: MarkdownBlock.Alignment = .natural,
         onEnlarge: @escaping (GraphicPreview) -> Void = { _ in }, onLink: @escaping (URL) -> Void = { _ in }) {
        self.url = url
        self.alt = alt
        self.width = width
        self.link = link
        self.theme = theme
        self.documentURL = documentURL
        self.fontScale = fontScale
        self.contentWidth = contentWidth
        self.heightCache = heightCache
        self.alignment = alignment
        self.onEnlarge = onEnlarge
        self.onLink = onLink
    }

    // A two-view TUPLE on purpose (picture, caption): the row's stack puts
    // `ImageBlock.captionSpacing` between them and pads each — the geometry
    // `ImageBlock.rowHeight` measures. Lined up (`alignment`), EACH is put
    // in the column's width at that side — the same two views, the same
    // heights, so the row measures as it always did; what belongs to the
    // picture (its placeholder, its link and enlarge areas, the hover
    // button in its corner) moves with it, being inside it.
    var body: some View {
        PictureView(url: url, alt: alt, width: width, link: link, theme: theme, documentURL: documentURL,
                    fontScale: fontScale, contentWidth: contentWidth, heightCache: heightCache,
                    style: .block, alignment: alignment, onEnlarge: onEnlarge, onLink: onLink)
            .alignedInColumn(alignment)

        if !alt.isEmpty {
            ImageCaption(alt: alt, color: theme.secondaryTextColor, fontScale: fontScale,
                         contentWidth: contentWidth, alignment: alignment)
                .alignedInColumn(alignment)
        }
    }
}

extension View {
    /// This view at `alignment`'s side of the column it is offered
    /// (#68 T5): natural = the view itself, exactly as before (no frame
    /// added); centred or right = in a frame as wide as the offer, the view
    /// offered that same width (so it wraps and sizes as before) and placed
    /// at that side. A frame takes no clicks: only the view does.
    @ViewBuilder
    func alignedInColumn(_ alignment: MarkdownBlock.Alignment) -> some View {
        if alignment == .natural {
            self
        } else {
            frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment.horizontal, vertical: .center))
        }
    }
}

// MARK: - Image Row View (v1.15)

/// A paragraph made only of images (`MarkdownBlock.BlockContent.imageRow`):
/// its pictures side by side, wrapping like words (`ImageFlowLayout`), each
/// at the single image's size rule, without captions (GitHub draws none;
/// the alt is the accessibility label and the copy text). Each picture
/// loads, fails and is clicked on its own; until it shows, it is a chip of
/// its alt text at badge height (`BlockLayout.ImageRow.chipSize`). Lines
/// break at the measured `contentWidth` (see `ImageFlowLayout`).
///
/// A README's table row of pictures may carry captions (1.18, O28:
/// `RowImage.caption`): each is drawn under its own picture by `caption` —
/// the window's text view, which this file does not know (the tests compile
/// it without the views) — at the size `ImageFlowLayout` measured it, with
/// its part of the row's search highlights.
struct ImageRowView<Caption: View>: View {
    let images: [RowImage]
    let theme: MarkdownTheme
    let documentURL: URL?
    let fontScale: CGFloat
    let contentWidth: CGFloat
    let heightCache: BlockHeightCache?
    /// How each line of pictures is lined up in the column
    /// (`MarkdownBlock.drawnAlignment`, #68 T5): the row breaks where it
    /// always did, its lines are placed at that side (`ImageFlowLayout`).
    var alignment: MarkdownBlock.Alignment = .natural
    var onEnlarge: (GraphicPreview) -> Void = { _ in }
    var onLink: (URL) -> Void = { _ in }
    /// The row's block and the parse it belongs to: the captions' strings
    /// are converted once per parse (`TextBlockView.cacheKey`'s rule — a
    /// new parse brings new captions for every theme, zoom and spacing).
    var blockId: String = ""
    var contentVersion: Int = 0
    /// Find's term and the row's focused match (`DocumentSearch`: the
    /// row's matches are its captions', in reading order).
    var searchTerm: String = ""
    var focusedOccurrence: Int? = nil
    /// Caption `index`'s view for its string and the focused match among
    /// its own highlights.
    let caption: (_ index: Int, _ text: NSAttributedString, _ focusedOccurrence: Int?) -> Caption

    @State private var cachedCaptions: [NSAttributedString?] = []
    @State private var cachedKey = ""

    private var cacheKey: String { "\(contentVersion)|\(blockId)" }

    var body: some View {
        let captions = cacheKey == cachedKey && cachedCaptions.count == images.count
            ? cachedCaptions
            : BlockLayout.ImageRow.captionStrings(images, theme: theme, fontScale: fontScale)
        let focus = captions.isEmpty ? [] : Self.focusedOccurrences(in: captions, term: searchTerm,
                                                                     focused: focusedOccurrence)
        ImageFlowLayout(separators: images.map(\.separator), fontScale: fontScale, wrapWidth: contentWidth,
                        alignment: alignment, captions: captions.isEmpty ? nil : .measured(captions)) {
            ForEach(images.indices, id: \.self) { index in
                let image = images[index]
                PictureView(url: image.url, alt: image.alt, width: image.width, link: image.link, theme: theme,
                            documentURL: documentURL, fontScale: fontScale, contentWidth: contentWidth,
                            heightCache: heightCache, style: .inline, onEnlarge: onEnlarge, onLink: onLink)
                if !captions.isEmpty {
                    if let text = captions[index] {
                        caption(index, text, focus[index])
                    } else {
                        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
                    }
                }
            }
        }
        .task(id: cacheKey) {
            guard !captions.isEmpty else { return }
            cachedCaptions = captions
            cachedKey = cacheKey
        }
    }

    /// Each caption's focused match: the row's `focused`-th match, counted
    /// over the captions in order with the matcher their highlights use
    /// (`searchMatchRanges`), is the n-th of exactly one caption.
    static func focusedOccurrences(in captions: [NSAttributedString?], term: String, focused: Int?) -> [Int?] {
        guard var remaining = focused, !term.isEmpty else { return Array(repeating: nil, count: captions.count) }
        return captions.map { caption in
            guard remaining >= 0, let caption else { return nil }
            let count = searchMatchRanges(in: caption, term: term).count
            defer { remaining -= count }
            return remaining < count ? remaining : nil
        }
    }
}

/// A text view that remembers Find's term and the focused occurrence it was
/// last highlighted with (`SelfSizingTextView`: every text kind's view,
/// a caption's too).
protocol SearchFocusHolding: NSTextView {
    var lastSearchTerm: String { get }
    var lastFocusedOccurrence: Int? { get }
}

/// Where Find's focused match is drawn in a row of pictures with captions
/// (1.18, O28): a caption joins no selection (`RowCaptionView`), so no
/// text view is registered for its row and the list cannot ask the row's
/// view (`displayedTextView`); ⌘G into a row taller than the window then
/// centred the row's middle and could leave the match off screen. The
/// caption holding the row's focused match is the one whose view was last
/// highlighted with a focused occurrence of the current term
/// (`ImageRowView.focusedOccurrences` gives one to that caption alone).
enum RowCaptionMatch {
    /// The middle, in `target`'s coordinates, of the focused match of
    /// `term` among the caption views under `row` (the row's cell); nil
    /// when no caption there holds it (not built yet, another term). The
    /// row is laid out first: ⌘G replaces the row's root view in the same
    /// turn it asks (`refreshMaterializedRootViews`, then `scroll(to:)`),
    /// and its captions take the new focused occurrence only when laid out
    /// — until then the PREVIOUS match's caption still holds one, and the
    /// jump would centre that match (rev-join F4).
    static func midY(in row: NSView, term: String, to target: NSView) -> CGFloat? {
        guard !term.isEmpty else { return nil }
        row.layoutSubtreeIfNeeded()
        guard let caption = focusedCaption(in: row, term: term),
              let occurrence = caption.lastFocusedOccurrence,
              let rect = caption.searchMatchRect(term: term, occurrence: occurrence) else { return nil }
        return caption.convert(rect, to: target).midY
    }

    /// Depth first: the first caption view highlighted with a focused
    /// occurrence of `term`.
    static func focusedCaption(in view: NSView, term: String) -> (any SearchFocusHolding)? {
        if let textView = view as? any SearchFocusHolding, textView.lastFocusedOccurrence != nil,
           textView.lastSearchTerm == term {
            return textView
        }
        for subview in view.subviews {
            if let found = focusedCaption(in: subview, term: term) { return found }
        }
        return nil
    }
}

// MARK: - Picture

/// One picture — loading, failed, access denied or shown — of an image
/// block or of an image row. A plain picture is a button that opens the
/// window-filling preview (PR #29). A LINKED picture is a link IN EVERY
/// STATE (a badge that cannot load is still the link it was as a 1.14
/// placeholder): a click follows it through the text links' handler, the
/// pointer is a pointing hand, the help tag is the destination; once shown,
/// the preview stays one hover away — the zoom button the diagrams have,
/// on a picture big enough to carry it (`ImageBlock.enlargeButtonMinimumSide`;
/// a badge is not worth previewing).
struct PictureView: View {
    /// `.block`: an image block (the 100 pt loading view while the size is
    /// unknown, the error card, the folder-access card). `.inline`: a
    /// picture of an image row (a chip of its alt text instead of all three,
    /// `ImageRow.chipSize`).
    enum Style { case block, inline }

    let url: String
    let alt: String
    let width: ImageWidth?
    let link: URL?
    let theme: MarkdownTheme
    let documentURL: URL?
    let fontScale: CGFloat
    let contentWidth: CGFloat
    let heightCache: BlockHeightCache?
    let style: Style
    /// The block's alignment (`ImageBlockView`): the folder-access card,
    /// as wide as the picture's cap, keeps its content at that side.
    let alignment: MarkdownBlock.Alignment
    let onEnlarge: (GraphicPreview) -> Void
    let onLink: (URL) -> Void

    /// Display width cap and the pre-load placeholder height — see
    /// `BlockLayout.ImageBlock` (shared with `BlockHeightMeasurer`, which starts
    /// an image row at the placeholder height).
    typealias Metrics = BlockLayout.ImageBlock

    /// `url` resolved once per init. Pure (no I/O): for a `data:` URL it only
    /// reads the header up to the first comma.
    private let source: ImageSource?

    @State private var image: NSImage?
    @State private var failure: ImageLoadFailure?
    /// The existing file the user declined folder access for (sandbox prompt).
    @State private var accessDeniedURL: URL?
    /// The pointer is on a linked picture (`.documentHover`): shows its
    /// enlarge button.
    @State private var isHovered = false

    /// What the picture's ONE load task does next. Every load — the first,
    /// a look again after a reload, a retry after a folder grant, the Grant
    /// button — runs in the `.task(id: LoadKey)`, never in an unstructured
    /// `Task`: SwiftUI cancels that task when the url changes or the row goes
    /// away, and a cancelled load applies nothing. Why: the table keeps this
    /// view's state when a cell shows another picture under the same block id
    /// (`image-N` after a block was inserted above), and a look started for
    /// the old picture used to land in the new one — its picture and its
    /// height under the other picture's caption (rev-b3 finding 1).
    struct LoadRequest: Equatable {
        enum Kind: Equatable {
            /// `loadImage()`: the first load, or again after a folder grant.
            case load
            /// `lookAgain`: the window re-read its document.
            case lookAgain
            /// The Grant button / menu item: asks even after a decline.
            case explicitAccess
        }

        var serial = 0
        var kind = Kind.load
        /// When it was asked for (`ImageLoader.now()`): a look again shares a
        /// decode that began after it (`ImageLoader.load(requestedAt:)`).
        var requestedAt: UInt64 = 0
    }

    private struct LoadKey: Equatable {
        let url: String
        let request: LoadRequest
    }

    @State private var request = LoadRequest()
    /// The request the task took up last, and for which url: a request is
    /// taken up once (the same key again, a row that re-appears, loads), and
    /// never for another picture (a url that changed loads).
    @State private var takenSerial = 0
    @State private var takenURL: String?
    /// The request whose run ended last, not cancelled (`isAnsweringGrantClick`).
    @State private var endedSerial = 0
    /// A reload asked for a look while a Grant click was answered: asked
    /// once that click's run ends (`runLoad`), never dropped.
    @State private var lookHeardWhileAnswering = false

    init(url: String, alt: String, width: ImageWidth?, link: URL?, theme: MarkdownTheme, documentURL: URL?,
         fontScale: CGFloat, contentWidth: CGFloat, heightCache: BlockHeightCache?, style: Style,
         alignment: MarkdownBlock.Alignment = .natural,
         onEnlarge: @escaping (GraphicPreview) -> Void, onLink: @escaping (URL) -> Void) {
        self.url = url
        self.alt = alt
        self.width = width
        self.link = link
        self.theme = theme
        self.documentURL = documentURL
        self.fontScale = fontScale
        self.contentWidth = contentWidth
        self.heightCache = heightCache
        self.style = style
        self.alignment = alignment
        self.onEnlarge = onEnlarge
        self.onLink = onLink
        let source = ImageSource.resolve(url, documentURL: documentURL)
        self.source = source
        // Seed from the cache (precedent: `MermaidBlockView` seeding from
        // `MermaidSnapshotStore`). NSTableView cell reuse re-creates this view
        // and resets `@State`; without the seed every scroll-back would show
        // the 100 pt placeholder, report it, then jump to the real height.
        let cached = source.flatMap {
            ImageLoader.cachedImage(for: url, source: $0, maxPixel: ImageLoader.displayMaxPixel)
        }
        _image = State(initialValue: cached)
        if let cached { heightCache?.setImageSize(cached.size, for: url) }
        // Same reasoning for failures known without I/O (a non-image or
        // oversized `data:` URL, a recorded data:/remote failure): the row
        // starts at the error view instead of the 100 pt spinner, so it reports
        // one height, once.
        _failure = State(initialValue: cached == nil
                         ? source.flatMap { ImageLoader.knownFailure(for: url, source: $0) }
                         : nil)
    }

    var body: some View {
        Group {
            if let image {
                if let link {
                    linkButton(image, link: link)
                } else {
                    graphicButton(image)
                }
            } else if let link {
                linkedPlaceholder(link)
            } else {
                placeholder
            }
        }
        .task(id: LoadKey(url: url, request: request)) { [request] in
            await runLoad(request)
        }
        // A folder was granted (here, another picture, another window):
        // a picture denied under it loads now, without another click.
        .onReceive(NotificationCenter.default.publisher(for: SandboxAccessManager.folderAccessGranted)) { note in
            guard let deniedURL = accessDeniedURL, let folder = note.object as? URL,
                  FolderAccessBroker.covers(FolderAccessBroker.canonicalPath(folder),
                                            FolderAccessBroker.canonicalPath(deniedURL)) else { return }
            ask(.load)
        }
        // This window re-read its document (watcher, package swap, ⌘R): a
        // local picture looks again — the cell and its `.task(id:)` outlive
        // the reload (`ImageLoader.picturesMayHaveChanged`). A row waiting on
        // its Grant card stays as it is: the grant reloads it. A Grant click
        // not yet answered is never replaced by a look (the click would be
        // lost: the look never asks, so a declined folder stayed unasked);
        // the look waits for the click's run instead (its retry may have
        // read the picture before the reload), never dropped (rev-b5
        // finding 2).
        .onReceive(NotificationCenter.default.publisher(for: ImageLoader.picturesMayHaveChanged)) { note in
            guard ImageLoader.isBaseFolder(note.object, of: documentURL),
                  case .file? = source, accessDeniedURL == nil else { return }
            if isAnsweringGrantClick {
                lookHeardWhileAnswering = true
                return
            }
            ask(.lookAgain)
        }
        #if DEBUG
        // Tests only: the Grant card's click (`retryWithAccess`, the button's
        // own action). A hosted SwiftUI button has no accessibility node to
        // press until an assistive app asks for one.
        .onReceive(NotificationCenter.default.publisher(for: Self.pressGrantForTesting)) { _ in
            if accessDeniedURL != nil { retryWithAccess() }
        }
        #endif
    }

    /// The Grant button's request is pending (not taken up yet) or running
    /// (its load or its panel not done): until it ends, a look again would
    /// cancel it, so a look heard meanwhile waits for it
    /// (`lookHeardWhileAnswering`).
    private var isAnsweringGrantClick: Bool {
        request.kind == .explicitAccess && endedSerial != request.serial
    }

    /// Hands the load task a new request (`LoadRequest`).
    private func ask(_ kind: LoadRequest.Kind) {
        request = LoadRequest(serial: request.serial &+ 1, kind: kind, requestedAt: ImageLoader.now())
    }

    #if DEBUG
    /// Tests only: hears every run of the load task end — the url it ran
    /// for, whether SwiftUI had cancelled it (its result applied nowhere),
    /// the picture this view shows after it and the file its Grant card
    /// names, if it shows one (`PictureViewTests`; a test awaits this
    /// instead of sleeping, constraint 28).
    @MainActor static var loadDidEndForTesting: ((_ url: String, _ wasCancelled: Bool, _ shown: NSImage?,
                                                  _ grantCardFile: URL?) -> Void)?

    /// Tests only: the folder-access broker pictures ask, as in the sandbox
    /// (the test host is not sandboxed, so no unreadable picture would ever
    /// reach the access path); its environment counts the panels.
    @MainActor static var folderAccessForTesting: FolderAccessBroker?

    /// Tests only: posted, a row showing its Grant card is clicked.
    static let pressGrantForTesting = Notification.Name("QuickMD.PictureView.pressGrantForTesting")
    #endif

    /// Whether an unreadable picture is the sandbox's doing (a folder grant
    /// helps) rather than a POSIX permission (`folderAccessFile`).
    @MainActor
    private var isSandboxed: Bool {
        #if DEBUG
        if Self.folderAccessForTesting != nil { return true }
        #endif
        return SandboxAccessManager.isSandboxed
    }

    /// The load task's body (`LoadRequest`). Cancelled before it ran (the key
    /// moved on at once): nothing. The request is the one of this task's key
    /// (captured with it), taken up only for the url it was made for.
    @MainActor
    private func runLoad(_ request: LoadRequest) async {
        if !Task.isCancelled {
            let kind = takenURL == url && takenSerial != request.serial ? request.kind : .load
            if takenURL != url { takenURL = url }
            if takenSerial != request.serial { takenSerial = request.serial }
            switch kind {
            case .load: await loadImage()
            case .lookAgain: await lookAgain(requestedAt: request.requestedAt)
            case .explicitAccess: await loadImage(explicitAccess: true)
            }
            if !Task.isCancelled, endedSerial != request.serial { endedSerial = request.serial }
            // A look a reload asked for while this run answered a Grant
            // click: now (a run that ends with the Grant card skips it, as
            // a look on the card does; a cancelled run leaves it to the run
            // that replaces it).
            if !Task.isCancelled, lookHeardWhileAnswering {
                lookHeardWhileAnswering = false
                if accessDeniedURL == nil { ask(.lookAgain) }
            }
        }
        #if DEBUG
        Self.loadDidEndForTesting?(url, Task.isCancelled, image, accessDeniedURL)
        #endif
    }

    /// What stands in for the picture until it shows (or for good).
    @ViewBuilder
    private var placeholder: some View {
        if let accessDeniedURL {
            if style == .inline {
                // Unlinked: the chip asks for the folder, as the card's button does.
                if link == nil {
                    Button {
                        retryWithAccess()
                    } label: {
                        chip
                    }
                    .buttonStyle(.plain)
                    .help("Can\u{2019}t load \u{201C}\(accessDeniedURL.lastPathComponent)\u{201D} \u{2014} click to grant folder access")
                } else {
                    chip
                }
            } else {
                accessDeniedView(for: accessDeniedURL)
            }
        } else if source == nil || failure != nil {
            if style == .inline { chip } else { imageErrorView }
        } else if let known = heightCache?.imageSize(for: url) {
            // Loading an image whose size this document already knows
            // (the bitmap was evicted from `ImageLoader`'s cache): hold
            // the picture's place, which is the row the measurer computed.
            let size = pictureSize(for: known)
            ProgressView()
                .frame(width: size.width, height: size.height)
        } else if style == .inline {
            chip
        } else {
            ProgressView()
                .frame(height: Metrics.placeholderHeight)
        }
    }

    /// A row picture that is not showing (loading, failed, folder access
    /// denied): its alt text in a badge-height chip, framed with exactly the
    /// size the measurer used (`BlockLayout.ImageRow.chipSize`).
    private var chip: some View {
        typealias Row = BlockLayout.ImageRow
        let size = Row.chipSize(alt: alt, fontScale: fontScale, contentWidth: contentWidth)
        let glyph = Row.chipGlyphSide * fontScale
        let isLoading = image == nil && accessDeniedURL == nil && source != nil && failure == nil
        return HStack(spacing: Row.chipGlyphSpacing * fontScale) {
            Group {
                if isLoading {
                    // A small control spinner (16 pt) scaled into the slot:
                    // the slot, not the spinner, is the layout.
                    ProgressView()
                        .controlSize(.small)
                        .scaleEffect(glyph / 16)
                } else {
                    Image(systemName: "photo")
                        .font(.system(size: Row.chipFontSize * fontScale))
                }
            }
            .frame(width: glyph, height: glyph)
            Text(Row.chipLabel(alt: alt))
                .font(.system(size: Row.chipFontSize * fontScale))
                .lineLimit(1)
                .truncationMode(.tail)
        }
            .foregroundColor(theme.secondaryTextColor)
            .padding(.horizontal, Row.chipHorizontalPadding * fontScale)
            .frame(width: size.width, height: size.height, alignment: .leading)
            .background(theme.codeBackgroundColor)
            .clipShape(RoundedRectangle(cornerRadius: Row.chipCornerRadius * fontScale))
    }

    /// A linked picture that is not showing is still its link: the same
    /// click path, help tag, cursor and role as the picture. Behind a denied
    /// folder (sandbox) the click follows the link, so the folder is offered
    /// in the context menu ("Grant Folder Access…"); the block's card keeps
    /// its Grant button BESIDE the linked part, never under the link's
    /// cursor area or help tag.
    @ViewBuilder
    private func linkedPlaceholder(_ link: URL) -> some View {
        if let accessDeniedURL, style == .block {
            accessDeniedView(for: accessDeniedURL, link: link)
                .contextMenu { grantAccessMenuItem }
        } else if accessDeniedURL != nil {
            linkButton(around: chip, link: link)
                .contextMenu { grantAccessMenuItem }
        } else {
            linkButton(around: placeholder, link: link)
        }
    }

    private func linkButton<Label: View>(around label: Label, link: URL) -> some View {
        Button {
            onLink(link)
        } label: {
            label.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .linkRole(link, alt: alt)
    }

    private var grantAccessMenuItem: some View {
        Button("Grant Folder Access\u{2026}") {
            retryWithAccess()
        }
    }

    /// The help tag of a linked picture: its destination. Never a megabyte
    /// `data:` destination in a help tag (#32).
    fileprivate static func helpText(for link: URL) -> String {
        DisplayString.middleTruncated(link.absoluteString, maxLength: 200)
    }

    private func picture(_ image: NSImage) -> some View {
        let size = pictureSize(for: image.size)
        return Image(nsImage: image).resizable()
            .aspectRatio(contentMode: .fit)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius(for: size)))
    }

    /// An image block's 8 pt corners; in a row the same, but never more than
    /// 15 % of the picture's shorter side — a 20 pt badge gets 3 pt (its own
    /// shape), not a capsule.
    private func cornerRadius(for size: CGSize) -> CGFloat {
        style == .block ? 8 : min(8, 0.15 * min(size.width, size.height))
    }

    private func graphicButton(_ image: NSImage) -> some View {
        Button {
            onEnlarge(preview(for: image))
        } label: {
            picture(image)
        }
        .buttonStyle(.plain)
        .help("Click to enlarge image")
        .accessibilityLabel(alt.isEmpty ? "Enlarge image" : "Enlarge image: \(alt)")
    }

    /// A linked picture: click = the link, as a text link (in-document
    /// anchors, other documents, the web, the scheme confirmation — all in
    /// `onLink`). The enlarge button sits in the corner while hovered.
    private func linkButton(_ image: NSImage, link: URL) -> some View {
        let size = pictureSize(for: image.size)
        let canEnlarge = size.width >= Metrics.enlargeButtonMinimumSide
            && size.height >= Metrics.enlargeButtonMinimumSide
        return Button {
            onLink(link)
        } label: {
            picture(image)
        }
        .buttonStyle(.plain)
        .linkRole(link, alt: alt)
        .overlay(alignment: .topTrailing) {
            if canEnlarge && isHovered {
                Button {
                    onEnlarge(preview(for: image))
                } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(5)
                        .background(theme.codeBackgroundColor.opacity(0.85))
                        .clipShape(Capsule())
                }
                .buttonStyle(.plain)
                .focusable(false)
                .help("Enlarge image")
                .accessibilityLabel(alt.isEmpty ? "Enlarge image" : "Enlarge image: \(alt)")
                .padding(6)
            }
        }
        .documentHover { hovering in
            isHovered = hovering
        }
    }

    /// GitHub parity (D4): the column cap from `ImageBlock.displayWidth`, but
    /// never wider than the image's own width × zoom — the rule `SVGBlockView`
    /// already used. A 90 px icon stays icon-sized instead of being blown up
    /// (blurry) to 600 pt; large images are unchanged (the cap wins). An HTML
    /// `<img width>` takes the place of the image's own width (T-C). The one
    /// rule the measurer sizes the row with (`ImageBlock.pictureSize`).
    private func pictureSize(for imageSize: CGSize) -> CGSize {
        Metrics.pictureSize(imageSize: imageSize, htmlWidth: width, fontScale: fontScale,
                            contentWidth: contentWidth)
    }

    /// The window-filling preview re-decodes at 4096 px. Local files keep the
    /// pre-existing path (`fileURL`, decoded by the overlay); `data:` and
    /// remote images hand over a loader closure — the preview tier is not
    /// cached, so it decodes (or re-fetches) on demand.
    private func preview(for image: NSImage) -> GraphicPreview {
        let shown = Image(nsImage: image)
        switch source {
        case .file(let fileURL):
            // The undecoded `%` fallback, if that is the file that exists.
            let existing = ImageLoader.fileCandidates(for: fileURL, raw: url)
                .first { FileManager.default.fileExists(atPath: $0.path) } ?? fileURL
            return .image(shown, title: alt, fileURL: existing)
        case .some(let source):
            let raw = url
            return .image(shown, title: alt, fileURL: nil, loadDetail: {
                try? await ImageLoader.load(raw: raw, source: source,
                                            maxPixel: ImageLoader.previewMaxPixel).get()
            })
        case nil:
            return .image(shown, title: alt, fileURL: nil)
        }
    }

    // MARK: - Loading

    /// Placeholder shown when the user denied folder access for a local image.
    /// `link`: the icon and the message are the picture's link (a sibling
    /// of the Grant button, so each keeps its own click and cursor).
    private func accessDeniedView(for fileURL: URL, link: URL? = nil) -> some View {
        VStack(spacing: 8) {
            if let link {
                linkButton(around: VStack(spacing: 8) { accessDeniedMessage(for: fileURL) }, link: link)
            } else {
                accessDeniedMessage(for: fileURL)
            }
            Button("Grant Folder Access") {
                retryWithAccess()
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
        }
        .frame(maxWidth: Metrics.displayWidth(fontScale: fontScale, contentWidth: contentWidth),
               alignment: alignment == .right ? .trailing : .center)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private func accessDeniedMessage(for fileURL: URL) -> some View {
        Image(systemName: "lock.shield")
            .font(.system(size: 24))
            .foregroundColor(.secondary)
        Text("Can\u{2019}t load \u{201C}\(fileURL.lastPathComponent)\u{201D}")
            .font(.system(size: 12, weight: .medium))
            .foregroundColor(.secondary)
    }

    /// Load through `ImageLoader` (decode off the main thread). A local file
    /// that exists but can't be read is most likely the sandbox: ask for
    /// folder access (`SandboxAccessManager.requestAccess` — at most once
    /// per folder per session; `explicitAccess` = a Grant button, which asks
    /// even after a decline) and retry once.
    ///
    /// Explicitly `@MainActor`: `SandboxAccessManager` is main-actor isolated,
    /// and on older SDKs (the CI toolchain) a View's methods are nonisolated —
    /// only `body` is annotated — so the call would not compile there.
    @MainActor
    private func loadImage(explicitAccess: Bool = false) async {
        guard let source else { return }
        if let known = ImageLoader.knownFailure(for: url, source: source) {
            // Already showing it when seeded in `init`; no spinner in between.
            image = nil
            accessDeniedURL = nil
            if failure != known { failure = known }
            return
        }
        failure = nil
        accessDeniedURL = nil
        // Re-seed for the CURRENT url: `.task(id:)` also re-runs when the url
        // of a live view changes, and the old bitmap must not linger.
        let seeded = ImageLoader.cachedImage(for: url, source: source, maxPixel: ImageLoader.displayMaxPixel)
        if image !== seeded { image = seeded }
        if let seeded { heightCache?.setImageSize(seeded.size, for: url) }

        // Source Edit: the preview re-renders a remote URL being typed after
        // every pause; fetch only a URL that stood still for a second (a
        // changed URL cancels this task, so a partial one is never fetched).
        if seeded == nil, case .remote = source, SandboxAccessManager.shared.isEditing(documentURL) {
            guard await RemoteFetchGate.waitUntilStable(url) else { return }
        }
        let first = await ImageLoader.load(raw: url, source: source, maxPixel: ImageLoader.displayMaxPixel)
        // Cancelled (another picture, a newer request, the row gone): no
        // result applied and no folder asked for on the old picture's behalf.
        guard !Task.isCancelled else { return }
        if case .failure(let loadFailure) = first,
           let fileURL = loadFailure.folderAccessFile(isSandboxed: isSandboxed) {
            await resolveAccess(to: fileURL, source: source, failed: first, explicit: explicitAccess, mayAsk: true)
            return
        }
        apply(first)
    }

    /// Sandboxed, and the file exists but couldn't be read: access first (a
    /// saved grant is restored even where no panel could help), then the
    /// picture again. Refused: the Grant card, or the plain error when no
    /// folder a panel could grant helps (a file in a TextBundle the app
    /// already reads) — no affordance a panel could not honour. `mayAsk`
    /// false: never a panel (a look again); a grant there is restored and a
    /// refusal shows the same card.
    @MainActor
    private func resolveAccess(to fileURL: URL, source: ImageSource, failed first: Result<NSImage, ImageLoadFailure>,
                               explicit: Bool, mayAsk: Bool) async {
        let access = await folderAccess(for: fileURL, explicit: explicit, mayAsk: mayAsk)
        guard !Task.isCancelled else { return }
        switch access {
        case .granted:
            let retry = await ImageLoader.load(raw: url, source: source, maxPixel: ImageLoader.displayMaxPixel)
            guard !Task.isCancelled else { return }
            apply(retry)
        case .grantCard:
            image = nil
            if failure != nil { failure = nil }
            accessDeniedURL = fileURL
        case .plainError:
            apply(first)
        }
    }

    /// The broker's answer for `file`. `mayAsk` true: a panel unless some
    /// window is in Source Edit (`SandboxAccessManager.mayRaisePanel`),
    /// always for an `explicit` request. False: never a panel.
    @MainActor
    private func folderAccess(for file: URL, explicit: Bool, mayAsk: Bool) async -> FolderAccessBroker.PictureAccess {
        #if DEBUG
        let broker = Self.folderAccessForTesting
        #else
        let broker: FolderAccessBroker? = nil
        #endif
        return await SandboxAccessManager.shared.pictureAccess(forFileAt: file, documentURL: documentURL,
                                                               explicit: explicit, mayAsk: mayAsk, broker: broker)
    }

    private func apply(_ result: Result<NSImage, ImageLoadFailure>) {
        switch result {
        case .success(let loaded):
            if failure != nil { failure = nil }
            heightCache?.setImageSize(loaded.size, for: url)
            if loaded !== image { image = loaded }
        case .failure(let loadFailure):
            // Terminal: shows the error placeholder. (Before, a retry that still
            // failed fell back to the initial state and re-ran the load forever.)
            image = nil
            failure = loadFailure
        }
    }

    /// A local picture after a reload: the same load, but the row keeps what
    /// it shows until the answer is in (no spinner, no placeholder height in
    /// between) and changes only when the answer differs: an unchanged file
    /// is one `stat` and the cached instance (nothing redrawn), a changed one
    /// shows the new picture, a gone or broken one the error a fresh open
    /// shows. A file the sandbox does not let us read NEVER raises a panel
    /// here: a saved or earlier grant is used, else the row shows its Grant
    /// card and only the reader's click asks. Why: a look is caused by a
    /// reload, also another window's (its Source Edit save, any document in
    /// the same folder), and an app-modal panel there took the keyboard in
    /// the middle of that window's edit (rev-b4 finding 3, constraint 26).
    /// A row waiting on its Grant card stays as it is: the grant reloads it
    /// (`folderAccessGranted`). `requestedAt`: when the reload asked (rows
    /// that heard it together share one decode).
    @MainActor
    private func lookAgain(requestedAt: UInt64) async {
        guard let source, case .file = source, accessDeniedURL == nil else { return }
        let result = await ImageLoader.load(raw: url, source: source, maxPixel: ImageLoader.displayMaxPixel,
                                            requestedAt: requestedAt)
        guard !Task.isCancelled else { return }
        switch result {
        case .success:
            apply(result)
        case .failure(let loadFailure):
            if let fileURL = loadFailure.folderAccessFile(isSandboxed: isSandboxed) {
                await resolveAccess(to: fileURL, source: source, failed: result, explicit: false, mayAsk: false)
            } else if image != nil || failure != loadFailure {
                apply(result)
            }
        }
    }

    /// The Grant button / menu item: an explicit request, which asks even
    /// for a folder declined earlier in this session (run by the load task).
    private func retryWithAccess() {
        accessDeniedURL = nil
        ask(.explicitAccess)
    }

    // MARK: - Error View

    private var imageErrorView: some View {
        HStack {
            Image(systemName: "photo")
            // Never the raw url: a `data:` payload is megabytes (#32).
            Text(ImageLabel.errorText(alt: alt, raw: url, source: source, failure: failure))
        }
        .font(.system(size: 13))
        .foregroundColor(theme.secondaryTextColor)
        .padding(12)
        .background(theme.codeBackgroundColor)
        .clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

// MARK: - Link role

private extension View {
    /// What makes a linked picture (or its stand-in) read and feel like a
    /// text link: the destination as help tag, the pointing hand, and a
    /// LINK role for VoiceOver ("Link: alt"), not a button's.
    func linkRole(_ link: URL, alt: String) -> some View {
        self
            .help(PictureView.helpText(for: link))
            .accessibilityLabel(alt.isEmpty ? "Link" : "Link: \(alt)")
            .accessibilityAddTraits(.isLink)
            .accessibilityRemoveTraits(.isButton)
            .overlay(PointingHandCursorArea().allowsHitTesting(false))
    }
}

// MARK: - Pointing-hand cursor

/// The pointing hand over a linked picture, as over a text link
/// (`linkTextAttributes[.cursor]`). A CURSOR RECT, not a hover callback:
/// AppKit clips cursor rects to what is visible, so a row scrolled under a
/// resting pointer can never leave a stale hand behind (the hover trap
/// `.documentHover` exists for). Transparent to clicks: `hitTest` is nil and
/// the SwiftUI side has `allowsHitTesting(false)`.
struct PointingHandCursorArea: NSViewRepresentable {
    final class CursorView: NSView {
        override func resetCursorRects() {
            addCursorRect(bounds, cursor: .pointingHand)
        }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    func makeNSView(context: Context) -> CursorView { CursorView() }
    func updateNSView(_ nsView: CursorView, context: Context) {}
}

// The document owns presentation so the preview covers the whole window,
// including sidebars, and survives virtualization of the originating row.
enum GraphicPreview {
    /// `fileURL`: a local image the overlay re-decodes at 4096 px.
    /// `loadDetail`: the same for `data:` / remote images, through `ImageLoader`.
    case image(Image, title: String, fileURL: URL?, loadDetail: (() async -> NSImage?)? = nil)
    case diagram(String, theme: MarkdownTheme)
}

struct GraphicPreviewOverlay: View {
    let preview: GraphicPreview
    let theme: MarkdownTheme
    let onClose: () -> Void
    @State private var detailedImage: NSImage?

    var body: some View {
        Group {
            switch preview {
            case .image(let image, let title, let fileURL, let loadDetail):
                VStack(spacing: 0) {
                    HStack {
                        // The title is the document's (shown as it is);
                        // "Image" without one is ours, a key.
                        (title.isEmpty ? Text("Image") : Text(verbatim: title))
                            .lineLimit(1)
                            .foregroundColor(theme.textColor)
                        Spacer()
                        Button("Done", action: onClose)
                            .keyboardShortcut(.cancelAction)
                    }
                    .padding()
                    GeometryReader { geometry in
                        (detailedImage.map { Image(nsImage: $0) } ?? image)
                            .resizable()
                            .aspectRatio(contentMode: .fit)
                            .frame(width: geometry.size.width, height: geometry.size.height)
                    }
                    .padding(16)
                }
                .task(id: fileURL) {
                    detailedImage = nil
                    if let fileURL {
                        let loaded = await Task.detached(priority: .userInitiated) {
                            ImageLoader.loadThumbnail(from: fileURL, maxPixelSize: ImageLoader.previewMaxPixel)
                        }.value
                        guard !Task.isCancelled else { return }
                        if let loaded {
                            detailedImage = NSImage(cgImage: loaded, size: NSSize(width: loaded.width, height: loaded.height))
                        }
                    } else if let loadDetail {
                        let loaded = await loadDetail()
                        guard !Task.isCancelled else { return }
                        detailedImage = loaded
                    }
                }
            case .diagram(let source, let diagramTheme):
                MermaidZoomView(source: source, theme: diagramTheme, onClose: onClose)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // The document's theme, not the system background: a dark custom
        // theme under a light appearance must not flash a white panel.
        .background(theme.backgroundColor)
    }
}
