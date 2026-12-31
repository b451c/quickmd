//
//  ColumnFloorTests.swift
//  QuickMDTests
//
//  The document column's floor: the window's minimum for the sidebars
//  shown, never more than the window has, the tab rule, and the growth when
//  a sidebar is shown in a window too narrow for it.
//

import AppKit
import XCTest

final class ColumnFloorTests: XCTestCase {
    private func room(_ width: CGFloat, visible: Bool = true, fullScreen: Bool = false,
                      changingFullScreen: Bool = false) -> ColumnFloor.Room {
        ColumnFloor.Room(contentWidth: width, isVisibleTab: visible, isFullScreen: fullScreen,
                         isChangingFullScreen: changingFullScreen)
    }

    private let screen = NSRect(x: 0, y: 0, width: 1440, height: 900)
    private var windows: [NSWindow] = []

    override func tearDown() {
        windows.forEach { $0.close() }
        windows = []
        super.tearDown()
    }

    private func window(width: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: 400),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        windows.append(window)
        return window
    }

    /// Runs the main queue until what is already queued on it has run.
    private func drainMainQueue() {
        var drained = false
        DispatchQueue.main.async { drained = true }
        while !drained { RunLoop.current.run(until: Date().addingTimeInterval(0.01)) }
    }

    private func required(documentList: CGFloat? = nil, contents: Bool = false) -> CGFloat {
        ColumnFloor.requiredContentWidth(sidebars: ColumnFloor.sidebarsWidth(documentList: documentList,
                                                                             contents: contents))
    }

    // MARK: - The minimum for the sidebars shown

    func testTheFloorIsAWindowWithoutSidebars() {
        XCTAssertEqual(ColumnFloor.listWidth, SideBySideLayout.standardMinimumWidth)
        XCTAssertEqual(required(), ColumnFloor.listWidth)
    }

    func testEverySidebarShownAddsItsCurrentWidth() {
        // Documents with its handle, at the default and at both ends of a drag.
        XCTAssertEqual(required(documentList: 220), 400 + 220 + 6)
        XCTAssertEqual(required(documentList: 160), 400 + 160 + 6)
        XCTAssertEqual(required(documentList: 500), 400 + 500 + 6)
        // Contents with its divider.
        XCTAssertEqual(required(contents: true), 400 + 220 + 1)
        // Both.
        XCTAssertEqual(required(documentList: 220, contents: true), 400 + 226 + 221)
    }

    func testANegativeSidebarWidthAddsNothing() {
        XCTAssertEqual(ColumnFloor.requiredContentWidth(sidebars: -5), ColumnFloor.listWidth)
    }

    // MARK: - A window opened now

    func testAWindowOpensWithTheFloorOfTheDocumentsSidebarAsTheReaderLeftIt() throws {
        let suite = try TemporaryDefaults("ColumnFloor")
        defer { suite.remove() }
        let defaults = suite.defaults
        XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults), ColumnFloor.listWidth, "hidden by default")
        defaults.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults), required(documentList: 220),
                       "never dragged: the default width")
        defaults.set(500.0, forKey: ColumnFloor.documentListWidthKey)
        XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults), required(documentList: 500))
        defaults.set(false, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults), ColumnFloor.listWidth)
    }

    /// Contents left on counts at open, before the document is read:
    /// a window restored too narrow is at its floor from its first
    /// frame instead of jumping when the headings arrive.
    func testAWindowOpensWithTheFloorOfContentsWhenTheReaderLeftItOn() throws {
        let suite = try TemporaryDefaults("ColumnFloor")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: ColumnFloor.contentsVisibleKey)
        XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults), required(contents: true))
        defaults.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults),
                       required(documentList: 220, contents: true))
    }

    /// Settings ▸ General ▸ Open documents in Reading Mode: a window that
    /// starts reading shows the shared sidebars, so it opens with the room
    /// for them any other window opens with.
    func testAWindowThatOpensInReadingModeNeedsTheSameRoomForTheSidebars() throws {
        let suite = try TemporaryDefaults("ColumnFloor")
        defer { suite.remove() }
        let defaults = suite.defaults
        defaults.set(true, forKey: ColumnFloor.documentListVisibleKey)
        defaults.set(true, forKey: ColumnFloor.contentsVisibleKey)
        for opensReading in [false, true] {
            defaults.set(opensReading, forKey: ReadingMode.opensDocumentsKey)
            XCTAssertEqual(ColumnFloor.openingRequiredContentWidth(in: defaults),
                           required(documentList: 220, contents: true))
            XCTAssertEqual(WindowSizeMemory.openingSize(NSSize(width: 450, height: 400), in: defaults).width,
                           required(documentList: 220, contents: true))
        }
    }

    /// Before the first parse a remembered Contents counts; a document
    /// without headings shows none.
    func testContentsCountsUntilTheDocumentTurnsOutToHaveNoHeadings() {
        func contents(_ headings: ColumnFloor.WindowState.Headings) -> Bool {
            ColumnFloor.layout(documentListVisible: false, documentListWidth: 220, contentsVisible: true,
                               state: ColumnFloor.WindowState(headings: headings)).contents
        }
        XCTAssertTrue(contents(.unknown))
        XCTAssertTrue(contents(.some))
        XCTAssertFalse(contents(.none))
    }

    // MARK: - Never more than the window has

    func testTheMinimumIsTheNeedWhenTheWindowHasIt() {
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: room(1000)), 847)
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: room(847)), 847)
    }

    func testTheMinimumNeverExceedsWhatTheWindowHas() {
        // Full screen, a tile, a small screen: what the window has.
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: room(600)), 600)
        // ...and never under the plain floor.
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: room(300)), ColumnFloor.listWidth)
    }

    func testAHiddenTabCarriesOnlyThePlainFloor() {
        // AppKit gives a tab the group's frame when it is selected; a larger
        // minimum would make SwiftUI resize the window on the switch.
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: room(1000, visible: false)),
                       ColumnFloor.listWidth)
    }

    func testAFullScreenChangeKeepsOnlyThePlainFloor() {
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: room(1728, changingFullScreen: true)),
                       ColumnFloor.listWidth)
    }

    func testNoWindowYetMeansThePlainFloor() {
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 847, room: nil), ColumnFloor.listWidth)
    }

    func testSideBySideNumbersGoThroughTheSameRule() {
        // The numbers `SideBySideTests.testTheMinimumNeverExceedsWhatTheWindowHas` pins.
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 921, room: room(1000)), 921)
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 1427, room: room(1200)), 1200)
        XCTAssertEqual(ColumnFloor.minimumContentWidth(required: 700, room: room(300)),
                       SideBySideLayout.standardMinimumWidth)
    }

    // MARK: - The window

    func testAWindowOfItsOwnIsTheVisibleTab() {
        XCTAssertEqual(ColumnFloor.Room(window(width: 626), isChangingFullScreen: false), room(626))
    }

    // MARK: - Growing for a sidebar shown

    private func grown(_ frame: NSRect, content: CGFloat? = nil, required: CGFloat,
                       screen: NSRect?) -> NSRect? {
        ColumnFloor.grownFrame(windowFrame: frame, contentWidth: content ?? frame.width,
                               requiredContentWidth: required, screenFrame: screen)
    }

    func testANarrowWindowGrowsByWhatIsMissingToTheRightKeepingItsTop() {
        XCTAssertEqual(grown(NSRect(x: 100, y: 200, width: 450, height: 600), required: 626, screen: screen),
                       NSRect(x: 100, y: 200, width: 626, height: 600))
    }

    func testTheGrowthIsWhatTheContentMisses() {
        // A frame wider than its content: the frame gets the missing points.
        XCTAssertEqual(grown(NSRect(x: 0, y: 0, width: 452, height: 600), content: 450, required: 626, screen: screen),
                       NSRect(x: 0, y: 0, width: 628, height: 600))
        // A fraction of a point still grows a whole one.
        XCTAssertEqual(grown(NSRect(x: 0, y: 0, width: 625.5, height: 600), required: 626, screen: screen)?.width,
                       626.5)
    }

    func testAtTheScreensEdgeItMovesLeftOnlyAsFarAsNeeded() {
        XCTAssertEqual(grown(NSRect(x: 1000, y: 0, width: 450, height: 600), required: 847, screen: screen),
                       NSRect(x: 593, y: 0, width: 847, height: 600))
    }

    func testAScreenTooSmallGivesTheScreensWidthInsteadOfRefusing() {
        // The sidebar still opens; the column takes what is left.
        XCTAssertEqual(grown(NSRect(x: 300, y: 0, width: 800, height: 600), required: 1600, screen: screen),
                       NSRect(x: 0, y: 0, width: 1440, height: 600))
        // Already as wide as the screen: nothing to do, the window is not moved.
        XCTAssertNil(grown(NSRect(x: 0, y: 0, width: 1440, height: 600), required: 1600, screen: screen))
    }

    func testAWindowThatHasTheRoomDoesNotChange() {
        XCTAssertNil(grown(NSRect(x: 0, y: 0, width: 847, height: 600), required: 847, screen: screen))
        XCTAssertNil(grown(NSRect(x: 0, y: 0, width: 900, height: 600), required: 626, screen: screen))
    }

    func testWithoutAScreenItGrowsInPlace() {
        XCTAssertEqual(grown(NSRect(x: 1300, y: 0, width: 450, height: 600), required: 626, screen: nil),
                       NSRect(x: 1300, y: 0, width: 626, height: 600))
    }

    func testOnlyTheVisibleTabOutsideFullScreenMayGrow() {
        let shown = ColumnFloor.Moment.sidebarShownOrHidden
        XCTAssertTrue(ColumnFloor.mayGrow(at: shown, room: room(450)))
        XCTAssertFalse(ColumnFloor.mayGrow(at: shown, room: room(450, visible: false)), "a hidden tab")
        XCTAssertFalse(ColumnFloor.mayGrow(at: shown, room: room(450, fullScreen: true)), "full screen, a tile")
        XCTAssertFalse(ColumnFloor.mayGrow(at: shown, room: room(450, changingFullScreen: true)))
    }

    func testWhichMomentsMayGrow() {
        XCTAssertTrue(ColumnFloor.mayGrow(at: .sidebarShownOrHidden, room: room(450)))
        XCTAssertFalse(ColumnFloor.mayGrow(at: .sidebarWidthChanged, room: room(450)),
                       "a drag, here or in another window, never grows a window")
        XCTAssertTrue(ColumnFloor.mayGrow(at: .windowSized, room: room(450)))
        XCTAssertTrue(ColumnFloor.mayGrow(at: .fullScreenEnded, room: room(450)))
        XCTAssertFalse(ColumnFloor.mayGrow(at: .windowChanged, room: room(450)), "a tab switch never resizes")
    }

    /// A sidebar that appears or goes away is a show or hide; the Documents
    /// width alone is a width change; the same sidebars are no moment.
    func testWhichSidebarChangeIsWhichMoment() {
        typealias Layout = ColumnFloor.SidebarLayout
        let documents = Layout(documentList: 220, contents: false)
        XCTAssertNil(ColumnFloor.moment(from: documents, to: documents))
        XCTAssertEqual(ColumnFloor.moment(from: Layout(documentList: nil, contents: false), to: documents),
                       .sidebarShownOrHidden)
        XCTAssertEqual(ColumnFloor.moment(from: documents, to: Layout(documentList: nil, contents: false)),
                       .sidebarShownOrHidden)
        XCTAssertEqual(ColumnFloor.moment(from: documents, to: Layout(documentList: 220, contents: true)),
                       .sidebarShownOrHidden)
        XCTAssertEqual(ColumnFloor.moment(from: documents, to: Layout(documentList: 400, contents: false)),
                       .sidebarWidthChanged)
    }

    func testARealWindowGrowsToTheFloorForTheSidebarsShown() {
        let window = window(width: 450)
        let required = ColumnFloor.requiredContentWidth(sidebars: ColumnFloor.sidebarsWidth(documentList: 220,
                                                                                            contents: false))
        let frame = ColumnFloor.grownFrame(for: window, required: required,
                                           at: .sidebarShownOrHidden, isChangingFullScreen: false,
                                           screenFrame: screen)
        XCTAssertEqual(frame?.width, 626)
        XCTAssertNil(ColumnFloor.grownFrame(for: window, required: required, at: .windowChanged,
                                            isChangingFullScreen: false, screenFrame: screen))
    }

    // MARK: - Dragging the Documents sidebar

    private func limit(start: CGFloat, window: CGFloat, contents: Bool = false,
                       column: CGFloat = ColumnFloor.listWidth) -> CGFloat {
        ColumnFloor.documentListDragLimit(startWidth: start, contentWidth: window,
                                          otherSidebars: ColumnFloor.sidebarsWidth(documentList: nil,
                                                                                   contents: contents),
                                          columnWidth: column)
    }

    func testTheDragStopsWhereTheColumnReachesItsFloor() {
        // 900 pt window: 400 for the column, 6 for the handle, the rest is the sidebar's.
        XCTAssertEqual(limit(start: 220, window: 900), 494)
        // Beside Contents.
        XCTAssertEqual(limit(start: 220, window: 1100, contents: true), 1100 - 400 - 6 - 221)
        // A window exactly at the floor: no wider than now.
        XCTAssertEqual(limit(start: 220, window: 626), 220)
    }

    func testTheDragKeepsItsOwnRange() {
        XCTAssertEqual(limit(start: 220, window: 3000), ColumnFloor.documentListWidths.upperBound)
        XCTAssertEqual(ColumnFloor.documentListWidths, 160...500)
    }

    func testUnderTheFloorTheSidebarMayGetNarrowerButNotWider() {
        // A window that could not grow (a screen too small, a tab switched into).
        XCTAssertEqual(limit(start: 220, window: 500), 220)
        XCTAssertEqual(limit(start: 160, window: 400), ColumnFloor.documentListWidths.lowerBound)
    }

    func testSideBySideStopsTheDragAtItsOwnRule() {
        XCTAssertEqual(limit(start: 220, window: 1150, contents: true, column: SideBySideLayout.minimumDocumentWidth),
                       1150 - 700 - 6 - 221)
    }

    /// The edge is where the pointer is: the width is the start plus
    /// the WHOLE travel, both ways, until the range or the stop. The
    /// gesture's space (the window's, not the moving handle's) is the
    /// window check's.
    func testTheDraggedEdgeFollowsThePointer() {
        let range = 160.0...500.0
        func dragged(_ start: Double, _ travel: Double, _ limit: Double) -> Double {
            ColumnFloor.draggedWidth(start: start, travel: travel, direction: .leftToRight, range: range, limit: limit)
        }
        XCTAssertEqual(dragged(220, 200, 500), 420)
        XCTAssertEqual(dragged(320, -100, 500), 220)
        // Another window at 800 pt stops it at 800 - 400 - 6.
        let stop = Double(limit(start: 220, window: 800))
        XCTAssertEqual(stop, 394)
        XCTAssertEqual(dragged(220, 200, stop), 394)
        XCTAssertEqual(dragged(220, 174, stop), 394)
        XCTAssertEqual(dragged(220, 173, stop), 393)
        XCTAssertEqual(dragged(220, -500, 500), 160)
        XCTAssertEqual(dragged(220, 900, 900), 500)
    }

    /// Right to left the sidebar stands at the window's right edge with its
    /// handle on its LEFT, and the window's space (the gesture's) is not
    /// mirrored (measured: the leading view's global x is 300 of 400 there):
    /// a pointer moving left widens it, by the whole travel, within the same
    /// range and stop.
    func testRightToLeftADragTowardTheLeftWidensTheSidebar() {
        let range = 160.0...500.0
        func dragged(_ start: Double, _ travel: Double, _ limit: Double) -> Double {
            ColumnFloor.draggedWidth(start: start, travel: travel, direction: .rightToLeft, range: range, limit: limit)
        }
        XCTAssertEqual(dragged(220, -200, 500), 420)
        XCTAssertEqual(dragged(320, 100, 500), 220)
        XCTAssertEqual(dragged(220, -200, 394), 394)
        XCTAssertEqual(dragged(220, -173, 394), 393)
        XCTAssertEqual(dragged(220, 500, 500), 160)
        XCTAssertEqual(dragged(220, -900, 900), 500)
    }

    // MARK: - Side by side's give-back

    func testTheWidthGivenBackKeepsTheWindowsMinimum() {
        XCTAssertEqual(SideBySideGrowthState.restoredFrame(current: NSRect(x: 100, y: 0, width: 1150, height: 600),
                                                          width: 450, screen: screen, minimumWidth: 626),
                       NSRect(x: 100, y: 0, width: 626, height: 600))
        XCTAssertEqual(SideBySideGrowthState.restoredFrame(current: NSRect(x: 100, y: 0, width: 1150, height: 600),
                                                          width: 800, screen: screen, minimumWidth: 626),
                       NSRect(x: 100, y: 0, width: 800, height: 600))
    }

    /// The real glue: side by side grew a window from 450; a sidebar shown
    /// meanwhile makes the window's minimum 626 once side by side ended (at
    /// the leave it is still side by side's own, 700 + 226) — the give-back
    /// stops there, in its first attempt.
    func testWindowSizeMemoryGivesBackNoLessThanTheWindowsMinimum() {
        let window = window(width: 1150)
        window.contentMinSize = NSSize(width: 926, height: 300)
        WindowSizeMemory.sideBySideDidGrow(window, from: NSSize(width: 450, height: window.frame.height))
        WindowSizeMemory.sideBySideDidEnd(window)
        window.contentMinSize = NSSize(width: 626, height: 300)
        drainMainQueue()
        XCTAssertFalse(WindowSizeMemory.sideBySideGrowth.isGrown(group: [ObjectIdentifier(window).hashValue]))
        XCTAssertEqual(window.frame.width, 626)
    }
}

