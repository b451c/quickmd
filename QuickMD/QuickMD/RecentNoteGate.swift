import Foundation
import ObjectiveC

/// Which documents AppKit may put on the system's recent list (File ▸ Open
/// Recent, the seed of the Documents sidebar at the next launch).
///
/// Why: AppKit notes a document by itself, through
/// `-[NSDocumentController noteNewRecentDocument:]`, when it is OPENED
/// (`addDocument:`, restored windows too) and again when it CLOSES
/// (`removeDocument:` inside `-[NSDocument close]`: a tab closed, and every
/// open document while the app quits; measured on macOS 27 with stacks). So
/// after Clear Menu / "Clear list" every document that was still open came
/// back on the system list the moment it closed, and the sidebar showed it
/// again after a relaunch.
///
/// The rule (owner, D17): after a clear a document is listed because it was
/// opened AFTER the clear, never because it was merely still open and then
/// closed. `refuse` takes the documents open at a clear; a note for one of
/// them is refused for as long as that instance lives — its close, a rename,
/// anything AppKit notes for it. A NEW instance of the same file (closed and
/// opened again, a restored window at the next launch) is an opening and is
/// noted.
///
/// Identity, held weakly: never the URL (a document renamed while open is
/// still the same document), never a strong reference (a refused document
/// must be able to go away), never an address (`ObjectIdentifier`) that can
/// outlive its object and match a new one at the same address. A weak
/// reference is zeroed when its object is deallocated, so a dead entry
/// matches nothing.
///
/// Thread-safe (a lock): AppKit calls the gate on the main thread today, but
/// the gate's block must not rely on it. Nothing is persisted.
final class RecentNotePolicy: @unchecked Sendable {
    private struct WeakEntry {
        weak var object: AnyObject?
    }

    private let lock = NSLock()
    private var refused: [WeakEntry] = []

    /// Refuses every later note for each of `documents` (added to the ones
    /// refused before). Dead entries are dropped here, so the list holds at
    /// most the documents alive at the last clear plus the ones added since.
    func refuse(_ documents: [AnyObject]) {
        lock.lock()
        defer { lock.unlock() }
        refused.removeAll { $0.object == nil }
        for document in documents where !refused.contains(where: { $0.object === document }) {
            refused.append(WeakEntry(object: document))
        }
    }

    /// False for a document refused while it is alive; true for anything
    /// else (nil included: nothing to judge, AppKit's behaviour stands).
    func allowsNote(for document: AnyObject?) -> Bool {
        guard let document else { return true }
        lock.lock()
        defer { lock.unlock() }
        return !refused.contains { $0.object === document }
    }

    /// Refused documents still alive (tests).
    var refusedCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return refused.filter { $0.object != nil }.count
    }
}

/// Puts a yes / no question in front of one Objective-C method of the shape
/// `- (void)name:(id)argument`, without subclassing: the method's
/// implementation is replaced at runtime by a block that asks `allows` and
/// calls the ORIGINAL implementation only when it answers yes.
///
/// Used for exactly one method, `-[NSDocumentController
/// noteNewRecentDocument:]` — AppKit's documented customisation point for
/// keeping documents off the recent list ("subclasses might override this
/// method"). SwiftUI creates the shared controller (its own subclass), so a
/// subclass of ours is not possible. Public runtime API only (App Store).
/// Nothing else of AppKit is replaced; `noteNewRecentDocumentURL:` (our own
/// registrations, the Open Recent repair) stays untouched.
enum ObjCMethodGate {
    private typealias Original = @convention(c) (AnyObject, Selector, AnyObject?) -> Void
    private typealias Replacement = @convention(block) (AnyObject, AnyObject?) -> Void

    private static let lock = NSLock()
    /// Methods already replaced, by their runtime `Method` pointer: a second
    /// install finds its method here and replaces nothing.
    private static var installed: Set<OpaquePointer> = []

    /// Replaces `selector` in whichever class of `cls`'s chain implements it
    /// (for the document controller that is `NSDocumentController` itself:
    /// SwiftUI's subclass does not override it), so it covers every instance
    /// of that class and of its subclasses that do not override it.
    ///
    /// Returns true when the gate is in place, now or from an earlier call
    /// (that call's `allows` stays: the method is replaced once). False, and
    /// nothing changed, when no class in the chain implements `selector` or
    /// its shape is not `- (void)name:(id)argument`.
    @discardableResult
    static func install(_ selector: Selector, on cls: AnyClass,
                        allows: @escaping (AnyObject?) -> Bool) -> Bool {
        guard let method = class_getInstanceMethod(cls, selector),
              hasVoidObjectShape(method) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard !installed.contains(method) else { return true }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: Replacement = { receiver, argument in
            if allows(argument) {
                original(receiver, selector, argument)
            }
        }
        // As an Objective-C block object (passing the closure as `Any` would
        // box it in a Swift value the runtime cannot call).
        method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(replacement, to: AnyObject.self)))
        installed.insert(method)
        return true
    }

    /// `v@:@` once the frame offsets are taken out (`v24@0:8@16`).
    private static func hasVoidObjectShape(_ method: Method) -> Bool {
        guard let encoding = method_getTypeEncoding(method) else { return false }
        let shape = String(cString: encoding).filter { !$0.isNumber }
        return shape == "v@:@"
    }
}
