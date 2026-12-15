import XCTest
import SwiftUI
import AppKit

/// A picture's asynchronous results land only in the picture they were
/// started for (rev-b3 finding 1). `PictureView` hosted for real, in an
/// `NSHostingView` of an offscreen window; the cell is "reused" by giving
/// the host another root view, as the table does when a block inserted above
/// shifts the rows: `image-N` keeps its block id, so the view keeps its
/// state while its url changes. Before: a look again started for A (A was
/// rewritten 40×40 → 100×400 and the window reloaded) landed in the row
/// that now showed B — A's picture and a 400 pt height under B's caption.
///
/// No sleep stands for "nothing happens" (constraint 28): A's decode is HELD
/// at a gate (`FileDecodeCounter.hold`), so "the look is in flight" is a
/// state the test waits for, and every run of the load task reports its end
/// (`PictureView.loadDidEndForTesting`), which the test awaits.
final class PictureViewTests: XCTestCase {
    private var dir: URL!

    /// One run of a picture's load task, as the view reported it.
    private struct End {
        let url: String
        let cancelled: Bool
        let shown: NSImage?
        /// The file the row's Grant card names, when it shows one.
        let grantCardFile: URL?
    }

    private enum Swap {
        /// The cell shows B in the same turn as the reload.
        case atOnce
        /// One run-loop turn after the reload (the look's task may start).
        case afterOneRunLoopTurn
        /// While A's look is decoding (its decode waits at the gate).
        case whileTheLookDecodes
    }

    override func setUpWithError() throws {
        dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("PictureViewTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ImageLoader.retainCachedEntriesForTesting(true)
        ImageLoader.fileDecodes.watch(dir)
    }

    override func tearDownWithError() throws {
        ImageLoader.fileDecodes.unwatch(dir)
        ImageLoader.retainCachedEntriesForTesting(false)
        try? FileManager.default.removeItem(at: dir)
    }

    @MainActor
    func testALookAgainNeverLandsInTheCellsNextPictureAtOnce() throws {
        try reloadThenShowB(.atOnce)
    }

    @MainActor
    func testALookAgainNeverLandsInTheCellsNextPictureAfterOneTurn() throws {
        try reloadThenShowB(.afterOneRunLoopTurn)
    }

    @MainActor
    func testALookAgainNeverLandsInTheCellsNextPictureWhileItDecodes() throws {
        try reloadThenShowB(.whileTheLookDecodes)
    }

    /// The first load is no different: a cell that shows B while A's first
    /// decode is still running shows B, at B's height, after A's decode ends.
    @MainActor
    func testAFirstLoadNeverLandsInTheCellsNextPicture() throws {
        let fixture = try makeFixture()
        let gate = ImageLoader.fileDecodes.hold(fixture.a)
        var ends: [End] = []
        PictureView.loadDidEndForTesting = { ends.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.loadDidEndForTesting = nil }
        let (window, host) = self.host(picture("a.png", fixture))
        defer { close(window) }
        spin(until: { gate.arrivals == 1 }, "A's first decode in flight")
        host.rootView = picture("b.png", fixture)
        var heights: [CGFloat] = []
        spin(until: {
            heights.append(height(host))
            return ends.contains { $0.url == "b.png" && !$0.cancelled }
        }, "B shown")
        gate.open()
        spin(until: { ends.contains { $0.url == "a.png" } }, "A's first load ended")
        heights.append(height(host))
        XCTAssertTrue(ends.last?.shown === fixture.b, "B's row shows B")
        XCTAssertEqual(height(host), fixture.bHeight, accuracy: 0.5)
        XCTAssertFalse(heights.contains { abs($0 - fixture.aHeight) < 0.5 }, "never A's height: \(heights)")
        XCTAssertEqual(ends.filter { $0.url == "a.png" }.map(\.cancelled), [true], "A's load ended cancelled")
    }

    /// Every load runs in the view's one `.task(id:)`, which SwiftUI cancels
    /// with the url or the row: no unstructured `Task` starts a load (the
    /// folder grant's reload, the look again and the Grant button included).
    func testEveryLoadRunsInTheViewsOneTask() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let view = try String(contentsOf: sources.appendingPathComponent("Views/ImageBlockView.swift"), encoding: .utf8)
        let picture = try XCTUnwrap(view.range(of: "struct PictureView: View {"))
        let end = try XCTUnwrap(view.range(of: "// MARK: - Link role", range: picture.upperBound..<view.endIndex))
        let body = view[picture.upperBound..<end.lowerBound]
        XCTAssertFalse(body.contains("Task {"), "no unstructured task in PictureView")
        XCTAssertTrue(body.contains(".task(id: LoadKey(url: url, request: request))"))
        for request in ["ask(.load)", "ask(.lookAgain)", "ask(.explicitAccess)"] {
            XCTAssertTrue(body.contains(request), "the grant, the look again and the Grant button: \(request)")
        }
    }

