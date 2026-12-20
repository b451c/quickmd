import SwiftUI
import AppKit

// MARK: - Recent Documents Sidebar

/// Left sidebar listing documents opened in this session — and, after
/// File ▸ Open Folder (#62), the Markdown files of that folder above them.
/// Clicking a row opens the file in QuickMD (`DocumentOpener`).
///
/// With no folder open the sidebar is exactly the 1.15 one: that branch of
/// `body` is kept as it was. Rows are plain `Text` inside the `LazyVStack`,
/// never `.textSelection` (constraints, first section); `.onHover` is right
/// here — window chrome, not a document row.
///
/// Originally contributed by COSMAX-JYP (https://github.com/COSMAX-JYP/quickmd).
struct RecentDocumentsSidebar: View {
    /// The `@AppStorage` key of "the Documents sidebar is shown" (all
    /// windows): Open Folder sets it from outside any window.
    static let visibilityDefaultsKey = ColumnFloor.documentListVisibleKey

    @ObservedObject var store: RecentDocumentsStore = .shared
    @ObservedObject var folders: FolderBrowserStore = .shared
    let theme: MarkdownTheme
    let currentURL: URL?
    let onCollapse: () -> Void
    /// A row's file could not be opened: the message, for this window's toast.
    let onOpenFailed: (String) -> Void
    /// The current document's path as the disk spells it (symlinks, case),
    /// computed once per document off the main thread — the folder's
    /// listing is built on the canonical root, so a document opened as
    /// `/tmp/x.md` still finds its `/private/tmp/x.md` row. No I/O in rows.
    @State private var canonicalCurrentPath: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Image(systemName: "doc.text")
                    .font(.system(size: 12))
                    .foregroundColor(.secondary)
                Text("Documents")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundColor(.secondary)
                    // Two header buttons now share the row; at the 160 pt minimum
                    // width the title must keep its single line, not wrap.
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                Spacer(minLength: 4)
                // Same symbol as the overlay capsule; inverse verb. Not xmark — that's row-remove.
                Button {
                    onCollapse()
                } label: {
                    Image(systemName: "sidebar.leading")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(3)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Hide recent documents (⇧⌘D)")
                .accessibilityLabel("Hide recent documents")
                if !store.documents.isEmpty {
                    Button {
                        store.clear()
                    } label: {
                        Image(systemName: "trash")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                            .padding(3)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("Clear list")
                    // Icon-only: without it accessibility reads the symbol's
                    // default label, not what the button does.
                    .accessibilityLabel("Clear list")
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)

            Divider()

            if let folder = folders.folder {
                ScrollView {
                    // Every row id in this stack comes from `SidebarRowID`;
                    // a file may be in both sections.
                    LazyVStack(alignment: .leading, spacing: 0) {
                        folderSection(folder)
                        if !store.documents.isEmpty {
                            Text("Recent")
                                .font(.system(size: 10))
                                .foregroundColor(.secondary)
                                .lineLimit(1)
                                .padding(.horizontal, 12)
                                .padding(.top, 10)
                                .padding(.bottom, 2)
                            recentRows
                        }
                    }
                    .padding(.vertical, 4)
                }
            } else if store.documents.isEmpty {
                Spacer(minLength: 0)
                Text("No documents opened yet")
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 12)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(store.documents, id: \.absoluteString) { url in
                            DocumentRow(
                                url: url,
                                isCurrent: RecentDocumentsStore.isSameDocument(currentURL, url),
                                theme: theme,
                                onOpen: { openDocument(url) },
                                onRemove: { store.remove(url) }
                            )
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
        .frame(maxHeight: .infinity)
        .background(theme.backgroundColor.opacity(0.5))
        // The remembered folder comes back on the first appearance (once per
        // process; the store does the I/O off the main thread).
        .task { await folders.restore() }
        .task(id: currentURL) {
            let url = currentURL
            let canonical = await Task.detached(priority: .utility) {
                url.map { FolderAccessBroker.canonicalPath($0) }
            }.value
            // A newer document's task replaced this one: its answer stands.
            guard !Task.isCancelled else { return }
            canonicalCurrentPath = canonical
        }
    }

    /// The recent rows, as in the no-folder branch, under the folder's
    /// list — with ids of their own (`SidebarRowID.recent`).
    private var recentRows: some View {
        ForEach(store.documents, id: \.sidebarRecentRowID) { url in
            DocumentRow(
                url: url,
                isCurrent: isCurrent(url),
                theme: theme,
                onOpen: { openDocument(url) },
                onRemove: { store.remove(url) }
            )
        }
    }

    /// The open folder: its header, then every folder that holds Markdown
    /// files (the root's without a header of its own).
    @ViewBuilder
    private func folderSection(_ folder: URL) -> some View {
        FolderHeaderRow(folder: folder, onClose: { folders.close() })
        if folders.isUnreadable {
            // Kept (restored, or listed before): the last listing, if any,
            // stays below.
            folderNote(Text("Can\u{2019}t read this folder"))
        }
        if folders.groups.isEmpty {
            // Only a COMPLETE scan may say there are none.
            if !folders.isLoading && !folders.isUnreadable {
                folderNote(folders.isTruncated ? Text("This folder is too large to list") : Text("No Markdown files"))
            }
        } else {
            ForEach(folders.groups, id: \.rowID) { group in
                if !group.relativePath.isEmpty {
                    Text(group.relativePath)
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                        .padding(.horizontal, 12)
                        .padding(.top, 8)
                        .padding(.bottom, 2)
                }
                ForEach(group.files, id: \.sidebarFolderRowID) { url in
                    FolderFileRow(url: url, isCurrent: isCurrentInFolder(url), theme: theme,
                                  onOpen: { openDocument(url) })
                }
            }
            if let note = folders.truncatedNote {
                folderNote(Text(verbatim: note))
            }
        }
    }

    /// A quiet line in the folder section. A `Text`, never a String: the
    /// fixed notes are keys SwiftUI looks up, the counted one comes looked up.
    private func folderNote(_ text: Text) -> some View {
        text
            .font(.system(size: 11))
            .foregroundColor(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
    }

    private func isCurrent(_ url: URL) -> Bool {
        RecentDocumentsStore.isSameDocument(currentURL, url)
    }

    /// Listing URLs are canonical (see `canonicalCurrentPath`).
    private func isCurrentInFolder(_ url: URL) -> Bool {
        (canonicalCurrentPath != nil && canonicalCurrentPath == url.path) || isCurrent(url)
    }

    private func openDocument(_ url: URL) {
        DocumentOpener.open(url, onFailure: onOpenFailed)
    }
}

// MARK: - Opening

/// The ONE way a sidebar row (folder file or recent document), Open Folder,
/// the Open Recent repair or a local Markdown link opens a file: in QuickMD
/// itself, as Finder would — a tab, or a window with "Open documents in
/// separate windows" on; an already open document gets its tab selected. A
/// failure is reported (`onFailure`, on the main queue, with the Local links
/// wording) instead of the pre-1.16 debug-only assertion: the sandbox may
/// have dropped a recent file's access, a listed file may have been removed
/// a moment ago. A success tells the recent list (`noteOpenedAgain`): an
/// already open document that a clear or a remove took off the lists is
/// listed again, because the reader opened it.
///
/// The sandboxed build (1.18.1) opens a file its own recent list holds a
/// bookmark for THROUGH that bookmark (`RecentFileOpening`: resolved off the
/// main thread, access started and held by `RecentFileAccess`, the resolved
/// file opened, the bookmark made again when stale); anything else by its
/// path, as before. After a failed open (its one message) a listed file that
/// is gone leaves the own list and the sidebar (`dropIfGone`), as the
/// system's list let a deleted file go in 1.18.0. A listed file in a Trash
/// counts as deleted: it is never opened from there nor followed there
/// (`RecentFileOpening.plan`), with the same one message. The unsandboxed
/// build takes the path every time.
enum DocumentOpener {
    static func open(_ url: URL, onFailure: @escaping (String) -> Void) {
        guard SandboxAccessManager.isSandboxed else {
            return openFile(url, onFailure: onFailure)
        }
        if Thread.isMainThread {
            MainActor.assumeIsolated { openThroughOwnList(url, onFailure: onFailure) }
        } else {
            DispatchQueue.main.async {
                MainActor.assumeIsolated { openThroughOwnList(url, onFailure: onFailure) }
            }
        }
    }

    @MainActor
    private static func openThroughOwnList(_ url: URL, onFailure reportFailure: @escaping (String) -> Void) {
        // One message, then a listed file that is gone (deleted, not on a
        // volume that is away) leaves the list and its row, judged off the
        // main thread (`RecentDocumentsStore.dropIfGone`).
        let onFailure: (String) -> Void = { message in
            reportFailure(message)
            MainActor.assumeIsolated { RecentDocumentsStore.shared.dropIfGone(url) }
        }
        let route = RecentFileOpening.route(isSandboxed: true, bookmark: OwnRecentList.shared.bookmark(for: url))
        guard case .bookmark(let bookmark) = route else {
            return openFile(url, onFailure: onFailure)
        }
        RecentFileOpening.resolutionQueue.async {
            let resolved = try? ReadOnlyBookmark.resolve(bookmark)
            // Where a Trash holds the file (it touches the file system: here,
            // off the main thread); the stored path only when it is tried.
            let resolvedInTrash = resolved.map { RecentFilePresence.isInTrash($0.url) } ?? false
            let trash = RecentFileOpening.TrashLook(
                stored: (resolved == nil || resolvedInTrash) && RecentFilePresence.isInTrash(url),
                resolved: resolvedInTrash)
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    let plan = RecentFileOpening.plan(stored: url, resolved: resolved?.url,
                                                      isStale: resolved?.isStale ?? false, trash: trash,
                                                      shown: NSDocumentController.shared.documents.compactMap(\.fileURL))
                    guard plan.opens else {
                        return onFailure(LocalLinkOpening.message(for: .openFailed, name: url.lastPathComponent))
                    }
                    let begun = plan.startsAccess && RecentFileAccess.shared.begin(plan.target)
                    if plan.moved {
                        RecentDocumentsStore.shared.entryMoved(from: url, to: plan.target)
                    } else if plan.remakesBookmark {
                        OwnRecentList.shared.refreshBookmark(for: plan.target)
                    }
                    openFile(plan.target, onFailure: onFailure) {
                        RecentFileAccess.shared.openFailed(plan.target, begun: begun)
                    }
                }
            }
        }
    }

    /// The open itself, as 1.18.0 does it; `failed` runs on the main queue
    /// before the failure is reported.
    private static func openFile(_ url: URL, onFailure: @escaping (String) -> Void,
                                 failed: (@MainActor () -> Void)? = nil) {
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.open(
            [url],
            withApplicationAt: Bundle.main.bundleURL,
            configuration: config,
            completionHandler: { _, error in
                guard error != nil else {
                    Task { @MainActor in RecentDocumentsStore.shared.noteOpenedAgain(url) }
                    return
                }
                let message = LocalLinkOpening.message(for: .openFailed, name: url.lastPathComponent)
                DispatchQueue.main.async {
                    if let failed { MainActor.assumeIsolated { failed() } }
                    onFailure(message)
                }
            }
        )
    }
}

// MARK: - Folder rows

/// The open folder's name, its path as help, and Close Folder on hover.
private struct FolderHeaderRow: View {
    let folder: URL
    let onClose: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "folder")
                .font(.system(size: 12))
                .foregroundColor(.secondary)
            Text(folder.lastPathComponent)
                .font(.system(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if isHovered {
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Close Folder")
                .accessibilityLabel("Close Folder")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovered = hovering
        }
        .help(folder.path)
    }
}

/// A file of the open folder: the recent row's look on one line (name only),
/// no remove button — the folder decides what is listed.
private struct FolderFileRow: View {
    let url: URL
    let isCurrent: Bool
    let theme: MarkdownTheme
    let onOpen: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.plaintext")
                .font(.system(size: 11))
                .foregroundColor(isCurrent ? .accentColor : .secondary)
            Text(url.lastPathComponent)
                .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                .foregroundColor(theme.textColor)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isCurrent
                      ? Color.accentColor.opacity(0.18)
                      : (isHovered ? Color.gray.opacity(0.12) : Color.clear))
                .padding(.horizontal, 4)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .help(url.path)
    }
}

