import XCTest
import SwiftUI
import AppKit
import WebKit

/// Since 1.17 a closed document window gives its memory back.
///
/// The document view itself (`MarkdownView`) is not in the test target. These
/// tests host stand-ins that use the SAME pieces the view uses
/// (`DocumentLifetime.swift`), in real windows that are never shown, close the
/// windows and check weak references. They prove each piece lets go; that the
/// real view uses them is shown by a probe (the app's sources, the real
/// view).
///
/// Negative controls (each made by hand, each fails its test):
/// - `WeakWindowRef` holding the window strongly →
///   `testAViewThatKnowsItsWindowLetsTheClosedWindowGo`;
/// - `DocumentWindowClosing` calling `onClose` inside the post instead of
///   after it → `testTheCloseRunsOnceAfterTheGuardAndTheReadingPlace`;
/// - `DocumentWindowClosing.isClosing` answering no →
///   `testAMonitorTheViewInstalledGoesWhenItsWindowCloses`;
///   answering yes for any window →
///   `testOnlyTheViewsOwnWindowClosingCounts`;
/// - `FocusedDocumentAction` holding the relay strongly →
///   `testWhatTheMenuKeepsOfAClosedWindowReachesNothing`;
/// - a closure or a reference stored in a published value →
///   `testWhatTheDocumentPublishesForTheMenuIsAWeakRelayAndPlainValues`;
/// - `WeakScriptMessageHandler` holding its handler strongly (or the handler
///   added to the controller directly, as before) →
///   `testWhatAPagesControllerKeepsLetsItsHandlerGo`;
/// - `DocumentWindowClosing.close` releasing before `beforeRelease` →
///   `testAClosedWindowsPlaceIsStoredAndItsDocumentReleased` and
///   `testTheCloseRunsOnceAfterTheGuardAndTheReadingPlace`;
/// - a `FocusedValueKey` typed `() -> Void` added to MarkdownExport.swift →
///   `testEveryFocusedValueKeyOfTheAppIsACommandOrPlainValues`.
/// What only the real view shows (a strong window put back in `MarkdownView`,
/// its close point removed, a late parse after the close, the reading place of
/// the real list) is checked by a probe outside the unit tests.
final class DocumentLifetimeTests: XCTestCase {

    // MARK: - The window, held weakly

    /// A view that remembers its window in its own state (as the document
    /// view does, for its key monitor and its pills) keeps neither the window
    /// nor its other state alive once the window is closed and released.
    @MainActor
    func testAViewThatKnowsItsWindowLetsTheClosedWindowGo() {
        weak var weakWindow: NSWindow?
        weak var weakParse: DocumentContentStandIn?
        autoreleasepool {
            let parse = DocumentContentStandIn()
            weakParse = parse
            let window = Self.offscreenWindow()
            weakWindow = window
            window.contentView = NSHostingView(rootView: WindowAwareDocument(parse: parse))
            Self.spin(until: { parse.knowsWindow }, window: window)
            XCTAssertTrue(parse.knowsWindow, "the stand-in learned its window")
            window.close()
        }
        Self.spin(until: { weakWindow == nil && weakParse == nil })
        XCTAssertNil(weakWindow, "the closed window outlived its view's reference to it")
        XCTAssertNil(weakParse, "the document's state outlived its window")
    }

    // MARK: - The one close point

