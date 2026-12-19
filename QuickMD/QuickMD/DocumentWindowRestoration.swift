import AppKit
import ObjectiveC
import os

private let restorationLog = Logger(subsystem: "pl.falami.studio.QuickMD", category: "WindowRestoration")

// MARK: - Window restoration without a read-write bookmark (sandboxed build, 1.18.1)

/// Document windows come back at the next launch (the system keeps windows,
/// a restart with "reopen windows", a relaunch after a crash) in the
/// SANDBOXED build without macOS marking their files with
/// `com.apple.quarantine`.
///
/// Why (measured 2026-12-19, macOS 27.2.1, a sandboxed copy; record: the
/// 1.18.1 spec): AppKit's window restoration put the mark on every open
/// document's file about 20 s after the open, whether the system keeps
/// windows or not (the state is saved for a relaunch after a crash too). The
/// document writes its file into the window's restorable state: AppKit calls
/// `-[NSDocument encodeRestorableStateWithCoder:]` (which writes no object)
/// and then, separately, `-[NSDocument encodeRestorableStateWithCoder:backgroundQueue:]`,
/// which encodes the file URL under `NSSandboxExtendingURL1`; AppKit's
/// restorable-state archiver turns that URL into a READ-WRITE security-scoped
/// bookmark (`-[NSPersistentUIArchiver archiver:willEncodeObject:]`, bookmark
/// options `.withSecurityScope` alone), and such a bookmark is what marks a
/// file (`ReadOnlyBookmark`). With that one method kept from running, nothing
/// marked the files, and nothing came back either: AppKit's own restoration
/// needs that URL.
///
/// So in the sandboxed build (nothing here runs in the unsandboxed one, which
/// stays exactly as 1.18.0):
/// - that method of `NSDocument` is replaced (`RestorableStateGate`, public
///   runtime API: SwiftUI owns the document class, so no subclass of ours is
///   possible). Documented as overridable (`NSDocument (NSRestorableState)`
///   in `NSWindowRestoration.h`; "the receiver may enqueue asynchronous work
///   that will encode additional restorable state using the provided serial
///   background NSOperationQueue"). The header also asks an override to call
///   through to super; this one deliberately never calls AppKit's
///   implementation, because that is what writes the URL (above). It
///   encodes the document's READ-ONLY bookmark, made on that queue (it
///   touches the file system), as plain `Data`
///   (`DocumentRestorationState`). Never a URL: the archiver would make a
///   read-write bookmark of any URL it is given. What else AppKit's version
///   wrote (type, versions, autosave, its own reopen record) a viewer does
///   not need to come back.
/// - each document window gets OUR restoration class
///   (`DocumentWindowRestorer`, set where the window attaches:
///   `WindowConfigurator`), as `-[NSWindowController setDocument:]` gives it
///   AppKit's. At the next launch AppKit hands it each window's state; it
///   resolves the bookmark, starts access, reopens the document without
///   showing it and asks the document for its window — what AppKit's own
///   `+[NSDocumentController restoreWindowWithIdentifier:state:completionHandler:]`
///   does (`NSWindowRestoration.h`, `NSDocumentController.h`: it calls
///   `reopenDocumentForURL:withContentsOfURL:display:completionHandler:`, then
///   `restoreDocumentWindowWithIdentifier:state:completionHandler:`). Frames,
///   tab groups, their order, the selected tab, minimised windows, full
///   screen and the views' own state (`TabAwareView`'s width owed to side by
///   side) stay AppKit's: it gets the window back and restores the rest.
/// - the access started for a restored document is stopped when that
///   document's window closes (`RestoredDocumentAccess`, from the one close
///   point `DocumentWindowClosing`), or at once when the reopen fails or the
///   document was already open (its own access serves it).
enum DocumentWindowRestoration {
    /// Installs the replacement of the document's restorable state, once per
    /// process, in the sandboxed build only. Before the first document window
    /// exists (`QuickMDApp.init`): it touches `NSDocument`'s class, never the
    /// shared document controller. The app passes no argument: the default
    /// is the build's one switch (pinned both ways by a test, as `adopt`'s).
    static func install(isSandboxed: Bool = SandboxAccessManager.isSandboxed) {
        guard isSandboxed else { return }
        RestorableStateGate.isActive = { true }
        // Cold path, once per process: Release logs it too.
        if !RestorableStateGate.install() {
            restorationLog.error("Window restoration not changed: -[NSDocument encodeRestorableStateWithCoder:backgroundQueue:] not found or of another shape; restored windows keep AppKit's own bookmark")
        }
    }

