import Foundation

/// Watches a single file for content changes (document auto-reload) using a
/// kqueue-backed DispatchSource — event-driven, zero CPU while idle.
///
/// Editors rarely write in place: VS Code, Zed, Sublime, vim and friends save
/// atomically (write a temp file, rename it over the original). That fires
/// .rename/.delete on the watched descriptor and leaves it pointing at the
/// dead inode. On those events the watcher re-opens the path and re-arms;
/// only when the path itself is gone does it report the file as missing.
///
/// A missing file is not the end: git checkout / stash pop, or an editor that
/// deletes and recreates after a pause, put it back at the same path later.
/// kqueue cannot watch a path that does not exist, so while the file is
/// missing a one-second main-queue timer checks whether the path exists again
/// (`access`, no descriptor); once it does, the watcher re-arms and reports a
/// (debounced) change. `onFileMissing` fires once per disappearance, never per
/// poll. Polling happens only while the path is ABSENT (ENOENT / ENOTDIR): a
/// path that exists but cannot be opened or seen (EACCES / EPERM — a sandbox
/// or permission denial, `chmod 000`) would fail the same way every second for
/// the life of the tab, so the watcher then reports `onFileUnreadable` instead
/// and does not poll (⌘R re-arms it). Until 1.14.4 that case was reported as
/// missing, and the window said "File no longer exists" about a file that is
/// right there.
///
/// All callbacks fire on the main queue (the DispatchSource and the debounce
/// both target `.main`). Changes are debounced 250 ms so an editor that
/// writes multiple times in quick succession coalesces into one reload.
///
/// Main-thread by convention, deliberately NOT @MainActor — SwiftUI view
/// callbacks that create/drive this are nonisolated on older SDKs and an
/// isolated call there is a hard compile error on the CI toolchain.
final class FileWatcher {

    /// Fired (debounced) when the file's content changed or the file was
    /// atomically replaced at the same path.
    var onChange: (() -> Void)?

    /// Fired when the file disappears from its path (moved or deleted and not
    /// re-created by an atomic save). If it comes back later, `onChange`
    /// follows.
    var onFileMissing: (() -> Void)?

    /// Fired when the file is at its path but cannot be opened (EACCES /
    /// EPERM) — at start, after an atomic replace, or when a missing file
    /// comes back without read permission. Not polled.
    var onFileUnreadable: (() -> Void)?

    /// What a document's text file is watched for: a write in place, a
    /// growth, and an atomic replace (delete / rename of the watched inode).
    static let contentEvents: DispatchSource.FileSystemEvent = [.write, .extend, .delete, .rename]
    /// What a TextBundle's PACKAGE is watched for (`DocumentFileWatch`): only
    /// the folder itself going away or being swapped. Never `.write`: on a
    /// folder that is every entry added, renamed or removed at its top level
    /// (an atomic save's temp file, `info.json`), which must not re-read the text.
    static let identityEvents: DispatchSource.FileSystemEvent = [.delete, .rename]

    private var source: DispatchSourceFileSystemObject?
    /// The watched path and what it is watched for (`start`).
    private(set) var url: URL?
    private(set) var events: DispatchSource.FileSystemEvent = FileWatcher.contentEvents
    private var debounce: DispatchWorkItem?
    /// Non-nil only while the file is missing (see the type comment).
    private var missingPoll: DispatchSourceTimer?
    /// Wait a a few ms before considering the file missing
    private var absenceTimer: DispatchSourceTimer?

    /// The file went missing and the watcher waits for it (the poll runs):
    /// what a TextBundle's watch asks when Source Edit lets go of the file
    /// (`DocumentFileWatch.ownershipEnded`).
    var isMissing: Bool { missingPoll != nil }

    #if DEBUG
    /// Every event the kernel delivered since `start` (tests: a watcher
    /// armed for identity events never receives a write, proved without
    /// waiting for "nothing happens").
    private(set) var deliveredEvents: DispatchSource.FileSystemEvent = []
    #endif

    private static let debounceInterval: TimeInterval = 0.25
    private static let missingPollInterval: TimeInterval = 1
    private static let absenceTimerInterval: TimeInterval = 0.025
    private static let absenceTimerDeadline: TimeInterval = 0.3

    deinit { stop() }

    func start(watching url: URL, events: DispatchSource.FileSystemEvent = FileWatcher.contentEvents) {
        stop()
        self.url = url
        self.events = events
        #if DEBUG
        deliveredEvents = []
        #endif
        let error = arm()
        if error != 0 { fileWentMissing(error) }
    }

    func stop() {
        debounce?.cancel()
        debounce = nil
        source?.cancel()  // cancel handler closes the descriptor
        source = nil
        stopAbsenceTimer()
        stopMissingPoll()
    }

    // MARK: - Private