    /// The one close point lets the formula caches go
    /// when the window it closes was the last document window — after the
    /// document's own release — and keeps them while another document
    /// window is open (`ClosedDocumentCaches`, the registry of
    /// `WindowTabbing`). Control: the close point not asking.
    @MainActor
    func testTheLastDocumentWindowsCloseLetsTheFormulaCachesGo() {
        // No host app: the engine reads its fonts from the source tree (restored after).
        let fonts = MathFontsBundle.overrideURL
        MathFontsBundle.overrideURL = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("QuickMD/SwiftMath/mathFonts.bundle")
        defer { MathFontsBundle.overrideURL = fonts }
        func formulaKept() -> () -> Bool {
            weak var display: MTMathListDisplay?
            autoreleasepool {
                display = MathFormula.displayBlock("a + b = \\text{" + UUID().uuidString + "}", fontSize: 20,
                                                   textColor: .black, background: .white, columnWidth: 600)?.layout.display
            }
            return { display != nil }
        }
        func closeADocument() -> CloseRecorder {
            let recorder = CloseRecorder()
            let window = Self.offscreenWindow()
            window.contentView = NSHostingView(rootView: ClosingDocument(recorder: recorder))
            Self.spin(until: { recorder.knowsWindow }, window: window)
            window.close()
            Self.spin(until: { recorder.events.contains("close") })
            Self.turnRunLoop(for: 0.1)
            return recorder
        }
        // Another document window is open (registered, shown): the caches stay.
        var keptWhileOpen = false
        autoreleasepool {
            let open = ShownWindowStandIn(contentRect: NSRect(x: 0, y: 0, width: 100, height: 100),
                                          styleMask: [.titled], backing: .buffered, defer: true)
            open.isReleasedWhenClosed = false
            WindowTabbing.registerDocumentWindow(open)
            let kept = formulaKept()
            XCTAssertTrue(kept())
            XCTAssertEqual(closeADocument().events.last, "close")
            keptWhileOpen = kept()
        }
        XCTAssertTrue(keptWhileOpen, "another document window is open: the caches stay")
        // The last one closes: they go.
        let kept = formulaKept()
        XCTAssertTrue(kept())
        XCTAssertEqual(closeADocument().events.last, "close")
        XCTAssertFalse(kept(), "the last document window closed: a formula is still kept")
    }

    /// The close runs once, on the turn after the window's `willClose` —
    /// after the Source Edit guard resolved unsaved text inside the post (the
    /// real `EditCloseGuard`, installed after the view appeared, as the
    /// session installs it once the buffer is dirty) and after the reading
    /// place was stored inside the post (`beforeRelease`).
    @MainActor
    func testTheCloseRunsOnceAfterTheGuardAndTheReadingPlace() {
        let recorder = CloseRecorder()
        let window = Self.offscreenWindow()
        window.contentView = NSHostingView(rootView: ClosingDocument(recorder: recorder, storesPlace: true))
        Self.spin(until: { recorder.knowsWindow }, window: window)
        XCTAssertTrue(recorder.knowsWindow)
        let closeGuard = EditCloseGuard.install(on: window, handlers: EditCloseGuard.Handlers(
            isDirty: { true },
            confirm: { _, completion in completion(false) },
            resolveSynchronously: { _ in recorder.events.append("guard") }))
        window.close()
        XCTAssertEqual(Set(recorder.events), ["guard", "place"], "nothing of the view's close inside the post")
        Self.spin(until: { recorder.events.count >= 3 })
        Self.turnRunLoop(for: 0.2)
        XCTAssertEqual(recorder.events.count, 3)
        XCTAssertEqual(recorder.events.last, "close", "the close ran before the guard or the place, or twice")
        XCTAssertTrue(closeGuard.isClosed)
    }

    /// The reading place of a closed window is stored — in the preferences
    /// domain, read back by a fresh store over a fresh `UserDefaults` of the
    /// same suite, as the next launch reads it — AND its document is
    /// released. The real `ReadingPlacesStore` (over `TemporaryDefaults`);
    /// the place is read from the content, as the document view reads the
    /// list: a release before the save would store nothing.
    @MainActor
    func testAClosedWindowsPlaceIsStoredAndItsDocumentReleased() throws {
        let suite = try TemporaryDefaults("DocumentLifetimeTests")
        defer { suite.remove() }
        let store = ReadingPlacesStore(defaults: suite.defaults, mayRemember: { _ in true })
        let url = URL(fileURLWithPath: "/DocumentLifetimeTests/closed.md", isDirectory: false)
        let key = ReadingPlaces.key(for: url, canonicalPath: nil)
        let token = UUID()
        store.windowOpened(token)
        store.window(token, hasKey: key)
        let markdown = (0..<40).map { "Paragraph \($0) of the closed document." }.joined(separator: "\n\n")
        let blocks = MarkdownBlockParser(theme: MarkdownTheme.cached(for: .light), fontScale: 1).parse(markdown)
        let place = NavigationPlace(block: blocks[20], row: 20, offset: 40, blockHeight: 160)

        weak var weakContent: PlacedContentStandIn?
        weak var weakWindow: NSWindow?
        autoreleasepool {
            let content = PlacedContentStandIn(place: place)
            weakContent = content
            let window = Self.offscreenWindow()
            weakWindow = window
            window.contentView = NSHostingView(rootView: PlaceKeepingDocument(content: content, store: store,
                                                                             token: token, url: url))
            Self.spin(until: { content.knowsWindow }, window: window)
            XCTAssertTrue(content.knowsWindow, "the stand-in learned its window")
            window.close()
        }
        Self.spin(until: { weakContent == nil && weakWindow == nil })
        XCTAssertNil(weakContent, "the closed window's document was not released")

        let reread = ReadingPlacesStore(defaults: try XCTUnwrap(UserDefaults(suiteName: suite.suiteName)),
                                        mayRemember: { _ in true })
        let entry = reread.entry(for: url, key: key)
        XCTAssertNotNil(entry, "the closed window's place was not stored (released before it was read?)")
        XCTAssertEqual(entry?.line, place.sourceLine)
    }