// MARK: - Row

private struct DocumentRow: View {
    let url: URL
    let isCurrent: Bool
    let theme: MarkdownTheme
    let onOpen: () -> Void
    let onRemove: () -> Void
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: "doc.plaintext")
                .font(.system(size: 11))
                .foregroundColor(isCurrent ? .accentColor : .secondary)

            VStack(alignment: .leading, spacing: 1) {
                Text(url.lastPathComponent)
                    .font(.system(size: 12, weight: isCurrent ? .semibold : .regular))
                    .foregroundColor(theme.textColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(url.deletingLastPathComponent().path)
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            if isHovered {
                Button {
                    onRemove()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                        .padding(2)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Remove from list")
                // The symbol's default label is "Close" (AX dump of the GUI
                // run); the folder header's button says "Close Folder".
                .accessibilityLabel("Remove from list")
                .transition(.opacity)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .background(
            RoundedRectangle(cornerRadius: 4)
                .fill(isCurrent
                      ? Color.accentColor.opacity(0.18)
                      : (isHovered ? Color.gray.opacity(0.12) : Color.clear))
                .padding(.horizontal, 4)
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onOpen()
        }
        .onHover { hovering in
            isHovered = hovering
        }
        .help(url.path)
    }
}

// MARK: - Resize Handle

/// Thin vertical handle for resizing the documents sidebar by drag.
struct SidebarResizeHandle: View {
    @Binding var width: Double
    let minWidth: Double
    let maxWidth: Double
    /// The widest a drag starting at the given width may go (where the
    /// document column of any visible window would drop under its floor),
    /// asked once as the drag starts — no window changes during it.
    /// Nil: `maxWidth`.
    var dragLimit: ((Double) -> Double)? = nil
    /// Where the running drag started and how far it may go.
    @State private var startWidth: Double?
    @State private var limit: Double?
    /// True while a drag runs. Gesture state: SwiftUI puts it back when the
    /// drag ends AND when it is cancelled (`onEnded` never runs then), and
    /// that clears the two above — a cancelled drag must not hand its start
    /// and limit to the next one.
    @GestureState private var isDragging = false
    /// Right to left the sidebar is at the right, its handle on its left.
    @Environment(\.layoutDirection) private var layoutDirection

    var body: some View {
        ZStack {
            Rectangle()
                .fill(Color.gray.opacity(0.18))
                .frame(width: 1)

            Rectangle()
                .fill(Color.clear)
                .frame(width: 6)
                .contentShape(Rectangle())
                .onHover { hovering in
                    if hovering {
                        NSCursor.resizeLeftRight.set()
                    } else {
                        NSCursor.arrow.set()
                    }
                }
                .gesture(
                    // Measured in the window's space: the handle moves with
                    // the edge it drags, and in its own space the edge
                    // followed the pointer at half speed.
                    DragGesture(minimumDistance: 0, coordinateSpace: .global)
                        .updating($isDragging) { _, dragging, _ in dragging = true }
                        .onChanged { value in
                            if startWidth == nil {
                                startWidth = width
                                limit = min(maxWidth, dragLimit?(width) ?? maxWidth)
                            }
                            width = ColumnFloor.draggedWidth(start: startWidth ?? width,
                                                             travel: Double(value.translation.width),
                                                             direction: layoutDirection,
                                                             range: minWidth...maxWidth, limit: limit ?? maxWidth)
                        }
                )
                .onChange(of: isDragging) { dragging in
                    guard !dragging else { return }
                    startWidth = nil
                    limit = nil
                }
        }
        .frame(width: 6)
    }
}