/// One window's floor as `MarkdownView` drives it (`ColumnFloorController`):
/// the shared sidebar settings reach it with no view in between, so these
/// tests pin the growth end to end: a stand-in window, no
/// screen, the settings in a temporary suite (constraint 28).
final class ColumnFloorControllerTests: XCTestCase {
    /// A document window without AppKit: what the floor reads and does.
    final class StandInWindow: ColumnFloorWindow {
        var frame: NSRect
        var floorScreenFrame: NSRect? = NSRect(x: 0, y: 0, width: 1440, height: 900)
        var floorIsSelectedTab = true
        var floorIsFullScreen = false
        var floorIsSeen = true
        var floorGroup: [AnyObject]?
        private(set) var frameChanges = 0
        var floorContentWidth: CGFloat { frame.width }

        init(width: CGFloat) { frame = NSRect(x: 100, y: 100, width: width, height: 600) }

        func setFrame(_ frameRect: NSRect, display flag: Bool, animate animateFlag: Bool) {
            frame = frameRect
            frameChanges += 1
        }
    }

    private var suite: TemporaryDefaults!
    private var settings: UserDefaults { suite.defaults }
    /// The test's own centre: AppKit's observers on the default one
    /// would take a stand-in window for an `NSWindow`.
    private let center = NotificationCenter()
    private let withHeadings = ColumnFloor.WindowState(headings: .some)