    /// A close the Source Edit guard cancels (the reader chose Cancel in the
    /// unsaved-changes sheet) posts no `willClose`: the view keeps its
    /// document and its monitor. Then a clean close releases them.
    @MainActor
    func testACloseTheGuardCancelsReleasesNothing() {
        let recorder = CloseRecorder()
        var isDirty = true
        let window = Self.offscreenWindow()
        window.contentView = NSHostingView(rootView: MonitoringDocument(parse: DocumentContentStandIn(),
                                                                        recorder: recorder))
        Self.spin(until: { recorder.monitorInstalled }, window: window)
        let closeGuard = EditCloseGuard.install(on: window, handlers: EditCloseGuard.Handlers(
            isDirty: { isDirty },
            confirm: { _, completion in completion(false) },
            resolveSynchronously: { _ in }))
        XCTAssertFalse(closeGuard.windowShouldClose(window), "the guard let a dirty window close")
        Self.turnRunLoop(for: 0.2, window: window)
        XCTAssertTrue(recorder.monitorInstalled, "a cancelled close released the document")

        isDirty = false
        XCTAssertTrue(closeGuard.windowShouldClose(window))
        window.close()
        Self.spin(until: { !recorder.monitorInstalled })
        XCTAssertFalse(recorder.monitorInstalled)
    }

    /// A document restored through its read-only bookmark (sandboxed build,
    /// `DocumentWindowRestoration`) holds the access it was opened with until
    /// ITS window closes: the one close point stops it, after the release.
    @MainActor
    func testTheAccessARestoredDocumentWasOpenedWithStopsAtItsWindowsClose() {
        final class TextDocument: NSDocument {
            override func read(from data: Data, ofType typeName: String) throws {}
        }
        let recorder = CloseRecorder()
        let window = Self.offscreenWindow()
        let controller = NSWindowController(window: window)
        let document = TextDocument()
        controller.document = document
        window.contentView = NSHostingView(rootView: ClosingDocument(recorder: recorder))
        Self.spin(until: { recorder.knowsWindow }, window: window)
        let access = RestoredDocumentAccess.shared
        let before = access.heldCount
        access.hold(URL(fileURLWithPath: "/nonexistent/restored.md"), for: document)
        XCTAssertEqual(access.heldCount, before + 1)

        window.close()
        Self.spin(until: { recorder.events.contains("close") })
        Self.spin(until: { access.heldCount == before })
        XCTAssertEqual(access.heldCount, before, "stopped at the document window's close")
        withExtendedLifetime(controller) {}
    }

    /// Only the `willClose` of the view's own window counts: hiding it, a
    /// miniaturise, another window's close (a sheet, another tab) do nothing.
    @MainActor
    func testOnlyTheViewsOwnWindowClosingCounts() {
        let recorder = CloseRecorder()
        let window = Self.offscreenWindow()
        window.contentView = NSHostingView(rootView: ClosingDocument(recorder: recorder))
        Self.spin(until: { recorder.knowsWindow }, window: window)
        let other = Self.offscreenWindow()
        other.close()
        window.orderOut(nil)
        NotificationCenter.default.post(name: NSWindow.willMiniaturizeNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: nil)
        Self.turnRunLoop(for: 0.2, window: window)
        XCTAssertEqual(recorder.events, [], "not this window's close")
        XCTAssertFalse(DocumentWindowClosing.isClosing(other, window: window))
        XCTAssertFalse(DocumentWindowClosing.isClosing(window, window: nil), "no window known yet")

        window.close()
        Self.spin(until: { !recorder.events.isEmpty })
        XCTAssertEqual(recorder.events, ["close"])
    }

