import SwiftUI
import AppKit

// MARK: - Window Configurator

/// Bridges into AppKit to configure the host NSWindow once it's available.
///
/// Tabbing itself is AppKit's: by default (`WindowTabbing.preferTabsAlways()`
/// at launch) every new document window joins the frontmost one as a tab while
/// AppKit orders it in, in full screen and Split View too; with Settings ▸
/// "Open documents in separate windows" on, AppKit tabs nothing on its own
/// (`WindowTabbing.applyWindowPreferenceAtLaunch`). SwiftUI already gives all
/// DocumentGroup windows one shared `tabbingIdentifier`, so it must be left as
/// is. This callback can't do the tabbing: it fires while AppKit orders the
/// window in or after (on macOS 26 only after the window is on screen and, in
/// full screen, already in a Space of its own). For the same reason it never
/// sets the window's `tabbingMode` (see the levers on `WindowTabbing`).
struct WindowConfigurator: NSViewRepresentable {
    let configure: (NSWindow) -> Void
    /// Called once the window has its first size (`sizeOnAttach`).
    var sized: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = TabAwareView()
        view.onWindowAttached = { window in
            // Sandboxed build: the window comes back through our restoration
            // class, from a read-only bookmark (`DocumentWindowRestoration`).
            DocumentWindowRestoration.adopt(window)
            configure(window)
            WindowTabbing.registerDocumentWindow(window)
            Self.joinAndSize(window, sized: sized)
            WindowSizeMemory.track(window)
        }
        return view
    }

    /// The window's tab group first (`WindowTabbing.joinExistingTabs`), then
    /// its first size (`sizeOnAttach`).
    ///
    /// The attach can come INSIDE AppKit's order-in (`makeKeyAndOrderFront`),
    /// before AppKit's own tabbing step: SwiftUI moves the content in during
    /// the order-in when the new window's size differs from its group's —
    /// once the reader has resized the window, for every later document
    /// (measured on macOS 27.2). A window merged by hand there was added a
    /// second time by AppKit right after, at the end of the group, and
    /// AppKit's tab bar kept the labels of the first add: tabs whose titles
    /// and documents were swapped (issue #74). So while AppKit tabs new
    /// windows itself (`WindowTabbing.appKitTabs`), a window that is not a
    /// tab yet is judged on the next turn of the main queue, when the
    /// order-in is over: a tab by then is AppKit's, and only a window AppKit
    /// left alone is merged by hand. In a process where AppKit does not tab
    /// (launched with separate windows, then switched off) nothing else will
    /// add the window: it is merged at once, as before.
    ///
    /// The hosts are tried front to back (`WindowTabbing.frontToBack`), so a
    /// new document joins the FRONT window's tabs, as AppKit's own tabbing
    /// does. In registry (pointer) order it joined whichever window came
    /// first — with separate windows switched off while two were open,
    /// documents went into the back window as often as the front one
    /// (measured, issue #74); every tab of a group reports `isVisible`, so
    /// visibility alone picks no group.
    ///
    /// A window AppKit left alone waits further while the group it would
    /// join is not on screen. At a launch that restores a tab group and opens
    /// a document, the document's window comes in through Quick Look's
    /// opening animation while the window server does not show the restored
    /// group yet; merged then, the group's front tab came back on screen on
    /// its own when the animation ended — a second window under the group,
    /// showing a tab that was no longer selected (measured on macOS 27.2,
    /// whenever AppKit did not tab that window itself). The merge waits
    /// until a window of that group is on screen (`WindowTabbing.isShown`),
    /// checked again at every change of a window's occlusion, and at most
    /// until `WindowTabbing.shownWaitLimit` has passed: then it is merged
    /// as if the group showed, as before the wait existed. A macOS that
    /// posts no occlusion change there would otherwise keep the document a
    /// window of its own until the next change (an app switch).
    /// `windows` (the document windows, `WindowTabbing.hostCandidates`), `ordered` (AppKit's
    /// front-to-back list), `appKitTabs`, `later`, `shown`, `whenShown` and
    /// `atLimit` are the tests' seams.
    static func joinAndSize(_ window: NSWindow,
                            among registered: @escaping () -> [NSWindow] = { WindowTabbing.hostCandidates },
                            frontToBack ordered: @escaping () -> [NSWindow] = { NSApplication.shared.orderedWindows },
                            appKitTabs: Bool? = nil,
                            in defaults: UserDefaults = .standard,
                            later: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
                            shown: @escaping (NSWindow) -> Bool = WindowTabbing.isShown,
                            whenShown: @escaping (@escaping () -> Void) -> Void = WindowTabbing.atNextOcclusionChange,
                            atLimit: @escaping (@escaping () -> Void) -> Void = WindowTabbing.afterShownWaitLimit,
                            sized: ((NSWindow) -> Void)?) {
        let windows = { WindowTabbing.frontToBack(registered(), ordered: ordered()) }
        let candidates = windows()
        let waitsForAppKit = WindowTabbing.joining(window, among: candidates, in: defaults) == .merge
            && (appKitTabs ?? WindowTabbing.appKitTabs(window))
        guard waitsForAppKit else {
            let merged = WindowTabbing.joinExistingTabs(window, among: candidates, in: defaults)
            sizeOnAttach(window, merged: merged, in: defaults, sized: sized)
            return
        }
        waiting.add(window)
        later { [weak window] in
            guard let window else { return }
            settle(window, among: windows, shown: shown, whenShown: whenShown, atLimit: atLimit,
                   in: defaults, sized: sized)
        }
    }

    /// The deferred step of `joinAndSize`: merges the window by hand if it
    /// is still not a tab, then sizes it — or, while the group it would join
    /// is not on screen, waits for the next change and comes back here.
    /// `owed`: the wait already under way (nil: none yet).
    private static func settle(_ window: NSWindow,
                               among windows: @escaping () -> [NSWindow],
                               shown: @escaping (NSWindow) -> Bool,
                               whenShown: @escaping (@escaping () -> Void) -> Void,
                               atLimit: @escaping (@escaping () -> Void) -> Void,
                               owed: OwedSettle? = nil,
                               in defaults: UserDefaults,
                               sized: ((NSWindow) -> Void)?) {
        // A window still waiting (for its own turn or for its group) is no
        // host: windows AppKit leaves alone at once (seen when a restore at
        // launch brought windows back untabbed) would otherwise join each
        // other, the newest in front, and make a group of their own beside
        // the reader's.
        let hosts = windows().filter { $0 === window || !waiting.contains($0) }
        // Closed before its turn (not freed yet): never brought back as
        // a tab — `addTabbedWindow` and `makeKeyAndOrderFront` would show
        // it again. Sized as before; a closed window is no tab.
        let open = window.isVisible || window.isMiniaturized
        if open, let host = WindowTabbing.mergeHost(for: window, among: hosts, in: defaults), !shown(host) {
            let wait = owed ?? OwedSettle()
            if owed == nil {
                // One check for the whole wait: judged without the screen.
                atLimit { [weak window] in
                    wait.settle = nil
                    guard let window, waiting.contains(window) else { return }
                    settle(window, among: windows, shown: { _ in true }, whenShown: whenShown, atLimit: atLimit,
                           in: defaults, sized: sized)
                }
            }
            wait.settle = { [weak window] in
                guard let window else { return }
                settle(window, among: windows, shown: shown, whenShown: whenShown, atLimit: atLimit, owed: wait,
                       in: defaults, sized: sized)
            }
            whenShown { wait.run() }
            return
        }
        waiting.remove(window)
        let merged = open && WindowTabbing.joinExistingTabs(window, among: hosts, in: defaults)
        WindowTabbing.extendStrayTabWatch()
        sizeOnAttach(window, merged: merged, in: defaults, sized: sized)
    }

    /// The windows `joinAndSize` left for the next turn, until their turn
    /// comes. Weak: a window closed meanwhile leaves nothing behind.
    private static let waiting = NSHashTable<NSWindow>.weakObjects()

    /// The settle a window waiting for its group still owes (`settle`): the
    /// next occlusion change runs it, the limit (`shownWaitLimit`) empties
    /// it and settles itself. Emptied, it holds nothing of the window — not
    /// its `sized` closure either — even in an occlusion observer that is
    /// never called again.
    private final class OwedSettle {
        var settle: (() -> Void)?

        func run() {
            let owed = settle
            settle = nil
            owed?()
        }
    }

    /// A document window's first size, then `sized` — in the same turn as
    /// that size, before the window is seen at it (a window opened or
    /// restored narrower than its column's floor grows THERE, not later
    /// with a visible jump). After the second `apply`, which would otherwise
    /// put the remembered size back over the growth. `defaults`: where the
    /// size is remembered (tests pass their own suite: constraint 28).
    static func sizeOnAttach(_ window: NSWindow, merged: Bool, in defaults: UserDefaults = .standard,
                             sized: ((NSWindow) -> Void)?) {
        guard !merged, !WindowTabbing.wasRestored(window) else {
            // A tab has the group's frame; a window state restoration
            // brought back, the frame the reader left it with — the
            // remembered size is the last one chosen in ANY window, and it
            // made every restored window the same size (measured on macOS
            // 27.2: a window left at 640 came back at 800, the size of the
            // window restored before it).
            sized?(window)
            return
        }
        // Standalone window (first of the session, or all others closed):
        // give it the last size the user chose instead of the hardcoded
        // default. Tabs skip this — they adopt the host window's frame.
        WindowSizeMemory.apply(to: window, in: defaults)
        // SwiftUI applies the scene's defaultSize to the window AFTER
        // this callback (same runloop turn), clobbering the resize
        // above — verified empirically on macOS 15. Re-apply once
        // scene setup has finished; apply() is a no-op when the size
        // already matches, so this never causes a visible double-jump.
        DispatchQueue.main.async {
            // Restored after all: its view attached before AppKit had
            // finished restoring windows (`watchRestorationAtLaunch`), and
            // the frame restoration set since stays, as above. The
            // remembered size is by now the last restored window's
            // (measured on macOS 27.2: two windows left at 700 and 900 both
            // came back at 900).
            if !WindowTabbing.wasRestored(window) {
                WindowSizeMemory.apply(to: window, in: defaults)
            }
            sized?(window)
        }
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}