    /// Opens the path and installs the kqueue source. Returns 0 when armed,
    /// otherwise `open(2)`'s errno — the caller decides what the failure means.
    private func arm() -> Int32 {
        guard let url else { return ENOENT }
        let fd = open(url.path, O_EVTONLY)
        guard fd >= 0 else { return errno }

        let src = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: fd,
            eventMask: events,
            queue: .main
        )
        src.setCancelHandler { close(fd) }
        src.setEventHandler { [weak self] in
            guard let self, let current = self.source else { return }
            #if DEBUG
            self.deliveredEvents.formUnion(current.data)
            #endif
            self.handle(events: current.data)
        }
        source = src
        src.resume()
        return 0
    }

    /// The path is not there (as opposed to there but off-limits).
    private static func isAbsence(_ error: Int32) -> Bool {
        error == ENOENT || error == ENOTDIR
    }

    /// Checks whether a briefly absent file has re-appeared, and stops the
    /// timer when it does. Reports the file missing once the deadline has
    /// passed: some programs, like vim, rename the original away before
    /// writing the new file in its place, so the path is absent for a moment
    /// on every save. This keeps that gap from flashing the missing-file
    /// banner and falls back to the one-second missing-file poll.
    private func startAbsenceTimer() {
        stopAbsenceTimer()
        let deadline = DispatchTime.now() + Self.absenceTimerDeadline
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.absenceTimerInterval,
                       repeating: Self.absenceTimerInterval,
                       leeway: .milliseconds(2))
        timer.setEventHandler { [weak self] in
            self?.checkAbsence(until: deadline)
        }
        absenceTimer = timer
        timer.resume()
    }

    private func stopAbsenceTimer() {
        absenceTimer?.cancel()
        absenceTimer = nil
    }

    private func checkAbsence(until deadline: DispatchTime) {
        guard url != nil else {
            stopAbsenceTimer()
            return
        }
        let error = arm()
        if error == 0 {
            stopAbsenceTimer()
            scheduleChange()
            return
        }
        if !Self.isAbsence(error) || DispatchTime.now() >= deadline {
            stopAbsenceTimer()
            fileWentMissing(error)
        }
    }

    /// Reports the disappearance ONCE; the poll that follows is silent. A file
    /// that is there but off-limits is reported as unreadable, not missing.
    private func fileWentMissing(_ error: Int32) {
        guard Self.isAbsence(error) else {
            onFileUnreadable?()
            return
        }
        // The poll first: the callback may stop this watcher (a TextBundle's
        // text file picked again, `DocumentFileWatch`), and a poll started
        // after it would outlive that stop.
        startMissingPoll()
        onFileMissing?()
    }

    private func startMissingPoll() {
        stopMissingPoll()
        let timer = DispatchSource.makeTimerSource(queue: .main)
        timer.schedule(deadline: .now() + Self.missingPollInterval,
                       repeating: Self.missingPollInterval,
                       leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            self?.pollMissingFile()
        }
        missingPoll = timer
        timer.resume()
    }

    private func stopMissingPoll() {
        missingPoll?.cancel()
        missingPoll = nil
    }

    private func pollMissingFile() {
        guard let url else { return stopMissingPoll() }
        if access(url.path, F_OK) != 0 {
            // Still absent: keep waiting. Not visible for another reason
            // (a parent folder became unreadable): give up, say so.
            if !Self.isAbsence(errno) {
                stopMissingPoll()
                onFileUnreadable?()
            }
            return
        }
        let error = arm()
        if error == 0 {
            stopMissingPoll()
            scheduleChange()
        } else if !Self.isAbsence(error) {
            // Back, but cannot be opened (EACCES / EPERM): retrying every
            // second would never succeed — stop, and say it is unreadable.
            stopMissingPoll()
            onFileUnreadable?()
        }
        // Absent again between `access` and `open`: already reported, keep polling.
    }

    private func handle(events: DispatchSource.FileSystemEvent) {
        if events.contains(.delete) || events.contains(.rename) {
            // Atomic save or a move. Drop the dead descriptor, then check the
            // path: a fresh file there means an editor save — re-arm and treat
            // as a change. An empty path means the document is really gone.
            source?.cancel()
            source = nil
            let error = arm()
            guard error == 0 else {
                if Self.isAbsence(error) {
                    startAbsenceTimer()
                } else {
                    onFileUnreadable?()
                }
                return
            }
            scheduleChange()
        } else if events.contains(.write) || events.contains(.extend) {
            scheduleChange()
        }
    }

    // MARK: - What the window says

    /// The banner a document window shows for a file the watcher lost.
    enum Problem: Equatable {
        case missing, unreadable

        /// One whole sentence per case, with the path or without one (no
        /// "this location" glued in for a missing path: a language words
        /// the two its own way).
        func bannerText(path: String?) -> String {
            switch (self, path) {
            case (.missing, let path?): return L10n.tr("File no longer exists at \(path)")
            case (.missing, nil): return L10n.tr("File no longer exists at this location")
            case (.unreadable, let path?): return L10n.tr("File can\u{2019}t be read at \(path)")
            case (.unreadable, nil): return L10n.tr("File can\u{2019}t be read at this location")
            }
        }
    }

    private func scheduleChange() {
        debounce?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.debounce = nil
            self?.onChange?()
        }
        debounce = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.debounceInterval, execute: work)
    }
}