    /// A view that installs a process-wide key monitor capturing its state
    /// (the document view does, for ⌘G and Esc) gets no `onDisappear` when
    /// its window closes; the close point removes the monitor, and the state
    /// it captured goes with the window.
    @MainActor
    func testAMonitorTheViewInstalledGoesWhenItsWindowCloses() {
        weak var weakWindow: NSWindow?
        weak var weakParse: DocumentContentStandIn?
        let recorder = CloseRecorder()
        autoreleasepool {
            let parse = DocumentContentStandIn()
            weakParse = parse
            let window = Self.offscreenWindow()
            weakWindow = window
            window.contentView = NSHostingView(rootView: MonitoringDocument(parse: parse, recorder: recorder))
            Self.spin(until: { parse.knowsWindow && recorder.monitorInstalled }, window: window)
            XCTAssertTrue(recorder.monitorInstalled, "the stand-in installed its monitor")
            window.close()
        }
        Self.spin(until: { weakWindow == nil && weakParse == nil })
        XCTAssertFalse(recorder.monitorInstalled, "the monitor outlived its window")
        XCTAssertNil(weakParse, "the state the monitor captured outlived the window")
        XCTAssertNil(weakWindow)
    }

    // MARK: - Menu commands

    /// A command reaches the document its relay is bound to, never another
    /// one's (one relay per window: constraint 10's per-tab routing), and
    /// nothing once the relay is unbound. An argument names its own command.
    func testACommandReachesItsOwnDocumentOnlyWhileBound() {
        let first = DocumentCommandRelay(), second = DocumentCommandRelay()
        var toFirst: [DocumentCommand] = [], toSecond: [DocumentCommand] = []
        first.bind { toFirst.append($0) }
        second.bind { toSecond.append($0) }
        let find = first.action(.find)
        let zoom = second.action(taking: MarkdownZoom.self)
        let back = first.action(taking: NavigationCommand.self)
        find()
        zoom(.bigger)
        back(.back)
        XCTAssertEqual(toFirst, [.find, .navigate(.back)])
        XCTAssertEqual(toSecond, [.zoom(.bigger)])
        XCTAssertTrue(first.isBound)

        first.unbind()
        find()
        zoom(.smaller)
        XCTAssertFalse(first.isBound)
        XCTAssertEqual(toFirst, [.find, .navigate(.back)], "an unbound relay ran a command")
        XCTAssertEqual(toSecond, [.zoom(.bigger), .zoom(.smaller)])
    }

    /// The menu keeps what a closed window published (its cached items)
    /// beyond the window. Once the window's state is gone — the relay with
    /// it, unbound at close — such a value reaches neither the relay nor the
    /// document it was bound to, and calling it does nothing.
    func testWhatTheMenuKeepsOfAClosedWindowReachesNothing() {
        weak var weakRelay: DocumentCommandRelay?
        weak var weakParse: DocumentContentStandIn?
        var keptByTheMenu: FocusedDocumentAction?
        var keptZoom: FocusedDocumentArgumentAction<MarkdownZoom>?
        var calls = 0
        autoreleasepool {
            let parse = DocumentContentStandIn()
            weakParse = parse
            // The window's state: the relay, bound to a view that holds the parse.
            var relay: DocumentCommandRelay? = DocumentCommandRelay()
            weakRelay = relay
            relay?.bind { _ in
                _ = parse.knowsWindow
                calls += 1
            }
            keptByTheMenu = relay?.action(.find)
            keptZoom = relay?.action(taking: MarkdownZoom.self)
            keptByTheMenu?()
            XCTAssertEqual(calls, 1)
            // The window closes: the relay is unbound, its state goes.
            relay?.unbind()
            relay = nil
        }
        XCTAssertNil(weakRelay, "a value the menu kept holds the relay")
        XCTAssertNil(weakParse, "a value the menu kept reaches the document")
        keptByTheMenu?()
        keptZoom?(.bigger)
        XCTAssertEqual(calls, 1, "a closed window's command ran")
    }

