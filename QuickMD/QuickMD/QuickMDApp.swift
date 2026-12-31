import SwiftUI
import UniformTypeIdentifiers

// MARK: - App URLs

enum AppURLs {
    static let github = URL(string: "https://github.com/b451c/quickmd")!
    static let website = URL(string: "https://qmd.app/")!
    static let buyMeCoffee = URL(string: "https://buymeacoffee.com/bsroczynskh")!
    static let kofi = URL(string: "https://ko-fi.com/quickmd")!
    static let latestRelease = URL(string: "https://github.com/b451c/quickmd/releases/latest")!
}

@main
struct QuickMDApp: App {
    @NSApplicationDelegateAdaptor(QuickMDAppDelegate.self) private var appDelegate

    init() {
        // Premium UX: every QuickMD document opens as a tab in an existing window
        // (instead of stacking standalone windows), also in full screen and
        // Split View. Overrides the system-wide "Prefer tabs when opening
        // documents" preference for our app only; AppKit does the tabbing as
        // each window is ordered in. Must run before the first window exists.
        //
        // Settings ▸ General ▸ "Open documents in separate windows" writes
        // "manual" instead (macOS's own "Never"). AppKit reads the value once
        // per process, so a change in Settings goes through
        // `WindowTabbing.applyWindowPreference()` instead.
        WindowTabbing.applyWindowPreferenceAtLaunch()
        // Windows that state restoration brings back keep the layout the
        // reader left: a window kept apart is never merged into a group.
        WindowTabbing.watchRestorationAtLaunch()
        // Sandboxed build: a window's restorable state carries the document's
        // read-only bookmark instead of AppKit's read-write one, which made
        // macOS mark the file (`DocumentWindowRestoration`). Before the first
        // document encodes its state.
        DocumentWindowRestoration.install()
        // Sandboxed build: AppKit's note on the system's recent list (which
        // makes macOS mark the file) is held from here on, before a document
        // opened or restored at launch can be noted; the recent list adopts
        // the gate at launch end. On the class: the shared controller is not
        // touched here (constraint 32). Only inside the check: the unsandboxed
        // build evaluates nothing of the call (no gate made, the document
        // controller's class not loaded), so its launch stays 1.18.0's.
        // The end of window restoration is listened for from here too
        // (before anything is restored): the recent list's launch pass waits
        // for it (`RestoredWindowsWait`).
        if SandboxAccessManager.isSandboxed {
            RecentDocumentsStore.installLaunchNoteGate(isSandboxed: true)
            RestoredWindowsWait.shared.observe()
        }
    }