    /// The restoration class a document window gets in this build: ours in
    /// the sandboxed build, nil (leave AppKit's) in the unsandboxed one.
    static func restorationClass(isSandboxed: Bool) -> NSWindowRestoration.Type? {
        isSandboxed ? DocumentWindowRestorer.self : nil
    }

    /// Gives a document window our restoration class (sandboxed build), so
    /// that its state comes back through `DocumentWindowRestorer`. Called
    /// when the window attaches (`WindowConfigurator`), after AppKit set its
    /// own class (`setDocument:`) and before AppKit first saves the window's
    /// state, about 15 s after the open (measured: a class set after the
    /// window appeared is the one AppKit restores the window with). A window
    /// restored with AppKit's class (its state saved by 1.18.0) gets ours
    /// here too, so its next save is ours.
    static func adopt(_ window: NSWindow, isSandboxed: Bool = SandboxAccessManager.isSandboxed) {
        guard let cls = restorationClass(isSandboxed: isSandboxed) else { return }
        window.restorationClass = cls
    }

    /// What a restore needs from AppKit and the file system; the tests' seam.
    /// `Document` and `Window` are `NSDocument` and `NSWindow` in the app.
    struct Environment<Document: AnyObject, Window> {
        /// The file a bookmark points to now (it follows a moved file); nil
        /// when it does not resolve (the file was deleted, the volume is gone).
        var resolve: (Data) -> URL?
        /// `reopenDocumentForURL:withContentsOfURL:display:NO completionHandler:`
        /// (document or nil, whether it was already open, error).
        var reopen: (URL, @escaping (Document?, Bool, Error?) -> Void) -> Void
        /// `-[NSDocument restoreDocumentWindowWithIdentifier:state:completionHandler:]`.
        var restoreWindow: (Document, @escaping (Window?, Error?) -> Void) -> Void
        /// Closes a document that was reopened but gave no window.
        var close: (Document) -> Void
        /// Where the bookmark is resolved (it touches the file system).
        var offMain: (@escaping () -> Void) -> Void
        /// Back on the main thread (AppKit's document calls).
        var onMain: (@escaping () -> Void) -> Void
    }

    /// Restores one document window from our read-only `bookmark`. A
    /// bookmark that does not resolve, a document that does not open or
    /// gives no window: that window is not restored (`completion(nil, …)`),
    /// and every other window is restored as usual (AppKit asks for each
    /// window separately). Access started here is either held for the
    /// document (`RestoredDocumentAccess.hold`) or stopped before
    /// `completion` runs: never left behind.
    static func restore<Document: AnyObject, Window>(
        bookmark: Data,
        access: RestoredDocumentAccess,
        environment env: Environment<Document, Window>,
        completion: @escaping (Window?, Error?) -> Void
    ) {
        env.offMain {
            let url = env.resolve(bookmark)
            env.onMain {
                guard let url else {
                    completion(nil, nil)
                    return
                }
                let started = access.start(url)
                env.reopen(url) { document, wasAlreadyOpen, error in
                    guard let document else {
                        if started { access.stop(url) }
                        completion(nil, error)
                        return
                    }
                    if started {
                        // Already open (the same launch opened the file):
                        // the access it was opened with serves it.
                        if wasAlreadyOpen { access.stop(url) } else { access.hold(url, for: document) }
                    }
                    env.restoreWindow(document) { window, error in
                        if window == nil, !wasAlreadyOpen {
                            env.close(document)
                            access.documentClosed(document)
                        }
                        completion(window, error)
                    }
                }
            }
        }
    }
}

// MARK: - What a document window's restorable state carries

/// The part of a document window's restorable state that is ours: the
/// document's read-only bookmark, as `Data`. Nothing else, and never a URL
/// (see `DocumentWindowRestoration`). Next to `TabAwareView`'s own value
/// (`WindowSizeMemory.widthToGiveBackKey`) in the same state.
enum DocumentRestorationState {
    static let bookmarkKey = "QuickMD.restoration.readOnlyBookmark"

    /// Writes `bookmark`; nothing when there is none (the bookmark could not
    /// be made: that window will not come back).
    static func encode(_ bookmark: Data?, into coder: NSCoder) {
        guard let bookmark else { return }
        coder.encode(bookmark as NSData, forKey: bookmarkKey)
    }

    /// The bookmark a window's state carries, if it was written by us.
    static func bookmark(in coder: NSCoder) -> Data? {
        guard coder.containsValue(forKey: bookmarkKey) else { return nil }
        return coder.decodeObject(of: NSData.self, forKey: bookmarkKey) as Data?
    }