    override func setUpWithError() throws {
        try super.setUpWithError()
        suite = try TemporaryDefaults("ColumnFloorController")
    }

    override func tearDown() {
        windows = []
        suite?.remove()
        suite = nil
        super.tearDown()
    }

    /// The controller holds its window weakly, as the view's window is held
    /// by AppKit: the test holds them.
    private var windows: [StandInWindow] = []

    private func attached(_ window: StandInWindow,
                          state: ColumnFloor.WindowState? = nil) -> ColumnFloorController {
        windows.append(window)
        let controller = ColumnFloorController(settings: settings, notifications: center)
        controller.attach(window, state: state ?? withHeadings)
        return controller
    }

    func testShowingDocumentsGrowsTheWindow() {
        let window = StandInWindow(width: 450)
        let controller = attached(window)
        XCTAssertEqual(window.frameChanges, 0, "nothing shown: 450 is enough")
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frame.width, 400 + 220 + 6)
        XCTAssertEqual(controller.viewerMinimum, 400 + 220 + 6)
    }

    func testShowingContentsGrowsTheWindowOfADocumentWithHeadings() {
        let window = StandInWindow(width: 450)
        let controller = attached(window)
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        XCTAssertEqual(window.frame.width, 400 + 220 + 1)
        XCTAssertEqual(controller.viewerMinimum, 400 + 220 + 1)
    }

    func testLeavingReadingModeGrowsTheWindow() {
        let window = StandInWindow(width: 450)
        var state = withHeadings
        state.readingMode = ReadingMode(isOn: true)
        let controller = attached(window, state: state)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frameChanges, 0, "Reading Mode shows no sidebar")
        state.readingMode = ReadingMode(isOn: false)
        controller.stateChanged(state)
        XCTAssertEqual(window.frame.width, 626)
    }

    /// A window that entered Reading Mode by hand, as the view drives it:
    /// `sidebar` shown or hidden in it. Fails when that touched the shared
    /// settings.
    private func setSidebar(_ sidebar: WritableKeyPath<SidebarVisibility, Bool>, shown: Bool,
                            in state: inout ColumnFloor.WindowState, of controller: ColumnFloorController,
                            file: StaticString = #filePath, line: UInt = #line) {
        let before = SidebarVisibility(documentList: settings.bool(forKey: ColumnFloor.documentListVisibleKey),
                                       contents: settings.bool(forKey: ColumnFloor.contentsVisibleKey))
        var shared = before
        state.readingMode.setSidebar(sidebar, shown: shown, shared: &shared)
        XCTAssertEqual(shared, before, file: file, line: line)
        controller.stateChanged(state)
    }

    /// #80: Documents, then Contents, shown in a window that reads. The
    /// column keeps its floor beside them — the window grows and its minimum
    /// follows — and hiding them gives nothing back, as outside Reading Mode.
    func testSidebarsShownInReadingModeCountForTheFloor() {
        let window = StandInWindow(width: 450)
        var state = withHeadings
        state.readingMode = ReadingMode(isOn: true)
        let controller = attached(window, state: state)
        setSidebar(\.documentList, shown: true, in: &state, of: controller)
        XCTAssertEqual(window.frame.width, 400 + 226)
        XCTAssertEqual(controller.viewerMinimum, 400 + 226)
        setSidebar(\.contents, shown: true, in: &state, of: controller)
        XCTAssertEqual(window.frame.width, 400 + 226 + 221)
        XCTAssertEqual(controller.viewerMinimum, 400 + 226 + 221)
        setSidebar(\.documentList, shown: false, in: &state, of: controller)
        XCTAssertEqual(window.frame.width, 400 + 226 + 221)
        XCTAssertEqual(controller.viewerMinimum, 400 + 221)
        XCTAssertNil(settings.object(forKey: ColumnFloor.documentListVisibleKey))
        XCTAssertNil(settings.object(forKey: ColumnFloor.contentsVisibleKey))
    }

    /// A window that OPENED reading has the shared sidebars: shown anywhere,
    /// they show and count in it too, and leaving the mode changes nothing.
    /// The window beside it that entered the mode by hand stays as it is.
    func testAWindowOpenedReadingGrowsWithTheSharedSidebars() {
        settings.set(true, forKey: ReadingMode.opensDocumentsKey)
        var state = withHeadings
        state.readingMode = ReadingMode.atOpen(in: settings)
        let window = StandInWindow(width: 450)
        let controller = attached(window, state: state)
        var entered = withHeadings
        entered.readingMode = ReadingMode(isOn: true)
        let beside = StandInWindow(width: 450)
        let besideController = attached(beside, state: entered)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frame.width, 400 + 226)
        XCTAssertEqual(controller.viewerMinimum, 400 + 226)
        XCTAssertEqual(beside.frameChanges, 0)
        XCTAssertEqual(besideController.viewerMinimum, ColumnFloor.listWidth)
        let changes = window.frameChanges
        state.readingMode = ReadingMode(isOn: false)
        controller.stateChanged(state)
        XCTAssertEqual(window.frameChanges, changes)
        XCTAssertEqual(controller.layout, ColumnFloor.SidebarLayout(documentList: 220, contents: false))
        state.readingMode = ReadingMode(isOn: true)
        controller.stateChanged(state)
        XCTAssertEqual(controller.layout, ColumnFloor.SidebarLayout(documentList: nil, contents: false))
    }

    /// A sidebar toggled in another window (the shared setting) neither shows
    /// nor grows anything in a window that entered Reading Mode by hand;
    /// leaving the mode does.
    func testTheSharedSidebarsWaitForTheEndOfReadingMode() {
        let window = StandInWindow(width: 450)
        var state = withHeadings
        state.readingMode = ReadingMode(isOn: true)
        let controller = attached(window, state: state)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        XCTAssertEqual(window.frameChanges, 0)
        XCTAssertEqual(controller.layout, ColumnFloor.SidebarLayout(documentList: nil, contents: false))
        setSidebar(\.contents, shown: true, in: &state, of: controller)
        XCTAssertEqual(controller.layout, ColumnFloor.SidebarLayout(documentList: nil, contents: true))
        state.readingMode = ReadingMode(isOn: false)
        controller.stateChanged(state)
        XCTAssertEqual(controller.layout, ColumnFloor.SidebarLayout(documentList: 220, contents: true))
        XCTAssertEqual(window.frame.width, 400 + 226 + 221)
    }

    /// Contents asked for in Reading Mode counts only in a document that has
    /// headings — the rule outside it.
    func testContentsInReadingModeNeedsHeadings() {
        let window = StandInWindow(width: 450)
        var state = ColumnFloor.WindowState(headings: .none)
        state.readingMode = ReadingMode(isOn: true)
        let controller = attached(window, state: state)
        setSidebar(\.contents, shown: true, in: &state, of: controller)
        XCTAssertEqual(window.frameChanges, 0)
        XCTAssertEqual(controller.viewerMinimum, ColumnFloor.listWidth)
    }

    func testASidebarShownByHandInFullScreenGrowsTheWindowAfterIt() {
        let window = StandInWindow(width: 500)
        window.floorIsFullScreen = true
        var state = withHeadings
        state.readingMode = ReadingMode(isOn: true)
        let controller = attached(window, state: state)
        setSidebar(\.documentList, shown: true, in: &state, of: controller)
        XCTAssertEqual(window.frameChanges, 0)
        XCTAssertLessThanOrEqual(controller.viewerMinimum, 500)
        center.post(name: NSWindow.willExitFullScreenNotification, object: window)
        window.floorIsFullScreen = false
        center.post(name: NSWindow.didExitFullScreenNotification, object: window)
        XCTAssertEqual(window.frame.width, 626)
    }

    func testASidebarShownByHandInAHiddenTabGrowsNothing() {
        let window = StandInWindow(width: 450)
        window.floorIsSelectedTab = false
        var state = withHeadings
        state.readingMode = ReadingMode(isOn: true)
        let controller = attached(window, state: state)
        setSidebar(\.documentList, shown: true, in: &state, of: controller)
        XCTAssertEqual(window.frameChanges, 0)
        XCTAssertEqual(controller.viewerMinimum, 400)
    }

    func testSideBySideInReadingWindowsCountsTheirSidebars() {
        settings.set(true, forKey: ReadingMode.opensDocumentsKey)
        var state = withHeadings
        state.readingMode = .atOpen(in: settings)
        state.isSideBySide = true
        let window = StandInWindow(width: 800)
        let controller = attached(window, state: state)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frame.width, 926)
        XCTAssertEqual(controller.sideBySideMinimum, 926)
        var hand = withHeadings
        hand.readingMode = ReadingMode(isOn: true)
        hand.isSideBySide = true
        let second = StandInWindow(width: 800)
        let secondController = attached(second, state: hand)
        XCTAssertEqual(second.frameChanges, 0)
        setSidebar(\.contents, shown: true, in: &hand, of: secondController)
        XCTAssertEqual(second.frame.width, 921)
        XCTAssertEqual(secondController.sideBySideMinimum, 921)
    }

    func testAWindowOpenedReadingStopsTheDrag() {
        settings.set(true, forKey: ReadingMode.opensDocumentsKey)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        var state = withHeadings
        state.readingMode = .atOpen(in: settings)
        let reading = attached(StandInWindow(width: 900), state: state)
        let normal = attached(StandInWindow(width: 1400))
        XCTAssertEqual(normal.documentListDragLimit(from: 220), 900 - 400 - 6 - 221)
        XCTAssertEqual(reading.documentListDragLimit(from: 220), 900 - 400 - 6 - 221)
    }

    func testHidingASidebarGivesNothingBack() {
        let window = StandInWindow(width: 450)
        let controller = attached(window)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        settings.set(false, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frame.width, 626, "the size is the reader's from then on")
        XCTAssertEqual(controller.viewerMinimum, ColumnFloor.listWidth)
    }

    func testAWindowOpenedTooNarrowGrowsWithItsFirstSize() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let window = StandInWindow(width: 450)
        let controller = attached(window)
        XCTAssertEqual(window.frame.width, 626)
        XCTAssertEqual(controller.viewerMinimum, 626)
    }

    /// Contents left on counts with the window's first size, before the
    /// parse: no jump when the headings arrive.
    func testRememberedContentsCountsBeforeTheFirstParse() {
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        let window = StandInWindow(width: 450)
        let controller = attached(window, state: ColumnFloor.WindowState())
        XCTAssertEqual(window.frame.width, 400 + 220 + 1)
        XCTAssertEqual(controller.viewerMinimum, 400 + 220 + 1)
        controller.stateChanged(withHeadings)
        XCTAssertEqual(window.frameChanges, 1, "the headings arriving change nothing")
    }

    /// A document that turns out to have no headings keeps the wider window
    /// (never shrink); only its minimum goes back to the plain floor.
    func testADocumentWithoutHeadingsKeepsTheWiderWindow() {
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        let window = StandInWindow(width: 450)
        let controller = attached(window, state: ColumnFloor.WindowState())
        controller.stateChanged(ColumnFloor.WindowState(headings: .none))
        XCTAssertEqual(window.frame.width, 621)
        XCTAssertEqual(window.frameChanges, 1)
        XCTAssertEqual(controller.viewerMinimum, ColumnFloor.listWidth)
    }

    /// A new tab is attached as it is created: selected, it grows its group
    /// for a remembered Contents at once; hidden, it never does (constraint 11).
    func testANewTabCountsContentsAtCreationOnlyWhenSelected() {
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        let hidden = StandInWindow(width: 450)
        hidden.floorIsSelectedTab = false
        _ = attached(hidden, state: ColumnFloor.WindowState())
        XCTAssertEqual(hidden.frameChanges, 0)
        let selected = StandInWindow(width: 450)
        _ = attached(selected, state: ColumnFloor.WindowState())
        XCTAssertEqual(selected.frame.width, 621)
    }

    func testAHiddenTabNeitherGrowsNorCarriesTheMinimum() {
        let window = StandInWindow(width: 450)
        window.floorIsSelectedTab = false
        let controller = attached(window)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frameChanges, 0)
        XCTAssertEqual(controller.viewerMinimum, ColumnFloor.listWidth)
    }

    /// Selected by AppKit (it became key): the minimum is what the window
    /// has, never a resize (constraint 11). Another tab of its group
    /// becoming key hides it: the plain 400.
    func testATabSwitchNeverResizes() {
        let window = StandInWindow(width: 450)
        let other = StandInWindow(width: 450)
        window.floorGroup = [window, other]
        window.floorIsSelectedTab = false
        let controller = attached(window)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        center.post(name: NSWindow.didBecomeKeyNotification, object: window)
        XCTAssertEqual(window.frameChanges, 0)
        XCTAssertEqual(controller.viewerMinimum, 450)
        center.post(name: NSWindow.didBecomeKeyNotification, object: other)
        XCTAssertEqual(controller.viewerMinimum, ColumnFloor.listWidth)
    }

    /// The minimum is the plain 400 while full screen changes; leaving it
    /// grows a window too narrow for what was shown in it.
    func testLeavingFullScreenGrowsTheWindow() {
        let window = StandInWindow(width: 1440)
        window.floorIsFullScreen = true
        let controller = attached(window)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frameChanges, 0, "full screen never grows")
        XCTAssertEqual(controller.viewerMinimum, 626)
        center.post(name: NSWindow.willExitFullScreenNotification, object: window)
        XCTAssertEqual(controller.viewerMinimum, ColumnFloor.listWidth)
        window.floorIsFullScreen = false
        window.frame.size.width = 450
        center.post(name: NSWindow.didExitFullScreenNotification, object: window)
        XCTAssertEqual(window.frame.width, 626)
        XCTAssertEqual(controller.viewerMinimum, 626)
    }

    /// Side by side keeps its own rule: 700 + the sidebars.
    func testSideBySideMinimumFollowsItsOwnRule() {
        let window = StandInWindow(width: 1200)
        var state = withHeadings
        state.isSideBySide = true
        let controller = attached(window, state: state)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frameChanges, 0, "1200 is enough")
        XCTAssertEqual(controller.sideBySideMinimum, 700 + 226)
        XCTAssertEqual(controller.viewerMinimum, 626)
    }

    // MARK: The Documents width is shared by every window

    /// Window A's drag reaches window B through the shared setting: B keeps
    /// its frame. Only a sidebar shown or hidden grows a window.
    func testADragNeverGrowsAnotherWindow() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let dragged = StandInWindow(width: 1200)
        let other = StandInWindow(width: 626)
        let controllers = [attached(dragged), attached(other)]
        settings.set(400.0, forKey: ColumnFloor.documentListWidthKey)
        XCTAssertEqual(dragged.frameChanges, 0)
        XCTAssertEqual(other.frameChanges, 0, "a width change never grows any window")
        XCTAssertEqual(other.frame.width, 626)
        XCTAssertEqual(controllers[1].viewerMinimum, 626, "never more than the window has")
    }

    /// The drag stops where the column of ANY visible document window would
    /// drop under its floor, the dragged one included.
    func testTheDragStopsAtTheFloorOfEveryVisibleWindow() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let dragged = attached(StandInWindow(width: 1200))
        let other = StandInWindow(width: 700)
        let controllers = [dragged, attached(other)]
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), 700 - 400 - 6)
        other.frame.size.width = 626
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), 220, "B is at its floor: no wider")
        XCTAssertEqual(controllers.count, 2)
    }

    /// Another window's Contents and side by side count with its own rule.
    func testTheDragStopsAtAnotherWindowsSideBySideFloor() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        settings.set(true, forKey: ColumnFloor.contentsVisibleKey)
        var sideBySide = withHeadings
        sideBySide.isSideBySide = true
        let dragged = attached(StandInWindow(width: 1400))
        let other = attached(StandInWindow(width: 1150), state: sideBySide)
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), 1150 - 700 - 6 - 221)
        XCTAssertNotNil(other.window)
    }

    /// Windows whose column the width does not reach do not stop the drag:
    /// one off screen (minimized), a hidden tab (it gets what the group
    /// has when selected), one in Reading Mode.
    func testWindowsTheDragDoesNotReachDoNotStopIt() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        var reading = withHeadings
        reading.readingMode = ReadingMode(isOn: true)
        let dragged = attached(StandInWindow(width: 1200))
        let minimized = StandInWindow(width: 626)
        minimized.floorIsSeen = false
        let hiddenTab = StandInWindow(width: 626)
        hiddenTab.floorIsSelectedTab = false
        let others = [attached(minimized), attached(hiddenTab), attached(StandInWindow(width: 450), state: reading)]
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), ColumnFloor.documentListWidths.upperBound)
        XCTAssertEqual(others.count, 3)
    }

    /// A window that entered Reading Mode by hand and shows Documents has the
    /// shared width in it: a drag in another window stops at its floor too.
    func testAReadingWindowThatShowsDocumentsStopsTheDrag() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let dragged = attached(StandInWindow(width: 1200))
        var state = withHeadings
        state.readingMode = ReadingMode(isOn: true)
        let reading = attached(StandInWindow(width: 700), state: state)
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), ColumnFloor.documentListWidths.upperBound)
        setSidebar(\.documentList, shown: true, in: &state, of: reading)
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), 700 - 400 - 6)
    }

    /// Windows reading other settings (another suite) are not peers.
    func testOnlyWindowsSharingTheSettingStopTheDrag() throws {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let dragged = attached(StandInWindow(width: 1200))
        let elsewhere = try TemporaryDefaults("ColumnFloorControllerOther")
        defer { elsewhere.remove() }
        elsewhere.defaults.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let strangersWindow = StandInWindow(width: 626)
        let stranger = ColumnFloorController(settings: elsewhere.defaults, notifications: center)
        stranger.attach(strangersWindow, state: withHeadings)
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), ColumnFloor.documentListWidths.upperBound)
    }

    /// A window the reader cannot see (on another Space, fully covered)
    /// does not stop the drag: one window at its floor must not freeze
    /// the handle in every other one.
    func testAWindowTheReaderCannotSeeDoesNotStopTheDrag() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let dragged = attached(StandInWindow(width: 1400))
        let unseen = StandInWindow(width: 626)
        unseen.floorIsSeen = false
        let unseenController = attached(unseen)
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), ColumnFloor.documentListWidths.upperBound)
        unseen.floorIsSeen = true
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), 220, "seen again, it stops the drag")
        XCTAssertNotNil(unseenController.window)
    }

    /// An unseen window is a hidden tab's case: the drag widened the
    /// sidebar past its floor, and when it comes back — seen, key — it keeps
    /// its frame; its column is narrower until a sidebar is shown or hidden
    /// or the reader widens the window, and its minimum is what it has.
    func testAnUnseenWindowNeverResizesWhenItComesBack() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let unseen = StandInWindow(width: 626)
        unseen.floorIsSeen = false
        let controller = attached(unseen)
        settings.set(400.0, forKey: ColumnFloor.documentListWidthKey)
        XCTAssertEqual(unseen.frameChanges, 0)
        XCTAssertEqual(controller.viewerMinimum, 626, "never more than it has")
        unseen.floorIsSeen = true
        center.post(name: NSWindow.didBecomeKeyNotification, object: unseen)
        XCTAssertEqual(unseen.frameChanges, 0, "becoming key never resizes")
        XCTAssertEqual(controller.viewerMinimum, 626)
    }

    /// Nothing is kept alive or observed after the controller goes.
    func testAReleasedControllerStopsObserving() {
        let window = StandInWindow(width: 450)
        var controller: ColumnFloorController? = attached(window)
        weak var weakController = controller
        controller = nil
        XCTAssertNil(weakController)
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        XCTAssertEqual(window.frameChanges, 0)
    }

    /// Asking for the drag stop holds no controller past the question:
    /// the other windows are read through weak references that leave
    /// nothing in the autorelease pool, so a window closed right after is
    /// gone at once, not when the event (or the test) ends.
    func testTheDragStopHoldsNoController() {
        settings.set(true, forKey: ColumnFloor.documentListVisibleKey)
        let dragged = attached(StandInWindow(width: 1200))
        var other: ColumnFloorController? = attached(StandInWindow(width: 700))
        weak var weakOther = other
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), 700 - 400 - 6)
        other = nil
        XCTAssertNil(weakOther)
        XCTAssertEqual(dragged.documentListDragLimit(from: 220), ColumnFloor.documentListWidths.upperBound)
    }
}

