import XCTest
import AppKit

/// Full-screen / Split View tabbing (opening a file used to give the tab group
/// a full-screen Space of its own, half black, without a menu bar). Headless:
/// windows are never ordered on screen; full screen, visibility and tab
/// membership are faked by a subclass. That AppKit then tabs real windows in
/// place is E2E territory; here we pin the preference AppKit reads and the
/// decisions WindowConfigurator makes once a window is on screen.
final class WindowTabbingTests: XCTestCase {

    /// NSWindow whose full-screen state, visibility and tab group are set by
    /// the test; tab merges and ordering are recorded, never performed.
    private final class FakeWindow: NSWindow {
        var fakeFullScreen = false
        var fakeVisible = false
        var fakeTabs: [NSWindow]?
        var fakeController: NSWindowController?
        private(set) var addedTabs: [NSWindow] = []

        convenience init(width: CGFloat = 600, height: CGFloat = 400) {
            self.init(contentRect: NSRect(x: 0, y: 0, width: width, height: height),
                      styleMask: [.titled, .resizable], backing: .buffered, defer: true)
            isReleasedWhenClosed = false
        }

        override var styleMask: NSWindow.StyleMask {
            get { fakeFullScreen ? super.styleMask.union(.fullScreen) : super.styleMask }
            set { super.styleMask = newValue }
        }
        override var isVisible: Bool { fakeVisible }
        override var tabbedWindows: [NSWindow]? { fakeTabs }
        override var windowController: NSWindowController? {
            get { fakeController ?? super.windowController } set { super.windowController = newValue }
        }
        override func addTabbedWindow(_ window: NSWindow, ordered: NSWindow.OrderingMode) {
            addedTabs.append(window)
        }
        override func makeKeyAndOrderFront(_ sender: Any?) {}
    }

    private var savedArguments: [String: Any] = [:]
    private var savedSize: (Any?, Any?)
    /// The sidebars' settings: `apply` floors the remembered size with them,
    /// so they are taken out of the runner's defaults.
    private var savedDocumentList: (Any?, Any?)
    private var savedContents: Any?
    private var savedAllowsAutomaticTabbing: Bool = true
    /// The separate-windows setting lives here, never in the test runner's
    /// saved defaults: a crash mid-test must not leave it on for later runs.
    private var suite: TemporaryDefaults!
    private var defaults: UserDefaults { suite.defaults }

    override func setUpWithError() throws {
        try super.setUpWithError()
        let standard = UserDefaults.standard
        savedArguments = standard.volatileDomain(forName: UserDefaults.argumentDomain)
        savedSize = (standard.object(forKey: "lastWindowFrameWidth"),
                     standard.object(forKey: "lastWindowFrameHeight"))
        savedDocumentList = (standard.object(forKey: ColumnFloor.documentListVisibleKey),
                             standard.object(forKey: ColumnFloor.documentListWidthKey))
        savedContents = standard.object(forKey: ColumnFloor.contentsVisibleKey)
        standard.removeObject(forKey: ColumnFloor.documentListVisibleKey)
        standard.removeObject(forKey: ColumnFloor.documentListWidthKey)
        standard.removeObject(forKey: ColumnFloor.contentsVisibleKey)
        savedAllowsAutomaticTabbing = NSWindow.allowsAutomaticWindowTabbing
        suite = try TemporaryDefaults("WindowTabbing")
    }

    override func tearDown() {
        let standard = UserDefaults.standard
        // The argument domain is process-wide (a suite writes the same one).
        standard.setVolatileDomain(savedArguments, forName: UserDefaults.argumentDomain)
        restore(savedSize.0, forKey: "lastWindowFrameWidth", in: standard)
        restore(savedSize.1, forKey: "lastWindowFrameHeight", in: standard)
        restore(savedDocumentList.0, forKey: ColumnFloor.documentListVisibleKey, in: standard)
        restore(savedDocumentList.1, forKey: ColumnFloor.documentListWidthKey, in: standard)
        restore(savedContents, forKey: ColumnFloor.contentsVisibleKey, in: standard)
        NSWindow.allowsAutomaticWindowTabbing = savedAllowsAutomaticTabbing
        suite?.remove()
        suite = nil
        super.tearDown()
    }