// MARK: - Window Tabbing

/// How document windows are grouped: as tabs of one window (default, PR #36)
/// or one window per document (Settings ▸ General, PR #57).
///
/// The levers. MEASURED on macOS 27.0.1 with a standalone probe (plain
/// NSWindows, invisible, ordered in outside full screen — full screen and
/// SwiftUI's own windows are not covered):
/// - `AppleWindowTabbingMode` in the argument domain becomes
///   `NSWindow.userTabbingPreference`. AppKit reads it ONCE per process and
///   keeps that value: rewriting the domain later changes neither the class
///   property nor whether a newly shown window is tabbed. So it is a
///   launch-time lever only.
/// - A window's own `tabbingMode` decides when set before `orderFront`
///   (`.disallowed` is not tabbed under "always", `.preferred` is tabbed
///   under "manual"). Set right after `orderFront` it changes nothing in
///   either direction.
/// - `NSWindow.allowsAutomaticWindowTabbing = false`, set between two
///   windows, stops the second one being tabbed.
/// - `addTabbedWindow` (our fallback merge) works whatever the global flag
///   and the windows' `tabbingMode`.
/// MEASURED on macOS 27.2 in the app (issue #74): `WindowConfigurator` fires
/// either after the order-in (the window already tabbed) or INSIDE it, before
/// AppKit's tabbing step — the latter for every new window once its group's
/// size differs from the size SwiftUI creates it with; and every tab of a
/// group reports `isVisible`, the selected one or not. AppKit's own add does
/// not go through `addTabbedWindow`. INFERRED, not measured: a per-window
/// mode set there comes too late (seen on macOS 26 in the #36 E2E); and the
/// global flag also takes the tab items out of the Window menu (WWDC 2016) —
/// the GUI E2E checks both.
enum WindowTabbing {
    /// The defaults key behind `NSWindow.userTabbingPreference` (System
    /// Settings ▸ Desktop & Dock ▸ "Prefer tabs when opening documents").
    static let preferenceKey = "AppleWindowTabbingMode"

    /// Settings ▸ General ▸ "Open documents in separate windows". Off by
    /// default: every document opens as a tab of the frontmost window.
    static let separateWindowsKey = "separateDocumentWindows"