/// Follows a document's TEXT FILE on disk (#73): what a document window
/// watches (`MarkdownView.startWatching`).
///
/// A plain file: ONE `FileWatcher` on the file, exactly as before.
///
/// A TextBundle: the same watcher on the text file (`text.md`: an in-place
/// write and an atomic save of it are seen as for any file), plus one on the
/// PACKAGE folder for `identityEvents` only (it went away or was swapped).
/// An app that saves the whole package by renaming the old one away and the
/// new one in leaves the old `text.md` untouched (its descriptor sees
/// nothing); the package's descriptor sees the rename, its watcher re-arms on
/// the folder now at the path, and the text watcher is armed again on THAT
/// folder's text file, which is then read. The package is never watched for
/// `.write` and `assets/` is never watched or listed, so a picture added or
/// rewritten reads nothing; nothing of ours renames or deletes the package,
/// so no event of ours comes back (Source Edit writes `text.md` in place).
///
/// When the text file is gone but the package is still there (another app
/// renamed `text.md` to `text.markdown`), the text file is picked again
/// with THE rule over the package's top-level names and kinds
/// (`DocumentLocation.repicked`); the window follows it (`onLocationChange`)
/// without a "missing" banner. Not while `mayRepick` says no (Source Edit
/// owns the file): then the banner, as for a plain file, until Source Edit
/// lets go (`ownershipEnded`), which picks again at once.
///
/// Main-thread by convention, like `FileWatcher`. The callbacks capture what
/// the caller gives them; this type holds no window.
final class DocumentFileWatch {
    /// The document's text changed on disk: read it at this location's `contentURL`.
    var onChange: ((DocumentLocation) -> Void)?
    var onFileMissing: (() -> Void)?
    var onFileUnreadable: (() -> Void)?
    /// The text file was picked again; `onChange` follows with the same location.
    var onLocationChange: ((DocumentLocation) -> Void)?
    /// Whether the text file may be picked again now.
    var mayRepick: () -> Bool = { true }
    /// The package's text-file candidates (a seam for tests).
    var listChildren: (URL) -> [(name: String, isRegularFile: Bool)]? = { TextBundle.textFileCandidates(of: $0)?.candidates }

    /// The location being followed: the one started with, or the one picked since.
    private(set) var location: DocumentLocation?
    private var text: FileWatcher?
    private var package: FileWatcher?

    deinit { stop() }

    func start(_ location: DocumentLocation) {
        stop()
        self.location = location
        if let packageURL = location.packageURL {
            let watcher = FileWatcher()
            watcher.onChange = { [weak self] in self?.packageReplaced() }
            watcher.onFileMissing = { [weak self] in self?.onFileMissing?() }
            watcher.onFileUnreadable = { [weak self] in self?.onFileUnreadable?() }
            package = watcher
            watcher.start(watching: packageURL, events: FileWatcher.identityEvents)
        }
        watchText(location)
    }

    func stop() {
        text?.stop()
        text = nil
        package?.stop()
        package = nil
    }

    /// Source Edit let go of the text file (`mayRepick` says yes again). A
    /// TextBundle's text file that went missing while it was owned (another
    /// app renamed `text.md` to `text.markdown`) is picked again NOW, by
    /// starting over as ⌘R does (`start` picks): before, the window kept a
    /// false "no longer exists" banner and followed nothing until ⌘R.
    /// Nothing for a plain file (its banner is true) or a text file that is
    /// there.
    func ownershipEnded() {
        guard let location, location.isTextBundle, text?.isMissing == true else { return }
        start(location)
    }

    /// What is watched, for the tests: path and event mask per watcher, the
    /// text file first.
    var watched: [(path: String, events: DispatchSource.FileSystemEvent)] {
        [text, package].compactMap { watcher in
            guard let watcher, let url = watcher.url else { return nil }
            return (url.path, watcher.events)
        }
    }

    // MARK: - Private

    private func watchText(_ location: DocumentLocation) {
        text?.stop()
        let watcher = FileWatcher()
        watcher.onChange = { [weak self] in
            guard let self, let location = self.location else { return }
            self.onChange?(location)
        }
        watcher.onFileMissing = { [weak self] in self?.textFileWentMissing() }
        watcher.onFileUnreadable = { [weak self] in self?.onFileUnreadable?() }
        text = watcher
        watcher.start(watching: location.contentURL)
    }

    private func textFileWentMissing() {
        guard let repicked = repick() else {
            onFileMissing?()
            return
        }
        follow(repicked)
        onChange?(repicked)
    }

    /// The package at the path is another folder now (or came back): its
    /// text file is picked by the rule (the current name when nothing else
    /// qualifies), watched, and read.
    private func packageReplaced() {
        guard let current = location else { return }
        if let repicked = repick() {
            follow(repicked)
        } else {
            watchText(current)
        }
        if let location { onChange?(location) }
    }

    private func follow(_ repicked: DocumentLocation) {
        location = repicked
        watchText(repicked)
        onLocationChange?(repicked)
    }

    private func repick() -> DocumentLocation? {
        guard let location, let packageURL = location.packageURL, mayRepick(),
              let children = listChildren(packageURL) else { return nil }
        return location.repicked(among: children)
    }
}