    /// Puts a value back, or removes the key when there was none (an explicit
    /// write would leave a value the runner never had).
    private func restore(_ value: Any?, forKey key: String, in defaults: UserDefaults) {
        if let value {
            defaults.set(value, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }

    private func setSeparateWindows(_ on: Bool) {
        defaults.set(on, forKey: WindowTabbing.separateWindowsKey)
    }

    private var argumentTabbingMode: String? {
        UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)[WindowTabbing.preferenceKey] as? String
    }

    // MARK: - Preference

    /// The root cause: with the system default ("In Full Screen") a new window
    /// arriving outside full screen, or one whose identifier no longer matched,
    /// was never tabbed by AppKit. QuickMD must ask for "always".
    ///
    /// Asserts the stored value, not `NSWindow.userTabbingPreference`: AppKit
    /// reads the preference once per process and keeps it (measured on macOS
    /// 27.0.1), so in a shared test runner that read depends on which test
    /// touched AppKit first. That the stored "always" is what AppKit then
    /// reports at launch is covered by the standalone probe and the E2E.
    func testPreferTabsAlwaysStoresAlwaysInTheArgumentDomain() {
        WindowTabbing.preferTabsAlways(in: defaults)
        XCTAssertEqual(argumentTabbingMode, "always")
    }

    func testPreferTabsAlwaysKeepsOtherLaunchArguments() {
        let defaults = UserDefaults.standard
        var arguments = savedArguments
        arguments["QuickMDTestArgument"] = "kept"
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        WindowTabbing.preferTabsAlways()

        let after = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        XCTAssertEqual(after["QuickMDTestArgument"] as? String, "kept")
        XCTAssertEqual(after[WindowTabbing.preferenceKey] as? String, "always")
    }

    func testPreferTabsAlwaysIsNotPersisted() {
        WindowTabbing.preferTabsAlways()
        XCTAssertNil(UserDefaults.standard.persistentDomain(
            forName: Bundle.main.bundleIdentifier ?? "")?[WindowTabbing.preferenceKey])
    }

    // MARK: - joinExistingTabs

    func testAlreadyTabbedByAppKitCountsAsMerged() {
        let host = FakeWindow()
        let new = FakeWindow()
        new.fakeTabs = [host, new]
        XCTAssertTrue(WindowTabbing.joinExistingTabs(new, among: [host, new], in: defaults))
    }

    func testFirstWindowIsStandalone() {
        let new = FakeWindow()
        XCTAssertFalse(WindowTabbing.joinExistingTabs(new, among: [new], in: defaults))
    }

    func testHiddenWindowsAreNotHosts() {
        let hidden = FakeWindow()
        let new = FakeWindow()
        XCTAssertFalse(WindowTabbing.joinExistingTabs(new, among: [hidden, new], in: defaults))
        XCTAssertTrue(hidden.addedTabs.isEmpty)
    }

    /// Hosts come from the registered document windows: the Settings or Tip
    /// Jar window is never registered, whatever identifier SwiftUI gives it.
    func testOnlyRegisteredWindowsAreDocumentWindows() {
        let document = FakeWindow()
        let settings = FakeWindow()
        WindowTabbing.registerDocumentWindow(document)
        XCTAssertTrue(WindowTabbing.documentWindows.contains { $0 === document })
        XCTAssertFalse(WindowTabbing.documentWindows.contains { $0 === settings })
    }

    /// The fallback does not depend on SwiftUI sharing one identifier across
    /// document windows (only seen on macOS 26): outside full screen a visible
    /// document window takes the new one as a tab, as before #36.
    func testVisibleDocumentHostMergesWhateverItsIdentifier() {
        let host = FakeWindow()
        host.fakeVisible = true
        host.tabbingIdentifier = "SwiftUI-1"
        let new = FakeWindow()
        new.tabbingIdentifier = "SwiftUI-2"
        XCTAssertTrue(WindowTabbing.joinExistingTabs(new, among: [host, new], in: defaults))
        XCTAssertTrue(host.addedTabs.count == 1 && host.addedTabs.first === new)
    }

    /// The black-half bug: never move a window into a full-screen (or Split
    /// View) tab group after it is already on screen.
    func testNoLateMergeIntoFullScreenHost() {
        let host = FakeWindow()
        host.fakeVisible = true
        host.fakeFullScreen = true
        let new = FakeWindow()
        XCTAssertFalse(WindowTabbing.joinExistingTabs(new, among: [host, new], in: defaults))
        XCTAssertTrue(host.addedTabs.isEmpty)
    }

    func testNoLateMergeOfWindowThatWentFullScreenOnItsOwn() {
        let host = FakeWindow()
        host.fakeVisible = true
        let new = FakeWindow()
        new.fakeFullScreen = true
        XCTAssertFalse(WindowTabbing.joinExistingTabs(new, among: [host, new], in: defaults))
        XCTAssertTrue(host.addedTabs.isEmpty)
    }

    /// List item 75: the fallback added the new tab right after whichever
    /// window the registry listed first (pointer order), so in the middle of
    /// a group about half the time; added again at the end, AppKit's tab bar
    /// kept the old labels (titles and documents swapped). The new tab goes
    /// after the group's LAST tab whatever order the windows come in (also
    /// when only the first tab, the selected one, is visible), and a lone
    /// host still takes it.
    func testANewTabJoinsAfterTheGroupsLastTab() {
        for (order, lastVisible) in [([0, 1], true), ([1, 0], true), ([1, 0], false)] {
            let first = FakeWindow()
            let last = FakeWindow()
            for tab in [first, last] {
                tab.fakeTabs = [first, last]
            }
            first.fakeVisible = true
            last.fakeVisible = lastVisible
            let new = FakeWindow()
            let among = order.map { [first, last][$0] } + [new]
            XCTAssertTrue(WindowTabbing.joinExistingTabs(new, among: among, in: defaults))
            XCTAssertTrue(last.addedTabs.count == 1 && last.addedTabs.first === new,
                          "after the group's last tab (windows listed as \(order))")
            XCTAssertTrue(first.addedTabs.isEmpty, "never in the middle (windows listed as \(order))")
            first.fakeTabs = nil  // the tab lists hold the windows strongly
            last.fakeTabs = nil
        }
        let lone = FakeWindow()
        lone.fakeVisible = true
        let new = FakeWindow()
        XCTAssertTrue(WindowTabbing.joinExistingTabs(new, among: [lone, new], in: defaults))
        XCTAssertTrue(lone.addedTabs.count == 1 && lone.addedTabs.first === new, "a window without tabs takes it")
    }

    // MARK: - A window AppKit is still tabbing (issue #74)

    /// What `joinAndSize` leaves for the next turn of the main queue, run when
    /// the test says so.
    private final class NextTurn {
        private var blocks: [() -> Void] = []
        var pending: Int { blocks.count }
        func schedule(_ block: @escaping () -> Void) { blocks.append(block) }
        func run() {
            let due = blocks
            blocks = []
            due.forEach { $0() }
        }
        /// The first block only, as the main queue runs them: one per turn.
        func runFirst() {
            guard !blocks.isEmpty else { return }
            blocks.removeFirst()()
        }
    }

    /// A group of two visible tabs (every tab of a group reports `isVisible`)
    /// and a new window, ordered in, not tabbed yet. The remembered size
    /// (450) differs from the group's (600): a tab must keep the group's.
    private func groupOfTwoAndANewWindow() -> (first: FakeWindow, last: FakeWindow, new: FakeWindow) {
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        let first = FakeWindow(width: 600)
        let last = FakeWindow(width: 600)
        for tab in [first, last] {
            tab.fakeTabs = [first, last]
            tab.fakeVisible = true
        }
        let new = FakeWindow(width: 600)
        new.fakeVisible = true
        return (first, last, new)
    }

    /// Issue #74: once the reader had resized the window, SwiftUI attached a
    /// new document's view INSIDE AppKit's order-in, before AppKit tabbed the
    /// window; the fallback merged it after some tab, AppKit added it again at
    /// the end, and the tab bar kept the labels of the first add: tabs showing
    /// each other's titles and documents. While AppKit tabs by itself nothing
    /// is merged by hand at the attach; on the next turn AppKit's tab counts
    /// as it is, keeps the group's frame and is sized once.
    func testEachTabKeepsItsTitleBecauseOnlyAppKitTabsANewDocument() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let nextTurn = NextTurn()
        var sized: [CGFloat] = []
        WindowConfigurator.joinAndSize(new, among: { [first, last, new] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule) { sized.append($0.frame.width) }
        XCTAssertTrue(first.addedTabs.isEmpty && last.addedTabs.isEmpty, "no hand merge inside AppKit's order-in")
        XCTAssertTrue(sized.isEmpty, "sized once it is known where it belongs")
        XCTAssertEqual(nextTurn.pending, 1)
        // AppKit's own tabbing step, before the order-in returns.
        for tab in [first, last, new] {
            tab.fakeTabs = [first, last, new]
        }
        nextTurn.run()
        drainMainQueue()
        XCTAssertTrue(first.addedTabs.isEmpty && last.addedTabs.isEmpty, "AppKit's tab is not added a second time")
        XCTAssertEqual(sized, [600], "sized once, as a tab")
        XCTAssertEqual(new.frame.width, 600, "the group's frame, not the remembered size")
        for tab in [first, last, new] {
            tab.fakeTabs = nil  // the tab lists hold the windows strongly
        }
    }

    /// A window AppKit left on its own by the next turn is merged by hand
    /// then, after the group's last tab, and sized as a tab.
    func testANewDocumentAppKitLeftAloneJoinsTheGroupOnTheNextTurn() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let nextTurn = NextTurn()
        var sized: [CGFloat] = []
        WindowConfigurator.joinAndSize(new, among: { [first, last, new] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule, shown: { _ in true }) { sized.append($0.frame.width) }
        XCTAssertTrue(last.addedTabs.isEmpty, "not at the attach")
        nextTurn.run()
        drainMainQueue()
        XCTAssertTrue(last.addedTabs.count == 1 && last.addedTabs.first === new, "after the group's last tab")
        XCTAssertTrue(first.addedTabs.isEmpty)
        XCTAssertEqual(sized, [600])
        XCTAssertEqual(new.frame.width, 600, "a tab keeps the group's frame")
        first.fakeTabs = nil
        last.fakeTabs = nil
    }

    /// Two documents AppKit left on their own at once (a restore at launch
    /// brings separate windows back untabbed): each joins the reader's
    /// window, never the other new one, which made a second group beside it.
    func testTwoDocumentsWaitingAtOnceJoinTheReadersWindowNotEachOther() {
        let reader = FakeWindow(width: 600)
        let second = FakeWindow(width: 600)
        let third = FakeWindow(width: 600)
        for window in [reader, second, third] {
            window.fakeVisible = true
        }
        let nextTurn = NextTurn()
        // Front to back, the newest first (`NSApp.orderedWindows`).
        let frontToBack = { [third, second, reader] }
        for new in [second, third] {
            WindowConfigurator.joinAndSize(new, among: frontToBack, appKitTabs: true, in: defaults,
                                           later: nextTurn.schedule, shown: { _ in true }, sized: nil)
        }
        XCTAssertEqual(nextTurn.pending, 2)
        nextTurn.runFirst()
        XCTAssertTrue(reader.addedTabs.count == 1 && reader.addedTabs.first === second,
                      "the reader's window takes the first")
        XCTAssertTrue(third.addedTabs.isEmpty, "never the other new window, still waiting")
        for tab in [reader, second] {
            tab.fakeTabs = [reader, second]
        }
        nextTurn.runFirst()
        XCTAssertTrue(second.addedTabs.count == 1 && second.addedTabs.first === third,
                      "the second after the reader's group's last tab")
        drainMainQueue()
        for tab in [reader, second] {
            tab.fakeTabs = nil  // the tab lists hold the windows strongly
        }
    }

    /// A new document AppKit left alone while the group it would join is not
    /// on screen yet (a restore at launch, the document opened with it) waits
    /// for the group: merged earlier, the group's front tab came back on
    /// screen alone, under the group. Checked again at each change; while it
    /// waits it is no host for another new document, which waits as well.
    func testANewDocumentWaitsUntilTheGroupItJoinsIsOnScreen() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let other = FakeWindow(width: 600)
        other.fakeVisible = true
        let nextTurn = NextTurn()
        let screen = NextTurn()
        let limit = NextTurn()
        var groupShown = false
        var sized: [CGFloat] = []
        for window in [new, other] {
            WindowConfigurator.joinAndSize(window, among: { [new, other, first, last] }, appKitTabs: true,
                                           in: defaults, later: nextTurn.schedule,
                                           shown: { $0 === first || $0 === last ? groupShown : true },
                                           whenShown: screen.schedule,
                                           atLimit: limit.schedule) { sized.append($0.frame.width) }
        }
        nextTurn.run()
        XCTAssertTrue(first.addedTabs.isEmpty && last.addedTabs.isEmpty, "not while the group is off screen")
        XCTAssertTrue(new.addedTabs.isEmpty && other.addedTabs.isEmpty, "a waiting window is no host")
        XCTAssertTrue(sized.isEmpty)
        XCTAssertEqual(screen.pending, 2)
        XCTAssertEqual(limit.pending, 2, "one limit per waiting window")
        screen.run()  // a change, the group still off screen
        XCTAssertTrue(last.addedTabs.isEmpty)
        XCTAssertEqual(screen.pending, 2, "still waiting")
        XCTAssertEqual(limit.pending, 2, "one limit for the whole wait")
        groupShown = true
        screen.runFirst()
        XCTAssertTrue(last.addedTabs.count == 1 && last.addedTabs.first === new,
                      "joins once the group is on screen, after its last tab")
        for tab in [first, last, new] {
            tab.fakeTabs = [first, last, new]
        }
        screen.runFirst()
        XCTAssertTrue(new.addedTabs.count == 1 && new.addedTabs.first === other,
                      "the other one after the group's new last tab")
        XCTAssertEqual(sized, [600, 600], "sized once each, as tabs")
        XCTAssertEqual(screen.pending, 0)
        limit.run()  // the limits of waits that are over
        XCTAssertEqual(last.addedTabs.count + new.addedTabs.count, 2, "nothing merged twice")
        XCTAssertEqual(sized, [600, 600], "nothing sized twice")
        drainMainQueue()
        for tab in [first, last, new] {
            tab.fakeTabs = nil  // the tab lists hold the windows strongly
        }
    }