    /// Whether each document should open in its own window.
    static func separateWindowsEnabled(in defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: separateWindowsKey)
    }

    /// Every QuickMD document opens as a tab, whatever the system-wide setting
    /// (default "In Full Screen" only). Set in the argument domain: it outranks
    /// the global domain, is never written to disk, and leaves the user's
    /// setting for other apps alone. Call before the first window exists.
    static func preferTabsAlways(in defaults: UserDefaults = .standard) {
        setTabbingMode("always", in: defaults)
    }

    /// The opposite of `preferTabsAlways()`: AppKit never tabs a new document
    /// on its own, whatever the system-wide setting. "manual" is the value
    /// macOS's own "Never" choice writes; an unknown value (e.g. "never")
    /// reads as the system default, "In Full Screen" (measured on macOS 27.0.1).
    static func preferTabsNever(in defaults: UserDefaults = .standard) {
        setTabbingMode("manual", in: defaults)
    }

    /// Writes the tabbing mode into the argument domain, keeping any other
    /// argument-domain value the app (or a test) put there.
    private static func setTabbingMode(_ mode: String, in defaults: UserDefaults) {
        var arguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        arguments[preferenceKey] = mode
        defaults.setVolatileDomain(arguments, forName: UserDefaults.argumentDomain)
    }

    /// At launch, before the first window exists. Separate windows = macOS's
    /// native "Never": "manual" only. Automatic tabbing stays ALLOWED, so the
    /// Window menu keeps Merge All Windows, Move Tab to New Window and Show
    /// Tab Bar — a reader can still put documents together on purpose (owner
    /// decision, review of #57). Our fallback merge is skipped
    /// (`joinExistingTabs`).
    static func applyWindowPreferenceAtLaunch(in defaults: UserDefaults = .standard) {
        NSWindow.allowsAutomaticWindowTabbing = true
        if separateWindowsEnabled(in: defaults) {
            preferTabsNever(in: defaults)
        } else {
            preferTabsAlways(in: defaults)
        }
    }

    /// The setting was toggled while the app runs. Windows and tab groups
    /// already open are never touched; only documents opened from now on
    /// follow the new value.
    ///
    /// The argument domain is rewritten to match (it costs nothing and is what
    /// a reader of the defaults sees), but AppKit keeps the preference it read
    /// at launch, so the process behaves by that cached value:
    /// - Launched with tabs ("always"), switched ON: a new window would still
    ///   be tabbed as AppKit orders it in, before any of our code sees it, so
    ///   the only lever left is the global `allowsAutomaticWindowTabbing =
    ///   false` (a per-window `.disallowed` from `WindowConfigurator` lands
    ///   too late). Cost until the next launch: the Window menu's tab items
    ///   (Merge All Windows, Move Tab to New Window, Show Tab Bar) go away —
    ///   expected from the flag, confirmed only by the E2E — while existing
    ///   groups still work by dragging tabs.
    /// - Switched OFF again in that process: the flag comes back, AppKit tabs
    ///   again — in full screen too.
    /// - Launched with separate windows ("manual"), switched ON again: nothing
    ///   to do — AppKit does not tab on its own.
    /// - Launched with separate windows, switched OFF: AppKit still does not
    ///   tab. Outside full screen our fallback merge moves the new window into
    ///   the frontmost group right after it appears (a brief flash of its own
    ///   window first). In full screen the fallback must not run (black half
    ///   of a Space), so the document opens in its own window. Real tabs
    ///   everywhere need a relaunch — the Settings caption says so.
    ///
    /// `tabbingPreference` is the value AppKit cached (injected by tests).
    static func applyWindowPreference(
        in defaults: UserDefaults = .standard,
        tabbingPreference: NSWindow.UserTabbingPreference? = nil
    ) {
        let separate = separateWindowsEnabled(in: defaults)
        if separate {
            preferTabsNever(in: defaults)
        } else {
            preferTabsAlways(in: defaults)
        }
        let cached = tabbingPreference ?? NSWindow.userTabbingPreference
        NSWindow.allowsAutomaticWindowTabbing = !(separate && cached != .manual)
    }

    /// Every document window, registered as it attaches (WindowConfigurator
    /// lives in MarkdownView only). The manual merge picks its host from these,
    /// not by `tabbingIdentifier`: SwiftUI chooses that value, and the Settings
    /// or Tip Jar window must never become a document's host.
    private static let registeredDocumentWindows = NSHashTable<NSWindow>.weakObjects()

    static var documentWindows: [NSWindow] { registeredDocumentWindows.allObjects }

    /// `windows` in the order of `ordered` (front to back, as
    /// `NSApp.orderedWindows` lists them); the ones it does not list (a tab
    /// that is not shown, a window still being ordered in) after them, in
    /// their own order.
    static func frontToBack(_ windows: [NSWindow], ordered: [NSWindow]) -> [NSWindow] {
        var rank: [ObjectIdentifier: Int] = [:]
        for (index, window) in ordered.enumerated() where rank[ObjectIdentifier(window)] == nil {
            rank[ObjectIdentifier(window)] = index
        }
        return windows.enumerated().sorted { a, b in
            let rankA = rank[ObjectIdentifier(a.element)] ?? Int.max
            let rankB = rank[ObjectIdentifier(b.element)] ?? Int.max
            return rankA != rankB ? rankA < rankB : a.offset < b.offset
        }.map(\.element)
    }

    static func registerDocumentWindow(_ window: NSWindow) {
        registeredDocumentWindows.add(window)
        extendStrayTabWatch()
    }

    /// The windows state restoration brought back at launch. AppKit restores
    /// a tab group as a group, and a window the reader kept apart as a window
    /// of its own, untabbed: merged by hand, such windows ended in one group
    /// — a layout the reader never left (issue #74 review). Weak.
    private static let restoredWindows = NSHashTable<NSWindow>.weakObjects()

    /// The windows a new document may join: the registered document windows
    /// and the restored ones whose view has not attached yet. At a launch
    /// that restores a window and opens a document, the document's view can
    /// attach BEFORE the restored window's (measured on macOS 27.2, 2 of 14
    /// launches): with the registry alone it found no host and stayed a
    /// window of its own beside the restored one. A restored window counts
    /// only while it shows a document (`windowController?.document`): never
    /// a restored Settings window; nil there on some macOS = as before.
    static var hostCandidates: [NSWindow] {
        documentWindows + restoredWindows.allObjects.filter { window in
            !registeredDocumentWindows.contains(window) && window.windowController?.document != nil
        }
    }

    /// Whether state restoration brought `window` back at launch.
    static func wasRestored(_ window: NSWindow) -> Bool {
        restoredWindows.contains(window)
    }

    /// Marks `windows` as brought back by state restoration
    /// (`watchRestorationAtLaunch`; the tests).
    static func noteRestored(_ windows: [NSWindow]) {
        windows.forEach { restoredWindows.add($0) }
    }

    /// Notes every window that exists when AppKit has finished restoring
    /// windows. MEASURED on macOS 27.2: the restorer creates and orders in
    /// all of them before `didFinishRestoringWindowsNotification`; a
    /// document opened at the same launch gets its window after it; the
    /// notification comes at every launch, also with nothing to restore
    /// (then before `didFinishLaunching`, before any document window). The
    /// views of restored windows attach before or after it — tabs of a
    /// restored group (`.tab` anyway) and windows of their own too (the
    /// first one restored in every run): `sizeOnAttach` asks again on the
    /// next turn. Then the restored windows' groups are watched for a while
    /// (`watchStrayTabsAfterRestoration`).
    /// Call before the first window exists (`QuickMDApp.init`). `center`,
    /// `windows` and `watchStrays` are the tests' seams.
    static func watchRestorationAtLaunch(center: NotificationCenter = .default,
                                         windows: @escaping () -> [NSWindow] = { NSApplication.shared.windows },
                                         watchStrays: @escaping (NotificationCenter) -> Void = {
                                             watchStrayTabsAfterRestoration(center: $0)
                                         }) {
        final class TokenBox { var token: NSObjectProtocol? }
        let box = TokenBox()
        box.token = center.addObserver(
            forName: NSApplication.didFinishRestoringWindowsNotification, object: nil, queue: nil
        ) { _ in
            noteRestored(windows())
            if let token = box.token { center.removeObserver(token) }
            box.token = nil
            watchStrays(center)
        }
    }

    // MARK: A restored window on screen beside its group

    /// At a launch that restores windows and opens documents, a window of a
    /// tab group could stay on screen under its group, at the frame it came
    /// back with, no longer selected — in Mission Control and when the group
    /// is moved. Measured on macOS 27.2: a restored group [01,02,03] with 01
    /// selected and 02 opened (already a tab), 4 of 4 launches. The restorer
    /// orders 01 in; the document controller finds 02 open and shows its
    /// window, which selects it in its group; 01 reaches the screen only
    /// after that (0.2 s later, when the opening animation that brought the
    /// document in ends) and nothing orders it out again. The same late
    /// arrival leaves a window restored alone drawn under the group the
    /// launch's documents joined it in (01 restored, launched with 01, 05
    /// and 06: 6 of 6). No code of ours runs on the first path, and on the
    /// second the join is right: the window comes back after it. So from
    /// the end of the restore, every change of a window's
    /// occlusion has the restored windows' groups checked on the next turn
    /// (`hideStrayTabs(ofGroupsOf:)`), until `shownWaitLimit` has passed
    /// without a document window attaching or ending its wait for a group
    /// (`extendStrayTabWatch`) — a join made at that wait's own limit still
    /// gets its time. Only when the restore brought a window back, and never
    /// after: opening an open document in a running app stays AppKit's.
    /// `restored`, `center`, `later`, `atLimit` and `hide` are the tests'
    /// seams.
    static func watchStrayTabsAfterRestoration(
        of restored: @escaping () -> [NSWindow] = { restoredWindows.allObjects },
        center: NotificationCenter = .default,
        later: @escaping (@escaping () -> Void) -> Void = { DispatchQueue.main.async(execute: $0) },
        atLimit: @escaping (@escaping () -> Void) -> Void = afterShownWaitLimit,
        hide: @escaping ([NSWindow]) -> Void = { hideStrayTabs(ofGroupsOf: $0) }
    ) {
        guard !restored().isEmpty else { return }
        strayTabWatch?.end()
        let watch = StrayTabWatch(center: center, atLimit: atLimit)
        watch.observe { [weak watch] in
            // AppKit is still inside its occlusion update here.
            later { if watch?.isWatching == true { hide(restored()) } }
        }
        strayTabWatch = watch
        watch.extend()
    }

    /// A document window attached, or a new document's wait for its group
    /// ended (`WindowConfigurator`): the watch under way, if any, runs
    /// `shownWaitLimit` from now.
    static func extendStrayTabWatch() {
        strayTabWatch?.extend()
    }

    /// Whether a watch for stray windows runs (the tests).
    static var isWatchingStrayTabs: Bool { strayTabWatch?.isWatching == true }

    private static var strayTabWatch: StrayTabWatch?

    /// One watch (`watchStrayTabsAfterRestoration`): an occlusion observer
    /// on `center`, removed when the last `extend` reaches its limit.
    private final class StrayTabWatch {
        private let center: NotificationCenter
        private let atLimit: (@escaping () -> Void) -> Void
        private var token: NSObjectProtocol?
        private var extensions = 0

        init(center: NotificationCenter, atLimit: @escaping (@escaping () -> Void) -> Void) {
            self.center = center
            self.atLimit = atLimit
        }

        var isWatching: Bool { token != nil }

        func observe(_ changed: @escaping () -> Void) {
            token = center.addObserver(forName: NSWindow.didChangeOcclusionStateNotification,
                                       object: nil, queue: nil) { _ in changed() }
        }

        func extend() {
            guard isWatching else { return }
            extensions += 1
            let this = extensions
            atLimit { [weak self] in
                guard let self, self.extensions == this else { return }
                self.end()
            }
        }

        func end() {
            if let token { center.removeObserver(token) }
            token = nil
            if WindowTabbing.strayTabWatch === self { WindowTabbing.strayTabWatch = nil }
        }
    }

    /// `hideStrayTabs` for the group of each of `windows`, once per group,
    /// with the window server's answer (`isOnScreen`), in one visually atomic
    /// change (`NSAnimationContext`, as AppKit's headers advise where
    /// visual atomicity matters: the stray tab is selected for an instant).
    static func hideStrayTabs(ofGroupsOf windows: [NSWindow]) {
        var seen = Set<ObjectIdentifier>()
        for window in windows {
            guard let group = window.tabGroup, group.windows.count > 1,
                  seen.insert(ObjectIdentifier(group)).inserted else { continue }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0
                hideStrayTabs(group.windows, selected: group.selectedWindow, shown: isOnScreen) {
                    group.selectedWindow = $0
                }
            }
        }
    }

    /// The repair for one group: the tabs `shown` on screen besides
    /// `selected` are selected in turn, then `selected` again — what a click
    /// on their tabs and back does: AppKit orders each out as the next one is
    /// selected, and the group stays whole (`orderOut` or `setIsVisible`
    /// take a tab OUT of its group: measured). `selected`, the document just
    /// opened, is the one shown at the end. Nothing while `selected` itself
    /// is not on screen yet. Returns the stray tabs.
    @discardableResult
    static func hideStrayTabs(_ tabs: [NSWindow], selected: NSWindow?, shown: (NSWindow) -> Bool,
                              select: (NSWindow) -> Void) -> [NSWindow] {
        guard let selected, shown(selected) else { return [] }
        let strays = tabs.filter { $0 !== selected && shown($0) }
        guard !strays.isEmpty else { return [] }
        strays.forEach(select)
        select(selected)
        return strays
    }

    /// Whether the window server has `window` on screen: in front or
    /// covered, on any Space (`isShown` asks the same for a whole group).
    static func isOnScreen(_ window: NSWindow) -> Bool {
        (NSWindow.windowNumbers(options: [.allSpaces]) ?? []).contains { $0.intValue == window.windowNumber }
    }

    /// Whether a document window other than `excluded` is open: shown, or
    /// in the Dock. A closed window is neither (it stays registered until it
    /// is freed). THE answer to "is a document still open" — the Open Folder
    /// and Open Recent alerts, the process-wide caches at a close
    /// (`ClosedDocumentCaches`).
    static func hasOpenDocumentWindow(besides excluded: NSWindow? = nil,
                                      among windows: [NSWindow] = documentWindows) -> Bool {
        windows.contains { $0 !== excluded && ($0.isVisible || $0.isMiniaturized) }
    }

    /// Where a document window whose view has attached belongs.
    enum Joining: Equatable {
        /// Already in a tab group: AppKit tabbed it, or the group came back
        /// with state restoration or the reader's Merge All Windows.
        case tab
        /// A window of its own: separate windows on, a window state
        /// restoration brought back on its own, no other document window
        /// shown, or full screen on either side.
        case standalone
        /// Not a tab while an ordinary window could take it as one.
        case merge
    }

    /// The answer `joinExistingTabs` acts on, without acting.
    ///
    /// A window that is already in a tab group counts as a tab in BOTH modes
    /// (checked first): it must never resize the group to the remembered size
    /// — e.g. a tab group brought back by state restoration, or one the
    /// reader made with Merge All Windows. Separate windows only rule out the
    /// fallback merge. A window restoration brought back on its own stays one:
    /// the reader left it apart (`restoredWindows`). Merging by hand is for
    /// ordinary windows only: in full
    /// screen the window already has its own Space, and moving it into
    /// another window's tab group then leaves a half-empty black full-screen
    /// Space without a menu bar.
    static func joining(_ newWindow: NSWindow, among documentWindows: [NSWindow],
                        in defaults: UserDefaults = .standard) -> Joining {
        if (newWindow.tabbedWindows?.count ?? 0) > 1 { return .tab }
        guard !separateWindowsEnabled(in: defaults), !wasRestored(newWindow),
              let host = host(for: newWindow, among: documentWindows),
              !host.styleMask.contains(.fullScreen), !newWindow.styleMask.contains(.fullScreen) else {
            return .standalone
        }
        return .merge
    }

    /// The window `joinExistingTabs` would merge `newWindow` into by hand,
    /// or nil when it would not merge it.
    static func mergeHost(for newWindow: NSWindow, among documentWindows: [NSWindow],
                          in defaults: UserDefaults = .standard) -> NSWindow? {
        guard joining(newWindow, among: documentWindows, in: defaults) == .merge else { return nil }
        return host(for: newWindow, among: documentWindows)
    }

    /// Whether the window server shows `host` or another tab of its group:
    /// in front or covered, on any Space. A group AppKit counts as visible
    /// can be off screen for a while (`WindowConfigurator.joinAndSize`).
    static func isShown(_ host: NSWindow) -> Bool {
        let onScreen = Set((NSWindow.windowNumbers(options: [.allSpaces]) ?? []).map(\.intValue))
        return (host.tabGroup?.windows ?? [host]).contains { onScreen.contains($0.windowNumber) }
    }

    /// How long a new document waits at most for the group it joins to come
    /// on screen (`WindowConfigurator.joinAndSize`). Measured on macOS 27.2
    /// (a restore at launch with a document opened with it): the group came
    /// on screen 0.17–0.54 s after the document's window attached, in seven
    /// launches; 3 s is well above that and still short for a reader.
    static let shownWaitLimit: TimeInterval = 3

    /// Runs `block` once, `shownWaitLimit` from now.
    static func afterShownWaitLimit(_ block: @escaping () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now() + shownWaitLimit, execute: block)
    }

    /// Runs `block` once, at the next change of any window's occlusion — when
    /// a window comes on screen or goes off it.
    static func atNextOcclusionChange(_ block: @escaping () -> Void) {
        let center = NotificationCenter.default
        final class TokenBox { var token: NSObjectProtocol? }
        let box = TokenBox()
        box.token = center.addObserver(
            forName: NSWindow.didChangeOcclusionStateNotification, object: nil, queue: nil
        ) { _ in
            guard let token = box.token else { return }
            center.removeObserver(token)
            box.token = nil
            block()
        }
    }

    /// The fallback's host: the first visible document window of the list
    /// other than the new one (`WindowConfigurator.joinAndSize` passes the
    /// list front to back).
    private static func host(for newWindow: NSWindow, among documentWindows: [NSWindow]) -> NSWindow? {
        documentWindows.first { other in other !== newWindow && other.isVisible }
    }

    /// Returns true when the new window ended up as a tab (so it must keep
    /// the group's frame); merges it by hand when `joining` says `.merge`.
    /// Normally AppKit has already tabbed it; `WindowConfigurator.joinAndSize`
    /// never calls this while AppKit may still be tabbing the window.
    ///
    /// The new tab goes after the host group's LAST tab, where AppKit puts a
    /// tab it adds itself. `addTabbedWindow(_:ordered: .above)` puts it right
    /// after its receiver, and the host is just the first visible window of
    /// the list (every tab of a group reports `isVisible`): a tab added in
    /// the middle of a group and then added again at the end leaves AppKit's
    /// tab bar stale — the labels in the old order while selection and clicks
    /// follow the new one (two tabs whose titles and documents swapped, list
    /// item 75, issue #74). Added at the end, a second add at the end moves
    /// nothing.
    @discardableResult
    static func joinExistingTabs(
        _ newWindow: NSWindow,
        among documentWindows: [NSWindow],
        in defaults: UserDefaults = .standard
    ) -> Bool {
        switch joining(newWindow, among: documentWindows, in: defaults) {
        case .tab:
            return true
        case .standalone:
            return false
        case .merge:
            guard let host = host(for: newWindow, among: documentWindows) else { return false }
            (host.tabbedWindows?.last ?? host).addTabbedWindow(newWindow, ordered: .above)
            newWindow.makeKeyAndOrderFront(nil)
            return true
        }
    }

    /// Whether AppKit tabs `window` by itself as it orders it in: the
    /// window's own mode first (`.preferred` / `.disallowed`; we never set
    /// one), then the preference AppKit read at launch — "always" — with
    /// automatic tabbing allowed (the global flag goes off only for a runtime
    /// switch to separate windows in a tabs-launched process). "In Full
    /// Screen" counts as no: the fallback never merges into full screen.
    /// The defaults are AppKit's values; tests pass their own (an AppKit
    /// read in a shared runner depends on which test touched it first).
    static func appKitTabs(_ window: NSWindow,
                           preference: NSWindow.UserTabbingPreference = NSWindow.userTabbingPreference,
                           automaticTabbing: Bool = NSWindow.allowsAutomaticWindowTabbing) -> Bool {
        guard automaticTabbing else { return false }
        switch window.tabbingMode {
        case .preferred: return true
        case .disallowed: return false
        default: return preference == .always
        }
    }
}

