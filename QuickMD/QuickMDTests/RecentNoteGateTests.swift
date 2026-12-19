import XCTest
import ObjectiveC

/// `RecentNotePolicy` (which documents AppKit may note after a clear) and
/// `ObjCMethodGate` (the runtime replacement that asks it). The gate is
/// tested only on test-only NSObject subclasses defined here, each test with
/// its own class (a replacement lasts for the process); of
/// `NSDocumentController` only the shapes of the two methods the app
/// replaces are read (no instance, nothing replaced). No waits, no clock.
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

    // MARK: - AppKit's methods

    /// The gates replace these two methods of AppKit's document controller
    /// as `- (void)name:(id)sender`; if a macOS changed either, the gate
    /// would not be installed (logged) and the sandboxed build would let
    /// AppKit note files on the system's list, which marks them with
    /// `com.apple.quarantine`. This says so in CI, on every macOS it runs.
    func testTheDocumentControllersRecentListMethodsHaveTheShapeTheGatesReplace() throws {
        for selector in [#selector(NSDocumentController.noteNewRecentDocument(_:)),
                         #selector(NSDocumentController.clearRecentDocuments(_:))] {
            let method = try XCTUnwrap(class_getInstanceMethod(NSDocumentController.self, selector),
                                       "\(NSStringFromSelector(selector)) exists")
            let encoding = String(cString: try XCTUnwrap(method_getTypeEncoding(method)))
            XCTAssertEqual(encoding.filter { !$0.isNumber }, "v@:@", "\(NSStringFromSelector(selector)): \(encoding)")
        }
    }

    // MARK: - The launch gate

    /// Before the store adopts it, a note is held (each document once, in
    /// order) and AppKit's original never runs; adopting drains the held
    /// notes through the store's step first; from then on the step answers.
    func testTheLaunchGateHoldsNotesUntilAdoptedThenTheStepGetsThemInOrder() {
        let gate = LaunchNoteGate()
        XCTAssertTrue(gate.install(#selector(LaunchGateTarget.noteNewRecentDocument(_:)), on: LaunchGateTarget.self))
        let target = LaunchGateTarget()
        let a = FakeDocument()
        let b = FakeDocument()
        target.noteNewRecentDocument(a)
        target.noteNewRecentDocument(b)
        target.noteNewRecentDocument(a)
        target.noteNewRecentDocument(nil)
        XCTAssertEqual(target.received.count, 0, "AppKit's original never runs before the store")
        XCTAssertEqual(gate.heldCount, 2, "each document once")

        var stepped: [AnyObject?] = []
        gate.adopt { stepped.append($0); return false }
        XCTAssertEqual(stepped.count, 2)
        XCTAssertTrue(stepped.first! === a && stepped.last! === b, "in the order they came")
        XCTAssertEqual(gate.heldCount, 0)
        target.noteNewRecentDocument(b)
        XCTAssertEqual(stepped.count, 3)
        XCTAssertEqual(target.received.count, 0, "the sandboxed step never lets the original run")

        // A step that allows (no such step in the app): the original runs.
        gate.adopt { _ in true }
        target.noteNewRecentDocument(a)
        XCTAssertEqual(target.received.count, 1)
    }

    /// Installed from `QuickMDApp.init` in the sandboxed build only: the
    /// unsandboxed build keeps AppKit's method untouched (1.18.0's timing).
    func testTheLaunchGateIsInstalledInTheSandboxedBuildOnly() throws {
        let selector = #selector(LaunchGateTargetUnsandboxed.noteNewRecentDocument(_:))
        let unsandboxedGate = LaunchNoteGate()
        let before = method_getImplementation(try XCTUnwrap(class_getInstanceMethod(LaunchGateTargetUnsandboxed.self,
                                                                                    selector)))
        XCTAssertFalse(RecentDocumentsStore.installLaunchNoteGate(isSandboxed: false, on: LaunchGateTargetUnsandboxed.self,
                                                                  gate: unsandboxedGate))
        let after = method_getImplementation(try XCTUnwrap(class_getInstanceMethod(LaunchGateTargetUnsandboxed.self,
                                                                                   selector)))
        XCTAssertEqual(before, after, "nothing replaced")
        let unsandboxed = LaunchGateTargetUnsandboxed()
        unsandboxed.noteNewRecentDocument(FakeDocument())
        XCTAssertEqual(unsandboxed.received.count, 1)
        XCTAssertEqual(unsandboxedGate.heldCount, 0)

        let sandboxedGate = LaunchNoteGate()
        XCTAssertTrue(RecentDocumentsStore.installLaunchNoteGate(isSandboxed: true, on: LaunchGateTargetSandboxed.self,
                                                                 gate: sandboxedGate))
        let sandboxed = LaunchGateTargetSandboxed()
        sandboxed.noteNewRecentDocument(FakeDocument())
        XCTAssertEqual(sandboxed.received.count, 0)
        XCTAssertEqual(sandboxedGate.heldCount, 1)
    }

    /// The unsandboxed build's `App.init` evaluates nothing of the launch
    /// gate: the class and the gate are autoclosures, asked only after the
    /// build check (a default argument evaluated by the caller would make
    /// the shared gate and load `NSDocumentController`'s class at
    /// `App.init`, unlike 1.18.0). `App.init` itself calls it only inside
    /// `if SandboxAccessManager.isSandboxed` (not compiled in this target).
    func testTheUnsandboxedCallEvaluatesNeitherTheClassNorTheGate() {
        var classesAsked = 0
        var gatesAsked = 0
        func cls() -> AnyClass { classesAsked += 1; return LaunchGateTargetUnsandboxed.self }
        func gate() -> LaunchNoteGate { gatesAsked += 1; return LaunchNoteGate() }
        XCTAssertFalse(RecentDocumentsStore.installLaunchNoteGate(isSandboxed: false, on: cls(), gate: gate()))
        XCTAssertEqual(classesAsked, 0, "the class is not asked")
        XCTAssertEqual(gatesAsked, 0, "no gate is made")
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

/// AppKit's note method by name (`noteNewRecentDocument:`), on classes of
/// their own.
private class LaunchGateTarget: NSObject {
    var received: [AnyObject?] = []
    @objc dynamic func noteNewRecentDocument(_ document: AnyObject?) { received.append(document) }
}

private class LaunchGateTargetUnsandboxed: NSObject {
    var received: [AnyObject?] = []
    @objc dynamic func noteNewRecentDocument(_ document: AnyObject?) { received.append(document) }
}

private class LaunchGateTargetSandboxed: NSObject {
    var received: [AnyObject?] = []
    @objc dynamic func noteNewRecentDocument(_ document: AnyObject?) { received.append(document) }
}