/// What a REAL window says about being seen (`NSWindow.floorIsSeen`, the
/// drag stop's "only a window the reader can see limits the drag"), never
/// on a screen. Measured first: a window never ordered in and one ordered
/// out are not visible (`isVisible` false — a bare `isVisible` would get
/// them right too); one ordered in OFF every screen is visible to AppKit yet
/// seen by no one (`occlusionState` without `.visible`), in the same turn —
/// the case a bare `isVisible` takes for seen. Miniaturizing a window
/// animates it into the Dock, so a miniaturized one is a window that
/// reports it.
@MainActor
final class ColumnFloorWindowSeenTests: XCTestCase {

    /// Reports the three states it is given.
    private final class ReportingWindow: NSWindow {
        var reportsVisible = true, reportsMiniaturized = false
        var reportsOcclusion: NSWindow.OcclusionState = .visible
        override var isVisible: Bool { reportsVisible }
        override var isMiniaturized: Bool { reportsMiniaturized }
        override var occlusionState: NSWindow.OcclusionState { reportsOcclusion }
    }

    private func offScreenWindow() -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: -30000, y: -30000, width: 400, height: 300),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        addTeardownBlock { window.orderOut(nil) }
        return window
    }

    func testAWindowNoOneCanSeeIsNotSeen() {
        let window = offScreenWindow()
        XCTAssertFalse(window.floorIsSeen, "never ordered in")
        window.orderBack(nil)
        XCTAssertTrue(window.isVisible, "AppKit: ordered in")
        XCTAssertFalse(window.occlusionState.contains(.visible), "off every screen")
        XCTAssertFalse(window.floorIsSeen, "ordered in off screen: no one sees it")
        window.orderOut(nil)
        XCTAssertFalse(window.floorIsSeen, "ordered out")
    }

    func testOnlyAVisibleUnminimizedUncoveredWindowIsSeen() {
        let window = ReportingWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 300),
                                     styleMask: [.borderless], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        XCTAssertTrue(window.floorIsSeen, "on screen, not minimized, not covered")
        window.reportsMiniaturized = true
        XCTAssertFalse(window.floorIsSeen, "minimized")
        window.reportsMiniaturized = false
        window.reportsOcclusion = []
        XCTAssertFalse(window.floorIsSeen, "fully covered, or on another Space")
        window.reportsOcclusion = .visible
        window.reportsVisible = false
        XCTAssertFalse(window.floorIsSeen, "not ordered in")
    }
}