    /// The wait for the group has one bound (`WindowTabbing.shownWaitLimit`):
    /// where no occlusion change comes (a macOS that posts none there), the
    /// new document joins the group at the limit, judged as before the wait
    /// existed, instead of staying a window of its own until the next app
    /// switch. One check for the whole wait; the occlusion check still
    /// pending afterwards does nothing and holds nothing of the window's.
    func testANewDocumentJoinsItsGroupAtTheLimitWhenTheGroupNeverShows() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let nextTurn = NextTurn()
        let screen = NextTurn()
        let limit = NextTurn()
        final class Held {}
        var held: Held? = Held()
        weak var heldWeakly = held
        var sized: [CGFloat] = []
        WindowConfigurator.joinAndSize(new, among: { [new, first, last] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule, shown: { _ in false },
                                       whenShown: screen.schedule, atLimit: limit.schedule) { [held] window in
            _ = held
            sized.append(window.frame.width)
        }
        held = nil
        nextTurn.run()
        XCTAssertTrue(last.addedTabs.isEmpty, "waits while the group is off screen")
        XCTAssertEqual(limit.pending, 1)
        screen.run()  // a change, the group still off screen
        XCTAssertEqual(limit.pending, 1, "one check for the whole wait")
        limit.run()
        XCTAssertTrue(last.addedTabs.count == 1 && last.addedTabs.first === new,
                      "joined at the limit, after the group's last tab")
        XCTAssertEqual(sized, [600], "sized once, as a tab")
        XCTAssertEqual(screen.pending, 1, "the occlusion check is still pending")
        XCTAssertNil(heldWeakly, "and holds nothing of the window's")
        screen.run()
        XCTAssertEqual(last.addedTabs.count, 1, "nothing merged twice")
        XCTAssertEqual(sized, [600], "nothing sized twice")
        drainMainQueue()
        for tab in [first, last] {
            tab.fakeTabs = nil  // the tab lists hold the windows strongly
        }
    }