// MARK: - Window Size Memory (issue #13)

/// Remembers the most recently used document-window size and applies it to new
/// standalone windows, replacing the hardcoded 800×600 default. Size only —
/// position is left to AppKit's cascade so windows don't pile up exactly on
/// top of each other. Main-thread by convention (all callers are AppKit
/// window callbacks); deliberately not @MainActor — the CI runner's older
/// toolchain hard-errors on it (see constraints.md).
enum WindowSizeMemory {
    private static let widthKey = "lastWindowFrameWidth"
    private static let heightKey = "lastWindowFrameHeight"
    /// Floor mirrors MarkdownView's smallest root frame (minWidth 400 =
    /// `ColumnFloor.listWidth`, minHeight 300); the sidebars shown raise the
    /// width (`openingSize`).
    private static let minSize = NSSize(width: 400, height: 300)
    static let fallbackSize = NSSize(width: 800, height: 600)

    /// Launch-time size for SwiftUI's .defaultSize — saved size or the classic
    /// 800×600, no narrower than the column's floor. New windows created
    /// mid-session are corrected by apply(to:) anyway; this just makes the
    /// very first frame land right.
    static var launchDefaultSize: NSSize {
        openingSize(savedSize(in: .standard) ?? fallbackSize, in: .standard)
    }

