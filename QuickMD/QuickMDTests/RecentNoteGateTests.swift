import XCTest
import ObjectiveC

/// `RecentNotePolicy` (which documents AppKit may note after a clear) and
/// `ObjCMethodGate` (the runtime replacement that asks it). The gate is
/// tested only on test-only NSObject subclasses defined here, each test with
/// its own class (a replacement lasts for the process); nothing here touches
/// `NSDocumentController`. No waits, no clock.
final class RecentNoteGateTests: XCTestCase {

    private final class FakeDocument: NSObject {}

    // MARK: - Policy

    func testARefusedDocumentIsRefusedEveryTimeAndOthersAreAllowed() {
        let policy = RecentNotePolicy()
        let refused = FakeDocument()
        let other = FakeDocument()
        policy.refuse([refused])
        XCTAssertFalse(policy.allowsNote(for: refused))
        XCTAssertFalse(policy.allowsNote(for: refused), "a rename, then the close: every note")
        XCTAssertTrue(policy.allowsNote(for: other))
        XCTAssertTrue(policy.allowsNote(for: nil))
    }

    func testRefusingAgainAddsTheNewOnesAndKeepsOneEntryEach() {
        let policy = RecentNotePolicy()
        let a = FakeDocument()
        let b = FakeDocument()
        policy.refuse([a])
        policy.refuse([a, b])
        XCTAssertEqual(policy.refusedCount, 2)
        XCTAssertFalse(policy.allowsNote(for: a))
        XCTAssertFalse(policy.allowsNote(for: b))
    }

    func testAReleasedDocumentIsAllowedAgainAndTheOthersStayRefused() {
        let policy = RecentNotePolicy()
        let a = FakeDocument()
        let b = FakeDocument()
        policy.refuse([a, b])
        policy.release([a])
        XCTAssertTrue(policy.allowsNote(for: a))
        XCTAssertFalse(policy.allowsNote(for: b))
        XCTAssertEqual(policy.refusedCount, 1)
    }

    /// The set holds its documents WEAKLY and by identity. A refused document
    /// still goes away (a strong set would keep it alive), and its entry then
    /// holds no identity at all: every new object is allowed, whatever its
    /// address, and the dead entry is dropped at the next `refuse`. An
    /// address-keyed set (`ObjectIdentifier`) cannot tell that its document
    /// is gone, so it keeps the entry and fails the last check, whether or
    /// not the allocator happens to reuse the address (no reliance on that).
    func testARefusedDocumentCanGoAwayAndItsEntryNeverMatchesAgain() {
        let policy = RecentNotePolicy()
        weak var gone: FakeDocument?
        autoreleasepool {
            let document = FakeDocument()
            gone = document
            policy.refuse([document])
            XCTAssertFalse(policy.allowsNote(for: document))
        }
        XCTAssertNil(gone, "the policy must not keep a refused document alive")
        XCTAssertEqual(policy.refusedCount, 0)
        let newcomers = (0..<1_000).map { _ in FakeDocument() }
        XCTAssertTrue(newcomers.allSatisfy { policy.allowsNote(for: $0) }, "a new document is an opening")
        policy.refuse([])
        XCTAssertEqual(policy.storedEntryCount, 0, "nothing of the dead document is kept")
    }

    // MARK: - Runtime gate (test-only classes)

    func testTheGatePassesAllowedCallsToTheOriginalAndDropsTheOthers() throws {
        let target = GateTargetA()
        let refused = FakeDocument()
        let allowed = FakeDocument()
        XCTAssertTrue(ObjCMethodGate.install(#selector(GateTargetA.take(_:)),
                                             on: try XCTUnwrap(object_getClass(target))) { $0 !== refused })
        target.take(refused)
        target.take(allowed)
        target.take(nil)
        XCTAssertEqual(target.received.count, 2)
        XCTAssertTrue(target.received.first! === allowed)
        XCTAssertNil(target.received.last!)
    }

