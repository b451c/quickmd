import XCTest
import SwiftUI
import AppKit

/// A document view that grows downwards, as the list's table does.
private final class FlippedDocument: NSView {
    override var isFlipped: Bool { true }
}

/// What a scroller's own target (the scroll view) gets: every action sent to it.
private final class ScrollerTargetSpy: NSObject {
    var hits: [NSScroller] = []
    @objc func scrolled(_ sender: NSScroller) { hits.append(sender) }
}

/// Stands at the end of the responder chain (as the app's delegate) for the
/// spy's action: whatever is sent with no target reaches it.
@MainActor
private final class ResponderChainEnd: NSObject, NSApplicationDelegate {
    var hits = 0
    @objc func scrolled(_ sender: Any?) { hits += 1 }
}

/// The brief mark on what a footnote link landed on (v1.17): which
/// characters it covers for which jump, when it is due and when it goes,
/// how it fades, and how it is drawn — behind its own glyphs, line by line,
/// never on to the column's edges, never in the text itself.
final class FootnoteLandingMarkTests: XCTestCase {

    private let theme = MarkdownTheme.cached(for: .light)

    private func parse(_ markdown: String) -> [MarkdownBlock] {
        MarkdownBlockParser(theme: theme).parse(markdown)
    }

    /// The footnote list as its text view holds it (`BlockTextConverter`'s
    /// scope: the footnote marks included).
    private func listText(_ markdown: String) throws -> NSAttributedString {
        let blocks = parse(markdown)
        guard let block = blocks.last, block.isFootnoteList, case .text(let list) = block.content else {
            throw XCTSkip("no footnote list")
        }
        return try NSAttributedString(list, including: \.documentText)
    }

    /// The first paragraph as its text view holds it.
    private func paragraphText(_ markdown: String) throws -> NSAttributedString {
        let blocks = parse(markdown)
        guard case .text(let text) = try XCTUnwrap(blocks.first).content else { throw XCTSkip("not a paragraph") }
        return try NSAttributedString(text, including: \.documentText)
    }

    private func marked(_ aim: FootnoteAim, in text: NSAttributedString,
                        reach: FootnoteLandingMark.ReferenceReach = .word) -> String? {
        FootnoteLandingMark.range(for: aim, in: text, reach: reach).map { (text.string as NSString).substring(with: $0) }
    }

    // MARK: - What is marked

    static let notes = """
        One[^a], two[^b], three[^c].

        [^a]: The first note.
        [^b]: Cited twice.

            A second paragraph of the note.
        [^c]: The last one.
        """

    /// A note: from its "N." to the end of its ↩, both paragraphs of a note
    /// of two, never a neighbour's characters.
    func testTheMarkCoversTheNoteFromItsNumberToItsBackLink() throws {
        let list = try listText(Self.notes)
        let back = FootnoteLinks.backLinkText
        XCTAssertEqual(marked(.note(1), in: list), "1. The first note." + back)
        XCTAssertEqual(marked(.note(2), in: list), "2. Cited twice.\nA second paragraph of the note." + back)
        XCTAssertEqual(marked(.note(3), in: list), "3. The last one." + back)
        XCTAssertNil(marked(.note(4), in: list))
        XCTAssertNil(marked(.reference(1), in: list), "the list cites nothing")
    }

    /// A reference: the word it hangs on and the punctuation between them
    /// (a 9 pt number alone is a speck), the number alone when nothing
    /// word-like stands right before it; never more than the run of
    /// characters before it, and never far back.
    func testTheMarkOnAReferenceTakesTheWordItHangsOn() throws {
        let one = "\u{00B9}"
        let cases: [(String, String)] = [
            ("Pulleys and a chain,[^a] and more.", "chain," + one),
            ("Used until (2001)[^a] at least.", "2001)" + one),
            ("Kept on **bold words**[^a] too.", "words" + one),
            ("Spaced [^a] out.", one),
            ("[^a] starts the paragraph.", one),
        ]
        for (source, expected) in cases {
            let text = try paragraphText(source + "\n\n[^a]: Note.\n")
            XCTAssertEqual(marked(.reference(1), in: text), expected, source)
            XCTAssertEqual(marked(.reference(1), in: text, reach: .superscript), one, source)
        }
        let cjk = try paragraphText("東京の潮[^a]です。\n\n[^a]: Note.\n")
        let cjkMark = try XCTUnwrap(marked(.reference(1), in: cjk))
        XCTAssertTrue(cjkMark.hasSuffix("潮" + one), cjkMark)
        XCTAssertLessThan(cjkMark.count, "東京の潮".count + 1, "a word, not the whole run")
        let long = try paragraphText("See " + String(repeating: "x", count: 200) + "[^a].\n\n[^a]: Note.\n")
        XCTAssertLessThanOrEqual(try XCTUnwrap(marked(.reference(1), in: long)).count, 65, "never far back")
    }