    /// The type-level rule behind "a focused value captures no content": the
    /// command keys carry `FocusedDocumentAction` / its argument variant (a
    /// closure does not compile there), and those hold nothing but the relay
    /// — weakly, `testWhatTheMenuKeepsOfAClosedWindowReachesNothing` — and
    /// plain values. Every other value the document publishes for the menu
    /// (its menu states) is plain values too. A stored property added to any
    /// of them that is a reference or a closure fails here.
    func testWhatTheDocumentPublishesForTheMenuIsAWeakRelayAndPlainValues() {
        let relay = DocumentCommandRelay()
        XCTAssertEqual(Self.storedProperties(of: relay.action(.find)), ["relay", "command"])
        XCTAssertEqual(Self.storedProperties(of: relay.action(taking: MarkdownZoom.self)), ["relay"])
        XCTAssertEqual(Self.storedProperties(of: relay.action(taking: FoldAllCommand.self)), ["relay"])
        XCTAssertEqual(Self.storedProperties(of: relay.action(taking: NavigationCommand.self)), ["relay"])

        let commands: [DocumentCommand] = [
            .find, .toggleContents, .copyMarkdown, .openInExternalEditor, .reload, .toggleDocumentList,
            .zoom(.bigger), .zoom(.smaller), .zoom(.actualSize), .toggleReadingMode,
            .foldAll(.foldAll), .foldAll(.unfoldAll), .navigate(.back), .navigate(.forward),
            .toggleSourceEdit, .toggleSideBySide, .saveSource, .discardSourceChanges,
        ]
        for command in commands {
            XCTAssertNil(Self.referenceOrClosure(in: relay.action(command), allowing: ["relay"]), "\(command)")
        }
        let states: [Any] = [
            SourceEditMenuState(isEditing: true, isDirty: true, isSideBySide: true),
            FoldMenuState(canFoldAll: true, hasFolds: true, isEditing: false, isSideBySide: false),
            NavigationMenuState(history: NavigationHistory(), isEditing: false, isCovered: false),
        ]
        for state in states {
            XCTAssertNil(Self.referenceOrClosure(in: state), "\(type(of: state))")
        }
    }

    // MARK: - Every focused value the app publishes

    /// What a `FocusedValueKey`'s value may be.
    private enum Published: Equatable {
        /// `FocusedDocumentAction` / `FocusedDocumentArgumentAction<…>`: the
        /// relay weakly and plain values.
        case command
        /// Plain values: no reference and no closure anywhere inside (checked
        /// on a sample, `plainSamples`).
        case plainValue
        /// `ExportWindowContext`: one instance per window, published by
        /// identity, its closures unbound at close
        /// (`testTheExportContextHoldsNothingOnceUnbound`).
        case unboundAtClose
    }

    /// THE registry: every `FocusedValueKey` the app declares, its `Value`
    /// as written there, and what that is. A key added to the app fails
    /// `testEveryFocusedValueKeyOfTheAppIsACommandOrPlainValues` until it is
    /// listed here — and a listing is checked against what it says.
    private static let focusedValueKeys: [String: (value: String, published: Published)] = [
        "FocusedDocumentTextKey": ("String", .plainValue),
        "FocusedSearchActionKey": ("FocusedDocumentAction", .command),
        "FocusedToggleToCKey": ("FocusedDocumentAction", .command),
        "FocusedCopyDocumentActionKey": ("FocusedDocumentAction", .command),
        "FocusedToggleDocumentListKey": ("FocusedDocumentAction", .command),
        "FocusedOpenInExternalEditorKey": ("FocusedDocumentAction", .command),
        "FocusedReloadDocumentKey": ("FocusedDocumentAction", .command),
        "FocusedZoomActionKey": ("FocusedDocumentArgumentAction<MarkdownZoom>", .command),
        "FocusedToggleReadingModeKey": ("FocusedDocumentAction", .command),
        "FocusedReadingModeStateKey": ("Bool", .plainValue),
        "FocusedExportNameKey": ("String", .plainValue),
        "FocusedExportDocumentLocationKey": ("ExportDocumentLocation", .plainValue),
        "FocusedExportWindowContextKey": ("ExportWindowContext", .unboundAtClose),
        "FocusedSourceEditStateKey": ("SourceEditMenuState", .plainValue),
        "FocusedToggleSourceEditKey": ("FocusedDocumentAction", .command),
        "FocusedToggleSideBySideKey": ("FocusedDocumentAction", .command),
        "FocusedSaveSourceKey": ("FocusedDocumentAction", .command),
        "FocusedDiscardSourceChangesKey": ("FocusedDocumentAction", .command),
        "FocusedFoldMenuStateKey": ("FoldMenuState", .plainValue),
        "FocusedFoldAllActionKey": ("FocusedDocumentArgumentAction<FoldAllCommand>", .command),
        "FocusedNavigationMenuStateKey": ("NavigationMenuState", .plainValue),
        "FocusedNavigationActionKey": ("FocusedDocumentArgumentAction<NavigationCommand>", .command),
    ]