    /// The clear gate's shape: a step with side effects that always lets the
    /// original run, and runs BEFORE it (the store's clear policy reads the
    /// open documents, then AppKit empties its list).
    func testTheStepRunsBeforeTheOriginal() throws {
        let target = GateTargetE()
        XCTAssertTrue(ObjCMethodGate.install(#selector(GateTargetE.take(_:)),
                                             on: try XCTUnwrap(object_getClass(target))) { _ in
            target.events.append("before")
            return true
        })
        target.take(nil)
        XCTAssertEqual(target.events, ["before", "original"])
    }

    func testTheGateIsPutOnTheClassThatImplementsTheMethod() throws {
        // Like SwiftUI's controller subclass that does not override the method.
        let sub = GateTargetBSub()
        let base = GateTargetB()
        let refused = FakeDocument()
        XCTAssertTrue(ObjCMethodGate.install(#selector(GateTargetB.take(_:)),
                                             on: try XCTUnwrap(object_getClass(sub))) { $0 !== refused })
        sub.take(refused)
        base.take(refused)
        sub.take(FakeDocument())
        XCTAssertEqual(sub.received.count, 1)
        XCTAssertEqual(base.received.count, 0)
    }

    func testInstallingTwiceReplacesOnce() throws {
        let target = GateTargetC()
        let cls: AnyClass = try XCTUnwrap(object_getClass(target))
        let selector = #selector(GateTargetC.take(_:))
        var firstAsked = 0
        var secondAsked = 0
        XCTAssertTrue(ObjCMethodGate.install(selector, on: cls) { _ in firstAsked += 1; return true })
        let afterFirst = method_getImplementation(try XCTUnwrap(class_getInstanceMethod(cls, selector)))
        XCTAssertTrue(ObjCMethodGate.install(selector, on: cls) { _ in secondAsked += 1; return true })
        let afterSecond = method_getImplementation(try XCTUnwrap(class_getInstanceMethod(cls, selector)))
        XCTAssertEqual(afterFirst, afterSecond)
        target.take(FakeDocument())
        XCTAssertEqual(firstAsked, 1, "asked once per call: not wrapped twice")
        XCTAssertEqual(secondAsked, 0)
        XCTAssertEqual(target.received.count, 1)
    }

    // MARK: - The open funnel observer

    func testTheOpenObserverSeesOnlyAlreadyOpenDocumentsAndChangesNothingElse() throws {
        let target = GateTargetOpen()
        let document = NSObject()
        target.open["/a"] = document
        var observed: [AnyObject] = []
        XCTAssertTrue(ObjCMethodGate.installAlreadyOpenObserver(#selector(GateTargetOpen.openThing(_:display:completionHandler:)),
                                                                on: try XCTUnwrap(object_getClass(target))) { observed.append($0) })
        var completions: [(AnyObject?, Bool)] = []
        target.openThing(NSURL(fileURLWithPath: "/a"), display: true) { document, wasAlreadyOpen, _ in completions.append((document, wasAlreadyOpen)) }
        target.openThing(NSURL(fileURLWithPath: "/new"), display: false) { document, wasAlreadyOpen, _ in completions.append((document, wasAlreadyOpen)) }
        XCTAssertEqual(target.calls.map(\.0), ["/a", "/new"], "the original ran for both, once each")
        XCTAssertEqual(target.calls.map(\.1), [true, false], "with the caller's flag")
        XCTAssertEqual(completions.count, 2, "the caller's completion ran once each")
        XCTAssertTrue(completions[0].0 === document)
        XCTAssertEqual(completions.map(\.1), [true, false], "with the original's values")
        XCTAssertEqual(observed.count, 1)
        XCTAssertTrue(observed.first === document, "only the already open one")
    }

    func testTheOpenObserverIsInstalledOnce() throws {
        let target = GateTargetOpenTwice()
        target.open["/a"] = NSObject()
        let cls: AnyClass = try XCTUnwrap(object_getClass(target))
        let selector = #selector(GateTargetOpenTwice.openThing(_:display:completionHandler:))
        var first = 0
        var second = 0
        XCTAssertTrue(ObjCMethodGate.installAlreadyOpenObserver(selector, on: cls) { _ in first += 1 })
        XCTAssertTrue(ObjCMethodGate.installAlreadyOpenObserver(selector, on: cls) { _ in second += 1 })
        target.openThing(NSURL(fileURLWithPath: "/a"), display: true) { _, _, _ in }
        XCTAssertEqual(first, 1, "not wrapped twice")
        XCTAssertEqual(second, 0)
        XCTAssertEqual(target.calls.count, 1)
    }