    var body: some Scene {
        DocumentGroup(viewing: MarkdownDocument.self) { file in
            MarkdownView(document: file.document, documentURL: file.fileURL)
        }
        .commands {
            // Lands BEFORE the system's Open… (New / Open Folder… / Open… /
            // Open Recent); app-level, so it works with no window. The
            // .saveItem group below is not touched.
            CommandGroup(after: .newItem) {
                OpenFolderCommand()
            }
            // Replacing .saveItem makes SwiftUI's first menu update leave a
            // blank "NSMenuItem" where Open Recent was; `OpenRecentMenu`
            // (installed in `applicationDidFinishLaunching`) repairs it in place.
            // It takes the item right after Open… for that blank, so nothing
            // of ours may sit directly after the system's Open….
            CommandGroup(replacing: .saveItem) {
                Button("Close") {
                    EditCloseGuard.requestClose(NSApp.keyWindow)
                }
                .keyboardShortcut("w", modifiers: .command)
                Divider()
                SourceEditCommands()
                Divider()
                OpenInExternalEditorCommand()
                Divider()
                ExportPDFCommand()
                PrintCommand()
            }
            CommandGroup(replacing: .textEditing) {
                FindMenuCommand()
                Divider()
                CopyMarkdownCommand()
            }
            CommandGroup(after: .toolbar) {
                ReloadDocumentCommand()
                Divider()
                ZoomCommands()
                ToggleToCCommand()
                ToggleDocumentListCommand()
                Divider()
                FoldSectionsCommands()
                Divider()
                ReadingModeCommand()
            }
            // Between View and Window, where Preview and Finder have theirs.
            CommandMenu("Go") {
                GoCommands()
            }
            CommandGroup(replacing: .help) {
                Button("QuickMD Help") {
                    NSWorkspace.shared.open(AppURLs.github)
                }
                AcknowledgementsCommand()
                Divider()
                #if APPSTORE
                TipJarMenuButton()
                #else
                UpdateMenuButton()
                Divider()
                Button("Visit qmd.app") {
                    NSWorkspace.shared.open(AppURLs.website)
                }
                Divider()
                Menu("Support QuickMD ☕") {
                    Button("Buy Me a Coffee") {
                        NSWorkspace.shared.open(AppURLs.buyMeCoffee)
                    }
                    Button("Ko-fi") {
                        NSWorkspace.shared.open(AppURLs.kofi)
                    }
                }
                #endif
            }
        }
        .defaultSize(width: WindowSizeMemory.launchDefaultSize.width,
                     height: WindowSizeMemory.launchDefaultSize.height)

        Settings {
            SettingsView()
        }

        #if APPSTORE
        Window("Tip Jar", id: "tip-jar") {
            TipJarView()
        }
        .windowResizability(.contentSize)
        #endif
    }
}

// MARK: - Open Folder (#62)

/// File ▸ Open Folder… (⇧⌘O): choose a folder; the Documents sidebar lists
/// its Markdown files above the recent documents. App-level, enabled with no
/// window open.
struct OpenFolderCommand: View {
    var body: some View {
        Button("Open Folder\u{2026}") {
            OpenFolderFlow.run()
        }
        .keyboardShortcut("o", modifiers: [.command, .shift])
    }
}

extension FolderBrowserStore {
    /// The app's folder (one at a time). Creating it does no I/O; the
    /// Documents sidebar starts `restore()` from a task when it first
    /// appears (an Open Folder before that makes the restore a no-op).
    static let shared: FolderBrowserStore = {
        FolderBrowserStore(environment: .init(
            defaults: .standard,
            restoreAccess: { folder in
                // Unsandboxed the path is enough; in the sandbox the
                // chooser's grant comes back through its bookmark.
                !SandboxAccessManager.isSandboxed || SandboxAccessManager.shared.restoreAccess(for: folder)
            },
            watch: { root, roots, onChange in
                // Called on the watcher's queue, once per relevant batch.
                FolderTreeWatcher(root: root, roots: roots) {
                    Task { @MainActor in onChange() }
                }
            }))
    }()
}

/// What File ▸ Open Folder does, start to end (F2, F7 of the 1.16 spec).
@MainActor
enum OpenFolderFlow {
    /// Posted when a folder was chosen; the object is the window the reader
    /// chose it in. The shared setting `run` writes shows the list in every
    /// window but one that entered Reading Mode by hand, which has sidebars
    /// of its own (`ReadingMode`): there the folder was nowhere to be seen.
    /// `nonisolated`: the view's helpers that read it are, on CI's older SDK.
    nonisolated static let folderChosen = Notification.Name("QuickMD.OpenFolderFlow.folderChosen")