    /// One value of every plain type a key publishes.
    private static let plainSamples: [String: Any] = [
        "String": "a name",
        "Bool": true,
        "ExportDocumentLocation": ExportDocumentLocation(url: URL(fileURLWithPath: "/a/b.md")),
        "SourceEditMenuState": SourceEditMenuState(isEditing: true, isDirty: true, isSideBySide: true),
        "FoldMenuState": FoldMenuState(canFoldAll: true, hasFolds: true, isEditing: false, isSideBySide: false),
        "NavigationMenuState": NavigationMenuState(history: NavigationHistory(), isEditing: false, isCovered: false),
    ]

    /// Every `FocusedValueKey` declared in the app's sources (the source tree
    /// this test was compiled from, `QuickMD/`: what CI checks out too), with
    /// its `Value` as written, and how often the protocol is named in code
    /// (comments stripped) — a declaration in a form this reader misses
    /// shows as a difference.
    private static func declaredFocusedValueKeys() throws -> (keys: [String: String], mentions: Int) {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD", isDirectory: true)
        let files = (FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)?.allObjects ?? [])
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" }
        let declaration = try NSRegularExpression(pattern: #"(?:struct|enum|class|extension)\s+(\w+)(?:<[^>{]*>)?\s*:[^{]*\bFocusedValueKey\b[^{]*\{\s*typealias\s+Value\s*=\s*([^\n]+)"#)
        var keys: [String: String] = [:]
        var mentions = 0
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            let code = text.split(separator: "\n", omittingEmptySubsequences: false).map { line -> Substring in
                guard let comment = line.range(of: "//") else { return line }
                return line[..<comment.lowerBound]
            }.joined(separator: "\n")
            mentions += code.components(separatedBy: "FocusedValueKey").count - 1
            for match in declaration.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
                guard let name = Range(match.range(at: 1), in: code), let value = Range(match.range(at: 2), in: code)
                else { continue }
                keys[String(code[name])] = code[value].trimmingCharacters(in: .whitespaces)
            }
        }
        return (keys, mentions)
    }

    /// The menu keeps the focused values it last read after their window has
    /// closed, so none may reach the document. Every `FocusedValueKey`
    /// the app declares (read from its sources) is in the registry above with
    /// the type it declares, and that type is a command (a weak relay and
    /// plain values), plain values (no reference or closure inside, checked
    /// on a sample), or the export context (unbound at close). A key typed
    /// with a closure — which compiles — fails here.
    func testEveryFocusedValueKeyOfTheAppIsACommandOrPlainValues() throws {
        let declared = try Self.declaredFocusedValueKeys()
        XCTAssertGreaterThanOrEqual(declared.keys.count, Self.focusedValueKeys.count,
                                    "fewer key declarations read than listed: are the app's sources at \(#filePath)/../../QuickMD?")
        XCTAssertEqual(declared.mentions, declared.keys.count,
                       "FocusedValueKey is named \(declared.mentions) times in the app's code but \(declared.keys.count) declarations were read: a key declared in a form this test cannot read")
        for (key, value) in declared.keys.sorted(by: { $0.key < $1.key }) {
            guard let listed = Self.focusedValueKeys[key] else {
                XCTFail("\(key) (Value = \(value)) is not in the focused-value registry: list it as a command or as plain values")
                continue
            }
            XCTAssertEqual(listed.value, value, "\(key) declares \(value); the registry says \(listed.value)")
            switch listed.published {
            case .command:
                XCTAssertTrue(value == "FocusedDocumentAction"
                              || value.range(of: #"^FocusedDocumentArgumentAction<\w+>$"#,
                                             options: .regularExpression) != nil,
                              "\(key): a command is a FocusedDocumentAction, never \(value)")
            case .plainValue:
                XCTAssertFalse(value.contains("->"), "\(key): a closure is not a plain value")
                if let sample = Self.plainSamples[value] {
                    XCTAssertNil(Self.referenceOrClosure(in: sample), "\(key): \(value) holds a reference or a closure")
                } else {
                    XCTFail("\(key): no sample of \(value) to check (add one to plainSamples)")
                }
            case .unboundAtClose:
                XCTAssertEqual(value, "ExportWindowContext", "\(key): only the export context is unbound at close")
            }
        }
        for key in Self.focusedValueKeys.keys.sorted() where declared.keys[key] == nil {
            XCTFail("the registry lists \(key), which the app does not declare")
        }
    }

    /// The export context's closures read the document view while bound;
    /// once unbound (the view does it at close), they hold nothing of it.
    func testTheExportContextHoldsNothingOnceUnbound() {
        let context = ExportWindowContext()
        weak var weakContent: DocumentContentStandIn?
        autoreleasepool {
            let content = DocumentContentStandIn()
            weakContent = content
            context.currentText = { content.knowsWindow ? "seen" : "text" }
            context.isEditing = { content.knowsWindow }
            context.showMessage = { _, _ in _ = content.knowsWindow }
            XCTAssertEqual(context.currentText(), "text")
            context.unbind()
        }
        XCTAssertNil(weakContent, "an unbound export context still holds the view's state")
        XCTAssertNil(context.currentText())
    }

    // MARK: - A diagram's page

    /// WebKit keeps a page's `WKUserContentController` after its web view is
    /// gone (`leaks --trace` of a closed diagram document: WebKit's table of
    /// controller proxies → the controller → its message handler). What the
    /// controller holds must not keep the handler — the inline diagram's
    /// coordinator, whose closures reach the document view. The controller
    /// here, kept alive by the test, stands for the one WebKit keeps; the
    /// messages still arriving is `MermaidTemplateTests`'
    /// `testAReportReachesItsHostThroughTheWeakForwarder`.
    func testWhatAPagesControllerKeepsLetsItsHandlerGo() {
        let controller = WKUserContentController()
        weak var weakHandler: MessageRecorder?
        autoreleasepool {
            let handler = MessageRecorder()
            weakHandler = handler
            let forwarder = WeakScriptMessageHandler(handler)
            controller.add(forwarder, name: "mermaidHeight")
            controller.add(forwarder, name: "mermaidGeometry")
            XCTAssertTrue(forwarder.handler === handler, "the forwarder names its handler")
        }
        XCTAssertNil(weakHandler, "the page's controller kept its message handler")
        withExtendedLifetime(controller) {}
    }

    // MARK: - Fixtures

    /// The labels of a value's stored properties.
    static func storedProperties(of value: Any) -> [String] {
        Mirror(reflecting: value).children.compactMap(\.label)
    }

    /// Where inside `value` a reference (a class instance) or a function is
    /// stored, as a path of property labels; nil when it holds plain values
    /// only. Top-level labels in `allowing` are skipped.
    static func referenceOrClosure(in value: Any, allowing: Set<String> = [], path: String = "") -> String? {
        // Foundation's value types are plain values, however they are built
        // inside (a URL may wrap an NSURL).
        if value is URL || value is Date || value is Data || value is UUID { return nil }
        let mirror = Mirror(reflecting: value)
        if mirror.displayStyle == .class { return path.isEmpty ? "self" : path }
        if String(describing: type(of: value)).contains("->") { return path.isEmpty ? "self" : path }
        for child in mirror.children {
            let label = child.label ?? "_"
            if path.isEmpty, allowing.contains(label) { continue }
            if let found = referenceOrClosure(in: child.value, path: path + "." + label) { return found }
        }
        return nil
    }

    /// Turns the run loop for `seconds` before a NEGATIVE assertion only: a
    /// close that must not come is queued on the main queue inside the post,
    /// so the first turn would already run it.
    @MainActor
    static func turnRunLoop(for seconds: TimeInterval, window: NSWindow? = nil) {
        let end = Date(timeIntervalSinceNow: seconds)
        repeat {
            autoreleasepool {
                window?.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        } while Date() < end
    }

    /// A titled, closable window far off screen, never ordered in.
    @MainActor
    static func offscreenWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -30_000, y: -30_000, width: 400, height: 300),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        return window
    }

    /// Turns the run loop (laying `window` out) until `condition` holds, at
    /// most 10 s: a bound for a loaded machine, never a measurement.
    @MainActor
    static func spin(until condition: () -> Bool, window: NSWindow? = nil) {
        let deadline = Date(timeIntervalSinceNow: 10)
        while !condition() && Date() < deadline {
            autoreleasepool {
                window?.contentView?.layoutSubtreeIfNeeded()
                RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.01))
            }
        }
    }
}