    /// A reload that picked a bundle's text file again (`text.md` ->
    /// `text.markdown`) names the bundle, not the new text file, so the rows
    /// rendered from `text.md` look again (rev-b3 finding 5).
    @MainActor
    func testALookAgainAfterARepickReachesTheRows() throws {
        let bundle = dir.appendingPathComponent("X.textbundle")
        try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        let old = Date(timeIntervalSinceNow: -3600)
        let file = bundle.appendingPathComponent("a.png")
        try Self.png(width: 40, height: 40).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        let rendered = DocumentLocation(documentURL: bundle, textFileName: "text.md")
        var ends: [End] = []
        PictureView.loadDidEndForTesting = { ends.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.loadDidEndForTesting = nil }
        let (window, _) = host(picture("a.png", documentURL: rendered.contentURL))
        defer { close(window) }
        spin(until: { ends.last?.shown?.size == NSSize(width: 40, height: 40) }, "the picture shown")
        try Self.png(width: 100, height: 400).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: old.addingTimeInterval(60)], ofItemAtPath: file.path)
        let repicked = DocumentLocation(documentURL: bundle, textFileName: "text.markdown")
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: repicked.baseFolder)
        spin(until: { ends.last?.shown?.size == NSSize(width: 100, height: 400) }, "the new picture after the re-pick")
    }

    /// The view asks with "now" (`ask` stamps each request with
    /// `ImageLoader.now()`), so a look after a reload never takes the answer
    /// of a load that read the file BEFORE the reload. A's first load has
    /// read the old bytes (100×400) and is held after its decode; A is
    /// replaced by another file (20×80) and the window reloads; the look
    /// joins the running load, which then ends: the row shows the new
    /// picture at its height. With the request's moment at 0 (rev-b4's
    /// control) every running load was taken, and the row kept the old
    /// picture at 400 pt instead of 80. The old hold point (before the read)
    /// cannot show it: the held load then reads the new bytes itself.
    @MainActor
    func testALookAfterAReloadNeverTakesALoadThatReadTheOldFile() throws {
        let document = dir.appendingPathComponent("doc.md")
        try Data("x\n".utf8).write(to: document)
        let old = Date(timeIntervalSinceNow: -3600)
        let a = dir.appendingPathComponent("a.png")
        try Self.png(width: 100, height: 400).write(to: a)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: a.path)
        let read = ImageLoader.fileDecodes.holdAfterDecode(a)
        var ends: [End] = []
        PictureView.loadDidEndForTesting = { ends.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.loadDidEndForTesting = nil }
        let (window, host) = self.host(picture("a.png", documentURL: document))
        defer { close(window) }
        spin(until: { read.arrivals == 1 }, "A's first load has read the old bytes")

        // Another file in A's place (a new inode), dated as the old one.
        try Self.png(width: 20, height: 80).write(to: a, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: a.path)
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged,
                                        object: document.deletingLastPathComponent())
        spin(until: { ImageLoader.fileDecodes.joins(in: dir) == 1 }, "the look waits for the running load")
        read.open()
        spin(until: { ends.contains { !$0.cancelled } }, "the look ended")
        XCTAssertEqual(ends.last?.shown?.size, NSSize(width: 20, height: 80), "the new picture, never the old one")
        XCTAssertEqual(height(host), Self.shownHeight(20, 80), accuracy: 0.5)
        XCTAssertEqual(ends.map(\.cancelled), [true, false], "control: the look overtook the first load")
        XCTAssertEqual(read.arrivals, 2, "control: the look decoded the new file itself")
    }

    /// A reload while Source Edit owns the file posts as well (rev-b5
    /// finding 1; the post is pinned on the sources in
    /// `ImageLoadingTests.testTheLookAgainDecision`), addressed by the edited
    /// document's folder, and the rows it is for look with "now": a row of
    /// the side-by-side preview (it renders the buffer with the edited
    /// document's URL) and a row of another window's document in the same
    /// folder. Each row's first load has read the old picture (held after its
    /// decode); another program re-ran its generator (same text, new
    /// pictures) and the window reloads; each look joins its row's running
    /// load and never takes its answer: both rows show the new picture at
    /// its height. Before (the echo silent), neither row looked again.
    @MainActor
    func testAReloadWhileEditingReachesThePreviewAndAnotherWindowWithNow() throws {
        let edited = dir.appendingPathComponent("doc1.md"), other = dir.appendingPathComponent("doc2.md")
        try Data("![](p.png)\n".utf8).write(to: edited)
        try Data("![](q.png)\n".utf8).write(to: other)
        let old = Date(timeIntervalSinceNow: -3600)
        var gates: [FileDecodeCounter.Gate] = []
        for name in ["p.png", "q.png"] {
            let file = dir.appendingPathComponent(name)
            try Self.png(width: 100, height: 400).write(to: file)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
            gates.append(ImageLoader.fileDecodes.holdAfterDecode(file))
        }
        var ends: [End] = []
        PictureView.loadDidEndForTesting = { ends.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.loadDidEndForTesting = nil }
        let (previewWindow, preview) = host(picture("p.png", documentURL: edited))
        defer { close(previewWindow) }
        let (otherWindow, otherRow) = host(picture("q.png", documentURL: other))
        defer { close(otherWindow) }
        spin(until: { gates.allSatisfy { $0.arrivals == 1 } }, "both first loads have read the old bytes")

        for name in ["p.png", "q.png"] {
            let file = dir.appendingPathComponent(name)
            try Self.png(width: 20, height: 80).write(to: file, options: .atomic)
            try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        }
        // What the editing window's `reloadFromDisk` posts.
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged,
                                        object: DocumentLocation(documentURL: edited).baseFolder)
        spin(until: { ImageLoader.fileDecodes.joins(in: dir) == 2 }, "both looks wait for their rows' running loads")
        gates.forEach { $0.open() }
        for (name, row) in [("p.png", preview), ("q.png", otherRow)] {
            spin(until: { ends.contains { $0.url == name && !$0.cancelled } }, "\(name): the look ended")
            XCTAssertEqual(ends.last { $0.url == name }?.shown?.size, NSSize(width: 20, height: 80),
                           "\(name): the new picture, never the old one")
            XCTAssertEqual(height(row), Self.shownHeight(20, 80), accuracy: 0.5, name)
        }
        XCTAssertEqual(ends.filter(\.cancelled).count, 2, "control: each look overtook its row's first load")
        XCTAssertEqual(gates.map(\.arrivals), [2, 2], "control: each look decoded the new file itself")
    }

    // MARK: - Folder access (sandboxed, through `folderAccessForTesting`)

    /// A look again NEVER asks for folder access (rev-b4 finding 3): another
    /// window's reload (its Source Edit save) made this row look again; its
    /// picture was missing when the row opened and exists now, but may not
    /// be read, and nothing in the folder was asked this session. The look
    /// shows the Grant card — before, it raised the app-modal panel in the
    /// middle of the other window's edit — and only the reader's click asks.
    @MainActor
    func testALookAgainNeverAsksForFolderAccess() throws {
        let document = dir.appendingPathComponent("doc2.md")
        try Data("x\n".utf8).write(to: document)
        let panels = Panels()
        PictureView.folderAccessForTesting = decliningBroker(panels)
        defer { PictureView.folderAccessForTesting = nil }
        var ends: [End] = []
        PictureView.loadDidEndForTesting = { ends.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.loadDidEndForTesting = nil }
        let (window, _) = self.host(picture("p.png", documentURL: document))
        defer { close(window) }
        spin(until: { ends.contains { !$0.cancelled } }, "the first load: missing")
        XCTAssertNil(ends.last?.grantCardFile, "control: the error card, no Grant card")

        let file = dir.appendingPathComponent("p.png")
        try Self.png(width: 20, height: 20).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        XCTAssertFalse(FileManager.default.isReadableFile(atPath: file.path), "precondition: unreadable")
        let before = ends.count
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        spin(until: { ends.dropFirst(before).contains { !$0.cancelled } }, "the look ended")
        XCTAssertEqual(panels.asked, [], "a look again never asks")
        XCTAssertEqual(ends.last?.grantCardFile?.lastPathComponent, "p.png", "the Grant card")

        let clicked = ends.count
        pressGrant()
        spin(until: { ends.dropFirst(clicked).contains { !$0.cancelled } }, "the click answered")
        XCTAssertEqual(panels.asked, [FolderAccessBroker.canonicalPath(dir)], "the reader's click asks")
        XCTAssertEqual(ends.last?.grantCardFile?.lastPathComponent, "p.png", "declined: the card again")
    }

    /// A Grant click and a reload in the same run-loop turn (rev-b4
    /// finding 4): the look never replaces the click's request, so the
    /// click asks — even for the folder declined before. Before: the look
    /// took its place and the click was lost.
    @MainActor
    func testAGrantClickIsNeverReplacedByALookInTheSameTurn() throws {
        let (panels, window, ends) = try declinedRow()
        defer { close(window) }
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let clicked = ends.value.count
        pressGrant()
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        spin(until: { ends.value.dropFirst(clicked).contains { !$0.cancelled } }, "the click answered")
        XCTAssertEqual(panels.asked.count, 2, "the click asked again: \(panels.asked)")
    }

    /// The same while the click's load runs (its decode held): a look then
    /// would cancel it before it asks — the click is answered first.
    @MainActor
    func testAGrantClickIsNeverReplacedByALookWhileItsLoadRuns() throws {
        let (panels, window, ends) = try declinedRow()
        defer { close(window) }
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let gate = ImageLoader.fileDecodes.hold(dir.appendingPathComponent("p.png"))
        let clicked = ends.value.count
        pressGrant()
        spin(until: { gate.arrivals == 1 }, "the click's load running")
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        gate.open()
        spin(until: { ends.value.dropFirst(clicked).contains { !$0.cancelled } }, "the click answered")
        XCTAssertEqual(panels.asked.count, 2, "the click asked again: \(panels.asked)")
    }

    /// A look heard while a Grant click is answered is deferred to the end
    /// of the click's run, never dropped (rev-b5 finding 2). The panel
    /// grants; the click's retry has read the old picture (100×400, held
    /// after its decode); another program replaces it (20×80) and the window
    /// reloads; the hold opens: the click's run shows what it read, then the
    /// look shows the new picture at its height. Before, the look was
    /// dropped and the row kept the old picture until the next reload.
    @MainActor
    func testALookWhileAGrantClickIsAnsweredIsDeferredNeverDropped() throws {
        let document = dir.appendingPathComponent("doc.md")
        try Data("x\n".utf8).write(to: document)
        let file = dir.appendingPathComponent("p.png")
        let old = Date(timeIntervalSinceNow: -3600)
        try Self.png(width: 100, height: 400).write(to: file)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let panels = Panels()
        var retry: FileDecodeCounter.Gate?
        PictureView.folderAccessForTesting = FolderAccessBroker(environment: .init(
            isSandboxed: true,
            savedFolders: { [] },
            restore: { _ in .notSaved },
            waitUntilReady: {},
            prompt: { folder in
                // The first load's panel is declined; the click's grants:
                // the picture is readable now, and its retry's decode held.
                panels.asked.append(FolderAccessBroker.canonicalPath(folder))
                if panels.asked.count == 1 { return nil }
                try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
                retry = ImageLoader.fileDecodes.holdAfterDecode(file)
                return folder
            },
            save: { _ in true },
            didGrant: { _ in }))
        let ends = Ends()
        PictureView.loadDidEndForTesting = { ends.value.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let (window, host) = self.host(picture("p.png", documentURL: document))
        defer { close(window) }
        spin(until: { ends.value.contains { !$0.cancelled } }, "the first load answered")
        XCTAssertEqual(ends.value.last?.grantCardFile?.lastPathComponent, "p.png", "control: the Grant card")

        let clicked = ends.value.count
        pressGrant()
        spin(until: { (retry?.arrivals ?? 0) == 1 }, "the click's retry has read the old bytes")
        try Self.png(width: 20, height: 80).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        retry?.open()
        spin(until: { ends.value.dropFirst(clicked).contains { !$0.cancelled } }, "the click's run ended")
        XCTAssertEqual(ends.value.dropFirst(clicked).first { !$0.cancelled }?.shown?.size,
                       NSSize(width: 100, height: 400), "control: the click's run showed what it had read")
        spin(until: { ends.value.last?.shown?.size == NSSize(width: 20, height: 80) }, "the deferred look")
        XCTAssertEqual(ends.value.last?.shown?.size, NSSize(width: 20, height: 80),
                       "the picture after the reload, never the bytes the click read before it")
        XCTAssertEqual(height(host), Self.shownHeight(20, 80), accuracy: 0.5)
        XCTAssertEqual(panels.asked.count, 2, "control: the first load and the click asked, the look never")
    }

    /// The deferral's read case: a cell reused for another local picture
    /// right after a Grant click runs that picture's first load under the
    /// click's request, and a look heard during it waits for it, never
    /// dropped. q.png's first load has read the old picture (held after its
    /// decode); q.png is replaced and the window reloads; the hold opens:
    /// the row ends on the new picture.
    @MainActor
    func testALookDuringTheFirstLoadOfACellReusedAfterAGrantClickIsNeverDropped() throws {
        let (_, window, ends) = try declinedRow()
        defer { close(window) }
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let host = try XCTUnwrap(window.contentView as? NSHostingView<PictureView>)
        let old = Date(timeIntervalSinceNow: -3600)
        let q = dir.appendingPathComponent("q.png")
        try Self.png(width: 100, height: 400).write(to: q)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: q.path)
        let read = ImageLoader.fileDecodes.holdAfterDecode(q)
        let clicked = ends.value.count
        pressGrant()
        host.rootView = picture("q.png", documentURL: dir.appendingPathComponent("doc.md"))
        spin(until: { read.arrivals == 1 }, "q's first load has read the old bytes")
        try Self.png(width: 20, height: 80).write(to: q, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: q.path)
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        read.open()
        let firstLoad = { ends.value.dropFirst(clicked).first { $0.url == "q.png" && !$0.cancelled } }
        spin(until: { firstLoad() != nil }, "q's first load ended")
        XCTAssertEqual(firstLoad()?.shown?.size, NSSize(width: 100, height: 400),
                       "control: the first load showed what it had read")
        spin(until: { ends.value.last?.shown?.size == NSSize(width: 20, height: 80) }, "the deferred look")
        XCTAssertEqual(ends.value.last?.shown?.size, NSSize(width: 20, height: 80), "the picture after the reload")
        XCTAssertEqual(height(host), Self.shownHeight(20, 80), accuracy: 0.5)
    }

    /// The guard never sticks (rev-b5 P2): the click's run is cancelled
    /// (the row left the window while its load was held), the row comes
    /// back with the picture readable meanwhile and shows it, and a later
    /// reload's look still reaches it.
    @MainActor
    func testAfterACancelledGrantClickALaterReloadStillReachesTheRow() throws {
        let (_, window, ends) = try declinedRow()
        defer { close(window) }
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let file = dir.appendingPathComponent("p.png")
        let host = try XCTUnwrap(window.contentView as? NSHostingView<PictureView>)
        let gate = ImageLoader.fileDecodes.hold(file)
        let clicked = ends.value.count
        pressGrant()
        spin(until: { gate.arrivals == 1 }, "the click's first load running")
        window.contentView = nil
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: file.path)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: file.path)
        gate.open()
        spin(until: { ends.value.count > clicked }, "the click's run ended")
        XCTAssertTrue(ends.value[clicked].cancelled, "control: out of the window cancels the click's run")
        let back = ends.value.count
        window.contentView = host
        spin(until: { ends.value.dropFirst(back).contains { !$0.cancelled } }, "the row's run after it came back")
        XCTAssertEqual(ends.value.last?.shown?.size, NSSize(width: 20, height: 20), "readable now: shown")

        try Self.png(width: 20, height: 80).write(to: file, options: .atomic)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: file.path)
        let looked = ends.value.count
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        spin(until: { ends.value.dropFirst(looked).contains { !$0.cancelled } }, "the later look ran")
        XCTAssertEqual(ends.value.last?.shown?.size, NSSize(width: 20, height: 80), "the later look shows the new picture")
    }

    // MARK: - Never while ANY window edits (constraint 26, rev-b5 finding 3)

    /// Two documents in one folder, a Source Edit session open on the first;
    /// another program added `![](p.png)` to the second, whose window shows
    /// the new row. Its first load finds the picture unreadable and nothing
    /// in the folder was asked: no panel (it is app-modal and would take the
    /// keyboard from the window being edited), the Grant card; the reader's
    /// click asks, session or not. Before, the second document was not
    /// edited itself, so its row raised the panel.
    @MainActor
    func testWhileAnyWindowEditsAFirstLoadShowsTheGrantCardAndNeverAsks() throws {
        let (panels, ends, edited, other) = try unreadablePictureOfTwoDocuments()
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let session = UUID()
        SandboxAccessManager.shared.setEditing(edited, window: session, true)
        defer { SandboxAccessManager.shared.setEditing(edited, window: session, false) }
        XCTAssertFalse(SandboxAccessManager.shared.isEditing(other), "control: the second document is not edited")

        let (window, _) = host(picture("p.png", documentURL: other))
        defer { close(window) }
        spin(until: { ends.value.contains { !$0.cancelled } }, "the first load answered")
        XCTAssertEqual(panels.asked, [], "no panel while a window edits")
        XCTAssertEqual(ends.value.last?.grantCardFile?.lastPathComponent, "p.png", "the Grant card")

        let clicked = ends.value.count
        pressGrant()
        spin(until: { ends.value.dropFirst(clicked).contains { !$0.cancelled } }, "the click answered")
        XCTAssertEqual(panels.asked, [FolderAccessBroker.canonicalPath(dir)], "the reader's click asks")
    }

    /// When the last session ends nothing asks by itself: the row keeps its
    /// Grant card, also when a reload makes the folder's pictures look again
    /// (a look passes a row on its card by), until it is clicked, a grant
    /// covers it, or a row of the picture loads anew: that later first load
    /// asks, once (the folder is then declined for the session).
    @MainActor
    func testWhenTheLastSessionEndsOnlyALaterFirstLoadAsks() throws {
        let (panels, ends, edited, other) = try unreadablePictureOfTwoDocuments()
        defer { PictureView.folderAccessForTesting = nil; PictureView.loadDidEndForTesting = nil }
        let session = UUID()
        SandboxAccessManager.shared.setEditing(edited, window: session, true)
        defer { SandboxAccessManager.shared.setEditing(edited, window: session, false) }
        let (window, _) = host(picture("p.png", documentURL: other))
        defer { close(window) }
        spin(until: { ends.value.contains { !$0.cancelled } }, "the first load answered")
        XCTAssertEqual(ends.value.last?.grantCardFile?.lastPathComponent, "p.png", "control: the Grant card")

        SandboxAccessManager.shared.setEditing(edited, window: session, false)
        XCTAssertFalse(SandboxAccessManager.shared.isEditingAnywhere)
        let cardRuns = ends.value.count
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: dir)
        // A new row of the picture (spelled `./p.png` only to tell its runs
        // apart). A look the card row took would have ended within its task's
        // first step, before this row's load has even read the file.
        let (later, _) = host(picture("./p.png", documentURL: other))
        defer { close(later) }
        spin(until: { ends.value.contains { $0.url == "./p.png" && !$0.cancelled } }, "the later first load answered")
        XCTAssertEqual(panels.asked, [FolderAccessBroker.canonicalPath(dir)], "the later first load asked, once")
        XCTAssertEqual(ends.value.dropFirst(cardRuns).filter { $0.url == "p.png" }.count, 0,
                       "the card row did not run again: nothing asked by itself")
        XCTAssertEqual(ends.value.last { $0.url == "p.png" }?.grantCardFile?.lastPathComponent, "p.png",
                       "the card stays")

        let (third, _) = host(picture("././p.png", documentURL: other))
        defer { close(third) }
        spin(until: { ends.value.contains { $0.url == "././p.png" && !$0.cancelled } }, "a third first load answered")
        XCTAssertEqual(panels.asked.count, 1, "declined this session: asked once")
    }

    // MARK: - The sequence

    /// A (40×40) shown; A rewritten in place (100×400) and the window
    /// reloads; the cell then shows B (cached, 20×80) at the given moment.
    /// B's row ends with B's picture at B's height, and never shows A's.
    @MainActor
    private func reloadThenShowB(_ swap: Swap, file: StaticString = #filePath, line: UInt = #line) throws {
        let fixture = try makeFixture()
        var ends: [End] = []
        PictureView.loadDidEndForTesting = { ends.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        defer { PictureView.loadDidEndForTesting = nil }
        let (window, host) = self.host(picture("a.png", fixture))
        defer { close(window) }
        spin(until: { ends.contains { $0.url == "a.png" && $0.shown?.size == NSSize(width: 40, height: 40) } },
             "A shown", file: file, line: line)
        XCTAssertEqual(height(host), fixture.aHeight, accuracy: 0.5, "control: A at its height", file: file, line: line)

        try Self.png(width: 100, height: 400).write(to: fixture.a)
        try FileManager.default.setAttributes([.modificationDate: fixture.old.addingTimeInterval(60)],
                                              ofItemAtPath: fixture.a.path)
        let gate = ImageLoader.fileDecodes.hold(fixture.a)
        let before = ends.count
        NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged,
                                        object: fixture.document.deletingLastPathComponent())
        switch swap {
        case .atOnce:
            break
        case .afterOneRunLoopTurn:
            RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.001))
        case .whileTheLookDecodes:
            spin(until: { gate.arrivals == 1 }, "A's look decoding", file: file, line: line)
        }
        host.rootView = picture("b.png", fixture)
        var heights: [CGFloat] = []
        spin(until: {
            heights.append(height(host))
            return ends.dropFirst(before).contains { $0.url == "b.png" && !$0.cancelled }
        }, "B shown", file: file, line: line)
        gate.open()
        if gate.arrivals > 0 {
            spin(until: { ends.dropFirst(before).contains { $0.url == "a.png" } }, "A's look ended",
                 file: file, line: line)
        }
        heights.append(height(host))
        XCTAssertTrue(ends.last?.shown === fixture.b, "B's row shows B, never A's late answer", file: file, line: line)
        XCTAssertEqual(height(host), fixture.bHeight, accuracy: 0.5, file: file, line: line)
        XCTAssertFalse(heights.contains { abs($0 - fixture.newAHeight) < 0.5 },
                       "never A's new height in B's row: \(heights)", file: file, line: line)
        for end in ends.dropFirst(before) where end.url == "a.png" {
            XCTAssertTrue(end.cancelled, "A's look ended cancelled", file: file, line: line)
        }
        if swap == .whileTheLookDecodes {
            XCTAssertEqual(gate.arrivals, 1, "control: A's look really was decoding", file: file, line: line)
        }
    }

    // MARK: - Helpers

    private struct Fixture {
        let document: URL
        let a: URL
        /// B's cached instance: what B's row must show.
        let b: NSImage
        /// Dates far from "now", so every stamp is trusted (never racy).
        let old: Date
        let aHeight: CGFloat
        let newAHeight: CGFloat
        let bHeight: CGFloat
    }

    private func makeFixture() throws -> Fixture {
        let document = dir.appendingPathComponent("doc.md")
        try Data("x\n".utf8).write(to: document)
        let old = Date(timeIntervalSinceNow: -3600)
        let bURL = dir.appendingPathComponent("b.png")
        try Self.png(width: 20, height: 80).write(to: bURL)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: bURL.path)
        let b = try XCTUnwrap(ImageLoader.loadSync(raw: "b.png", source: .file(bURL), maxPixel: ImageLoader.displayMaxPixel))
        let a = dir.appendingPathComponent("a.png")
        try Self.png(width: 40, height: 40).write(to: a)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: a.path)
        return Fixture(document: document, a: a, b: b, old: old, aHeight: Self.shownHeight(40, 40),
                       newAHeight: Self.shownHeight(100, 400), bHeight: Self.shownHeight(20, 80))
    }

    /// The folders a broker's panel was opened at (canonical paths).
    private final class Panels {
        var asked: [String] = []
    }

    /// The run ends a picture reported, shared with the test by reference.
    private final class Ends {
        var value: [End] = []
    }

    /// A sandboxed broker whose panel the reader always cancels.
    @MainActor
    private func decliningBroker(_ panels: Panels) -> FolderAccessBroker {
        FolderAccessBroker(environment: .init(
            isSandboxed: true,
            savedFolders: { [] },
            restore: { _ in .notSaved },
            waitUntilReady: {},
            prompt: { folder in
                panels.asked.append(FolderAccessBroker.canonicalPath(folder))
                return nil
            },
            save: { _ in false },
            didGrant: { _ in }))
    }

    /// `p.png` exists but may not be read; its row asked once at its first
    /// load, the reader declined, and the row shows its Grant card. The
    /// caller resets the two test hooks.
    @MainActor
    private func declinedRow() throws -> (Panels, NSWindow, Ends) {
        let document = dir.appendingPathComponent("doc.md")
        try Data("x\n".utf8).write(to: document)
        let file = dir.appendingPathComponent("p.png")
        try Self.png(width: 20, height: 20).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let panels = Panels()
        PictureView.folderAccessForTesting = decliningBroker(panels)
        let ends = Ends()
        PictureView.loadDidEndForTesting = { ends.value.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        let (window, _) = self.host(picture("p.png", documentURL: document))
        spin(until: { ends.value.contains { !$0.cancelled } }, "the first load answered")
        XCTAssertEqual(panels.asked, [FolderAccessBroker.canonicalPath(dir)], "control: the first load asked")
        XCTAssertEqual(ends.value.last?.grantCardFile?.lastPathComponent, "p.png", "control: the Grant card")
        return (panels, window, ends)
    }

    /// Two documents in the test's folder (the first to be edited) and an
    /// unreadable `p.png` beside them; nothing asked yet (a declining
    /// broker). The caller resets the two test hooks.
    @MainActor
    private func unreadablePictureOfTwoDocuments() throws -> (Panels, Ends, URL, URL) {
        let edited = dir.appendingPathComponent("doc1.md"), other = dir.appendingPathComponent("doc2.md")
        try Data("x\n".utf8).write(to: edited)
        try Data("![](p.png)\n".utf8).write(to: other)
        let file = dir.appendingPathComponent("p.png")
        try Self.png(width: 20, height: 20).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: file.path)
        let panels = Panels()
        PictureView.folderAccessForTesting = decliningBroker(panels)
        let ends = Ends()
        PictureView.loadDidEndForTesting = { ends.value.append(End(url: $0, cancelled: $1, shown: $2, grantCardFile: $3)) }
        return (panels, ends, edited, other)
    }

    /// Clicks the Grant card of the row (`PictureView.pressGrantForTesting`
    /// runs the button's own action; a hosted SwiftUI button exposes no
    /// accessibility node to press in a test).
    @MainActor
    private func pressGrant() {
        NotificationCenter.default.post(name: PictureView.pressGrantForTesting, object: nil)
    }

    /// The row height of a picture of this pixel size in the 400 pt column.
    private static func shownHeight(_ width: CGFloat, _ height: CGFloat) -> CGFloat {
        BlockLayout.ImageBlock.pictureSize(imageSize: CGSize(width: width, height: height), htmlWidth: nil,
                                           fontScale: 1, contentWidth: 400).height
    }

    @MainActor
    private func picture(_ raw: String, _ fixture: Fixture) -> PictureView {
        picture(raw, documentURL: fixture.document)
    }

    @MainActor
    private func picture(_ raw: String, documentURL: URL) -> PictureView {
        PictureView(url: raw, alt: raw, width: nil, link: nil, theme: MarkdownTheme.cached(for: .light),
                    documentURL: documentURL, fontScale: 1, contentWidth: 400, heightCache: nil,
                    style: .block, onEnlarge: { _ in }, onLink: { _ in })
    }

    @MainActor
    private func host(_ view: PictureView) -> (NSWindow, NSHostingView<PictureView>) {
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 500, height: 700),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let host = NSHostingView(rootView: view)
        window.contentView = host
        return (window, host)
    }

    @MainActor
    private func close(_ window: NSWindow) {
        window.contentView = nil
        window.close()
    }

    @MainActor
    private func height(_ host: NSHostingView<PictureView>) -> CGFloat {
        host.layoutSubtreeIfNeeded()
        return host.fittingSize.height
    }

    /// Runs the main run loop until `condition` holds (at most 15 s: an
    /// upper bound only, constraint 28).
    @MainActor
    private func spin(until condition: () -> Bool, _ what: String,
                      file: StaticString = #filePath, line: UInt = #line) {
        let deadline = Date(timeIntervalSinceNow: 15)
        while !condition(), Date() < deadline {
            autoreleasepool { RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.005)) }
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)", file: file, line: line)
    }

    private static func png(width: Int, height: Int) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.4, blue: 0.9, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }
}

// MARK: - Shims for compiling `ImageBlockView.swift` into the tests

// Two of the file's dependencies live in files the test target does not
// compile (the block table and the diagram views). Neither touches a
// picture's state or loads: the hover only shows a linked picture's enlarge
// button, the zoom view is the diagram preview overlay. Should either file
// join the test target, delete its shim here.
extension View {
    func documentHover(perform action: @escaping (Bool) -> Void) -> some View {
        onHover(perform: action)
    }
}

struct MermaidZoomView: View {
    let source: String
    let theme: MarkdownTheme
    let onClose: () -> Void

    var body: some View { EmptyView() }
}
