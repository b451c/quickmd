//
//  ColumnFloorTests.swift
//  QuickMDTests
//
//  The document column's floor (T5i): the window's minimum for the sidebars
//  shown, never more than the window has, and the tab rule.
//

import AppKit
import XCTest

final class ColumnFloorTests: XCTestCase {
    private func room(_ width: CGFloat, visible: Bool = true, changingFullScreen: Bool = false) -> ColumnFloor.Room {
        ColumnFloor.Room(contentWidth: width, isVisibleTab: visible, isChangingFullScreen: changingFullScreen)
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
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 626, height: 400),
                              styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let room = ColumnFloor.Room(window, isChangingFullScreen: false)
        XCTAssertEqual(room, self.room(626))
    }
}