    static func run() {
        let store = FolderBrowserStore.shared
        let readersWindow = NSApp.mainWindow
        guard let folder = chooseFolder(startingAt: store.folder) else { return }
        // In the sandbox the chooser's answer is also a folder grant: the
        // documents' pictures and links in it never ask.
        SandboxAccessManager.shared.registerUserChosenFolder(folder)
        UserDefaults.standard.set(true, forKey: RecentDocumentsSidebar.visibilityDefaultsKey)
        NotificationCenter.default.post(name: folderChosen, object: readersWindow)
        Task { @MainActor in
            let name = folder.lastPathComponent
            switch await store.open(folder) {
            case .superseded:
                // The reader chose again (or closed it): that answer stands.
                return
            case .missing, .unreadable:
                // An explicit command: say so, window or not.
                alert(LocalLinkOpening.message(for: .openFailed, name: name))
                return
            case .listed:
                break
            }
            // With a document window open the list is all that changes.
            guard !hasDocumentWindow,
                  store.folder == folder.standardizedFileURL else { return }
            guard let file = FolderListing.Result(groups: store.groups, isTruncated: store.isTruncated)
                .preferredFile else {
                // Truncated with nothing listed: there may well be files.
                alert(FolderListing.emptyFolderMessage(name: name, isTruncated: store.isTruncated))
                return
            }
            DocumentOpener.open(file) { alert($0) }
        }
    }

    /// The chooser: ONE panel, folders only, no message — a list to read
    /// from, not an access request (the sandbox grant comes with it).
    private static func chooseFolder(startingAt current: URL?) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false
        panel.prompt = L10n.tr("Open")
        if let current { panel.directoryURL = current.deletingLastPathComponent() }
        guard panel.runModal() == .OK else { return nil }
        return panel.url
    }

    /// A visible (or minimised) document window exists.
    private static var hasDocumentWindow: Bool {
        WindowTabbing.hasOpenDocumentWindow()
    }

    private static func alert(_ message: String) {
        MessageAlert.run(message)
    }
}

// MARK: - Acknowledgements

/// Help ▸ Acknowledgements: the notices of the components that ship inside
/// QuickMD (`Acknowledgements.md` in the app's resources), opened in QuickMD
/// itself like any document (`DocumentOpener`): a tab, or a window with
/// separate windows on; chosen again, its tab comes forward. It is read, never
/// kept or edited (`BundledDocuments`). App-level, so it works with no window.
/// The bundle is readable in the sandbox without a grant, and the document
/// links nothing local, so the folder question never comes up for it.
struct AcknowledgementsCommand: View {
    var body: some View {
        Button("Acknowledgements") {
            Self.open()
        }
    }

    @MainActor
    static func open() {
        guard let url = BundledDocuments.acknowledgementsURL() else {
            MessageAlert.run(LocalLinkOpening.message(for: .openFailed, name: BundledDocuments.acknowledgementsFileName))
            return
        }
        DocumentOpener.open(url) { MessageAlert.run($0) }
    }
}

/// The app-modal message alert of the flows that may run with no window
/// (Open Folder, File ▸ Open Recent): one message, OK.
@MainActor
enum MessageAlert {
    static func run(_ message: String) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L10n.tr("OK"))
        alert.runModal()
    }
}

// MARK: - Open Recent repair

extension OpenRecentMenu {
    /// The app's instance: the system's recent list (it follows the user's
    /// setting for the number of items) through the store's one filter
    /// (rows the reader removed stay hidden), opened through
    /// `DocumentOpener`, cleared through `RecentDocumentsStore` (session list
    /// and system list together, as the sidebar's trash button does). In the
    /// sandboxed build "the system's list" is the own list, so the system's
    /// own Open Recent (healthy on macOS 13 to 26) is taken over too.
    /// Created at `install()` in `applicationDidFinishLaunching`.
    static let shared = OpenRecentMenu(
        mainMenu: { NSApp.mainMenu },
        takesOverSystemMenu: SandboxAccessManager.isSandboxed,
        environment: RecentDocumentsStore.shared.openRecentMenuEnvironment(
            open: { url, onFailure in DocumentOpener.open(url, onFailure: onFailure) },
            reportFailure: { MessageAlert.run($0) }))
}