    // MARK: - When it shows and when it goes

    /// Due when a footnote jump LANDS (once); gone at once with the reader's
    /// scroll, any other jump, a new table or the close — due or shown.
    func testTheMarkIsDueWhenTheJumpLandsAndGoesWithTheReader() {
        let note = FootnoteLandingMarkState.Target(blockId: "text-40", aim: .note(3))
        var state = FootnoteLandingMarkState()
        XCTAssertNil(state.landed(), "a landing with no footnote jump marks nothing")

        state.requested(note)
        XCTAssertNil(state.shown, "not before the jump lands")
        XCTAssertEqual(state.landed(), note)
        XCTAssertEqual(state.shown, note)
        XCTAssertNil(state.landed(), "once")

        state.readerScrolled()
        XCTAssertEqual(state, FootnoteLandingMarkState())

        state.requested(note)
        state.readerScrolled()
        XCTAssertNil(state.landed(), "the reader scrolled before it landed")

        state.requested(note)
        _ = state.landed()
        state.requested(nil)
        XCTAssertNil(state.shown, "a heading or search jump takes it away")
        XCTAssertNil(state.landed())

        let back = FootnoteLandingMarkState.Target(blockId: "text-3", aim: .reference(3))
        state.requested(note)
        _ = state.landed()
        state.requested(back)
        XCTAssertNil(state.shown, "a second footnote jump: the first mark goes at once")
        XCTAssertEqual(state.landed(), back)

        state.dropped()
        XCTAssertEqual(state, FootnoteLandingMarkState(), "a new table, a close")
        state.requested(note)
        _ = state.landed()
        state.gone()
        XCTAssertNil(state.shown)
    }

    /// A mark shows only where the list put the view : the reader
    /// who moves it while the jump is on its way — by any means: the
    /// scroller set through accessibility posts no live scroll and no wheel
    /// event — gets no mark when the jump ends, and a shown mark goes once
    /// the view is away from where the list put it; the list's own moves (a
    /// height report re-placing the reader) keep it. Within a point is
    /// "there" (a glide ends on a device pixel).
    func testAMarkShowsOnlyWhereTheListPutTheView() {
        let note = FootnoteLandingMarkState.Target(blockId: "text-40", aim: .note(3))
        var state = FootnoteLandingMarkState()
        state.requested(note)
        state.listMoved(to: 752.34)
        XCTAssertEqual(state.landed(), note)
        XCTAssertTrue(state.viewStays(at: 752.5))
        XCTAssertEqual(state.shown, note)

        state.listMoved(to: 760)
        XCTAssertTrue(state.viewStays(at: 760), "the list's own move")
        XCTAssertEqual(state.shown, note)
        XCTAssertFalse(state.viewStays(at: 378), "moved away by the reader")
        XCTAssertNil(state.shown)

        state.requested(note)
        state.listMoved(to: 692.5)
        XCTAssertFalse(state.viewStays(at: 378), "the scroller set during the glide")
        XCTAssertNil(state.landed(), "no mark where the reader went")

        state.requested(note)
        state.listMoved(to: 692.5)
        state.dropped()
        XCTAssertTrue(state.viewStays(at: 10), "a new table: put nowhere yet")
        XCTAssertEqual(state, FootnoteLandingMarkState())
    }