    /// `size` no narrower than the column's floor for the sidebars a window
    /// opens with (`ColumnFloor.openingRequiredContentWidth`), so a
    /// window opened or restored narrower than that is at its floor from its
    /// first frame. A document window's frame is as wide as its content.
    static func openingSize(_ size: NSSize, in defaults: UserDefaults) -> NSSize {
        NSSize(width: max(size.width, ColumnFloor.openingRequiredContentWidth(in: defaults)), height: size.height)
    }

    private static func savedSize(in defaults: UserDefaults) -> NSSize? {
        let w = defaults.double(forKey: widthKey)
        let h = defaults.double(forKey: heightKey)
        guard w >= minSize.width, h >= minSize.height else { return nil }
        return NSSize(width: w, height: h)
    }

    // MARK: Side by side's grown width (#55)

    /// The one owner of the width side by side added, for every window group.
    /// Ids, not windows: nothing here keeps a window alive.
    private(set) static var sideBySideGrowth = SideBySideGrowthState()

    private static func id(_ window: NSWindow) -> Int { ObjectIdentifier(window).hashValue }

    /// The window's group NOW: its tabs, or itself.
    private static func group(_ window: NSWindow) -> Set<Int> {
        Set((window.tabbedWindows ?? [window]).map(id))
    }

