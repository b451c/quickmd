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

    /// The set holds its documents WEAKLY and by identity: a refused document
    /// still goes away, and a new object that the allocator puts at the very
    /// address of the dead one is a new document (allowed). A set of
    /// addresses (`ObjectIdentifier`) would refuse it; a strong set would
    /// keep the first one alive. The test insists on finding a reused
    /// address, so it cannot pass without testing that case.
    func testARefusedDocumentCanGoAwayAndANewObjectAtItsAddressIsAllowed() {
        let policy = RecentNotePolicy()
        weak var gone: FakeDocument?
        var address: UnsafeMutableRawPointer?
        autoreleasepool {
            let document = FakeDocument()
            gone = document
            address = Unmanaged.passUnretained(document).toOpaque()
            policy.refuse([document])
            XCTAssertFalse(policy.allowsNote(for: document))
        }
        XCTAssertNil(gone, "the policy must not keep a refused document alive")
        XCTAssertEqual(policy.refusedCount, 0)

        // Keep every miss alive so the allocator moves on; stop at a reuse.
        var misses: [FakeDocument] = []
        var reused: FakeDocument?
        for _ in 0..<100_000 {
            let candidate = FakeDocument()
            if Unmanaged.passUnretained(candidate).toOpaque() == address {
                reused = candidate
                break
            }
            misses.append(candidate)
        }
        guard let reused else {
            return XCTFail("no object was allocated at the freed address (\(misses.count) tried): the case is not tested")
        }
        XCTAssertTrue(policy.allowsNote(for: reused), "a new document at a reused address is an opening")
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