extension QuickMDAppDelegate {
    /// Lives here, not next to the delegate in `EditCloseGuard.swift`: the
    /// test target compiles that file but not the live dependencies above.
    /// Not earlier than this: SwiftUI installs its document controller in
    /// its own `applicationWillFinishLaunching`.
    /// The recent list's gates go in here too, before any reader's action can
    /// clear (`RecentDocumentsStore.installGates`), then the sandboxed build's
    /// one-time move of the system's list to its own (a no-op unsandboxed).
    /// The sandboxed build then drops the recent entries whose file is gone,
    /// one main-queue turn later (after launch's own turn, which opened the
    /// launch documents' windows) and once window restoration is over
    /// (`RestoredWindowsWait`: a restored window's file is spared), judged
    /// off the main thread on the recent list's queue, behind the
    /// migration's bookmarks.
    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        OpenRecentMenu.shared.install()
        RecentDocumentsStore.shared.installGates()
        RecentDocumentsStore.shared.migrateSystemListOnce()
        if SandboxAccessManager.isSandboxed {
            DispatchQueue.main.async {
                RecentDocumentsStore.shared.dropGoneEntries()
            }
        }
        #if DEBUG
        OpenRecentMenuDump.runIfAsked()
        #endif
    }

    /// The Dock's menu: in the sandboxed build the recent documents of the
    /// own list (`OpenRecentMenu.dockMenu`), which the system's list no
    /// longer holds; nil in the unsandboxed build, where AppKit lists the
    /// system's recent documents in the Dock itself — answered before
    /// `OpenRecentMenu.shared` (and the store) is created. SwiftUI's
    /// application delegate passes this on to the adaptor's delegate
    /// (measured on macOS 27.2.1 through `NSApp.delegate`, the object AppKit
    /// asks).
    @MainActor
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        OpenRecentMenu.dockMenu(isSandboxed: SandboxAccessManager.isSandboxed, of: .shared)
    }
}

#if DEBUG
/// CI's check of File ▸ Open Recent and the Dock menu on the macOS versions
/// the development Mac cannot run (13 to 26;
/// `.github/scripts/open-recent-check.sh`). Launched with
/// `-QMDMenuDump <seconds>`, the app waits, then writes to standard output
/// and to `open-recent-dump.txt` in its temporary directory, and quits:
/// 1. section `file`: the File menu after what opening it does
///    (`menuNeedsUpdate` of the File menu, then of its submenus;
///    `OpenRecentMenu.dumpLines`);
/// 2. section `dock`: the Dock menu asked as AppKit asks it, from
///    `NSApp.delegate` (SwiftUI's delegate, which must pass
///    `applicationDockMenu:` on to ours): `@dock<TAB>responds 0|1<TAB>menu 0|1`,
///    then its items;
/// and ONLY with the second argument `-QMDMenuDumpClear YES` (the script's),
/// before the wait the own list is emptied and given two files the app
/// creates in its temporary directory (the sandboxed build's list, so meant
/// for a sandboxed Debug build), and after the two sections:
/// 3. `@clear<TAB>title<TAB>action`: Open Recent's Clear Menu chosen as the
///    reader chooses it (`performActionForItem`), or `@clear<TAB>none`;
/// 4. sections `fileAfterClear` and `dockAfterClear`: the same two again.
/// Every section starts with `@section<TAB>name`; `#` lines are comments.
///
/// Why the second argument, and why both are read from the ARGUMENT domain
/// only (`UserDefaults.argumentDomain`), never the app's persistent or the
/// global defaults: Clear Menu runs `RecentDocumentsStore.clear()` (both
/// recent lists, the removed rows and EVERY reading place), and the Debug
/// configuration carries the production bundle id, so a Debug build started
/// on the owner's Mac shares the installed app's defaults (the App Store
/// build's container too, when sandboxed). Without `-QMDMenuDumpClear YES`
/// the dump only reads: nothing is emptied, added or chosen. The script
/// itself refuses the production bundle id outside CI.
@MainActor
enum OpenRecentMenuDump {
    static let argument = "QMDMenuDump"
    /// The second argument; only the value `YES` lets the dump change the lists.
    static let clearArgument = "QMDMenuDumpClear"
    static let fileNames = ["open-recent-check-1.md", "open-recent-check-2.md"]