    func testTheOpenObserverRefusesAnotherShape() throws {
        let target = GateTargetD()
        let cls: AnyClass = try XCTUnwrap(object_getClass(target))
        XCTAssertFalse(ObjCMethodGate.installAlreadyOpenObserver(#selector(GateTargetD.count(_:)), on: cls) { _ in })
        XCTAssertFalse(ObjCMethodGate.installAlreadyOpenObserver(NSSelectorFromString("noSuchMethod:display:completionHandler:"), on: cls) { _ in })
        XCTAssertEqual(target.count(3), 3)
    }

    func testAMissingMethodOrAnotherShapeIsReportedAndChangesNothing() throws {
        let target = GateTargetD()
        let cls: AnyClass = try XCTUnwrap(object_getClass(target))
        XCTAssertFalse(ObjCMethodGate.install(NSSelectorFromString("noSuchMethod:"), on: cls) { _ in false })
        let countSelector = #selector(GateTargetD.count(_:))
        let before = method_getImplementation(try XCTUnwrap(class_getInstanceMethod(cls, countSelector)))
        XCTAssertFalse(ObjCMethodGate.install(countSelector, on: cls) { _ in false })
        let after = method_getImplementation(try XCTUnwrap(class_getInstanceMethod(cls, countSelector)))
        XCTAssertEqual(before, after)
        XCTAssertEqual(target.count(7), 7)
    }
}

// One class per test: a replaced implementation stays for the process.

/// The open funnel's shape (`openDocumentWithContentsOfURL:display:completionHandler:`):
/// reports `alreadyOpen` for the URLs in `open`, through its completion.
/// Two classes with their OWN method each (a subclass would share it).
private class GateTargetOpen: NSObject {
    var open: [String: NSObject] = [:]
    var calls: [(String, Bool)] = []
    @objc dynamic func openThing(_ url: NSURL, display: Bool,
                                 completionHandler: @escaping (AnyObject?, Bool, Error?) -> Void) {
        openForTesting(url, display, open, &calls, completionHandler)
    }
}

private class GateTargetOpenTwice: NSObject {
    var open: [String: NSObject] = [:]
    var calls: [(String, Bool)] = []
    @objc dynamic func openThing(_ url: NSURL, display: Bool,
                                 completionHandler: @escaping (AnyObject?, Bool, Error?) -> Void) {
        openForTesting(url, display, open, &calls, completionHandler)
    }
}

private func openForTesting(_ url: NSURL, _ display: Bool, _ open: [String: NSObject], _ calls: inout [(String, Bool)],
                            _ completionHandler: (AnyObject?, Bool, Error?) -> Void) {
    let path = url.path ?? ""
    calls.append((path, display))
    if let document = open[path] {
        completionHandler(document, true, nil)
    } else {
        completionHandler(NSObject(), false, nil)
    }
}

private class GateTargetA: NSObject {
    var received: [AnyObject?] = []
    @objc dynamic func take(_ thing: AnyObject?) { received.append(thing) }
}

private class GateTargetB: NSObject {
    var received: [AnyObject?] = []
    @objc dynamic func take(_ thing: AnyObject?) { received.append(thing) }
}

private final class GateTargetBSub: GateTargetB {}

private class GateTargetC: NSObject {
    var received: [AnyObject?] = []
    @objc dynamic func take(_ thing: AnyObject?) { received.append(thing) }
}

private class GateTargetE: NSObject {
    var events: [String] = []
    @objc dynamic func take(_ thing: AnyObject?) { events.append("original") }
}

private class GateTargetD: NSObject {
    /// Another shape (returns a value, takes an integer): never replaced.
    @objc dynamic func count(_ value: Int) -> Int { value }
}