    /// The document's part of its window's state, written on AppKit's
    /// background queue (`queue`; at once without one): the bookmark
    /// `makeBookmark` makes of its file. A document without a file writes
    /// nothing. No default maker: the one caller that ships
    /// (`RestorableStateGate`) names `ReadOnlyBookmark.make` itself, where a
    /// reader of the gate sees it, and a test pins that the state it writes
    /// is the read-only bookmark (a read-write one restores the same and
    /// marks every file).
    static func encode(fileURL: URL?, into coder: NSCoder, queue: OperationQueue?,
                       makeBookmark: @escaping (URL) throws -> Data) {
        guard let fileURL else { return }
        let work = { encode(try? makeBookmark(fileURL), into: coder) }
        if let queue { queue.addOperation(work) } else { work() }
    }
}

// MARK: - The replaced method

/// Replaces `-[NSDocument encodeRestorableStateWithCoder:backgroundQueue:]`
/// once, with public runtime API (as `ObjCMethodGate` does for the recent
/// list): while `isActive` answers true, the document's part of its window's
/// state is ours (`DocumentRestorationState`) and AppKit's implementation
/// does not run; otherwise AppKit's runs, unchanged. The plain
/// `encodeRestorableStateWithCoder:` stays AppKit's: in the sandboxed app on
/// macOS 27.2.1 it writes no object (measured), so the URL is written only by
/// the replaced variant. Its test (`testAppKitsPlainVariantWritesNothing`)
/// proves less: it runs UNSANDBOXED, where AppKit writes no sandbox URL in
/// either variant, so it shows only that the plain variant writes nothing
/// outside the sandbox on the macOS the tests run on. A sandboxed macOS 13 to
/// 26 was not measured: if its plain variant wrote the URL, the files would
/// be marked as by 1.18.0, and the windows would still come back through our
/// bookmark.
enum RestorableStateGate {
    private typealias Original = @convention(c) (AnyObject, Selector, AnyObject?, AnyObject?) -> Void
    private typealias Replacement = @convention(block) (AnyObject, AnyObject?, AnyObject?) -> Void

    static let selector = NSSelectorFromString("encodeRestorableStateWithCoder:backgroundQueue:")

    /// Read at every call. `{ true }` in the sandboxed build
    /// (`DocumentWindowRestoration.install`); the tests switch it.
    static var isActive: () -> Bool = { false }

    private static let lock = NSLock()
    private static var installed = false

    /// Replaces the method on `NSDocument` (SwiftUI's document class does not
    /// override it; a subclass that does and calls super reaches this one).
    /// True when the replacement is in place, now or from an earlier call;
    /// false, and nothing changed, when `NSDocument` lacks the method or it
    /// is not `- (void)name:(id)coder name:(id)queue`.
    @discardableResult
    static func install() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard !installed else { return true }
        guard let method = class_getInstanceMethod(NSDocument.self, selector),
              hasShape(method) else { return false }
        let original = unsafeBitCast(method_getImplementation(method), to: Original.self)
        let replacement: Replacement = { document, coder, queue in
            guard isActive(), let coder = coder as? NSCoder else {
                original(document, selector, coder, queue)
                return
            }
            // READ-ONLY: a read-write bookmark is what marks the file
            // (`ReadOnlyBookmark`; pinned by
            // `testTheGateWritesTheReadOnlyBookmarkNeverAReadWriteOne`).
            DocumentRestorationState.encode(fileURL: (document as? NSDocument)?.fileURL, into: coder,
                                            queue: queue as? OperationQueue, makeBookmark: ReadOnlyBookmark.make)
        }
        // As an Objective-C block object (see `ObjCMethodGate.install`).
        method_setImplementation(method, imp_implementationWithBlock(unsafeBitCast(replacement, to: AnyObject.self)))
        installed = true
        return true
    }

    /// `v@:@@` once the frame offsets are taken out (`v32@0:8@16@24`).
    private static func hasShape(_ method: Method) -> Bool {
        guard let encoding = method_getTypeEncoding(method) else { return false }
        return String(cString: encoding).filter { !$0.isNumber } == "v@:@@"
    }
}

// MARK: - Our restoration class