    /// Side by side grew `window` (and so its tab group) from `before`.
    static func sideBySideDidGrow(_ window: NSWindow, from before: NSSize) {
        sideBySideGrowth.didGrow(window: id(window), group: group(window), from: before, to: window.frame.size)
    }

    /// `window` shows side by side without having grown (it fit).
    static func sideBySideDidShow(_ window: NSWindow) {
        sideBySideGrowth.didShowWithoutGrowing(window: id(window), group: group(window))
    }

    /// `window` no longer shows side by side (toggled off, left Source Edit):
    /// the group gets its width back if this was its last side-by-side tab.
    static func sideBySideDidEnd(_ window: NSWindow) {
        if sideBySideGrowth.didLeave(window: id(window), remaining: group(window), size: window.frame.size,
                                     isFullScreen: window.styleMask.contains(.fullScreen)) != nil {
            // Read now, the minimum is still side by side's own: the action
            // that ended side by side runs before SwiftUI's next update.
            giveBack(toAnyOf: [window], heldBy: minimumWidth(of: window))
        }
    }

    /// The width of `window`'s minimum frame now (its content minimum, which
    /// SwiftUI sets from the root `minWidth`).
    private static func minimumWidth(of window: NSWindow) -> CGFloat {
        window.frameRect(forContentRect: NSRect(origin: .zero, size: window.contentMinSize)).width
    }

    /// How many turns of the main queue a give-back waits at most for the
    /// window's minimum to drop. The action that ended side by side runs
    /// outside the run loop, and the first attempt can run before the run
    /// loop's update pass (its exit / before-waiting observers, where
    /// AppKit lays windows out and SwiftUI sets their minimum); a block
    /// queued from a main-queue block runs on a later callback, after that
    /// pass (measured, macOS 27.2). So one turn more is expected to be
    /// enough; the bound only ends the wait for a minimum that never drops.
    /// The last attempt takes the minimum it finds for the window's own: one
    /// below the current width is where the window ends, and the growth is
    /// forgotten; one still at the current width keeps the window's width
    /// and the state the growth (the size to remember stays the one from
    /// before until the reader resizes, shows side by side again or closes
    /// the window).
    static let giveBackTurns = 8