/// A page's message handler that records nothing: watched through a weak
/// reference.
private final class MessageRecorder: NSObject, WKScriptMessageHandler {
    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {}
}

/// What a document's parse stands for: something big the view keeps in its
/// state, watched through a weak reference.
private final class DocumentContentStandIn {
    var knowsWindow = false
}

/// Reports the window its view moves into, once — like `WindowConfigurator`,
/// without its tabbing and size side effects.
private struct WindowReporter: NSViewRepresentable {
    let report: (NSWindow) -> Void

    final class ReportingView: NSView {
        var report: ((NSWindow) -> Void)?
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { report?(window) }
        }
    }

    func makeNSView(context: Context) -> ReportingView {
        let view = ReportingView()
        view.report = report
        return view
    }

    func updateNSView(_ nsView: ReportingView, context: Context) {}
}

/// The document view's shape: its window and its parse in its own state.
private struct WindowAwareDocument: View {
    @State private var parse: DocumentContentStandIn
    @State private var window = WeakWindowRef()

    init(parse: DocumentContentStandIn) {
        _parse = State(initialValue: parse)
    }

    var body: some View {
        Text(window.window == nil ? "no window" : "a window")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                parse.knowsWindow = true
            })
    }
}

/// What a stand-in saw: its window, its monitor, its close.
private final class CloseRecorder {
    var knowsWindow = false
    var monitorInstalled = false
    var events: [String] = []
}

