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
    static func run() {
        let store = FolderBrowserStore.shared
        guard let folder = chooseFolder(startingAt: store.folder) else { return }
        // In the sandbox the chooser's answer is also a folder grant: the
        // documents' pictures and links in it never ask.
        SandboxAccessManager.shared.registerUserChosenFolder(folder)
        UserDefaults.standard.set(true, forKey: RecentDocumentsSidebar.visibilityDefaultsKey)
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
                alert(emptyFolderMessage(name: name, isTruncated: store.isTruncated))
                return
            }
            DocumentOpener.open(file) { alert($0) }
        }
    }

    /// What Open Folder says when the folder gave it nothing to open. One
    /// whole sentence per case with the name AND its quotation marks inside
    /// the key, so a language puts its own marks around it („…” in Polish).
    static func emptyFolderMessage(name: String, isTruncated: Bool) -> String {
        let shown = LocalLinkSafety.displayName(name)
        return isTruncated ? L10n.tr("\u{201C}\(shown)\u{201D} is too large to list")
                           : L10n.tr("No Markdown files in \u{201C}\(shown)\u{201D}")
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
    /// and system list together, as the sidebar's trash button does).
    /// Created at `install()` in `applicationDidFinishLaunching`.
    static let shared = OpenRecentMenu(
        mainMenu: { NSApp.mainMenu },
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
    /// clear (`RecentDocumentsStore.installGates`).
    @MainActor
    func applicationDidFinishLaunching(_ notification: Notification) {
        OpenRecentMenu.shared.install()
        RecentDocumentsStore.shared.installGates()
    }
}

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

struct ToggleToCCommand: View {
    @FocusedValue(\.toggleToCAction) var toggleToCAction
    @FocusedValue(\.isReadingMode) var isReadingMode

    var body: some View {
        Button("Table of Contents") {
            toggleToCAction?()
        }
        .keyboardShortcut("t", modifiers: [.command, .shift])
        // Reading mode hides both sidebars without touching their flags; a
        // toggle now would only flip hidden state and surprise the reader later.
        .disabled(isReadingMode == true)
    }
}

struct ToggleDocumentListCommand: View {
    @FocusedValue(\.toggleDocumentListAction) var toggleDocumentListAction
    @FocusedValue(\.isReadingMode) var isReadingMode

    var body: some View {
        Button("Recent Documents") {
            toggleDocumentListAction?()
        }
        .keyboardShortcut("d", modifiers: [.command, .shift])
        .disabled(isReadingMode == true)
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
            statusText = Self.upToDateText(version: currentVersion)
        } else {
            return
        }
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        statusText = nil
    }

    /// The disabled menu item after a check that found this version current.
    /// `version` is the app's own ("1.18"), never a translated text.
    static func upToDateText(version: String) -> String {
        L10n.tr("You're up to date (v\(version))")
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