    /// From the next turn on: after a close AppKit has selected the tab that
    /// stays visible, and the frame is set on THAT tab (the group's visible
    /// window). An attempt the window's minimum still forbids tries again on
    /// the next turn, at most `giveBackTurns` in all; nothing else retries.
    /// `held`: side by side's minimum, read when it was left
    /// (`sideBySideDidEnd`); nil after a close or the exit from full screen,
    /// where the minimum read then is not side by side's. The last turn
    /// judges without it: a minimum that never dropped from the one read at
    /// the leave is the window's own (were it read after SwiftUI's update,
    /// waiting on it would keep the whole growth).
    private static func giveBack(toAnyOf candidates: [NSWindow], heldBy held: CGFloat? = nil) {
        giveBack(toAnyOf: candidates.map { WeakWindow(window: $0) }, heldBy: held, turnsLeft: giveBackTurns)
    }

    private static func giveBack(toAnyOf candidates: [WeakWindow], heldBy held: CGFloat?, turnsLeft: Int) {
        DispatchQueue.main.async {
            guard let host = candidates.lazy.compactMap(\.window).first(where: { $0.isVisible })
                    ?? candidates.lazy.compactMap(\.window).first else { return }
            if attemptGiveBack(to: host, heldBy: turnsLeft > 1 ? held : nil) == .waiting, turnsLeft > 1 {
                giveBack(toAnyOf: candidates, heldBy: held, turnsLeft: turnsLeft - 1)
            }
        }
    }

    enum GiveBackAttempt: Equatable {
        /// Given back, nothing owed (any more), or left to the exit from
        /// full screen.
        case finished
        /// The window's minimum still forbids it: try again.
        case waiting
    }

    /// One attempt to give the group of `window` the width it is owed (the
    /// retry's entry point; tests call it directly instead of waiting for
    /// turns). What is owed is asked NOW (`owedWidth`): nothing after the
    /// width went back, after side by side showed again or after the window
    /// closed; in full screen it waits for the exit. The frame goes on the
    /// group's selected tab, at its current origin clamped to the screen,
    /// never under the window's minimum now (the column's floor for the
    /// sidebars it shows, `ColumnFloor`); only then does the state forget
    /// the growth. `held`: side by side's minimum as read when it was left —
    /// while the window still has it, the attempt waits, even when a sidebar
    /// narrowed or hidden meanwhile put it below the grown width
    /// (`minimumForbidsGiveBack`).
    @discardableResult
    static func attemptGiveBack(to window: NSWindow, heldBy held: CGFloat? = nil) -> GiveBackAttempt {
        let target = window.tabGroup?.selectedWindow ?? window
        let tabs = group(target)
        guard !target.styleMask.contains(.fullScreen) else {
            sideBySideGrowth.waitForFullScreenExit(group: tabs)
            return .finished
        }
        guard let width = sideBySideGrowth.owedWidth(group: tabs, size: target.frame.size) else { return .finished }
        let minimum = minimumWidth(of: target)
        if SideBySideGrowthState.minimumForbidsGiveBack(width: width, currentWidth: target.frame.width,
                                                        minimumWidth: minimum, sideBySideMinimum: held) {
            return .waiting
        }
        let frame = SideBySideGrowthState.restoredFrame(current: target.frame, width: width,
                                                       screen: (target.screen ?? NSScreen.main)?.visibleFrame,
                                                       minimumWidth: minimum)
        target.setFrame(frame, display: true, animate: false)
        sideBySideGrowth.didGiveBack(group: tabs)
        return .finished
    }

    private struct WeakWindow { weak var window: NSWindow? }

    /// The size `persist` remembers for `window`, nil for none: a full-screen
    /// (or Split View) frame is the screen's size, not one the user chose —
    /// saving it would open later standalone windows screen-sized; a window
    /// side by side grew remembers its size from before.
    static func sizeToRemember(_ window: NSWindow) -> NSSize? {
        sideBySideGrowth.sizeToRemember(group: group(window), size: window.frame.size,
                                        isFullScreen: window.styleMask.contains(.fullScreen))
    }

    // MARK: Side by side's growth across a relaunch

    /// At ⌘Q nothing of ours can: AppKit saves a window's frame for state
    /// restoration before any quit hook could give the growth back
    /// (measured, macOS 27.2: a frame set in `applicationShouldTerminate` or
    /// `applicationWillTerminate` never reached the saved state, and side by
    /// side's minimum widened the window again a turn later). A window quit
    /// while side by side had grown it came back that wide, without side by
    /// side (it never comes back by itself). So the width it owes travels in
    /// the window's own restorable state (`TabAwareView`): only that number,
    /// only while the growth is in effect, and it is given back when the
    /// window is restored (`giveBackAfterRelaunch`). The growth itself stays
    /// `SideBySideGrowthState`'s alone.
    static let widthToGiveBackKey = "QuickMD.sideBySide.widthToGiveBack"

    /// The width `window` owes side by side's growth now: the width of the
    /// size it would remember (`sizeToRemember`) while that is narrower
    /// than the window — grown and not resized by hand since. nil
    /// otherwise, and in full screen.
    static func widthToGiveBack(_ window: NSWindow) -> CGFloat? {
        guard let size = sizeToRemember(window), size.width < window.frame.width - 1 else { return nil }
        return size.width
    }

    /// Writes what `window` owes (`widthToGiveBack`) into its restorable
    /// state; nothing when it owes nothing.
    static func encodeGrowth(of window: NSWindow, into coder: NSCoder) {
        guard let width = widthToGiveBack(window) else { return }
        coder.encode(Double(width), forKey: widthToGiveBackKey)
    }

    /// Reads what `window` owed when its state was saved, if anything, and
    /// gives it back (`giveBackAfterRelaunch`).
    static func restoreGrowth(of window: NSWindow, from coder: NSCoder, in defaults: UserDefaults = .standard) {
        guard coder.containsValue(forKey: widthToGiveBackKey) else { return }
        giveBackAfterRelaunch(window, width: coder.decodeDouble(forKey: widthToGiveBackKey), in: defaults)
    }