    static func runIfAsked() {
        let arguments = UserDefaults.standard.volatileDomain(forName: UserDefaults.argumentDomain)
        guard let value = arguments[argument], let seconds = Double(String(describing: value)) else { return }
        let clears = arguments[clearArgument] as? String == "YES"
        let folder = FileManager.default.temporaryDirectory
        if clears, SandboxAccessManager.isSandboxed {
            OwnRecentList.shared.removeAll()
            for name in fileNames {
                let file = folder.appendingPathComponent(name, isDirectory: false)
                try? "# Open Recent check\n".write(to: file, atomically: true, encoding: .utf8)
                OwnRecentList.shared.note(file)
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            var lines = ["# QMDMenuDump: File menu at launch"]
            lines += (fileMenu().map { OpenRecentMenu.dumpLines(of: $0) } ?? ["# no File menu"]).map { "# " + $0 }
            lines.append("# QMDMenuDump: File menu after the update opening it makes")
            lines += openedFileMenu(section: "file")
            lines.append("# QMDMenuDump: Dock menu, asked through NSApp.delegate")
            lines += dockMenu(section: "dock")
            if clears {
                lines.append("# QMDMenuDump: Clear Menu of Open Recent, chosen")
                lines.append(chooseClearMenu())
                lines.append("# QMDMenuDump: File menu after Clear Menu")
                lines += openedFileMenu(section: "fileAfterClear")
                lines.append("# QMDMenuDump: Dock menu after Clear Menu")
                lines += dockMenu(section: "dockAfterClear")
            } else {
                lines.append("# QMDMenuDump: read only (no -\(clearArgument) YES): nothing emptied, added or chosen")
            }
            lines.append("# QMDMenuDump: end")
            let text = lines.joined(separator: "\n") + "\n"
            FileHandle.standardOutput.write(Data(text.utf8))
            try? text.write(to: folder.appendingPathComponent("open-recent-dump.txt", isDirectory: false),
                            atomically: true, encoding: .utf8)
            NSApp.terminate(nil)
        }
    }

    /// What opening the File menu does, then the File menu.
    private static func openedFileMenu(section: String) -> [String] {
        guard let file = fileMenu() else { return ["@section\t\(section)", "# no File menu"] }
        file.delegate?.menuNeedsUpdate?(file)
        file.update()
        for case let submenu? in file.items.map(\.submenu) {
            submenu.delegate?.menuNeedsUpdate?(submenu)
        }
        return ["@section\t\(section)"] + OpenRecentMenu.dumpLines(of: file)
    }

    /// The Dock menu as AppKit gets it: from the application's delegate.
    private static func dockMenu(section: String) -> [String] {
        let delegate = NSApp.delegate
        let responds = (delegate as AnyObject?)?.responds(to: #selector(NSApplicationDelegate.applicationDockMenu(_:))) ?? false
        let menu = delegate?.applicationDockMenu?(NSApp)
        return ["@section\t\(section)", "@dock\t\(responds ? 1 : 0)\t\(menu == nil ? 0 : 1)"]
            + (menu.map { OpenRecentMenu.dumpLines(of: $0) } ?? [])
    }

    /// Open Recent's Clear Menu (ours or, if it came back, the system's),
    /// chosen as a click chooses it.
    private static func chooseClearMenu() -> String {
        let openDocument = #selector(NSDocumentController.openDocument(_:))
        let clears = [NSSelectorFromString("clearMenu:"), #selector(NSDocumentController.clearRecentDocuments(_:))]
        guard let file = fileMenu(), let open = file.items.firstIndex(where: { $0.action == openDocument }),
              open + 1 < file.numberOfItems, let recent = file.item(at: open + 1)?.submenu,
              let index = recent.items.firstIndex(where: { $0.action.map(clears.contains) ?? false }) else {
            return "@clear\tnone"
        }
        let item = recent.items[index]
        recent.performActionForItem(at: index)
        return "@clear\t\(item.title)\t\(item.action.map(NSStringFromSelector) ?? "-")"
    }

    /// The top-level menu holding Open… (`openDocument:`): File, by action,
    /// whatever its title's language.
    private static func fileMenu() -> NSMenu? {
        let openDocument = #selector(NSDocumentController.openDocument(_:))
        return NSApp.mainMenu?.items.lazy.compactMap(\.submenu)
            .first { $0.items.contains { $0.action == openDocument } }
    }
}
#endif

/// View ▸ Bigger / Smaller / Actual Size — scales the rendered text of the
/// frontmost document only, via @FocusedValue (same routing as ⌘F and ⌘⇧T),
/// so zooming one tab leaves the others alone.
struct ZoomCommands: View {
    @FocusedValue(\.zoomAction) var zoomAction

    var body: some View {
        Button("Bigger") { zoomAction?(.bigger) }
            .keyboardShortcut("+", modifiers: .command)
            .disabled(zoomAction == nil)

        Button("Smaller") { zoomAction?(.smaller) }
            .keyboardShortcut("-", modifiers: .command)
            .disabled(zoomAction == nil)

        Button("Actual Size") { zoomAction?(.actualSize) }
            .keyboardShortcut("0", modifiers: .command)
            .disabled(zoomAction == nil)

        Divider()
    }
}

/// View ▸ Reading Mode (⌘⇧R) — distraction-free reading for the frontmost
/// document only, via @FocusedValue (same routing as ⌘F, ⌘⇧T and the zoom
/// commands), so one tab entering reading mode leaves the others alone.
struct ReadingModeCommand: View {
    @FocusedValue(\.toggleReadingModeAction) var toggleReadingModeAction
    /// Optional because that is how focused values arrive; `== true` therefore
    /// also covers "no document focused", where the title is moot anyway.
    @FocusedValue(\.isReadingMode) var isReadingMode

    var body: some View {
        Button(isReadingMode == true ? "Exit Reading Mode" : "Reading Mode") {
            toggleReadingModeAction?()
        }
        .keyboardShortcut("r", modifiers: [.command, .shift])
        .disabled(toggleReadingModeAction == nil)
    }
}

/// View ▸ Fold All Sections (⌥⇧⌘←) / Unfold All Sections (⌥⇧⌘→) — Xcode's
/// keys for the same commands — for the frontmost document only, via
/// @FocusedValue like every per-document command. Fold All folds one level
/// of the outline (`HeadingFolds.foldAllTargets`); Unfold All clears every
/// fold. Off while Source Edit's editor alone covers the list, so the keys
/// reach the editor then (`FoldMenuState`). The keys are free in this app's
/// menus, in the text system's bindings (the document's text, the search
/// field, the editor) and among the system's window and tab shortcuts.
struct FoldSectionsCommands: View {
    @FocusedValue(\.foldMenuState) var foldMenuState
    @FocusedValue(\.foldAllAction) var foldAllAction

    var body: some View {
        Button("Fold All Sections") { foldAllAction?(.foldAll) }
            .keyboardShortcut(.leftArrow, modifiers: [.command, .option, .shift])
            .disabled(foldAllAction == nil || foldMenuState?.canFoldAll != true)

        Button("Unfold All Sections") { foldAllAction?(.unfoldAll) }
            .keyboardShortcut(.rightArrow, modifiers: [.command, .option, .shift])
            .disabled(foldAllAction == nil || foldMenuState?.canUnfoldAll != true)
    }
}

/// Go ▸ Back (⌘[) / Forward (⌘]) — back to where the reader was before a
/// Contents click or an in-document link, and on to where it took them
/// (`NavigationHistory`), for the frontmost document only, via @FocusedValue
/// like every per-document command (an NSEvent monitor would act on every
/// tab). The menu, the titles and the keys are Preview's and Finder's (Safari:
/// History ▸ Back / Forward, the same keys); ⇧⌘[ / ⇧⌘] stay AppKit's tab
/// switching. Off while Source Edit is active (`NavigationMenuState`).
struct GoCommands: View {
    @FocusedValue(\.navigationMenuState) var navigationMenuState
    @FocusedValue(\.navigationAction) var navigationAction

    var body: some View {
        Button("Back") { navigationAction?(.back) }
            .keyboardShortcut("[", modifiers: .command)
            .disabled(navigationAction == nil || navigationMenuState?.canGoBack != true)

        Button("Forward") { navigationAction?(.forward) }
            .keyboardShortcut("]", modifiers: .command)
            .disabled(navigationAction == nil || navigationMenuState?.canGoForward != true)
    }
}

/// In Reading Mode too: entered by hand, it shows or hides Contents in the
/// focused window only (`ReadingMode`), as Recent Documents below does.
struct ToggleToCCommand: View {
    @FocusedValue(\.toggleToCAction) var toggleToCAction

    var body: some View {
        Button("Table of Contents") {
            toggleToCAction?()
        }
        .keyboardShortcut("t", modifiers: [.command, .shift])
    }
}

struct ToggleDocumentListCommand: View {
    @FocusedValue(\.toggleDocumentListAction) var toggleDocumentListAction

    var body: some View {
        Button("Recent Documents") {
            toggleDocumentListAction?()
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])
    }
}

/// File ▸ Edit Source / Done Editing (⌥⌘E), Edit Side by Side / Editor Only
/// (⌥⇧⌘E), Save (⌘S), Discard Changes —
/// Source Edit for the frontmost document only, via @FocusedValue like every
/// other per-document command (an NSEvent monitor would act on every tab).
/// ⌘S belongs to Save only while there is something to save: the viewer has
/// no other Save, so a disabled item costs nothing.
struct SourceEditCommands: View {
    @FocusedValue(\.toggleSourceEditAction) var toggleSourceEditAction
    @FocusedValue(\.toggleSideBySideAction) var toggleSideBySideAction
    @FocusedValue(\.saveSourceAction) var saveSourceAction
    @FocusedValue(\.discardSourceChangesAction) var discardSourceChangesAction
    @FocusedValue(\.sourceEditState) var sourceEditState

    var body: some View {
        // Off for a document inside the app's bundle (Help ▸ Acknowledgements).
        Button(sourceEditState?.isEditing == true ? "Done Editing" : "Edit Source") {
            toggleSourceEditAction?()
        }
        .keyboardShortcut("e", modifiers: [.command, .option])
        .disabled(toggleSourceEditAction == nil || sourceEditState?.offersSourceEdit == false)

        Button(SourceEditMenuState.sideBySideTitle(for: sourceEditState)) {
            toggleSideBySideAction?()
        }
        .keyboardShortcut("e", modifiers: [.command, .option, .shift])
        .disabled(toggleSideBySideAction == nil || sourceEditState?.offersSourceEdit == false)

        Button("Save") {
            saveSourceAction?()
        }
        .keyboardShortcut("s", modifiers: .command)
        .disabled(saveSourceAction == nil || sourceEditState?.canSave != true)

        Button("Discard Changes") {
            discardSourceChangesAction?()
        }
        .disabled(discardSourceChangesAction == nil || sourceEditState?.canSave != true)
    }
}

struct CopyMarkdownCommand: View {
    @FocusedValue(\.copyDocumentAction) var copyDocumentAction
    @FocusedValue(\.sourceEditState) var sourceEditState

    var body: some View {
        Button("Copy Markdown") {
            copyDocumentAction?()
        }
        .keyboardShortcut("c", modifiers: [.command, .shift])
        // While editing it would copy the saved text, not the one on screen
        // (side by side included: the preview shows the buffer).
        .disabled(copyDocumentAction == nil || sourceEditState?.allowsSavedTextCommands == false)
    }
}

/// View ▸ Reload (⌘R) — re-reads the frontmost document from disk, for the
/// times auto-reload did not notice a change (network volumes, some editors'
/// save strategies). Off while Source Edit shows: the session owns the disk.
struct ReloadDocumentCommand: View {
    @FocusedValue(\.reloadDocumentAction) var reloadDocumentAction
    @FocusedValue(\.sourceEditState) var sourceEditState

    var body: some View {
        Button("Reload") {
            reloadDocumentAction?()
        }
        .keyboardShortcut("r", modifiers: .command)
        .disabled(reloadDocumentAction == nil || sourceEditState?.isEditing == true)
    }
}

struct OpenInExternalEditorCommand: View {
    @FocusedValue(\.openInExternalEditorAction) var openInExternalEditorAction
    @FocusedValue(\.sourceEditState) var sourceEditState

    var body: some View {
        Button("Open in External Editor") {
            openInExternalEditorAction?()
        }
        .keyboardShortcut("e", modifiers: .command)
        // Two editors on one file while editing here: off until Done. Off
        // for a document inside the app's bundle (Help ▸ Acknowledgements).
        .disabled(openInExternalEditorAction == nil || sourceEditState?.offersExternalEditor == false)
    }
}

/// ⌘F: the document search — or, while Source Edit is showing, the editor's
/// own find bar (the focused view decides; `MarkdownView.findCommand`).
struct FindMenuCommand: View {
    @FocusedValue(\.searchAction) var searchAction

    var body: some View {
        Button("Find\u{2026}") {
            searchAction?()
        }
        .keyboardShortcut("f", modifiers: .command)
    }
}

#if APPSTORE
struct TipJarMenuButton: View {
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        Button("Tip Jar 💝") {
            openWindow(id: "tip-jar")
        }
    }
}
#endif

// MARK: - Update Checker (GitHub version only)

#if !APPSTORE
struct UpdateMenuButton: View {
    @State private var latestVersion: String?
    /// Transient status shown after a check that found no update (or failed) —
    /// previously the menu item silently stayed "Check for Updates…" and the
    /// click looked like it did nothing.
    @State private var statusText: String?