/// A view with the document view's close point and nothing else.
private struct ClosingDocument: View {
    let recorder: CloseRecorder
    /// Also stores a "reading place" before the release, as the document
    /// view does (`beforeRelease`).
    var storesPlace = false
    @State private var window = WeakWindowRef()

    var body: some View {
        Text("closing")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                recorder.knowsWindow = true
            })
            .modifier(DocumentWindowClosing(window: { window.window }, beforeRelease: {
                if storesPlace { recorder.events.append("place") }
            }, onClose: {
                recorder.events.append("close")
            }))
    }
}

/// A document whose reading place is read from its content — as the document
/// view reads the list's place and its blocks: once the content is dropped,
/// there is no place to tell.
private final class PlacedContentStandIn {
    let place: NavigationPlace
    var knowsWindow = false

    init(place: NavigationPlace) {
        self.place = place
    }
}

/// The document view's close as it is wired: the reading place told to the
/// REAL store before the release, the content dropped by the release.
private struct PlaceKeepingDocument: View {
    let store: ReadingPlacesStore
    let token: UUID
    let url: URL
    @State private var content: PlacedContentStandIn?
    @State private var window = WeakWindowRef()

    init(content: PlacedContentStandIn, store: ReadingPlacesStore, token: UUID, url: URL) {
        self.store = store
        self.token = token
        self.url = url
        _content = State(initialValue: content)
    }

    var body: some View {
        Text(content == nil ? "released" : "open")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                content?.knowsWindow = true
            })
            .modifier(DocumentWindowClosing(window: { window.window }, beforeRelease: {
                store.readerLeaves(token, url: url, place: content?.place, at: .windowCloses)
            }, onClose: {
                content = nil
            }))
    }
}

/// The document view's key monitor: installed on appear, capturing the view
/// (and its parse), removed on disappear and at close.
private struct MonitoringDocument: View {
    let recorder: CloseRecorder
    @State private var parse: DocumentContentStandIn
    @State private var window = WeakWindowRef()
    @State private var monitor: Any?

    init(parse: DocumentContentStandIn, recorder: CloseRecorder) {
        self.recorder = recorder
        _parse = State(initialValue: parse)
    }

    var body: some View {
        Text("monitoring")
            .background(WindowReporter { window in
                self.window = WeakWindowRef(window)
                parse.knowsWindow = true
            })
            .onAppear {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
                    _ = parse.knowsWindow
                    return event
                }
                recorder.monitorInstalled = true
            }
            .onDisappear { stop() }
            .modifier(DocumentWindowClosing(window: { window.window }, onClose: { stop() }))
    }

    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        recorder.monitorInstalled = false
    }
}