    /// The document's scroller says when it moves the document, before the
    /// scroll view scrolls by it — a value set through accessibility (as
    /// VoiceOver or an assistive app sets it) posts no live scroll, a drag of
    /// the knob does — and the reader's value stands when what it is told
    /// (stopping a jump in flight) puts the knob back where the clip is.
    @MainActor
    func testTheScrollerSaysWhenTheReaderMovesTheDocument() throws {
        _ = NSApplication.shared
        let (scrollView, relay) = Self.documentScrollView(edgeInset: 0)
        scrollView.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        scrollView.documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 300, height: 2300))
        scrollView.tile()
        let scroller = try XCTUnwrap(scrollView.verticalScroller)
        var told: [Double] = []
        relay.onAction = {
            told.append(scroller.doubleValue)
            scrollView.reflectScrolledClipView(scrollView.contentView)   // what stopping a glide does
        }
        let before = scrollView.contentView.bounds.origin.y
        withExtendedLifetime(relay) {
            scroller.setAccessibilityValue(NSNumber(value: 0.5))
        }
        XCTAssertEqual(told.count, 1, "told once, by the accessibility set alone")
        XCTAssertEqual(try XCTUnwrap(told.first), 0.5, accuracy: 0.001)
        let maxY = 2300 - scrollView.contentView.bounds.height
        XCTAssertNotEqual(scrollView.contentView.bounds.origin.y, before)
        XCTAssertEqual(scrollView.contentView.bounds.origin.y, maxY * 0.5, accuracy: 1,
                       "the document went where the reader set the scroller")
    }

    /// Scrolling never depends on the relay: it takes a scroller's place only
    /// when the scroller has a target AND an action to pass on (a scroller
    /// with either missing keeps AppKit's own wiring, untouched); once both
    /// are set it does, passes each action on to that target after telling
    /// the list, and attaching again changes nothing.
    @MainActor
    func testTheRelayTakesTheScrollersPlaceOnlyWithSomethingToPassOn() {
        _ = NSApplication.shared
        let relay = ReaderScrollerRelay()
        var told = 0
        relay.onAction = { told += 1 }
        let spy = ScrollerTargetSpy()
        let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 300))
        relay.attach(to: scroller)
        XCTAssertNil(scroller.target, "no target, no action: untouched")
        XCTAssertNil(scroller.action, "no target, no action: untouched")
        scroller.target = spy
        relay.attach(to: scroller)
        XCTAssertTrue(scroller.target === spy, "no action: untouched")
        XCTAssertNil(scroller.action, "no action: untouched")
        scroller.target = nil
        scroller.action = #selector(ScrollerTargetSpy.scrolled(_:))
        relay.attach(to: scroller)
        XCTAssertNil(scroller.target, "no target: untouched")
        XCTAssertEqual(scroller.action, #selector(ScrollerTargetSpy.scrolled(_:)), "no target: untouched")

        scroller.target = spy
        relay.attach(to: scroller)
        XCTAssertTrue(scroller.target === relay, "target and action set: the relay takes the place")
        XCTAssertNotEqual(scroller.action, #selector(ScrollerTargetSpy.scrolled(_:)))
        relay.attach(to: scroller)
        XCTAssertTrue(scroller.target === relay, "attaching again changes nothing")
        withExtendedLifetime(relay) {
            _ = scroller.sendAction(scroller.action, to: scroller.target)
        }
        XCTAssertEqual(told, 1, "told once")
        XCTAssertEqual(spy.hits.count, 1, "the action reached the scroller's own target once")
        XCTAssertTrue(spy.hits.first === scroller, "sent from the scroller")
    }

    /// With the relay in its place and the scroller's own target gone (the
    /// scroll view released), a scroller action sends nothing — not to the
    /// list and not up the responder chain — and nothing breaks.
    @MainActor
    func testWithTheScrollersOwnTargetGoneTheRelaySendsNothing() {
        _ = NSApplication.shared
        let relay = ReaderScrollerRelay()
        var told = 0
        relay.onAction = { told += 1 }
        let scroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 300))
        weak var gone: ScrollerTargetSpy?
        autoreleasepool {
            let spy = ScrollerTargetSpy()
            gone = spy
            scroller.target = spy
            scroller.action = #selector(ScrollerTargetSpy.scrolled(_:))
            relay.attach(to: scroller)
            XCTAssertTrue(scroller.target === relay)
        }
        XCTAssertNil(gone, "the scroller's own target is gone")
        let chainEnd = ResponderChainEnd()
        let savedDelegate = NSApp.delegate
        NSApp.delegate = chainEnd
        defer { NSApp.delegate = savedDelegate }
        withExtendedLifetime(relay) {
            _ = scroller.sendAction(scroller.action, to: scroller.target)
        }
        XCTAssertEqual(told, 0, "nothing told")
        XCTAssertEqual(chainEnd.hits, 0, "nothing sent up the responder chain")
    }

    /// A drag of the document scroller's knob (the scroller's own tracking,
    /// fed events posted to this process — none leaves it, none is left in
    /// its queue) tells the list before the clip view first moves, in either
    /// scroller style. A style whose scroller cannot take the drag here (no
    /// knob, the style not applied, no tracking at all) is reported as a
    /// skip, never as a failure.
    @MainActor
    func testADragOfTheScrollersKnobTellsTheListBeforeTheDocumentMoves() throws {
        _ = NSApplication.shared
        let posted: NSEvent.EventTypeMask = [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        func drainPosted() {
            while NSApp.nextEvent(matching: posted, until: nil, inMode: .default, dequeue: true) != nil {}
        }
        /// The drag in `style`; nil when it ran, else why it could not.
        func drag(in style: NSScroller.Style) throws -> String? {
            let (scrollView, relay) = Self.documentScrollView(edgeInset: 0)
            scrollView.scrollerStyle = style
            scrollView.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
            scrollView.documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 300, height: 2300))
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 300, height: 300),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close() }
            window.contentView = scrollView
            scrollView.tile()
            scrollView.layoutSubtreeIfNeeded()
            let scroller = try XCTUnwrap(scrollView.verticalScroller)
            guard scroller.scrollerStyle == style else {
                return "\(style.rawValue): the scroller kept style \(scroller.scrollerStyle.rawValue)"
            }
            let knob = scroller.rect(for: .knob)
            guard !knob.isEmpty else { return "\(style.rawValue): no knob shown" }
            var order: [String] = []
            relay.onAction = { order.append("told") }
            let moved = NotificationCenter.default.addObserver(forName: NSView.boundsDidChangeNotification,
                                                               object: scrollView.contentView, queue: nil) { _ in
                order.append("moved")
            }
            defer { NotificationCenter.default.removeObserver(moved) }
            func event(_ type: NSEvent.EventType, down: CGFloat) throws -> NSEvent {
                let point = scroller.convert(NSPoint(x: knob.midX, y: knob.midY + (scroller.isFlipped ? down : -down)),
                                             to: nil)
                return try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: 0,
                                                        windowNumber: window.windowNumber, context: nil,
                                                        eventNumber: 0, clickCount: 1, pressure: 1))
            }
            drainPosted()
            defer { drainPosted() }
            for step in 1...4 {
                NSApp.postEvent(try event(.leftMouseDragged, down: CGFloat(step) * 15), atStart: false)
            }
            NSApp.postEvent(try event(.leftMouseUp, down: 60), atStart: false)
            try withExtendedLifetime(relay) {
                scroller.mouseDown(with: try event(.leftMouseDown, down: 0))
            }
            drainPosted()
            guard !order.isEmpty else { return "\(style.rawValue): the scroller tracked nothing (knob \(knob))" }
            XCTAssertGreaterThan(scrollView.contentView.bounds.origin.y, 0,
                                 "style \(style.rawValue): the drag moved the document down")
            XCTAssertEqual(order.first, "told",
                           "style \(style.rawValue): told before the document first moved: \(order)")
            return nil
        }
        let skipped = try [NSScroller.Style.legacy, .overlay].compactMap { try drag(in: $0) }
        if !skipped.isEmpty {
            throw XCTSkip("a scroller style could not take the drag here: \(skipped.joined(separator: "; "))")
        }
    }

    /// The document's scroller follows the system's scroller style: an
    /// overlay scroller where the system shows those (AppKit takes a
    /// scroller subclass for legacy-only unless it says otherwise, which put
    /// an always-visible track in every document window and narrowed the
    /// column), a legacy one otherwise.
    @MainActor
    func testTheDocumentsScrollerFollowsTheSystemsScrollerStyle() throws {
        let (scrollView, relay) = Self.documentScrollView(edgeInset: 24)
        defer { withExtendedLifetime(relay) {} }
        scrollView.frame = NSRect(x: 0, y: 0, width: 300, height: 300)
        let scroller = try XCTUnwrap(scrollView.verticalScroller)
        XCTAssertTrue(type(of: scroller).isCompatibleWithOverlayScrollers)
        for style in [NSScroller.Style.overlay, .legacy] {
            scrollView.scrollerStyle = style
            XCTAssertEqual(scrollView.scrollerStyle, style)
            XCTAssertEqual(scrollView.verticalScroller?.scrollerStyle, style)
        }
    }

    /// The document's scroller is drawn as the system draws its own: the
    /// list's scroll view (`DocumentScrollView`) and a scroll view set
    /// up the same way with its own `NSScroller` (the list's in 1.16,
    /// `ListMaterializationTests.listScrollView`), in windows that are never
    /// shown, give the same picture of the scroller — what it paints
    /// (`cacheDisplay`), byte for byte — and the same layers under it (the
    /// system's scroller is a rounded track and knob of its own layers, which
    /// no offscreen capture renders), at the same frames, so the column
    /// (the clip view) is as wide as with the system's scroller too; for
    /// both scroller styles, light and dark, the knob at the top and further
    /// down. An `NSScroller` subclass — even one that overrides nothing — is
    /// drawn the old way (a square track with a border line, painted into
    /// bitmaps), which 1.17's first document scroller was (macOS 27.2).
    /// Where AppKit draws a subclass as its own class, this passes for one
    /// too.
    @MainActor
    func testTheDocumentsScrollerIsDrawnAsTheSystemsOwn() throws {
        _ = NSApplication.shared
        struct Picture: Equatable {
            let pixels: Data
            let layers: [String]
            let clip: CGRect
            let scroller: CGRect
        }
        func picture(of scrollView: NSScrollView, style: NSScroller.Style, dark: Bool, down: Double) throws -> Picture {
            let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 600, height: 400),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            defer { window.contentView = nil; window.close() }
            let appearance = try XCTUnwrap(NSAppearance(named: dark ? .darkAqua : .aqua))
            window.appearance = appearance
            scrollView.frame = NSRect(x: 0, y: 0, width: 600, height: 400)
            window.contentView = scrollView
            scrollView.scrollerStyle = style
            scrollView.tile()
            scrollView.layoutSubtreeIfNeeded()
            let clip = scrollView.contentView
            let range = (scrollView.documentView?.frame.height ?? 0) - clip.bounds.height
            clip.scroll(to: NSPoint(x: 0, y: -24 + (range + 24) * down))
            scrollView.reflectScrolledClipView(clip)
            window.displayIfNeeded()
            let scroller = try XCTUnwrap(scrollView.verticalScroller)
            let rep = try XCTUnwrap(scrollView.bitmapImageRepForCachingDisplay(in: scroller.frame))
            appearance.performAsCurrentDrawingAppearance { scrollView.cacheDisplay(in: scroller.frame, to: rep) }
            let bytes = try XCTUnwrap(rep.bitmapData)
            func describe(_ layer: CALayer) -> [String] {
                let colour = layer.backgroundColor.map { "\($0.components ?? [])" } ?? "none"
                let radius = layer.cornerRadius.isNaN ? "capsule" : "\(layer.cornerRadius)"
                return ["\(layer.frame) background \(colour) radius \(radius) opacity \(layer.opacity) "
                        + "picture \(layer.contents != nil) hidden \(layer.isHidden)"]
                    + (layer.sublayers ?? []).flatMap(describe)
            }
            return Picture(pixels: Data(bytes: bytes, count: rep.bytesPerRow * rep.pixelsHigh),
                           layers: scroller.layer.map(describe) ?? [], clip: clip.frame, scroller: scroller.frame)
        }
        for style in [NSScroller.Style.legacy, .overlay] {
            for dark in [false, true] {
                for down in [0.0, 0.6] {
                    let label = "\(style == .legacy ? "legacy" : "overlay"), \(dark ? "dark" : "light"), knob at \(down)"
                    let (list, relay) = Self.documentScrollView(edgeInset: 24)
                    list.documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 600, height: 20_000))
                    list.documentView?.autoresizingMask = [.width]
                    let system = ListMaterializationTests.listScrollView(style: style, rows: 0)
                    system.contentView.drawsBackground = false   // as the list (1.16 too)
                    system.documentView = FlippedDocument(frame: NSRect(x: 0, y: 0, width: 600, height: 20_000))
                    system.documentView?.autoresizingMask = [.width]
                    let mine = try picture(of: list, style: style, dark: dark, down: down)
                    let own = try picture(of: system, style: style, dark: dark, down: down)
                    XCTAssertEqual(mine.clip, own.clip, "\(label): the column")
                    XCTAssertEqual(mine.scroller, own.scroller, "\(label): the scroller's frame")
                    XCTAssertEqual(mine.layers, own.layers, "\(label): the layers that draw the scroller")
                    XCTAssertTrue(mine.pixels == own.pixels, "\(label): what the scroller paints")
                    withExtendedLifetime(relay) {}
                }
            }
        }
    }

    /// A scroll view set up as the list sets up its own
    /// (`DocumentScrollView.configure`), with the relay the list keeps (the
    /// scroller does not retain its target).
    @MainActor
    private static func documentScrollView(edgeInset: CGFloat) -> (NSScrollView, ReaderScrollerRelay) {
        let scrollView = NSScrollView()
        let relay = ReaderScrollerRelay()
        DocumentScrollView.configure(scrollView, edgeInset: edgeInset, relay: relay)
        return (scrollView, relay)
    }

    /// Full strength for `hold`, then down to nothing over `fade`; with
    /// Reduce Motion, shown and then removed without a fade.
    func testTheMarkHoldsThenFadesOrWithReduceMotionJustGoes() throws {
        let hold = FootnoteLandingMark.hold, fade = FootnoteLandingMark.fade
        XCTAssertEqual(hold, 1.2, accuracy: 0.001)
        XCTAssertGreaterThan(fade, 0)
        for reduceMotion in [false, true] {
            XCTAssertEqual(FootnoteLandingMark.strength(after: 0, reduceMotion: reduceMotion), 1)
            XCTAssertEqual(FootnoteLandingMark.strength(after: hold, reduceMotion: reduceMotion), 1)
        }
        let half = try XCTUnwrap(FootnoteLandingMark.strength(after: hold + fade / 2, reduceMotion: false))
        XCTAssertEqual(half, 0.5, accuracy: 0.001)
        XCTAssertNil(FootnoteLandingMark.strength(after: hold + fade, reduceMotion: false))
        XCTAssertNil(FootnoteLandingMark.strength(after: hold + 0.001, reduceMotion: true))
    }

    // MARK: - The presenter

    /// A text view as a document row has it, holding `text`.
    private func documentTextView(_ text: NSAttributedString, width: CGFloat = 320) -> NSTextView {
        let textView = MarkDrawingTextView(frame: NSRect(x: 0, y: 0, width: width, height: 10))
        textView.configureForSelfSizing()
        textView.installDocumentSelectionLayoutManager()
        textView.textStorage?.setAttributedString(text)
        let layoutManager = textView.layoutManager!, container = textView.textContainer!
        layoutManager.ensureLayout(for: container)
        let height = ceil(max(layoutManager.usedRect(for: container).maxY, layoutManager.extraLineFragmentRect.minY))
        textView.frame = NSRect(x: 0, y: 0, width: width, height: max(height, 1))
        layoutManager.ensureLayout(for: container)
        return textView
    }

    /// A clock and a run loop the test turns by hand.
    private final class ManualClock {
        var now: TimeInterval = 100
        var steps: [(at: TimeInterval, step: DispatchWorkItem)] = []

        func presenter(reduceMotion: Bool = false) -> FootnoteLandingMarkPresenter {
            FootnoteLandingMarkPresenter(now: { [unowned self] in now },
                                         schedule: { [unowned self] delay, step in steps.append((now + delay, step)) },
                                         reducesMotion: { reduceMotion })
        }

        /// Moves to `time` and runs the steps due by then, in order.
        func advance(to time: TimeInterval) {
            while let index = steps.indices.min(by: { steps[$0].at < steps[$1].at }), steps[index].at <= time {
                let due = steps.remove(at: index)
                now = due.at
                // A cancelled step does not run, as on a dispatch queue.
                if !due.step.isCancelled { due.step.perform() }
            }
            now = time
        }

        /// Steps still to run.
        var live: Int { steps.filter { !$0.step.isCancelled }.count }
    }

    private func markAlpha(_ textView: NSTextView) -> CGFloat? {
        (textView.layoutManager as? DocumentSelectionLayoutManager)?.landingMark?.color.alphaComponent
    }

    /// The mark's one colour : the focused search
    /// match's — what the find bar fills a focused match with, in every
    /// theme, custom ones too (no theme sets it) — weaker: "what you went
    /// to find", never a selection's colour. Pinned as that role, in light
    /// and in dark, never as a colour value.
    func testTheMarkIsTheFocusedSearchMatchWeaker() throws {
        let textView = documentTextView(try paragraphText("Find the tide here.\n"))
        applyNSSearchHighlight(in: textView, term: "tide", focusedOccurrence: 0)
        let focused = try XCTUnwrap(textView.layoutManager?.temporaryAttribute(
            .backgroundColor, atCharacterIndex: 9, effectiveRange: nil) as? NSColor)
        for name in [NSAppearance.Name.aqua, .darkAqua] {
            try XCTUnwrap(NSAppearance(named: name)).performAsCurrentDrawingAppearance {
                guard let mark = FootnoteLandingMark.color.usingColorSpace(.sRGB),
                      let match = focused.usingColorSpace(.sRGB) else { return XCTFail("no sRGB colour") }
                XCTAssertEqual(mark.redComponent, match.redComponent, accuracy: 0.002, name.rawValue)
                XCTAssertEqual(mark.greenComponent, match.greenComponent, accuracy: 0.002, name.rawValue)
                XCTAssertEqual(mark.blueComponent, match.blueComponent, accuracy: 0.002, name.rawValue)
                XCTAssertLessThan(mark.alphaComponent, match.alphaComponent / 2, "weaker")
                XCTAssertGreaterThan(mark.alphaComponent, 0.1, "still seen")
            }
        }
    }

    /// Shown at full strength for the hold, faded, then gone — with the
    /// text, its attributes and the selection untouched all along; with
    /// Reduce Motion it goes in one step at the hold's end.
    func testThePresenterHoldsFadesAndGoes() throws {
        let text = try listText(Self.notes)
        let range = try XCTUnwrap(FootnoteLandingMark.range(for: .note(2), in: text))
        for reduceMotion in [false, true] {
            let textView = documentTextView(text)
            textView.setSelectedRange(NSRange(location: 3, length: 4))
            let shownText = NSAttributedString(attributedString: textView.attributedString())
            let clock = ManualClock(), presenter = clock.presenter(reduceMotion: reduceMotion)
            let full = FootnoteLandingMark.color.alphaComponent
            var gone = 0
            presenter.show(range, in: textView) { gone += 1 }
            XCTAssertTrue(presenter.isShowing)
            XCTAssertEqual(try XCTUnwrap(markAlpha(textView)), full, accuracy: 0.0001)
            XCTAssertEqual((textView.layoutManager as? DocumentSelectionLayoutManager)?.landingMark?.range, range)

            clock.advance(to: 100 + FootnoteLandingMark.hold - 0.01)
            XCTAssertEqual(try XCTUnwrap(markAlpha(textView)), full, accuracy: 0.0001, "held")
            if reduceMotion {
                clock.advance(to: 100 + FootnoteLandingMark.hold + 0.05)
                XCTAssertNil(markAlpha(textView), "Reduce Motion: removed, no fade")
            } else {
                clock.advance(to: 100 + FootnoteLandingMark.hold + FootnoteLandingMark.fade / 2)
                let fading = try XCTUnwrap(markAlpha(textView))
                XCTAssertGreaterThan(fading, full * 0.3)
                XCTAssertLessThan(fading, full * 0.7)
                clock.advance(to: 100 + FootnoteLandingMark.hold + FootnoteLandingMark.fade + 0.05)
                XCTAssertNil(markAlpha(textView))
            }
            XCTAssertFalse(presenter.isShowing)
            XCTAssertEqual(gone, 1)
            XCTAssertTrue(clock.steps.isEmpty, "nothing left scheduled")
            XCTAssertEqual(textView.attributedString(), shownText, "the text and its attributes are never touched")
            XCTAssertEqual(textView.selectedRange(), NSRange(location: 3, length: 4), "the selection stays")
        }
    }

    /// `cancel` (a scroll, a jump, a new table, the close) removes it at
    /// once, never reports it gone, and a step already scheduled does
    /// nothing. A scheduled step keeps neither the presenter nor the text
    /// view alive.
    func testACancelledMarkGoesAtOnceAndNothingKeepsTheViewAlive() throws {
        let text = try listText(Self.notes)
        let range = try XCTUnwrap(FootnoteLandingMark.range(for: .note(1), in: text))
        let clock = ManualClock()
        var presenter: FootnoteLandingMarkPresenter? = clock.presenter()
        let textView = documentTextView(text)
        var gone = 0
        presenter?.show(range, in: textView) { gone += 1 }
        presenter?.cancel()
        XCTAssertNil(markAlpha(textView))
        XCTAssertEqual(clock.live, 0, "nothing left to run")
        clock.advance(to: 200)
        XCTAssertNil(markAlpha(textView), "a stale step does not bring it back")
        XCTAssertEqual(gone, 0)

        // A second show replaces the first.
        presenter?.show(range, in: textView) { gone += 1 }
        let other = try XCTUnwrap(FootnoteLandingMark.range(for: .note(3), in: text))
        presenter?.show(other, in: textView) { gone += 1 }
        XCTAssertEqual(clock.live, 1, "one mark, one step")
        XCTAssertEqual((textView.layoutManager as? DocumentSelectionLayoutManager)?.landingMark?.range, other)
        XCTAssertEqual(gone, 0, "replaced, not gone")

        weak var weakPresenter = presenter
        presenter = nil
        XCTAssertNil(weakPresenter, "a scheduled step holds the presenter weakly")
        clock.advance(to: 400)

        // The text's own objects (its storage owns the layout manager) go
        // when their row lets them go, mark or no mark. Watched on the text
        // system without a view: AppKit keeps a text view, and whatever it
        // was attached to, beyond any scope a test can close.
        weak var weakLayoutManager: NSLayoutManager?
        weak var weakStorage: NSTextStorage?
        let holder = clock.presenter()
        autoreleasepool {
            let storage = NSTextStorage(attributedString: text)
            let layoutManager = DocumentSelectionLayoutManager()
            storage.addLayoutManager(layoutManager)
            layoutManager.addTextContainer(NSTextContainer(size: NSSize(width: 320, height: 10_000_000)))
            weakLayoutManager = layoutManager
            weakStorage = storage
            holder.show(range, drawnBy: layoutManager) {}
            XCTAssertTrue(holder.isShowing)
        }
        XCTAssertNil(weakStorage, "the presenter keeps nothing of the text")
        XCTAssertNil(weakLayoutManager)
        XCTAssertFalse(holder.isShowing)
        clock.advance(to: 600)
        XCTAssertTrue(clock.steps.isEmpty, "the next step finds nothing and ends")
    }

    // MARK: - The drawing

    private final class MarkDrawingTextView: NSTextView {
        override func drawBackground(in rect: NSRect) {
            super.drawBackground(in: rect)
            (layoutManager as? DocumentSelectionLayoutManager)?.drawSelection(in: rect, of: self)
        }
    }

    private let markRed = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)

    private func drawn(_ view: NSView) -> NSBitmapImageRep {
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(view.bounds.width) * 2,
                                   pixelsHigh: Int(view.bounds.height) * 2, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    /// Per line fragment the mark is on: the bounding rect of its glyphs on
    /// that line, a line's ending newline left out (view coordinates).
    private func glyphRectsPerLine(of range: NSRange, in textView: NSTextView) -> [NSRect] {
        let layoutManager = textView.layoutManager!, container = textView.textContainer!
        let origin = textView.textContainerOrigin, string = textView.string as NSString
        let glyphs = layoutManager.glyphRange(forCharacterRange: range, actualCharacterRange: nil)
        var rects: [NSRect] = []
        var index = glyphs.location
        while index < NSMaxRange(glyphs) {
            var line = NSRange()
            _ = layoutManager.lineFragmentRect(forGlyphAt: index, effectiveRange: &line)
            var part = NSIntersectionRange(glyphs, line)
            guard part.length > 0 else { break }
            if string.character(at: layoutManager.characterIndexForGlyph(at: NSMaxRange(part) - 1)) == 10 {
                part.length -= 1
            }
            if part.length > 0 {
                rects.append(layoutManager.boundingRect(forGlyphRange: part, in: container)
                    .offsetBy(dx: origin.x, dy: origin.y))
            }
            index = NSMaxRange(line)
        }
        return rects
    }

    private func isMarkPixel(_ color: NSColor?) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB) else { return false }
        return color.alphaComponent > 0.3 && color.redComponent > 0.6
            && color.greenComponent < 0.35 && color.blueComponent < 0.35
    }

    private func isInkPixel(_ color: NSColor?) -> Bool {
        guard let color = color?.usingColorSpace(.sRGB) else { return false }
        return color.alphaComponent > 0.5 && color.redComponent < 0.35
    }

    /// The note of two paragraphs in a narrow view: every mark pixel lies
    /// inside the glyph rects of its line (half a point of slack), every
    /// line of the note has mark pixels, the glyphs stay on top (ink inside
    /// the mark), and the drawing changes nothing else — the layout, and
    /// every pixel outside the mark.
    func testTheMarkFillsItsGlyphsLineByLineNotToTheColumnEdges() throws {
        let text = try listText(Self.notes.replacingOccurrences(
            of: "Cited twice.", with: "Cited twice, and long enough to wrap in a narrow column of text."))
        let range = try XCTUnwrap(FootnoteLandingMark.range(for: .note(2), in: text))
        let textView = documentTextView(text, width: 260)
        let layoutManager = try XCTUnwrap(textView.layoutManager as? DocumentSelectionLayoutManager)
        let lines = { () -> [NSRect] in
            var rects: [NSRect] = []
            layoutManager.enumerateLineFragments(forGlyphRange: NSRange(location: 0, length: layoutManager.numberOfGlyphs)) {
                rect, _, _, _, _ in rects.append(rect)
            }
            return rects
        }
        let linesBefore = lines()
        let plain = drawn(textView)

        layoutManager.landingMark = (range, markRed)
        let marked = drawn(textView)
        XCTAssertEqual(lines(), linesBefore, "drawing only: the layout is the same")
        let allowed = glyphRectsPerLine(of: range, in: textView)
        XCTAssertGreaterThanOrEqual(allowed.count, 3, "fixture: the note wraps and has two paragraphs")

        let scale = CGFloat(marked.pixelsWide) / textView.bounds.width
        var stray = 0, changedOutside = 0, inkInside = 0
        var linesHit = Set<Int>()
        for py in 0..<marked.pixelsHigh {
            for px in 0..<marked.pixelsWide {
                // Pixel centre in view coordinates (the view is flipped).
                let point = NSPoint(x: (CGFloat(px) + 0.5) / scale, y: (CGFloat(py) + 0.5) / scale)
                let color = marked.colorAt(x: px, y: py)
                let inside = allowed.firstIndex { $0.insetBy(dx: -0.5, dy: -0.5).contains(point) }
                if let inside {
                    if isMarkPixel(color) { linesHit.insert(inside) }
                    if isInkPixel(color) { inkInside += 1 }
                } else {
                    if isMarkPixel(color) { stray += 1 }
                    if color != plain.colorAt(x: px, y: py) { changedOutside += 1 }
                }
            }
        }
        XCTAssertEqual(stray, 0, "no mark beyond its glyphs on any line (no fill to the column edges)")
        XCTAssertEqual(linesHit.count, allowed.count, "every line of the note is marked")
        XCTAssertGreaterThan(inkInside, 50, "the text is drawn over the mark")
        XCTAssertEqual(changedOutside, 0, "nothing outside the mark changes")

        layoutManager.landingMark = nil
        XCTAssertEqual(drawn(textView).bitmapData.map { Data(bytes: $0, count: plain.bytesPerRow * plain.pixelsHigh) },
                       plain.bitmapData.map { Data(bytes: $0, count: plain.bytesPerRow * plain.pixelsHigh) },
                       "gone: drawn exactly as without it")
    }
}