    private var currentVersion: String {
        Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
    }

    private var updateAvailable: Bool {
        guard let latest = latestVersion else { return false }
        return latest.compare(currentVersion, options: .numeric) == .orderedDescending
    }

    var body: some View {
        if updateAvailable, let latest = latestVersion {
            Button("Update Available — v\(latest)") {
                NSWorkspace.shared.open(AppURLs.latestRelease)
            }
        } else if let status = statusText {
            Button(status) {}
                .disabled(true)
        } else {
            Button("Check for Updates…") {
                Task { await checkForUpdate() }
            }
        }
    }

    private func checkForUpdate() async {
        let fetched = await UpdateChecker.fetchLatestVersion()
        latestVersion = fetched
        if fetched == nil {
            statusText = L10n.tr("Update check failed — try again later")
        } else if !updateAvailable {
            statusText = UpdateStatusText.upToDate(version: currentVersion)
        } else {
            return
        }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        statusText = nil
    }
}

enum UpdateChecker {
    private static let releaseURL = URL(string: "https://api.github.com/repos/b451c/quickmd/releases/latest")!

    /// Fetches the latest release tag from GitHub. Returns version string (e.g. "1.3.3") or nil.
    static func fetchLatestVersion() async -> String? {
        do {
            var request = URLRequest(url: releaseURL)
            request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            request.timeoutInterval = 10
            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else { return nil }
            guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let tag = json["tag_name"] as? String else { return nil }
            // Strip leading "v" from tag (e.g. "v1.3.3" → "1.3.3")
            return tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
        } catch {
            return nil
        }
    }
}
#endif
