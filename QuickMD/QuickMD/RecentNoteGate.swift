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
/// noted. So is an explicit open through our own code of the same, still
/// open instance (`release`, from `RecentDocumentsStore.noteOpenedAgain`):
/// AppKit only selects its tab and notes nothing. The same open from Finder
/// or `open` cannot be seen by us (no call reaches our code): that document
/// stays off until it is closed and opened again (a recorded limit).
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

    /// Lets these documents be noted again: the reader opened one of them
    /// explicitly (an open of an already-open document creates no new
    /// instance, so it would stay refused otherwise).
    func release(_ documents: [AnyObject]) {
        lock.lock()
        defer { lock.unlock() }
        refused.removeAll { entry in
            guard let object = entry.object else { return true }
            return documents.contains { $0 === object }
        }
    }

    /// False for a document refused while it is alive; true for anything
    /// else (nil included: nothing to judge, AppKit's behaviour stands).
    /// Before any refusal this is a lock and an empty scan, so the gate is a
    /// pass-through for readers who never clear.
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

    /// Entries stored, alive or not (tests: an entry whose document went
    /// away is dropped at the next `refuse`, so nothing of it can match).
    var storedEntryCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return refused.count
    }
}

/// Puts a step in front of one Objective-C method of the shape
/// `- (void)name:(id)argument`, without subclassing: the method's
/// implementation is replaced at runtime by a block that calls `before` with
/// the argument and calls the ORIGINAL implementation only when it answers
/// true.
///
/// Used for exactly two methods of `NSDocumentController`, AppKit's funnels
/// for the recent list (`RecentDocumentsStore.Environment.appKit`):
/// - `noteNewRecentDocument:`, the documented customisation point for keeping
///   documents off the list ("subclasses might override this method"): every
///   note AppKit makes by itself (open, close, quit, restore) — `before` asks
///   `RecentNotePolicy`;
/// - `clearRecentDocuments:`, every clear of the system list, AppKit's own
///   Clear Menu included (macOS 13 to 26, where the system's Open Recent is
///   healthy and never reaches our code) — `before` runs the store's clear
///   and answers true.
///
/// SwiftUI creates the shared controller (its own subclass), so a subclass of
/// ours is not possible. Public runtime API only (App Store). Nothing else of
/// AppKit is replaced; `noteNewRecentDocumentURL:` (our own registrations,
/// the Open Recent repair) stays untouched.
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
    /// (that call's `before` stays: the method is replaced once). False, and
    /// nothing changed, when no class in the chain implements `selector` or
    /// its shape is not `- (void)name:(id)argument`.
    @discardableResult
    static func install(_ selector: Selector, on cls: AnyClass,
                        before: @escaping (AnyObject?) -> Bool) -> Bool {
        guard let method = class_getInstanceMethod(cls, selector),
              hasVoidObjectShape(method) else { return false }
        lock.lock()
        defer { lock.unlock() }
        guard !installed.contains(method) else { return true }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: Replacement = { receiver, argument in
            if before(argument) {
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