    /// State restoration just set `window`'s saved frame; `width` is what it
    /// owed side by side when that frame was saved. The window gets that
    /// width at its current origin, kept on the screen, no narrower than the
    /// column's floor (`openingSize`), and the size is remembered
    /// (`persist`): the restorer's own resize ends a live resize and was
    /// just remembered at the grown width, and the second `apply` of a
    /// window that attached before the restoration (still queued,
    /// `WindowConfigurator.sizeOnAttach`) would put that width back
    /// (measured). Nothing when `width` is not a usable width or not
    /// narrower than the window, in full screen, or while side by side has
    /// grown the window in this process (it keeps that width).
    static func giveBackAfterRelaunch(_ window: NSWindow, width: Double, in defaults: UserDefaults = .standard) {
        guard width.isFinite, CGFloat(width) >= minSize.width, CGFloat(width) < window.frame.width - 1,
              !window.styleMask.contains(.fullScreen),
              !sideBySideGrowth.isGrown(group: group(window)) else { return }
        let target = openingSize(NSSize(width: CGFloat(width), height: window.frame.height), in: defaults).width
        guard target < window.frame.width - 1 else { return }
        let frame = SideBySideGrowthState.restoredFrame(current: window.frame, width: target,
                                                       screen: (window.screen ?? NSScreen.main)?.visibleFrame)
        window.setFrame(frame, display: false)
        persist(window)
    }

    private static func persist(_ window: NSWindow) {
        guard let size = sizeToRemember(window) else { return }
        guard size.width >= minSize.width, size.height >= minSize.height else { return }
        let defaults = UserDefaults.standard
        defaults.set(Double(size.width), forKey: widthKey)
        defaults.set(Double(size.height), forKey: heightKey)
    }

    /// Resizes `window` to the remembered size (no narrower than the column's
    /// floor, `openingSize`), clamped to the screen's visible frame, keeping
    /// the top-left corner anchored (so the title bar doesn't jump). No-op
    /// when nothing is saved or the size already matches.
    static func apply(to window: NSWindow, in defaults: UserDefaults = .standard) {
        guard !window.styleMask.contains(.fullScreen), let saved = savedSize(in: defaults) else { return }
        var target = openingSize(saved, in: defaults)
        if let screen = window.screen ?? NSScreen.main {
            target.width = min(target.width, screen.visibleFrame.width)
            target.height = min(target.height, screen.visibleFrame.height)
        }
        guard abs(window.frame.width - target.width) > 1
                || abs(window.frame.height - target.height) > 1 else { return }
        var frame = window.frame
        frame.origin.y += frame.height - target.height
        frame.size = target
        window.setFrame(frame, display: false)
    }

    /// Persists the window's size after every user resize and once more on
    /// close (catches zoom/maximize, which never fires didEndLiveResize).
    /// Observers self-remove on willClose, so closed windows leak nothing.
    static func track(_ window: NSWindow) {
        let center = NotificationCenter.default
        let resizeToken = center.addObserver(
            forName: NSWindow.didEndLiveResizeNotification, object: window, queue: .main
        ) { note in
            guard let w = note.object as? NSWindow else { return }
            persist(w)
        }
        // Side by side left in full screen gives its width back here.
        let fullScreenToken = center.addObserver(
            forName: NSWindow.didExitFullScreenNotification, object: window, queue: .main
        ) { note in
            guard let w = note.object as? NSWindow,
                  sideBySideGrowth.didExitFullScreen(group: group(w), size: w.frame.size) != nil else { return }
            giveBack(toAnyOf: [w])
        }
        // Keeps the group a dragged-out side-by-side tab may leave behind
        // known (`SideBySideGrowthState.knownGroup`): a tab opened into the
        // group becomes key.
        let keyToken = center.addObserver(
            forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main
        ) { note in
            guard let w = note.object as? NSWindow else { return }
            sideBySideGrowth.noteGroup(group(w))
        }
        final class TokenBox { var token: NSObjectProtocol? }
        let closeBox = TokenBox()
        closeBox.token = center.addObserver(
            forName: NSWindow.willCloseNotification, object: window, queue: .main
        ) { note in
            if let w = note.object as? NSWindow {
                // Remembered first (the pre-grow size while grown), then a
                // closing side-by-side tab hands the width back to the tabs
                // that stay, and the window is forgotten.
                persist(w)
                // The tabs that stay. If AppKit no longer lists them during
                // the close, the ones the state knew in the group and that
                // are still open.
                var siblings = (w.tabbedWindows ?? w.tabGroup?.windows ?? []).filter { $0 !== w }
                if siblings.isEmpty {
                    let known = sideBySideGrowth.knownSiblings(of: id(w))
                    siblings = WindowTabbing.documentWindows.filter { $0 !== w && known.contains(id($0)) }
                }
                if sideBySideGrowth.didLeave(window: id(w), remaining: Set(siblings.map(id)), size: w.frame.size,
                                             isFullScreen: w.styleMask.contains(.fullScreen)) != nil {
                    giveBack(toAnyOf: siblings)
                }
                sideBySideGrowth.didClose(window: id(w))
            }
            center.removeObserver(resizeToken)
            center.removeObserver(fullScreenToken)
            center.removeObserver(keyToken)
            if let token = closeBox.token { center.removeObserver(token) }
        }
    }
}

/// NSView subclass that fires `onWindowAttached` exactly once, when the host
/// NSWindow becomes available via `viewDidMoveToWindow`. More reliable than
/// `DispatchQueue.main.async` polling.
///
/// It also carries the width side by side's growth owes into the window's
/// restorable state (`WindowSizeMemory.encodeGrowth` / `restoreGrowth`):
/// the one view of ours in every document window. AppKit saves and restores
/// a view's state only when it has an identifier (set at the attach, which
/// comes before AppKit restores the window's state: measured), and saves it
/// again only after `invalidateRestorableState` — at every resize of the
/// window, as every growth, give-back and resize by hand is one. Internal
/// for the tests.
final class TabAwareView: NSView {
    var onWindowAttached: ((NSWindow) -> Void)?
    private var fired = false
    private var resizeToken: NSObjectProtocol?

    static let restorationIdentifier = NSUserInterfaceItemIdentifier("QuickMD.TabAwareView")

    deinit {
        if let resizeToken { NotificationCenter.default.removeObserver(resizeToken) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard !fired, let window = self.window else { return }
        fired = true
        identifier = Self.restorationIdentifier
        resizeToken = NotificationCenter.default.addObserver(
            forName: NSWindow.didResizeNotification, object: window, queue: nil
        ) { [weak self] _ in
            self?.invalidateRestorableState()
        }
        onWindowAttached?(window)
    }

    override func encodeRestorableState(with coder: NSCoder) {
        super.encodeRestorableState(with: coder)
        if let window { WindowSizeMemory.encodeGrowth(of: window, into: coder) }
    }

    override func restoreState(with coder: NSCoder) {
        super.restoreState(with: coder)
        if let window { WindowSizeMemory.restoreGrowth(of: window, from: coder) }
    }
}