/// The restoration class of document windows in the sandboxed build
/// (`DocumentWindowRestoration.adopt`). Its Objective-C name is fixed: AppKit
/// stores it in the saved state and looks it up by name at the next launch.
@objc(QMDDocumentWindowRestorer)
final class DocumentWindowRestorer: NSObject, NSWindowRestoration {
    /// AppKit's own restoration class for document windows: the shared
    /// document controller's class (SwiftUI's `PlatformDocumentController`,
    /// which overrides none of it), the one AppKit itself would have called
    /// for a window it gave that controller's class. Read at every call; the
    /// tests switch it.
    static var appKitsRestoration: () -> NSWindowRestoration.Type = { type(of: NSDocumentController.shared) }

    /// AppKit passes the window's identifier (nil for SwiftUI's document
    /// windows; "" here) and the window's combined state (window, window
    /// controller, document). A state without our bookmark (it could not be
    /// made, or an AppKit that wrote the document's state elsewhere) goes to
    /// AppKit's own restoration, as in 1.18.0; it restores what AppKit wrote,
    /// if anything. (A state saved by 1.18.0 names AppKit's class and never
    /// reaches this one.)
    static func restoreWindow(withIdentifier identifier: NSUserInterfaceItemIdentifier, state: NSCoder,
                              completionHandler: @escaping (NSWindow?, Error?) -> Void) {
        guard let bookmark = DocumentRestorationState.bookmark(in: state) else {
            appKitsRestoration().restoreWindow(withIdentifier: identifier, state: state,
                                               completionHandler: completionHandler)
            return
        }
        DocumentWindowRestoration.restore(bookmark: bookmark, access: .shared,
                                          environment: .appKit(identifier: identifier, state: state),
                                          completion: completionHandler)
    }
}

extension DocumentWindowRestoration.Environment where Document == NSDocument, Window == NSWindow {
    static func appKit(identifier: NSUserInterfaceItemIdentifier, state: NSCoder) -> Self {
        Self(
            resolve: { try? ReadOnlyBookmark.resolve($0).url },
            reopen: { url, done in
                NSDocumentController.shared.reopenDocument(for: url, withContentsOf: url, display: false,
                                                           completionHandler: done)
            },
            restoreWindow: { document, done in
                document.restoreWindow(withIdentifier: identifier, state: state, completionHandler: done)
            },
            close: { $0.close() },
            offMain: { DispatchQueue.global(qos: .userInitiated).async(execute: $0) },
            onMain: { DispatchQueue.main.async(execute: $0) }
        )
    }
}

// MARK: - Access to restored documents, balanced

/// The access started for documents restored through their read-only
/// bookmark: each `start` is matched by exactly one `stop` — at once when the
/// document did not open or was already open, otherwise when that document's
/// window closes (`documentClosed`, from `DocumentWindowClosing`), never
/// while it is open. A document is held weakly (one document per file:
/// AppKit never opens a file twice); an entry whose document went away
/// without a close is stopped at the next close of any document window.
/// Main thread in the app; a lock keeps it consistent anyway.
final class RestoredDocumentAccess: @unchecked Sendable {
    struct Environment {
        var start: (URL) -> Bool
        var stop: (URL) -> Void
    }

    static let shared = RestoredDocumentAccess(environment: Environment(
        start: { $0.startAccessingSecurityScopedResource() },
        stop: { $0.stopAccessingSecurityScopedResource() }))

    private struct Entry {
        weak var document: AnyObject?
        let url: URL
    }

    private let environment: Environment
    private let lock = NSLock()
    private var entries: [Entry] = []

    init(environment: Environment) {
        self.environment = environment
    }

    /// Starts access to `url`; false when there is nothing to balance (no
    /// security scope, or the system refused).
    func start(_ url: URL) -> Bool {
        environment.start(url)
    }

    /// Stops access started with `start` that is not held for a document.
    func stop(_ url: URL) {
        environment.stop(url)
    }

    /// Keeps the access started for `url` until `document`'s window closes.
    func hold(_ url: URL, for document: AnyObject) {
        lock.lock()
        defer { lock.unlock() }
        entries.append(Entry(document: document, url: url))
    }

    /// A document window closed: the access held for its document is
    /// stopped, and so is any held for a document that went away. nil (the
    /// document already gone, or a window without one) stops only the latter.
    func documentClosed(_ document: AnyObject?) {
        lock.lock()
        var released: [URL] = []
        entries.removeAll { entry in
            guard entry.document == nil || (document != nil && entry.document === document) else { return false }
            released.append(entry.url)
            return true
        }
        lock.unlock()
        released.forEach(environment.stop)
    }

    /// Accesses held now (tests).
    var heldCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return entries.count
    }
}