    /// A restore at launch brings a window the reader kept apart back on its
    /// own, untabbed, beside the others: it stays a window of its own — at
    /// once, nothing waits, nothing merges. A restored tab group stays a
    /// group, and a NEW document still joins the front window.
    func testWindowsTheReaderKeptApartComeBackApart() {
        let (first, last, apart) = groupOfTwoAndANewWindow()
        WindowTabbing.noteRestored([first, last, apart])
        let nextTurn = NextTurn()
        var sized = 0
        WindowConfigurator.joinAndSize(apart, among: { [first, last, apart] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule) { _ in sized += 1 }
        XCTAssertEqual(WindowTabbing.joining(apart, among: [first, last, apart], in: defaults), .standalone)
        XCTAssertEqual(nextTurn.pending, 0, "a restored window does not wait")
        drainMainQueue()
        XCTAssertTrue(first.addedTabs.isEmpty && last.addedTabs.isEmpty, "never merged into the restored group")
        XCTAssertEqual(sized, 1)
        XCTAssertEqual(WindowTabbing.joining(last, among: [first, last, apart], in: defaults), .tab,
                       "a restored group stays a group")
        let new = FakeWindow(width: 600)
        new.fakeVisible = true
        WindowConfigurator.joinAndSize(new, among: { [first, last, apart, new] }, frontToBack: { [new, first] },
                                       appKitTabs: true, in: defaults, later: nextTurn.schedule,
                                       shown: { _ in true }, sized: nil)
        nextTurn.run()
        XCTAssertTrue(last.addedTabs.count == 1 && last.addedTabs.first === new,
                      "a new document joins the front window, after its last tab")
        drainMainQueue()
        first.fakeTabs = nil
        last.fakeTabs = nil
    }

    /// A window restoration brought back keeps the size the reader left it
    /// with, not the remembered size of the last window resized; a window
    /// opened on its own still takes the remembered size.
    func testARestoredWindowKeepsTheSizeItWasLeftWith() {
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        let restored = FakeWindow(width: 640, height: 480)
        restored.fakeVisible = true
        let left = restored.frame.size
        WindowTabbing.noteRestored([restored])
        let opened = FakeWindow(width: 640, height: 480)
        opened.fakeVisible = true
        var sized: [CGFloat] = []
        for window in [restored, opened] {
            WindowConfigurator.joinAndSize(window, among: { [window] }, appKitTabs: true, in: defaults,
                                           sized: { sized.append($0.frame.width) })
        }
        drainMainQueue()
        XCTAssertEqual(restored.frame.size, left, "the size it was left with")
        XCTAssertEqual(opened.frame.width, 450, "a new window of its own: the remembered size")
        XCTAssertEqual(sized, [640, 450], "each sized once")
    }

    /// A window restoration brought back whose view attached BEFORE AppKit
    /// said it had finished restoring (not yet noted at the attach) keeps
    /// the frame restoration gave it too: the second `apply` runs after the
    /// note, and the remembered size is by then the last restored window's
    /// (measured on macOS 27.2: two windows left at 700 and 900 both came
    /// back at 900).
    func testARestoredWindowNotedAfterItsViewAttachedKeepsItsRestoredFrame() {
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        let window = FakeWindow(width: 800, height: 400)
        window.fakeVisible = true
        var sized: [CGFloat] = []
        WindowConfigurator.sizeOnAttach(window, merged: false, in: defaults) { sized.append($0.frame.width) }
        XCTAssertEqual(window.frame.width, 450, "not known as restored yet: the remembered size first")
        // Restoration sets the frame the reader left, another restored
        // window is remembered, then AppKit says it has finished.
        window.setFrame(NSRect(x: 0, y: 0, width: 700, height: 480), display: false)
        defaults.set(900.0, forKey: "lastWindowFrameWidth")
        WindowTabbing.noteRestored([window])
        drainMainQueue()
        XCTAssertEqual(window.frame.width, 700, "the frame restoration gave it")
        XCTAssertEqual(sized, [700], "sized once")
    }

    /// The windows that exist when AppKit says it has finished restoring are
    /// the restored ones; later windows (a document opened at the same
    /// launch) are not, and the note is taken once.
    func testTheWindowsPresentWhenRestorationEndsAreTheRestoredOnes() {
        let center = NotificationCenter()
        let restored = FakeWindow(width: 600)
        let later = FakeWindow(width: 600)
        let host = FakeWindow(width: 600)
        for window in [restored, later, host] {
            window.fakeVisible = true
        }
        var present: [NSWindow] = [restored, host]
        WindowTabbing.watchRestorationAtLaunch(center: center, windows: { present }, watchStrays: { _ in })
        XCTAssertEqual(WindowTabbing.joining(restored, among: [host, restored], in: defaults), .merge,
                       "nothing is restored before AppKit says so")
        center.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        present.append(later)
        center.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        XCTAssertEqual(WindowTabbing.joining(restored, among: [host, restored], in: defaults), .standalone)
        XCTAssertEqual(WindowTabbing.joining(later, among: [host, later], in: defaults), .merge,
                       "a window made after the restore is a new document")
    }

    /// A launch document's view can attach BEFORE the view of a window state
    /// restoration brought back (macOS 27.2, 2 of 14 launches): that window is
    /// a host all the same while it shows a document, and the new document
    /// joins it instead of staying a window of its own; a restored window
    /// without a document (Settings) is never a host.
    func testANewDocumentJoinsARestoredWindowWhoseViewAttachesLater() {
        let restored = FakeWindow(width: 600)
        restored.fakeVisible = true
        restored.fakeController = ShowingDocument(window: nil)
        let settings = FakeWindow(width: 600)
        settings.fakeVisible = true
        WindowTabbing.noteRestored([restored, settings])
        XCTAssertTrue(WindowTabbing.hostCandidates.contains { $0 === restored }, "its view still to come")
        XCTAssertFalse(WindowTabbing.hostCandidates.contains { $0 === settings }, "no document, no host")
        let new = FakeWindow(width: 600)
        new.fakeVisible = true
        let nextTurn = NextTurn()
        WindowConfigurator.joinAndSize(new, frontToBack: { [settings, restored] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule, shown: { _ in true }, sized: nil)
        nextTurn.run()
        XCTAssertTrue(restored.addedTabs.count == 1 && restored.addedTabs.first === new,
                      "joins the restored window, not a window of its own")
        XCTAssertTrue(settings.addedTabs.isEmpty)
        drainMainQueue()
    }

    // MARK: - A restored tab on screen beside its group

    private func ids(_ windows: [NSWindow]) -> [ObjectIdentifier] { windows.map(ObjectIdentifier.init) }

    /// A launch restores [01, 02, 03] with 01 selected and opens 02, already a
    /// tab: 02 is selected, and 01 reaches the screen after that — a second
    /// window under the group (macOS 27.2, 4 of 4). It is selected and 02
    /// again, as a click on its tab and back would do: AppKit orders it out,
    /// the group stays whole, and the opened document is the one shown.
    func testATabRestoredOnScreenBesideItsGroupGoesBackBehindTheOpenedDocument() {
        let first = FakeWindow(), opened = FakeWindow(), third = FakeWindow()
        var selections: [NSWindow] = []
        let strays = WindowTabbing.hideStrayTabs([first, opened, third], selected: opened,
                                                 shown: { $0 === first || $0 === opened }) { selections.append($0) }
        XCTAssertEqual(ids(strays), ids([first]))
        XCTAssertEqual(ids(selections), ids([first, opened]), "the stray tab, then the opened document, shown last")
    }

    /// A group that shows only its selected tab is left alone, and so is one
    /// whose selected tab is not on screen yet (its own order-in may be the
    /// one still on the way).
    func testAGroupShowingOnlyItsSelectedTabIsLeftAlone() {
        let first = FakeWindow(), opened = FakeWindow(), third = FakeWindow()
        var selections: [NSWindow] = []
        let select: (NSWindow) -> Void = { selections.append($0) }
        WindowTabbing.hideStrayTabs([first, opened, third], selected: opened, shown: { $0 === opened }, select: select)
        WindowTabbing.hideStrayTabs([first, opened, third], selected: opened, shown: { $0 === first }, select: select)
        WindowTabbing.hideStrayTabs([first, opened, third], selected: nil, shown: { _ in true }, select: select)
        XCTAssertTrue(selections.isEmpty)
    }

    /// After a restore, the restored windows' groups are checked on the turn
    /// after each change of a window's occlusion — also a window restored
    /// alone, which the launch's documents may join (such a window was drawn
    /// under that group, 6 of 6 launches) — until the limit: opening an open
    /// document in a running app stays AppKit's alone. Nothing restored, no
    /// watch.
    func testRestoredWindowsAreCheckedForStrayTabsOnlyUntilTheLimit() {
        let center = NotificationCenter()
        let alone = FakeWindow()
        let nextTurn = NextTurn()
        var limits: [() -> Void] = []
        var checks = 0
        WindowTabbing.watchStrayTabsAfterRestoration(of: { [alone] }, center: center, later: nextTurn.schedule,
                                                     atLimit: { limits.append($0) }, hide: { _ in checks += 1 })
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        XCTAssertEqual(checks, 0, "not inside AppKit's occlusion update")
        nextTurn.run()
        XCTAssertEqual(checks, 1)
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        limits.forEach { $0() }
        XCTAssertFalse(WindowTabbing.isWatchingStrayTabs)
        nextTurn.run()
        center.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        nextTurn.run()
        XCTAssertEqual(checks, 1, "nothing after the limit, not even a check already queued")

        let quiet = NotificationCenter()
        var watched = false
        WindowTabbing.watchStrayTabsAfterRestoration(of: { [] }, center: quiet, later: { $0() },
                                                     atLimit: { _ in watched = true }, hide: { _ in checks += 1 })
        quiet.post(name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        XCTAssertFalse(watched, "nothing restored, no watch")
        XCTAssertEqual(checks, 1)
    }

    /// The watch runs until the limit has passed without a document window
    /// attaching or ending its wait for a group: a launch's document that
    /// joins the restored window at its own wait's limit still has the
    /// arrival of that window checked.
    func testEveryDocumentWindowOfTheLaunchGivesTheWatchItsTimeAgain() {
        let center = NotificationCenter()
        var limits: [() -> Void] = []
        WindowTabbing.watchStrayTabsAfterRestoration(of: { [FakeWindow()] }, center: center, later: { $0() },
                                                     atLimit: { limits.append($0) }, hide: { _ in })
        XCTAssertEqual(limits.count, 1)
        let (first, last, new) = groupOfTwoAndANewWindow()
        WindowTabbing.registerDocumentWindow(new)
        XCTAssertEqual(limits.count, 2, "a document window attached")
        let nextTurn = NextTurn()
        WindowConfigurator.joinAndSize(new, among: { [first, last, new] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule, shown: { _ in true }, sized: nil)
        nextTurn.run()
        XCTAssertEqual(limits.count, 3, "its wait for the group ended")
        limits[0]()
        limits[1]()
        XCTAssertTrue(WindowTabbing.isWatchingStrayTabs, "an earlier limit ends nothing")
        limits[2]()
        XCTAssertFalse(WindowTabbing.isWatchingStrayTabs)
        drainMainQueue()
        first.fakeTabs = nil
        last.fakeTabs = nil
    }

    /// The watch starts when AppKit has finished restoring windows, once.
    func testTheEndOfTheRestoreStartsTheWatchForStrayTabs() {
        let center = NotificationCenter()
        var started: [NotificationCenter] = []
        WindowTabbing.watchRestorationAtLaunch(center: center, windows: { [] }, watchStrays: { started.append($0) })
        XCTAssertTrue(started.isEmpty)
        center.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        center.post(name: NSApplication.didFinishRestoringWindowsNotification, object: nil)
        XCTAssertEqual(started.count, 1)
        XCTAssertTrue(started.first === center)
    }

    /// A window controller that shows a document, without AppKit's document
    /// machinery (a real `NSDocument` reaches `NSDocumentController.shared`).
    private final class ShowingDocument: NSWindowController {
        private let shownDocument = NSObject()
        override var document: AnyObject? { get { shownDocument } set {} }
    }

    /// A document closed before its turn (the window not freed yet) does not
    /// come back as a tab of the group: no hand merge, sized as a window.
    func testADocumentClosedBeforeItsTurnDoesNotComeBackAsATab() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let nextTurn = NextTurn()
        var sized = 0
        WindowConfigurator.joinAndSize(new, among: { [first, last, new] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule) { _ in sized += 1 }
        new.fakeVisible = false  // the reader closed it
        nextTurn.run()
        drainMainQueue()
        XCTAssertTrue(first.addedTabs.isEmpty && last.addedTabs.isEmpty, "a closed window is never merged")
        XCTAssertEqual(sized, 1, "sized as before")
        first.fakeTabs = nil
        last.fakeTabs = nil
    }

    /// Where AppKit does not tab (a process launched with separate windows,
    /// the option switched off since), nothing else adds the window: it is
    /// merged at the attach, as before, and nothing waits.
    func testWithoutAppKitsTabbingANewDocumentJoinsAtOnce() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let nextTurn = NextTurn()
        var sized: [CGFloat] = []
        WindowConfigurator.joinAndSize(new, among: { [first, last, new] }, appKitTabs: false, in: defaults,
                                       later: nextTurn.schedule) { sized.append($0.frame.width) }
        XCTAssertTrue(last.addedTabs.count == 1 && last.addedTabs.first === new, "merged at the attach")
        XCTAssertEqual(nextTurn.pending, 0)
        XCTAssertEqual(sized, [600])
        first.fakeTabs = nil
        last.fakeTabs = nil
    }

    /// A window already tabbed at the attach, or one of its own, is sized at
    /// once whatever AppKit does: only a window a group could still take waits.
    func testATabOrAWindowOfItsOwnDoesNotWait() {
        let (first, last, new) = groupOfTwoAndANewWindow()
        let nextTurn = NextTurn()
        var sized = 0
        for tab in [first, last, new] {
            tab.fakeTabs = [first, last, new]
        }
        WindowConfigurator.joinAndSize(new, among: { [first, last, new] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule) { _ in sized += 1 }
        XCTAssertEqual(sized, 1, "AppKit tabbed it before the attach")
        for tab in [first, last, new] {
            tab.fakeTabs = nil
        }
        setSeparateWindows(true)
        let own = FakeWindow()
        own.fakeVisible = true
        WindowConfigurator.joinAndSize(own, among: { [first, own] }, appKitTabs: true, in: defaults,
                                       later: nextTurn.schedule) { _ in sized += 1 }
        drainMainQueue()
        XCTAssertEqual(sized, 2, "a window of its own")
        XCTAssertEqual(nextTurn.pending, 0)
        XCTAssertTrue(first.addedTabs.isEmpty && last.addedTabs.isEmpty)
    }

    /// Two windows open (separate windows switched off since): a new document
    /// joins the FRONT window's tabs whatever order the registry lists the
    /// windows in, as AppKit's own tabbing does. A window the window server
    /// does not list (a tab not shown) comes after the ones it lists.
    func testANewDocumentJoinsTheFrontWindowsTabs() {
        for registry in [[0, 1], [1, 0]] {
            let front = FakeWindow(width: 600)
            let back = FakeWindow(width: 600)
            front.fakeVisible = true
            back.fakeVisible = true
            let new = FakeWindow(width: 600)
            let registered = registry.map { [front, back][$0] } + [new]
            let hosts = WindowTabbing.frontToBack(registered, ordered: [new, front, back])
            XCTAssertTrue(WindowTabbing.joinExistingTabs(new, among: hosts, in: defaults))
            XCTAssertTrue(front.addedTabs.count == 1 && front.addedTabs.first === new,
                          "the front window takes it (registry order \(registry))")
            XCTAssertTrue(back.addedTabs.isEmpty, "never the back window (registry order \(registry))")
        }
        let shown = FakeWindow()
        let hidden = FakeWindow()
        let other = FakeWindow()
        XCTAssertTrue(WindowTabbing.frontToBack([hidden, other, shown], ordered: [shown])
            .elementsEqual([shown, hidden, other], by: ===), "unlisted ones last, in their own order")
    }

    /// The attach itself puts the registered windows in AppKit's front-to-back
    /// order before it picks a host: a new document joins the front window
    /// whether it is merged at once or on the next turn, even when the
    /// registry lists the back window first.
    func testAnOpenedDocumentJoinsTheFrontWindowNotTheFirstRegistered() {
        for appKitTabs in [false, true] {
            let front = FakeWindow(width: 600)
            let back = FakeWindow(width: 600)
            let new = FakeWindow(width: 600)
            for window in [front, back, new] {
                window.fakeVisible = true
            }
            let nextTurn = NextTurn()
            WindowConfigurator.joinAndSize(new, among: { [back, front, new] }, frontToBack: { [new, front, back] },
                                           appKitTabs: appKitTabs, in: defaults, later: nextTurn.schedule,
                                           shown: { _ in true }, sized: nil)
            nextTurn.run()
            XCTAssertTrue(front.addedTabs.count == 1 && front.addedTabs.first === new,
                          "the front window takes it (AppKit tabs: \(appKitTabs))")
            XCTAssertTrue(back.addedTabs.isEmpty, "never the back window (AppKit tabs: \(appKitTabs))")
        }
        drainMainQueue()
    }

    /// AppKit tabs by itself under "always" with automatic tabbing allowed,
    /// or for a window that prefers tabs; never under "manual" / "In Full
    /// Screen", with the global flag off, or for a window that refuses.
    func testAppKitTabsByItselfOnlyUnderAlwaysWithAutomaticTabbing() {
        let window = FakeWindow()
        XCTAssertTrue(WindowTabbing.appKitTabs(window, preference: .always, automaticTabbing: true))
        XCTAssertFalse(WindowTabbing.appKitTabs(window, preference: .manual, automaticTabbing: true))
        XCTAssertFalse(WindowTabbing.appKitTabs(window, preference: .inFullScreen, automaticTabbing: true))
        XCTAssertFalse(WindowTabbing.appKitTabs(window, preference: .always, automaticTabbing: false))
        window.tabbingMode = .disallowed
        XCTAssertFalse(WindowTabbing.appKitTabs(window, preference: .always, automaticTabbing: true))
        window.tabbingMode = .preferred
        XCTAssertTrue(WindowTabbing.appKitTabs(window, preference: .manual, automaticTabbing: true))
    }

    // MARK: - First size, then the column's floor

    /// Runs the main queue until what is already queued on it has run.
    private func drainMainQueue() {
        var drained = false
        DispatchQueue.main.async { drained = true }
        while !drained { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    /// A window of its own opened (or restored) at a remembered 450 pt with
    /// Documents shown: it grows to the column's floor after the second
    /// `apply`, which would otherwise put 450 back over the growth.
    func testAWindowOfItsOwnGrowsToItsFloorAfterTheRememberedSize() {
        // The test's own suite: another test process writing the runner's
        // shared domain at the same time must not change the size read.
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        let window = FakeWindow(width: 800, height: 400)
        let required = ColumnFloor.requiredContentWidth(sidebars: ColumnFloor.sidebarsWidth(documentList: 220,
                                                                                            contents: false))
        var widthWhenSized: CGFloat?
        WindowConfigurator.sizeOnAttach(window, merged: false, in: defaults) { attached in
            widthWhenSized = attached.frame.width
            if let frame = ColumnFloor.grownFrame(for: attached, required: required, at: .windowSized,
                                                  isChangingFullScreen: false,
                                                  screenFrame: NSRect(x: 0, y: 0, width: 1440, height: 900)) {
                attached.setFrame(frame, display: false)
            }
        }
        XCTAssertNil(widthWhenSized, "not before the remembered size is applied again")
        drainMainQueue()
        XCTAssertEqual(widthWhenSized, 450)
        XCTAssertEqual(window.frame.width, required)
    }

    /// The remembered size itself is no narrower than the floor of the
    /// Documents sidebar the window opens with: right from the first frame.
    func testTheRememberedSizeIsNoNarrowerThanTheFloorOfTheDocumentsSidebar() {
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        defaults.set(true, forKey: ColumnFloor.documentListVisibleKey)
        defaults.set(300.0, forKey: ColumnFloor.documentListWidthKey)
        let window = FakeWindow(width: 800, height: 400)
        WindowSizeMemory.apply(to: window, in: defaults)
        XCTAssertEqual(window.frame.size, NSSize(width: 400 + 300 + 6, height: 400))
        defaults.set(false, forKey: ColumnFloor.documentListVisibleKey)
        WindowSizeMemory.apply(to: window, in: defaults)
        XCTAssertEqual(window.frame.size, NSSize(width: 450, height: 400), "without the sidebar: the size remembered")
    }

    /// Contents left on counts in the remembered size too, before
    /// the document is read.
    func testTheRememberedSizeIsNoNarrowerThanTheFloorOfContents() {
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        defaults.set(true, forKey: ColumnFloor.contentsVisibleKey)
        let window = FakeWindow(width: 800, height: 400)
        WindowSizeMemory.apply(to: window, in: defaults)
        XCTAssertEqual(window.frame.size, NSSize(width: 400 + 220 + 1, height: 400))
    }

    func testATabIsSizedAtOnceWithTheGroupsFrame() {
        defaults.set(450.0, forKey: "lastWindowFrameWidth")
        defaults.set(400.0, forKey: "lastWindowFrameHeight")
        let window = FakeWindow(width: 800, height: 400)
        var sized = 0
        WindowConfigurator.sizeOnAttach(window, merged: true, in: defaults) { _ in sized += 1 }
        XCTAssertEqual(sized, 1)
        drainMainQueue()
        XCTAssertEqual(sized, 1)
        XCTAssertEqual(window.frame.width, 800, "a tab keeps the group's frame")
    }

    // MARK: - Side by side gives its width back (list item 77)

    /// A window side by side grew from 800 to 926 beside Documents (or from
    /// `before` to `grown`): while side by side shows, and the sidebars stay
    /// as they were, the window's minimum is the width it grew to.
    private func windowSideBySideGrew(from before: CGFloat = 800, to grown: CGFloat = 926) -> FakeWindow {
        let window = FakeWindow(width: grown, height: 600)
        window.contentMinSize = NSSize(width: grown, height: 300)
        WindowSizeMemory.sideBySideDidGrow(window, from: NSSize(width: before, height: window.frame.height))
        return window
    }

    /// What SwiftUI's next update does once side by side ended: the viewer's
    /// floor beside Documents (400 + 226).
    private func lowerTheMinimum(of window: NSWindow) {
        window.contentMinSize = NSSize(width: 626, height: 300)
    }

    private func isGrown(_ window: NSWindow) -> Bool {
        WindowSizeMemory.sideBySideGrowth.isGrown(group: [ObjectIdentifier(window).hashValue])
    }

    /// Runs ONE turn of the main queue: the blocks queued now run, the ones
    /// they queue wait for a later turn (`run(mode:before:)` returns after
    /// one callback; the date is only an upper bound for the wait).
    /// `drainMainQueue` spins for 10 ms and so runs any number of turns.
    private func runOneMainQueueTurn() {
        var ran = false
        DispatchQueue.main.async { ran = true }
        while !ran { _ = RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(1)) }
    }

    private func setWidth(_ width: CGFloat, of window: NSWindow) {
        window.setFrame(NSRect(origin: window.frame.origin, size: NSSize(width: width, height: window.frame.height)),
                        display: false)
    }

    /// The reproduction (lead, 2026-12-15: 800 → side by side → 926 → Done →
    /// still 926): the give-back ran before SwiftUI lowered the window's
    /// minimum, was clamped to that minimum (926 again) and forgot the
    /// growth; nothing tried again. An attempt the minimum forbids gives and
    /// forgets nothing; a later turn gives the width back.
    func testLeavingSideBySideGivesTheWidthBackOnceTheMinimumDrops() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 926, "never under the minimum the window still has")
        XCTAssertTrue(isGrown(window), "nothing given back: nothing forgotten")
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 800, "closed now: the size from before")
        lowerTheMinimum(of: window)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 800, "given back once the minimum dropped")
        XCTAssertFalse(isGrown(window))
    }

    /// How the wait ends when the minimum never drops: after its turns
    /// nothing retries; the window keeps its width and the state the growth
    /// (the size to remember stays the one from before).
    func testTheGiveBackWaitsAtMostItsTurns() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.sideBySideDidEnd(window)
        for _ in 0..<WindowSizeMemory.giveBackTurns { runOneMainQueueTurn() }
        lowerTheMinimum(of: window)
        drainMainQueue()
        XCTAssertEqual(window.frame.width, 926, "nothing retries after the last turn")
        XCTAssertTrue(isGrown(window))
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 800)
        XCTAssertEqual(WindowSizeMemory.attemptGiveBack(to: window), .finished, "still owed")
        XCTAssertEqual(window.frame.width, 800)
    }

    func testTheWidthIsGivenBackOnce() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()  // the first attempt waits; the next one is queued
        lowerTheMinimum(of: window)
        XCTAssertEqual(WindowSizeMemory.attemptGiveBack(to: window), .finished)
        XCTAssertEqual(window.frame.width, 800)
        // The reader widens the window by hand: the attempt still queued,
        // and any later one, find nothing owed.
        setWidth(1000, of: window)
        drainMainQueue()
        XCTAssertEqual(WindowSizeMemory.attemptGiveBack(to: window), .finished)
        XCTAssertEqual(window.frame.width, 1000)
    }

    /// Side by side shown again while the give-back waited: the window
    /// keeps its width, whatever the minimum (lowered here on purpose: the
    /// state decides, not the minimum); leaving again gives it back.
    func testNothingIsGivenBackAfterSideBySideShowedAgain() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        WindowSizeMemory.sideBySideDidShow(window)
        lowerTheMinimum(of: window)
        drainMainQueue()
        XCTAssertEqual(WindowSizeMemory.attemptGiveBack(to: window), .finished)
        XCTAssertEqual(window.frame.width, 926)
        XCTAssertTrue(isGrown(window))
        WindowSizeMemory.sideBySideDidEnd(window)
        drainMainQueue()
        XCTAssertEqual(window.frame.width, 800)
        XCTAssertFalse(isGrown(window))
    }

    /// Full screen entered while the give-back waited: nothing in full
    /// screen; the width goes back after the exit, as when side by side was
    /// left in full screen.
    func testAGiveBackThatFindsFullScreenWaitsForTheExit() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.track(window)
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        window.fakeFullScreen = true
        lowerTheMinimum(of: window)
        drainMainQueue()
        XCTAssertEqual(WindowSizeMemory.attemptGiveBack(to: window), .finished)
        XCTAssertEqual(window.frame.width, 926, "nothing in full screen")
        window.fakeFullScreen = false
        NotificationCenter.default.post(name: NSWindow.didExitFullScreenNotification, object: window)
        drainMainQueue()
        XCTAssertEqual(window.frame.width, 800, "given back after the exit")
        XCTAssertFalse(isGrown(window))
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
    }

    /// The window closed while the give-back waited: the state forgot it,
    /// and the attempt still queued does nothing.
    func testNothingIsGivenBackAfterTheWindowClosed() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.track(window)
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertFalse(isGrown(window))
        lowerTheMinimum(of: window)
        drainMainQueue()
        XCTAssertEqual(WindowSizeMemory.attemptGiveBack(to: window), .finished)
        XCTAssertEqual(window.frame.width, 926)
    }

    /// Review F1: Documents dragged from 220 to 160 while side by side
    /// showed (a drag never resizes the window) put side by side's minimum
    /// at 700 + 166 = 866, below the 926 the window grew to. The first
    /// attempt still saw it (before SwiftUI's update), gave back only down
    /// to 866 and forgot the growth (7d819e2: 866, not 800). Side by side's
    /// minimum read at the leave holds the attempt; the viewer's floor
    /// beside Documents at 160 (400 + 166) lets it through.
    func testADocumentsSidebarNarrowedDuringSideBySideStillHoldsTheGiveBack() {
        let window = windowSideBySideGrew()
        window.contentMinSize = NSSize(width: 866, height: 300)
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 926, "side by side's own minimum, lowered by the drag: nothing given back")
        XCTAssertTrue(isGrown(window), "nothing given back: nothing forgotten")
        window.contentMinSize = NSSize(width: 566, height: 300)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 800, "the width from before side by side")
        XCTAssertFalse(isGrown(window))
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 800)
    }

    /// The same with Contents hidden during side by side (review G2): 880
    /// beside Documents and Contents (floor 400 + 226 + 221 = 847) grew to
    /// 700 + 447 = 1147; hiding Contents gives nothing back and puts side by
    /// side's minimum at 700 + 226 = 926. The width goes back to 880, not 926.
    func testContentsHiddenDuringSideBySideStillHoldsTheGiveBack() {
        let window = windowSideBySideGrew(from: 880, to: 1147)
        window.contentMinSize = NSSize(width: 926, height: 300)
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 1147, "side by side's own minimum, lowered by the hide: nothing given back")
        XCTAssertTrue(isGrown(window))
        window.contentMinSize = NSSize(width: 626, height: 300)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 880, "the width from before side by side")
        XCTAssertFalse(isGrown(window))
    }

    /// A minimum that never drops to the width from before (the reader's own
    /// layout needs more): 800 beside Documents grew to 926; Contents shown
    /// during side by side grew it to 700 + 226 + 221 = 1147 (still owing
    /// 800); Documents then dragged to 180: side by side's minimum 700 + 186
    /// + 221 = 1107. After the leave the viewer's floor is 400 + 186 + 221 =
    /// 807: the window ends there, the growth is forgotten and 807 is the
    /// size remembered (7d819e2: 1107).
    func testAMinimumThatNeverDropsToTheOldWidthIsWhereTheWindowEnds() {
        let window = windowSideBySideGrew()
        setWidth(1147, of: window)
        WindowSizeMemory.sideBySideDidGrow(window, from: NSSize(width: 926, height: window.frame.height))
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 800, "a regrow keeps the width from before")
        window.contentMinSize = NSSize(width: 1107, height: 300)
        WindowSizeMemory.sideBySideDidEnd(window)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 1147, "side by side's own minimum: nothing given back")
        XCTAssertTrue(isGrown(window))
        window.contentMinSize = NSSize(width: 807, height: 300)
        runOneMainQueueTurn()
        XCTAssertEqual(window.frame.width, 807, "the viewer's floor beside the sidebars shown now")
        XCTAssertFalse(isGrown(window), "the growth is forgotten")
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 807)
    }

    /// A minimum read at the leave that never drops, below the grown width:
    /// already the viewer's floor (847 beside Documents and Contents, in a
    /// window grown from 800 to 1147), as if SwiftUI's update had come
    /// before the leave was seen. Waiting on it alone would keep the whole
    /// growth; the wait's last turn judges without it, so the window ends at
    /// its true minimum and the growth is forgotten.
    func testAMinimumReadAtTheLeaveThatNeverDropsIsWhereTheWindowEndsAfterTheWait() {
        let window = windowSideBySideGrew(from: 800, to: 1147)
        window.contentMinSize = NSSize(width: 847, height: 300)
        WindowSizeMemory.sideBySideDidEnd(window)
        for _ in 0..<WindowSizeMemory.giveBackTurns { runOneMainQueueTurn() }
        XCTAssertEqual(window.frame.width, 847, "the window's true minimum")
        XCTAssertFalse(isGrown(window), "the growth is forgotten")
        XCTAssertEqual(WindowSizeMemory.sizeToRemember(window)?.width, 847)
    }

    // MARK: - Side by side's growth across a relaunch

    /// What `window`'s own view (`TabAwareView`) writes into the window's
    /// restorable state.
    private func savedState(of window: NSWindow) -> Data {
        let view = TabAwareView()
        window.contentView = view
        let archiver = NSKeyedArchiver(requiringSecureCoding: true)
        view.encodeRestorableState(with: archiver)
        archiver.finishEncoding()
        return archiver.encodedData
    }

    /// A relaunch: the window state restoration brings back `width` wide,
    /// its view handed `state`.
    private func restore(_ state: Data, width: CGFloat) throws -> FakeWindow {
        let window = FakeWindow(width: width, height: 600)
        let view = TabAwareView()
        window.contentView = view
        let unarchiver = try NSKeyedUnarchiver(forReadingFrom: state)
        view.restoreState(with: unarchiver)
        unarchiver.finishDecoding()
        return window
    }

    private func owesWidth(_ state: Data) throws -> Bool {
        try NSKeyedUnarchiver(forReadingFrom: state).containsValue(forKey: WindowSizeMemory.widthToGiveBackKey)
    }

    /// The window closes: the growth state (process-wide) forgets it.
    private func close(_ window: NSWindow) {
        WindowSizeMemory.track(window)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
    }

    /// The reader quit while side by side had grown the window (800 → 926).
    /// ⌘Q closes no window and AppKit saves the grown frame before any quit
    /// hook could change it, so the window came back 926 wide without side
    /// by side. The width it owed travels in its view's restorable state: the
    /// window restored at 926, in a process that knows no growth, gets 800
    /// back, and 800 is remembered again (the restorer's resize had
    /// remembered 926).
    func testAWindowQuitWhileSideBySideHadGrownItComesBackAtTheWidthFromBefore() throws {
        let window = windowSideBySideGrew()
        let state = savedState(of: window)
        XCTAssertEqual(window.contentView?.identifier, TabAwareView.restorationIdentifier,
                       "AppKit saves the state of a view with an identifier only")
        close(window)
        UserDefaults.standard.set(926.0, forKey: "lastWindowFrameWidth")
        let restored = try restore(state, width: 926)
        XCTAssertEqual(restored.frame.width, 800, "the width the reader had before the growth")
        XCTAssertEqual(UserDefaults.standard.double(forKey: "lastWindowFrameWidth"), 800, "and the size remembered")
    }

    /// Only the width side by side's growth owes is written, and only while
    /// the growth is in effect.
    func testOnlyAWindowSideBySideHasGrownWritesAWidthToGiveBack() throws {
        XCTAssertFalse(try owesWidth(savedState(of: FakeWindow(width: 926, height: 600))), "never grown")
        let resized = windowSideBySideGrew()
        setWidth(1000, of: resized)
        XCTAssertFalse(try owesWidth(savedState(of: resized)), "resized by hand since")
        let fullScreen = windowSideBySideGrew()
        fullScreen.fakeFullScreen = true
        XCTAssertFalse(try owesWidth(savedState(of: fullScreen)), "in full screen")
        let givenBack = windowSideBySideGrew()
        WindowSizeMemory.sideBySideDidEnd(givenBack)
        lowerTheMinimum(of: givenBack)
        drainMainQueue()
        XCTAssertEqual(givenBack.frame.width, 800)
        XCTAssertFalse(try owesWidth(savedState(of: givenBack)), "given back")
        let grown = windowSideBySideGrew()
        XCTAssertTrue(try owesWidth(savedState(of: grown)), "grown")
        for window in [resized, fullScreen, givenBack, grown] {
            close(window)
        }
    }

    /// Nothing saved, a width that is no width, or one not narrower than the
    /// restored window: it keeps the frame it was restored with. Full
    /// screen too.
    func testARestoredWindowIgnoresAWidthMissingNonsenseOrNotNarrower() throws {
        let nothingSaved = try restore(savedState(of: FakeWindow(width: 926, height: 600)), width: 926)
        XCTAssertEqual(nothingSaved.frame.width, 926, "nothing saved")
        for width in [Double.nan, .infinity, -800, 0, 120, 926, 1200] {
            let window = FakeWindow(width: 926, height: 600)
            WindowSizeMemory.giveBackAfterRelaunch(window, width: width)
            XCTAssertEqual(window.frame.width, 926, "\(width)")
        }
        let fullScreen = FakeWindow(width: 926, height: 600)
        fullScreen.fakeFullScreen = true
        WindowSizeMemory.giveBackAfterRelaunch(fullScreen, width: 800)
        XCTAssertEqual(fullScreen.frame.width, 926, "full screen")
    }

    /// A window side by side has grown in this process (its side by side
    /// came back) keeps the width it grew to.
    func testAWindowWhoseSideBySideShowsAgainKeepsTheGrownWidth() {
        let window = windowSideBySideGrew()
        WindowSizeMemory.giveBackAfterRelaunch(window, width: 800)
        XCTAssertEqual(window.frame.width, 926)
        close(window)
    }

    // MARK: - WindowSizeMemory in full screen

    func testApplyLeavesFullScreenWindowAlone() {
        UserDefaults.standard.set(500.0, forKey: "lastWindowFrameWidth")
        UserDefaults.standard.set(350.0, forKey: "lastWindowFrameHeight")
        let window = FakeWindow(width: 900, height: 700)
        window.fakeFullScreen = true
        let before = window.frame.size
        WindowSizeMemory.apply(to: window)
        XCTAssertEqual(window.frame.size, before)
    }

    func testApplyStillResizesOrdinaryWindow() {
        UserDefaults.standard.set(500.0, forKey: "lastWindowFrameWidth")
        UserDefaults.standard.set(350.0, forKey: "lastWindowFrameHeight")
        let window = FakeWindow(width: 900, height: 700)
        WindowSizeMemory.apply(to: window)
        XCTAssertEqual(window.frame.size, NSSize(width: 500, height: 350))
    }

    /// A Split View half (1534 × 1920 on the reporter's Mac) was saved as the
    /// "last size", so later standalone windows opened screen-sized.
    func testFullScreenSizeIsNotRemembered() {
        UserDefaults.standard.set(500.0, forKey: "lastWindowFrameWidth")
        UserDefaults.standard.set(350.0, forKey: "lastWindowFrameHeight")
        let window = FakeWindow(width: 1534, height: 1200)
        window.fakeFullScreen = true
        WindowSizeMemory.track(window)
        NotificationCenter.default.post(name: NSWindow.didEndLiveResizeNotification, object: window)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "lastWindowFrameWidth"), 500)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "lastWindowFrameHeight"), 350)
    }

    func testOrdinarySizeIsRemembered() {
        let window = FakeWindow(width: 640, height: 480)
        WindowSizeMemory.track(window)
        NotificationCenter.default.post(name: NSWindow.willCloseNotification, object: window)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "lastWindowFrameWidth"), window.frame.width)
        XCTAssertEqual(UserDefaults.standard.double(forKey: "lastWindowFrameHeight"), window.frame.height)
    }

    // MARK: - Separate windows (#57)

    /// Stored value only: what `NSWindow.userTabbingPreference` then reports
    /// cannot be tested in this process — AppKit reads the preference once per
    /// process and keeps it (measured with a standalone probe; whichever test
    /// reads it first decides for the whole run).
    func testPreferTabsNeverStoresManualInTheArgumentDomain() {
        WindowTabbing.preferTabsNever(in: defaults)
        XCTAssertEqual(argumentTabbingMode, "manual")
    }

    /// Native "Never": "manual" only, automatic tabbing stays allowed so the
    /// Window menu keeps Merge All Windows / Move Tab to New Window.
    func testLaunchWithSeparateWindowsIsManualAndKeepsTabCommands() {
        setSeparateWindows(true)
        NSWindow.allowsAutomaticWindowTabbing = false
        WindowTabbing.applyWindowPreferenceAtLaunch(in: defaults)
        XCTAssertEqual(argumentTabbingMode, "manual")
        XCTAssertTrue(NSWindow.allowsAutomaticWindowTabbing)
    }

    func testLaunchKeepsTheAlwaysPreferenceByDefault() {
        setSeparateWindows(false)
        NSWindow.allowsAutomaticWindowTabbing = false
        WindowTabbing.applyWindowPreferenceAtLaunch(in: defaults)
        XCTAssertEqual(argumentTabbingMode, "always")
        XCTAssertTrue(NSWindow.allowsAutomaticWindowTabbing)
    }

    func testSeparateWindowsKeepsOtherLaunchArguments() {
        var arguments = savedArguments
        arguments["QuickMDTestArgument"] = "kept"
        UserDefaults.standard.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)

        setSeparateWindows(true)
        WindowTabbing.applyWindowPreferenceAtLaunch(in: defaults)

        let after = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        XCTAssertEqual(after["QuickMDTestArgument"] as? String, "kept")
        XCTAssertEqual(after[WindowTabbing.preferenceKey] as? String, "manual")
    }

    /// Launched with tabs, switched on: AppKit still holds "always" and would
    /// tab the next window before our code sees it, so automatic tabbing must
    /// go off for new windows.
    func testSwitchingOnInATabsProcessStopsAutomaticTabbing() {
        setSeparateWindows(true)
        WindowTabbing.applyWindowPreference(in: defaults, tabbingPreference: .always)
        XCTAssertFalse(NSWindow.allowsAutomaticWindowTabbing)
        XCTAssertEqual(argumentTabbingMode, "manual")
    }

    /// Launched with separate windows ("manual"): AppKit never tabs on its own,
    /// so switching on again needs no global lever and keeps the tab commands.
    func testSwitchingOnInAManualProcessKeepsTabCommands() {
        setSeparateWindows(true)
        WindowTabbing.applyWindowPreference(in: defaults, tabbingPreference: .manual)
        XCTAssertTrue(NSWindow.allowsAutomaticWindowTabbing)
    }

    /// Switched off again (either launch mode): automatic tabbing is back and
    /// the argument domain asks for tabs.
    func testSwitchingOffRestoresAutomaticTabbing() {
        for cached in [NSWindow.UserTabbingPreference.always, .manual] {
            setSeparateWindows(true)
            WindowTabbing.applyWindowPreference(in: defaults, tabbingPreference: cached)
            setSeparateWindows(false)
            WindowTabbing.applyWindowPreference(in: defaults, tabbingPreference: cached)
            XCTAssertTrue(NSWindow.allowsAutomaticWindowTabbing, "cached \(cached.rawValue)")
            XCTAssertEqual(argumentTabbingMode, "always", "cached \(cached.rawValue)")
        }
    }

    /// The manual merge is what forces a second document into the first
    /// window's tab group outside full screen — with separate windows on, it
    /// must not run. Same host as `testVisibleDocumentHostMergesWhateverItsIdentifier`.
    func testSeparateWindowsNeverMergesIntoAVisibleHost() {
        setSeparateWindows(true)
        let host = FakeWindow()
        host.fakeVisible = true
        let new = FakeWindow()
        XCTAssertFalse(WindowTabbing.joinExistingTabs(new, among: [host, new], in: defaults))
        XCTAssertTrue(host.addedTabs.isEmpty)
    }

    /// A window that is already in a tab group (state restoration, or Merge
    /// All Windows) counts as merged with separate windows on too, so
    /// `WindowSizeMemory.apply` never resizes the group.
    func testSeparateWindowsStillCountsAnAppKitTabGroupAsMerged() {
        setSeparateWindows(true)
        let host = FakeWindow()
        let new = FakeWindow()
        new.fakeTabs = [host, new]
        XCTAssertTrue(WindowTabbing.joinExistingTabs(new, among: [host, new], in: defaults))
        XCTAssertTrue(host.addedTabs.isEmpty)
    }
}
