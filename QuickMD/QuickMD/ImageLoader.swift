//
//  ImageLoader.swift
//  QuickMD
//
//  One loading path for every image source a Markdown image can name — a
//  local file, an http(s) URL or an inline `data:` URL (#32) — shared by the
//  on-screen block (`ImageBlockView`), the click-to-enlarge preview and the
//  print/PDF path (`PrintableImageView`).
//
//  Why one loader instead of the previous three code paths:
//  - Remote images used SwiftUI `AsyncImage`, which never downsampled, kept
//    nothing across row re-creation (NSTableView cell reuse resets `@State`,
//    so every scroll-back re-downloaded and flashed the placeholder) and
//    cannot decode SVG — and shields.io badges are SVG.
//  - `data:` URLs were not handled at all.
//  - PDF export loaded only absolute file paths, so relative images (the
//    common case) always printed as a placeholder.
//
//  Decoding happens off the main thread for on-screen images; the main thread
//  only ever does a cache lookup. Kept out of the view files (AppKit is fine,
//  as in `SVGImageDecoder`) so the unit-test target can compile it.
//

import AppKit
import ImageIO

// MARK: - Image source

/// Where an image URL from the document points. Resolution is pure — no I/O —
/// so it is cheap enough to run in a view's `init` on every body evaluation.
enum ImageSource: Sendable {
    case file(URL)
    case remote(URL)
    case data(DataImageURI)

    /// Order matters: `data:` first (a payload may contain anything, including
    /// "http://"), then the network schemes, then file URLs and paths.
    ///
    /// Paths are CommonMark link destinations, i.e. URLs: `a%20b.png` names the
    /// file "a b.png", so `%XX` escapes are decoded here. A file literally
    /// called `a%20b.png` is still found — `ImageLoader.fileCandidates` adds
    /// the undecoded path as a fallback.
    ///
    /// Defensive against what the parser may hand over (`![]( data:…)`,
    /// `![](<data:…>)`): classification runs on `normalized(raw)`, a slice —
    /// never a copy — of the string. Without it such a `data:` URL fell
    /// through to the path branch, i.e. `removingPercentEncoding` +
    /// `appendingPathComponent` over megabytes on the main thread (~50 ms per
    /// row init). For the same reason the non-`data:` branches refuse strings
    /// no real path or URL is that long.
    static func resolve(_ raw: String, documentURL: URL?) -> ImageSource? {
        let trimmed = normalized(raw)
        if DataImageURI.hasDataScheme(trimmed) {
            return DataImageURI.parse(trimmed).map { .data($0) }
        }
        let byteCount = trimmed.utf8.count
        if hasASCIIPrefix(trimmed, "http://") || hasASCIIPrefix(trimmed, "https://") {
            guard byteCount <= maxURLBytes else { return nil }
            return URL(string: String(trimmed)).map { .remote($0) }
        }
        guard byteCount <= maxPathBytes else { return nil }
        let destination = String(trimmed)
        if hasASCIIPrefix(destination, "file://") {
            guard let url = URL(string: destination), url.isFileURL else { return nil }
            return .file(url)
        }
        let path = destination.removingPercentEncoding ?? destination
        if destination.hasPrefix("/") {
            return .file(URL(fileURLWithPath: path))
        }
        guard let documentURL else { return nil }
        return .file(documentURL.deletingLastPathComponent().appendingPathComponent(path))
    }

    /// No file path is longer than this (PATH_MAX is 1024 on macOS; 4096 leaves
    /// room for percent-escapes).
    static let maxPathBytes = 4096
    /// Remote URLs get more room (signed CDN URLs run to a few KB), still far
    /// below anything that would make `URL(string:)` a measurable cost.
    static let maxURLBytes = 32 * 1024

    /// The destination with ASCII whitespace trimmed (at most 64 bytes per
    /// side, so a payload that ENDS in megabytes of whitespace is not walked)
    /// and one surrounding `<…>` pair removed. O(1) in the string's length;
    /// the result is a slice of `raw`'s storage.
    static func normalized(_ raw: String) -> Substring {
        let utf8 = raw.utf8
        var start = utf8.startIndex
        var end = utf8.endIndex
        var steps = 0
        while start < end, steps < 64, isASCIIWhitespace(utf8[start]) {
            start = utf8.index(after: start)
            steps += 1
        }
        steps = 0
        while start < end, steps < 64, isASCIIWhitespace(utf8[utf8.index(before: end)]) {
            end = utf8.index(before: end)
            steps += 1
        }
        if start < end, utf8[start] == UInt8(ascii: "<"),
           utf8[utf8.index(before: end)] == UInt8(ascii: ">"),
           utf8.index(after: start) < end {
            start = utf8.index(after: start)
            end = utf8.index(before: end)
        }
        return raw[start..<end]
    }

    private static func isASCIIWhitespace(_ byte: UInt8) -> Bool {
        byte == 0x20 || byte == 0x09 || byte == 0x0A || byte == 0x0D || byte == 0x0C
    }

    /// Case-insensitive ASCII prefix test over the first `prefix.utf8.count`
    /// bytes only — `raw` may be a multi-megabyte `data:` string.
    static func hasASCIIPrefix<S: StringProtocol>(_ raw: S, _ prefix: String) -> Bool {
        var iterator = raw.utf8.makeIterator()
        for expected in prefix.utf8 {
            guard let byte = iterator.next() else { return false }
            let lower = (UInt8(ascii: "A")...UInt8(ascii: "Z")).contains(byte) ? byte + 32 : byte
            guard lower == expected else { return false }
        }
        return true
    }
}

// MARK: - Failures

enum ImageLoadFailure: Error, Equatable {
    /// No file at the resolved path (nor at the undecoded fallback).
    case notFound
    /// The file exists but could not be loaded — usually the sandbox. Carries
    /// the file that exists, so the view can ask for access to ITS folder.
    case unreadable(URL)
    /// Bytes arrived but are not an image ImageIO or CoreSVG can draw.
    case undecodable
    /// `data:` payload or remote response over the 64 MiB cap.
    case tooLarge
    /// A `data:` URL whose media type is not `image/*`.
    case notAnImage
    /// Transport error or a non-2xx HTTP status.
    case network

    /// The file to ask folder access for, or nil when the failure is final.
    /// Only an `.unreadable` file, and only in the sandbox: unsandboxed
    /// (GitHub/Homebrew build) it is a POSIX permission (`chmod 000`) that a
    /// folder panel cannot fix — the broker never asks there, so a Grant
    /// button would do nothing; the picture shows the plain error instead.
    func folderAccessFile(isSandboxed: Bool) -> URL? {
        guard isSandboxed, case .unreadable(let file) = self else { return nil }
        return file
    }
}

// MARK: - Loader

enum ImageLoader {
    /// On-screen tier: 2× the 600 pt column cap. Cached.
    static let displayMaxPixel = 1200
    /// Print/PDF tier. Cached separately — `generateMultiPagePDF` renders every
    /// block twice (measure, then draw), so the second pass is a cache hit.
    static let printMaxPixel = 2000
    /// Click-to-enlarge tier. Deliberately NOT cached: one image at a time,
    /// up to 64 MB of bitmap each.
    static let previewMaxPixel = 4096
    /// Same cap as `DataImageURI.maxEncodedBytes`, for remote responses.
    static let maxRemoteBytes = 64 * 1024 * 1024

    /// What the caches hold: the image, plus — for local files — which file was
    /// decoded and its `FileStamp` taken before the decode, so an image edited
    /// or replaced on disk is re-decoded the next time its row loads (the
    /// behaviour before the cache, when every row re-creation decoded from
    /// disk) or looks again (`picturesMayHaveChanged`).
    final class Entry {
        let image: NSImage
        let fileURL: URL?
        let fileStamp: FileStamp?

        init(image: NSImage, fileURL: URL? = nil, fileStamp: FileStamp? = nil) {
            self.image = image
            self.fileURL = fileURL
            self.fileStamp = fileStamp
        }
    }

    /// The file a picture was decoded from, as `stat(2)` sees it: device,
    /// inode, size and modification time to the nanosecond. Read fresh every
    /// time, NEVER through a URL's resource values: a stored `URL` instance
    /// keeps the values it read once, and off the main thread (the decode
    /// tasks) no run-loop turn ever flushes them — probed 2026-12-14: the
    /// stored entry URL kept answering the old date after the file's date
    /// moved an hour, so an edited picture was never decoded again while it
    /// was cached. Device and inode catch a file REPLACED by another that
    /// carries the same date (a package swap, a copy that keeps dates); the
    /// size most writes within one timestamp tick. Links followed (`stat`):
    /// the stamp is the picture's, not the link's.
    ///
    /// Equal = the same file in the same state (device, inode, size, date);
    /// `isRacy` says how far the stamp can be trusted and is no part of it.
    struct FileStamp: Equatable, Sendable {
        let device: Int64
        let inode: UInt64
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
        /// Taken within `racyWindow` of the file's date (or up to `clockSkew`
        /// before it): a write in the same timestamp tick, after the stamp,
        /// would leave the date as it is — on a volume with whole-second or two-second dates
        /// (HFS+, exFAT) even a write of the same size. Such a stamp is never
        /// trusted (`isCurrent`): the next look decodes again and stamps
        /// anew, until the file's date is old enough. Git's "racy" rule.
        let isRacy: Bool

        /// Nil when there is nothing to stat (gone, or a folder above it may
        /// not be searched).
        init?(path: String) {
            var info = stat()
            guard stat(path, &info) == 0 else { return nil }
            device = Int64(info.st_dev)
            inode = UInt64(info.st_ino)
            size = Int64(info.st_size)
            seconds = info.st_mtimespec.tv_sec
            nanoseconds = info.st_mtimespec.tv_nsec
            isRacy = Self.isRacy(modified: TimeInterval(seconds) + TimeInterval(nanoseconds) / 1e9,
                                 takenAt: Date().timeIntervalSince1970)
        }

        /// How close to the file's date a stamp may be taken and still not
        /// be trusted: exFAT's two-second dates, plus a margin for a clock
        /// that differs from the volume's (a network share).
        static let racyWindow: TimeInterval = 3

        /// How far AHEAD of this Mac's clock a file written just now can be
        /// dated: a write takes "now" from the clock of the machine that
        /// wrote it, and a network share's server may run ahead. Five
        /// minutes is Kerberos' default limit for clock skew, beyond which an
        /// authenticated SMB share stops working at all. A date further ahead
        /// was SET (a camera whose clock or time zone is ahead, a wrong camera
        /// year, `touch -t`, a copy that keeps such a date): no write now
        /// carries it, and a write would move it, so the stamp is trusted.
        /// Before, any date ahead counted as "written just now" for as long as
        /// it stayed ahead (for ever, for a wrong year): never served from the
        /// cache, so 5 rows scrolled back in were 5 decodes (rev-b4).
        static let clockSkew: TimeInterval = 300

        /// A stamp taken at `takenAt` of a file dated `modified` (both Unix
        /// seconds) is racy when less than `racyWindow` lies between them, or
        /// the date is later than the stamp by less than `clockSkew` (the
        /// writer's clock ahead of ours).
        static func isRacy(modified: TimeInterval, takenAt: TimeInterval) -> Bool {
            let age = takenAt - modified
            return age < racyWindow && age > -clockSkew
        }

        static func == (lhs: FileStamp, rhs: FileStamp) -> Bool {
            lhs.device == rhs.device && lhs.inode == rhs.inode && lhs.size == rhs.size
                && lhs.seconds == rhs.seconds && lhs.nanoseconds == rhs.nanoseconds
        }
    }

    /// The "look again" decision for a cached picture: shown again only
    /// when the file it was decoded from is that file, unchanged (its stamp
    /// now equal to the one taken before the decode), and that stamp was
    /// taken safely after the file's date (`FileStamp.isRacy`). Anything
    /// unknown on either side (gone now, no stamp recorded) decodes again.
    static func isCurrent(cached: FileStamp?, now: FileStamp?) -> Bool {
        guard let cached, let now, !cached.isRacy else { return false }
        return cached == now
    }

    /// Posted by a window that re-read its document from disk
    /// (`MarkdownView.reloadFromDisk`: the watcher, a package swap, ⌘R);
    /// `object` is the FOLDER its pictures resolve from
    /// (`DocumentLocation.baseFolder`: the bundle, or the plain file's
    /// folder). Every loaded local picture resolved from that folder looks
    /// again (`PictureView`, `isBaseFolder(_:of:)`): one `stat` and a cache
    /// hit when the file is unchanged (nothing redrawn), the new picture when
    /// it changed, what a fresh open shows when it is gone. The table reuses
    /// cells and `.task(id:)` is keyed by the link as written, so without
    /// this a reload kept showing the old picture. The folder, not the text
    /// file: a reload that picked a bundle's text file again (`text.md` ->
    /// `text.markdown`) names the new file while the rows still hold the one
    /// they were rendered with (rev-b3). Another window whose document shares
    /// the folder looks again too: one `stat` per picture.
    static let picturesMayHaveChanged = Notification.Name("QuickMD.ImageLoader.picturesMayHaveChanged")

    /// A `picturesMayHaveChanged` notification is for the pictures of the
    /// document at `documentURL` (its text file): the folder it names is
    /// that file's folder, by standardized path. Never for an untitled
    /// document or a notification without a URL.
    static func isBaseFolder(_ object: Any?, of documentURL: URL?) -> Bool {
        guard let folder = object as? URL, let documentURL else { return false }
        return folder.standardizedFileURL.path == documentURL.deletingLastPathComponent().standardizedFileURL.path
    }

    #if DEBUG
    /// Local files decoded (`decodeFile`), for tests: an unchanged file that
    /// looks again decodes nothing (constraint 28: a work counter, not a
    /// clock). Counted per test folder (`FileDecodeCounter`).
    static let fileDecodes = FileDecodeCounter()
    #endif

    /// `NSCache` keyed by `NSString`: a lookup bridges the caller's String
    /// without copying it, and when that String is the parser's own storage
    /// the hash/compare is cheap (measured 2026-10-01: 0.3 µs per lookup for a
    /// 5 MB `data:` URL vs 4 ms for a Swift `Dictionary<String, _>`, which
    /// hashes every byte). For the same reason keys are never built by string
    /// concatenation, and each pixel tier has its own cache instead of a
    /// composite "tier|url" key.
    private static let displayCache = makeCache()
    private static let printCache = makeCache()

    /// Failures of `data:` and remote images, keyed like the image caches
    /// (raw string bridged to NSString), so a re-created failing row starts at
    /// the error view instead of the 100 pt spinner — which would report one
    /// height, then another, and make the list compensate on every
    /// scroll-back. Local files are never negatively cached: a missing file
    /// may appear later. Network failures expire (the machine may have been
    /// offline for a moment); undecodable bytes do not change.
    private final class FailureEntry {
        let failure: ImageLoadFailure
        let expires: Date?
        init(_ failure: ImageLoadFailure, expires: Date?) {
            self.failure = failure
            self.expires = expires
        }
    }

    private static let failureCache = ImageCache<FailureEntry>(countLimit: 512)

    static let networkFailureLifetime: TimeInterval = 60

    /// A failure known WITHOUT I/O: a `data:` URL whose header says it is not
    /// an image or whose byte count is over the cap, or a recorded failure of
    /// a `data:` / remote image. Cheap enough for a view's `init`.
    static func knownFailure(for raw: String, source: ImageSource) -> ImageLoadFailure? {
        switch source {
        case .file:
            return nil
        case .data(let uri):
            if !uri.isImage { return .notAnImage }
            if uri.encodedByteCount > DataImageURI.maxEncodedBytes { return .tooLarge }
        case .remote:
            break
        }
        guard let entry = failureCache.object(forKey: raw as NSString) else { return nil }
        if let expires = entry.expires, expires < Date() { return nil }
        return entry.failure
    }

    private nonisolated static func recordFailure(_ failure: ImageLoadFailure, raw: String) {
        let expires = failure == .network ? Date().addingTimeInterval(networkFailureLifetime) : nil
        failureCache.setObject(FailureEntry(failure, expires: expires), forKey: raw as NSString)
    }

    /// Called when a print / PDF generation finishes: the 2000 px tier exists
    /// to serve the renders of ONE export, not to keep up to 256 MB
    /// of bitmaps resident afterwards.
    static func clearPrintCache() {
        printCache.removeAllObjects()
    }

    #if DEBUG
    /// Unit tests only: see `ImageCache.retainEntriesForTesting`. Starts every
    /// cache empty, in both directions.
    static func retainCachedEntriesForTesting(_ retain: Bool) {
        displayCache.retainEntriesForTesting(retain)
        printCache.retainEntriesForTesting(retain)
        failureCache.retainEntriesForTesting(retain)
    }
    #endif

    private static func makeCache() -> ImageCache<Entry> {
        ImageCache<Entry>(totalCostLimit: 256 * 1024 * 1024)
    }

    private static func cache(for maxPixel: Int) -> ImageCache<Entry>? {
        switch maxPixel {
        case displayMaxPixel: return displayCache
        case printMaxPixel: return printCache
        default: return nil
        }
    }

    /// Local files are keyed by their RESOLVED path, not the raw string: two
    /// documents in different folders can both say `![](image.png)`. Remote
    /// and `data:` URLs are absolute, so the raw string is the identity — and
    /// for `data:` it must be the raw string (the parser's storage), never a
    /// derived copy of megabytes.
    private static func cacheKey(raw: String, source: ImageSource) -> NSString {
        if case .file(let url) = source { return url.path as NSString }
        return raw as NSString
    }

    /// Main-thread fast path: what the row can show immediately when it is
    /// re-created (cell reuse resets `@State`), so it lands at its real height
    /// instead of flashing the 100 pt placeholder. No I/O; a stale local file
    /// is caught by the `load` that follows.
    static func cachedImage(for raw: String, source: ImageSource, maxPixel: Int) -> NSImage? {
        cache(for: maxPixel)?.object(forKey: cacheKey(raw: raw, source: source))?.image
    }

    /// Loads (or returns the cached) image, decoding off the main thread.
    ///
    /// The decode runs in an explicit detached task rather than relying on
    /// this function being `nonisolated async` (which today also runs off the
    /// caller's actor): a future language mode where nonisolated async code
    /// inherits the caller's actor must not quietly move decoding onto main.
    ///
    /// A local file goes through `FileLoads`: one load of a file at a time,
    /// shared by every look asked before it looked at the file
    /// (`requestedAt`, `now()`: a look after a reload passes the moment the
    /// reload asked, so rows that heard it together share one decode).
    static func load(raw: String, source: ImageSource, maxPixel: Int,
                     requestedAt: UInt64 = now()) async -> Result<NSImage, ImageLoadFailure> {
        switch source {
        case .file(let url):
            return await FileLoads.shared.load(raw: raw, url: url, maxPixel: maxPixel, requestedAt: requestedAt).value

        case .data(let uri):
            if let known = knownFailure(for: raw, source: source) { return .failure(known) }
            return await Task.detached(priority: .userInitiated) {
                Handoff(loadData(raw: raw, uri: uri, maxPixel: maxPixel))
            }.value.value

        case .remote(let url):
            let key = raw as NSString
            if let hit = cache(for: maxPixel)?.object(forKey: key) { return .success(hit.image) }
            if let known = knownFailure(for: raw, source: source) { return .failure(known) }
            let data: Data
            let mimeType: String?
            switch await fetchRemote(url) {
            case .failure(let failure):
                // A fetch cancelled because the row scrolled away is not a
                // failure of the image — do not remember it.
                if !Task.isCancelled { recordFailure(failure, raw: raw) }
                return .failure(failure)
            case .success(let fetched):
                (data, mimeType) = fetched
            }
            let image = await Task.detached(priority: .userInitiated) {
                Handoff(decodeImage(data: data, mediaType: mimeType, maxPixel: maxPixel))
            }.value.value
            guard let image else {
                recordFailure(.undecodable, raw: raw)
                return .failure(.undecodable)
            }
            store(Entry(image: image), key: key, maxPixel: maxPixel)
            return .success(image)
        }
    }

    /// The loader's clock for `load(requestedAt:)`: monotonic nanoseconds.
    static func now() -> UInt64 {
        DispatchTime.now().uptimeNanoseconds
    }

    /// One load of a local file at a time (per link and tier): a look at a
    /// file whose load is running — two rows of one picture, two windows of
    /// one document after a reload — waits for that load and takes its
    /// answer, when that load began looking at the file at or after the
    /// moment this look was asked: the answer is then as fresh as its own
    /// would be. A load that began before (the file may have changed since)
    /// is waited for and not taken: this look loads itself, which is one
    /// `stat` and the cached picture when the file did not change. An
    /// actor, so the main thread never waits on a lock: a row's load hops
    /// here and back, as it hopped to a detached task before.
    private actor FileLoads {
        static let shared = FileLoads()

        private struct Key: Hashable {
            let path: String
            let raw: String
            let maxPixel: Int
        }

        /// A load's answer and when it began looking at the file.
        private struct Shared {
            let checkedAt: UInt64
            let result: Result<NSImage, ImageLoadFailure>
        }

        private struct Running {
            let token: UInt64
            let task: Task<Handoff<Shared>, Never>
        }

        private var running: [Key: Running] = [:]
        private var lastToken: UInt64 = 0

        func load(raw: String, url: URL, maxPixel: Int,
                  requestedAt: UInt64) async -> Handoff<Result<NSImage, ImageLoadFailure>> {
            let key = Key(path: url.path, raw: raw, maxPixel: maxPixel)
            // At most twice: a load registered after the one waited for
            // began after this look was asked, so its answer is taken.
            while let joined = running[key] {
                #if DEBUG
                ImageLoader.fileDecodes.didJoin(url)
                #endif
                let shared = await joined.task.value.value
                if shared.checkedAt >= requestedAt { return Handoff(shared.result) }
                if running[key]?.token == joined.token { running[key] = nil }
            }
            lastToken &+= 1
            let token = lastToken
            let task = Task.detached(priority: .userInitiated) {
                let checkedAt = ImageLoader.now()
                return Handoff(Shared(checkedAt: checkedAt, result: ImageLoader.loadFile(raw: raw, url: url, maxPixel: maxPixel)))
            }
            running[key] = Running(token: token, task: task)
            let shared = await task.value.value
            if running[key]?.token == token { running[key] = nil }
            return Handoff(shared.result)
        }
    }

    /// Print/PDF: `ImageRenderer` needs the image NOW. Files and `data:` URLs
    /// decode synchronously (through the cache); remote images are a cache
    /// hit or nothing — PDF export never touches the network (a deliberate,
    /// pre-existing rule: export must not stall on, or leak to, a server).
    /// The on-screen tier is accepted for remote hits, since print never
    /// downloads at its own tier. Never prompts for sandbox access.
    static func loadSync(raw: String, source: ImageSource, maxPixel: Int) -> NSImage? {
        switch source {
        case .file(let url):
            return try? loadFile(raw: raw, url: url, maxPixel: maxPixel).get()
        case .data(let uri):
            guard knownFailure(for: raw, source: source) == nil else { return nil }
            return try? loadData(raw: raw, uri: uri, maxPixel: maxPixel).get()
        case .remote:
            let key = raw as NSString
            return (cache(for: maxPixel)?.object(forKey: key) ?? displayCache.object(forKey: key))?.image
        }
    }

    // MARK: Files

    /// The resolved file, plus the undecoded path when the raw destination had
    /// `%XX` escapes (`ImageSource.resolve` decodes them; a file literally
    /// named `a%20b.png` needs the original). Pure — no I/O.
    static func fileCandidates(for url: URL, raw original: String) -> [URL] {
        // Same normalisation as `resolve`; a `.file` source is ≤ maxPathBytes.
        let raw = String(ImageSource.normalized(original))
        guard !ImageSource.hasASCIIPrefix(raw, "file://"), raw.contains("%"),
              let decoded = raw.removingPercentEncoding, decoded != raw else { return [url] }
        let path = url.path
        guard path.hasSuffix(decoded) else { return [url] }
        return [url, URL(fileURLWithPath: String(path.dropLast(decoded.count)) + raw)]
    }

    private nonisolated static func loadFile(raw: String, url: URL, maxPixel: Int) -> Result<NSImage, ImageLoadFailure> {
        let key = url.path as NSString
        let tierCache = cache(for: maxPixel)
        if let entry = tierCache?.object(forKey: key), let loadedURL = entry.fileURL,
           isCurrent(cached: entry.fileStamp, now: FileStamp(path: loadedURL.path)) {
            return .success(entry.image)
        }
        // Not served: what is cached under this path is stale or absent. A
        // success below replaces it; a failure drops it, so no later row
        // seeds a picture that is gone or changed (`cachedImage`).
        var existing: URL?
        var readableButNotAnImage = false
        for candidate in fileCandidates(for: url, raw: raw) {
            // Before the decode: bytes written during it make the next look
            // decode again, never cache new bytes under an old stamp.
            let stamp = FileStamp(path: candidate.path)
            if let image = decodeFile(candidate, maxPixel: maxPixel) {
                store(Entry(image: image, fileURL: candidate, fileStamp: stamp), key: key, maxPixel: maxPixel)
                return .success(image)
            }
            // A FOLDER is no picture and no reason to ask for access: an
            // empty destination (`![x]()`) resolves to the document's own
            // folder, and the Source Edit preview renders `![l](assets/)`
            // while the reader deletes a file name.
            var isDirectory: ObjCBool = false
            guard FileManager.default.fileExists(atPath: candidate.path, isDirectory: &isDirectory),
                  !isDirectory.boolValue else { continue }
            if FileManager.default.isReadableFile(atPath: candidate.path) {
                // Readable bytes that do not decode: not the sandbox.
                readableButNotAnImage = true
            } else if existing == nil {
                existing = candidate
            }
        }
        // A file that exists but could not be READ is the sandbox (or a
        // permission) — the view turns `.unreadable` into the folder-access
        // request (`FolderAccessBroker`).
        tierCache?.removeObject(forKey: key)
        if let existing { return .failure(.unreadable(existing)) }
        return .failure(readableButNotAnImage ? .undecodable : .notFound)
    }

    /// ImageIO thumbnail (downsampled, EXIF orientation applied); then a file
    /// that starts like SVG markup goes to `SVGImageDecoder`, the decoder of
    /// remote, `data:` and fenced SVGs, so a local badge or diagram gets the
    /// same repair (`SVGMarkupRepair`) instead of CoreSVG drawing it without
    /// its text. `NSImage(contentsOf:)` stays the last resort, as before this
    /// step: for what ImageIO declines and is no SVG markup (a gzip `.svgz`,
    /// a PDF), a file over the `data:` / remote cap, and markup the decoder
    /// refuses (it is never worse than before).
    private nonisolated static func decodeFile(_ url: URL, maxPixel: Int) -> NSImage? {
        #if DEBUG
        fileDecodes.willDecode(url)
        defer { fileDecodes.didDecode(url) }
        #endif
        if let source = CGImageSourceCreateWithURL(url as CFURL, nil),
           let image = downsampledBitmap(from: source, maxPixel: maxPixel) {
            return image
        }
        if let markup = svgFileBytes(url), let image = SVGImageDecoder.decode(data: markup) {
            return image
        }
        return NSImage(contentsOf: url)
    }

    /// The file's bytes when it starts like SVG markup
    /// (`SVGImageDecoder.looksLikeSVG` on its first 512 bytes, so a large file
    /// of another kind — a PDF ImageIO declined — is not read whole for
    /// nothing) and is within `maxRemoteBytes`, the cap of the same markup
    /// from the web; nil otherwise, or on a read error (the sandbox: the
    /// caller's `NSImage(contentsOf:)` then fails as before and `loadFile`
    /// reports `.unreadable`). At most the size found before the read: a file
    /// that grows meanwhile is cut there, decodes to nothing or a wrong
    /// picture once, and its `FileStamp` (taken before the decode) makes the
    /// next look decode it again. Read into memory, never mapped: the image
    /// may keep the bytes, and a file edited on disk must not change them
    /// under it.
    private nonisolated static func svgFileBytes(_ url: URL) -> Data? {
        // The size NOW: a URL keeps the resource values it was first asked
        // for, so a file edited since would be read only up to its old size.
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let size = (attributes[.size] as? NSNumber)?.intValue,
              size > 0, size <= maxRemoteBytes,
              let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        do {
            guard let head = try handle.read(upToCount: min(size, 512)),
                  SVGImageDecoder.looksLikeSVG(head) else { return nil }
            guard size > head.count else { return head }
            return head + (try handle.read(upToCount: size - head.count) ?? Data())
        } catch {
            return nil
        }
    }

    /// The bitmap is downsampled to `maxPixel`, but the NSImage's `size` is the
    /// ORIGINAL pixel size. `kCGImageSourceThumbnailMaxPixelSize` caps the
    /// LONGER side, so sizing from the thumbnail made an 800×4000 PNG 240 pt
    /// wide instead of the 600 pt cap (D4 compares against `size.width`), and
    /// the screen (1200) and print (2000) tiers disagreed. Drawing a smaller
    /// bitmap into the original size is just scaling — the view caps the width
    /// far below the original anyway.
    private nonisolated static func downsampledBitmap(from source: CGImageSource, maxPixel: Int) -> NSImage? {
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(
            source, 0, thumbnailOptions(maxPixelSize: maxPixel)) else { return nil }
        let size = originalPixelSize(of: source)
            ?? NSSize(width: cgImage.width, height: cgImage.height)
        // An explicit bitmap rep, not `NSImage(cgImage:size:)`: that one
        // reports `pixelsWide/High` derived from `size`, which would hide the
        // real (downsampled) bitmap from the cache-cost computation.
        let rep = NSBitmapImageRep(cgImage: cgImage)
        rep.size = size
        let image = NSImage(size: size)
        image.addRepresentation(rep)
        return image
    }

    /// Pixel width/height from the image properties, swapped for EXIF
    /// orientations 5–8 (90° rotations) because the thumbnail is created WITH
    /// the transform applied (`kCGImageSourceCreateThumbnailWithTransform`).
    nonisolated static func originalPixelSize(of source: CGImageSource) -> NSSize? {
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.doubleValue,
              let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.doubleValue,
              width > 0, height > 0 else { return nil }
        let orientation = (properties[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1
        return (5...8).contains(orientation)
            ? NSSize(width: height, height: width)
            : NSSize(width: width, height: height)
    }

    /// Downsampled decode: a 4K photo never exists in memory at full size.
    /// Also used by the preview overlay at `previewMaxPixel`.
    nonisolated static func loadThumbnail(from url: URL, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions(maxPixelSize: maxPixelSize))
    }

    private nonisolated static func thumbnailOptions(maxPixelSize: Int) -> CFDictionary {
        let options: [CFString: Any] = [
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true
        ]
        return options as CFDictionary
    }

    // MARK: data: URLs

    private nonisolated static func loadData(raw: String, uri: DataImageURI, maxPixel: Int) -> Result<NSImage, ImageLoadFailure> {
        let key = raw as NSString
        if let hit = cache(for: maxPixel)?.object(forKey: key) { return .success(hit.image) }
        switch uri.decodeData() {
        case .failure(.tooLarge): return .failure(.tooLarge)
        case .failure(.notAnImage): return .failure(.notAnImage)
        case .failure(.undecodable):
            recordFailure(.undecodable, raw: raw)
            return .failure(.undecodable)
        case .success(let data):
            guard let image = decodeImage(data: data, mediaType: uri.mediaType, maxPixel: maxPixel) else {
                recordFailure(.undecodable, raw: raw)
                return .failure(.undecodable)
            }
            store(Entry(image: image), key: key, maxPixel: maxPixel)
            return .success(image)
        }
    }

    // MARK: Remote

    /// Streams the response so the 64 MiB cap bounds memory: a declared
    /// `Content-Length` over the cap is refused before the body arrives, an
    /// undeclared one is cut off as soon as it crosses the cap. (`data(from:)`
    /// would buffer the whole body before any check could run.)
    private static func fetchRemote(_ url: URL) async -> Result<(Data, String?), ImageLoadFailure> {
        do {
            let (bytes, response) = try await URLSession.shared.bytes(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
                bytes.task.cancel()
                return .failure(.network)
            }
            if response.expectedContentLength > Int64(maxRemoteBytes) {
                bytes.task.cancel()
                return .failure(.tooLarge)
            }
            var data = Data()
            if response.expectedContentLength > 0 {
                data.reserveCapacity(Int(response.expectedContentLength))
            }
            for try await byte in bytes {
                data.append(byte)
                if data.count > maxRemoteBytes {
                    bytes.task.cancel()
                    return .failure(.tooLarge)
                }
            }
            return .success((data, response.mimeType?.lowercased()))
        } catch {
            return .failure(.network)
        }
    }

    // MARK: Bytes → image (remote + data:)

    /// ImageIO first (every bitmap format, downsampled like files, `size` =
    /// original pixel size); SVG — which ImageIO does not decode — goes to
    /// `SVGImageDecoder` when the bytes start like SVG markup
    /// (`SVGImageDecoder.looksLikeSVG`, which `decode(data:)` enforces whatever
    /// the declared media type). SVGs keep their declared size, which the D4
    /// sizing rule honours.
    nonisolated static func decodeImage(data: Data, mediaType: String?, maxPixel: Int) -> NSImage? {
        if let source = CGImageSourceCreateWithData(data as CFData, nil),
           let image = downsampledBitmap(from: source, maxPixel: maxPixel) {
            return image
        }
        return SVGImageDecoder.decode(data: data)
    }

    /// Carries a decoder result out of its detached task. `NSImage` is declared
    /// `Sendable` only from macOS 14 on; ours are created inside the task,
    /// never mutated afterwards and handed over exactly once — the same
    /// contract the 1.x view code relied on implicitly.
    private struct Handoff<Value>: @unchecked Sendable {
        let value: Value
        init(_ value: Value) { self.value = value }
    }

    private nonisolated static func store(_ entry: Entry, key: NSString, maxPixel: Int) {
        guard let cache = cache(for: maxPixel) else { return }
        // Cost = the bitmap actually held (the downsampled one), not `size`,
        // which is the original pixel size since D4 needs it.
        let pixels = entry.image.representations.map { $0.pixelsWide * $0.pixelsHigh }.max() ?? 0
        let size = entry.image.size
        let cost = max(1, pixels > 0 ? pixels * 4 : Int(size.width) * Int(size.height) * 4)
        cache.setObject(entry, forKey: key, cost: cost)
    }
}

// MARK: - Cache

/// The loader's caches — and the ```svg block (`SVGImageDecoder`) and Mermaid
/// snapshot (`MermaidSnapshotStore`) stores: an `NSCache` keyed by `NSString`
/// (why NSString: see `ImageLoader.displayCache`) behind a forwarder whose
/// only purpose is a Debug-build test seam. In Release every method is a plain forward to the
/// NSCache — same keys, same costs, same limits, same eviction.
///
/// Why the seam exists: `NSCache` may evict ANY object at any moment under
/// system memory pressure, whatever its limits, so a unit test asserting "the
/// second lookup is a cache hit" failed on a loaded machine (2026-10-22). Tests
/// switch the caches to a store that holds strong references until switched
/// back; the loader code they exercise is the code that ships.
final class ImageCache<Value: AnyObject> {
    private let cache = NSCache<NSString, Value>()

    /// 0 = no limit, NSCache's own default.
    init(totalCostLimit: Int = 0, countLimit: Int = 0) {
        cache.totalCostLimit = totalCostLimit
        cache.countLimit = countLimit
    }

    func object(forKey key: NSString) -> Value? {
        #if DEBUG
        if let retained { return retained.object(forKey: key) }
        #endif
        return cache.object(forKey: key)
    }

    func setObject(_ object: Value, forKey key: NSString, cost: Int = 0) {
        #if DEBUG
        if let retained { return retained.setObject(object, forKey: key) }
        #endif
        cache.setObject(object, forKey: key, cost: cost)
    }

    func removeAllObjects() {
        #if DEBUG
        if let retained { return retained.removeAll() }
        #endif
        cache.removeAllObjects()
    }

    func removeObject(forKey key: NSString) {
        #if DEBUG
        if let retained { return retained.removeObject(forKey: key) }
        #endif
        cache.removeObject(forKey: key)
    }

    #if DEBUG
    private var retained: RetainingStore?

    /// `true`: from now on entries live in a fresh dictionary that never
    /// evicts (keys compare like NSCache's: `hash` / `isEqual:` of the
    /// NSString); `false`: back to the NSCache, emptied. Switch only while no
    /// load is in flight (test `setUp` / `tearDown`).
    func retainEntriesForTesting(_ retain: Bool) {
        cache.removeAllObjects()
        retained = retain ? RetainingStore() : nil
    }

    /// Locked: the loader stores from detached decode tasks.
    private final class RetainingStore {
        private let lock = NSLock()
        private var entries: [NSString: Value] = [:]

        func object(forKey key: NSString) -> Value? {
            lock.lock(); defer { lock.unlock() }
            return entries[key]
        }

        func setObject(_ object: Value, forKey key: NSString) {
            lock.lock(); defer { lock.unlock() }
            entries[key] = object
        }

        func removeAll() {
            lock.lock(); defer { lock.unlock() }
            entries.removeAll()
        }

        func removeObject(forKey key: NSString) {
            lock.lock(); defer { lock.unlock() }
            entries[key] = nil
        }
    }
    #endif
}

#if DEBUG
// MARK: - Decode counts for tests

/// What the loader did with local files, counted PER TEST (constraint 28):
/// only files under a folder a test watches (its own temporary folder) are
/// counted. A process-wide count was disturbed by any decode another test
/// left running — a detached decode outlives the test that started it.
/// A test can also HOLD the decodes of one file, so "a load is in flight" is
/// a state the test waits for, never a timing it hopes for: before the
/// decode reads the file (`hold`: it then reads what the test wrote
/// meanwhile) or after it has read it (`holdAfterDecode`: the load carries
/// the bytes it read, whatever the test writes now — the case that tells a
/// look asked "now" from one that would take any running load's answer).
final class FileDecodeCounter: @unchecked Sendable {
    /// The decodes of one held file wait in `pass()` until `open()` (or 30 s,
    /// so a failing test can never hang the run).
    final class Gate: @unchecked Sendable {
        private let condition = NSCondition()
        private var isOpen = false
        private var count = 0

        /// Decodes that reached the gate so far.
        var arrivals: Int {
            condition.lock(); defer { condition.unlock() }
            return count
        }

        func open() {
            condition.lock()
            isOpen = true
            condition.broadcast()
            condition.unlock()
        }

        fileprivate func pass() {
            let deadline = Date(timeIntervalSinceNow: 30)
            condition.lock()
            count += 1
            while !isOpen, condition.wait(until: deadline) {}
            condition.unlock()
        }
    }

    private let lock = NSLock()
    /// Watched folder path ending in "/" -> decodes / shared loads joined.
    private var decodeCounts: [String: Int] = [:]
    private var joinCounts: [String: Int] = [:]
    /// Held file path -> its gate, before / after the decode reads it.
    private var gates: [String: Gate] = [:]
    private var gatesAfterDecode: [String: Gate] = [:]

    private static func prefix(_ folder: URL) -> String {
        let path = folder.standardizedFileURL.path
        return path.hasSuffix("/") ? path : path + "/"
    }

    /// Counts from zero what happens to files under `folder`.
    func watch(_ folder: URL) {
        lock.lock(); defer { lock.unlock() }
        decodeCounts[Self.prefix(folder)] = 0
        joinCounts[Self.prefix(folder)] = 0
    }

    /// Stops counting under `folder` and opens its gates.
    func unwatch(_ folder: URL) {
        let prefix = Self.prefix(folder)
        lock.lock()
        decodeCounts[prefix] = nil
        joinCounts[prefix] = nil
        let opened = gates.filter { $0.key.hasPrefix(prefix) }
        for path in opened.keys { gates[path] = nil }
        let openedAfter = gatesAfterDecode.filter { $0.key.hasPrefix(prefix) }
        for path in openedAfter.keys { gatesAfterDecode[path] = nil }
        lock.unlock()
        opened.values.forEach { $0.open() }
        openedAfter.values.forEach { $0.open() }
    }

    /// Local files under `folder` decoded since `watch`.
    func decodes(in folder: URL) -> Int {
        lock.lock(); defer { lock.unlock() }
        return decodeCounts[Self.prefix(folder)] ?? 0
    }

    /// Loads of files under `folder` that joined a load already running.
    func joins(in folder: URL) -> Int {
        lock.lock(); defer { lock.unlock() }
        return joinCounts[Self.prefix(folder)] ?? 0
    }

    /// From now on every decode of `file` waits at the returned gate.
    func hold(_ file: URL) -> Gate {
        let gate = Gate()
        lock.lock()
        gates[file.standardizedFileURL.path] = gate
        lock.unlock()
        return gate
    }

    /// From now on every decode of `file` waits at the returned gate once it
    /// has READ the file (the decoded picture in hand, not yet returned).
    func holdAfterDecode(_ file: URL) -> Gate {
        let gate = Gate()
        lock.lock()
        gatesAfterDecode[file.standardizedFileURL.path] = gate
        lock.unlock()
        return gate
    }

    /// `decodeFile`, on the decoding thread, before it reads the file.
    func willDecode(_ file: URL) {
        let path = file.standardizedFileURL.path
        lock.lock()
        for (prefix, count) in decodeCounts where path.hasPrefix(prefix) { decodeCounts[prefix] = count + 1 }
        let gate = gates[path]
        lock.unlock()
        gate?.pass()
    }

    /// `decodeFile`, on the decoding thread, after it read the file.
    func didDecode(_ file: URL) {
        let path = file.standardizedFileURL.path
        lock.lock()
        let gate = gatesAfterDecode[path]
        lock.unlock()
        gate?.pass()
    }

    /// A load of `file` joined the one already running for it.
    func didJoin(_ file: URL) {
        let path = file.standardizedFileURL.path
        lock.lock(); defer { lock.unlock() }
        for (prefix, count) in joinCounts where path.hasPrefix(prefix) { joinCounts[prefix] = count + 1 }
    }
}
#endif

// MARK: - Labels

/// Text for image placeholders, on screen and in PDF. The one rule: no `data:`
/// payload, and no unbounded URL, ever reaches a user-visible string (#32 —
/// the placeholder used to print megabytes of base64).
enum ImageLabel {
    static let maxURLLength = 80

    /// Every row and every printed placeholder asks: the texts are looked
    /// up once per process (`L10n.Template`). The alt text and the address
    /// are the document's, the words around them ours.
    static func errorText(alt: String, raw: String, source: ImageSource?,
                          failure: ImageLoadFailure? = nil) -> String {
        if !alt.isEmpty { return named(alt) }
        if case .data(let uri)? = source {
            let tooLarge = failure == .tooLarge || uri.encodedByteCount > DataImageURI.maxEncodedBytes
            return tooLarge ? embeddedTooLarge(uri.displayLabel) : embeddedNotShown(uri.displayLabel)
        }
        // A `data:` URL that did not even parse (no comma): no label to offer,
        // and the text after `data:` is payload.
        if DataImageURI.hasDataScheme(ImageSource.normalized(raw)) { return embeddedNotShownBare }
        return named(DisplayString.middleTruncated(raw, maxLength: maxURLLength))
    }

    /// "Image: Logo" (the alt text) or "Image: pics/logo.png" (the address).
    private static let named = L10n.Template(L10n.tr("Image: \(L10n.Template.slot(0))"))
    /// The argument is `DataImageURI.displayLabel` ("embedded PNG image, 1.4 MB").
    private static let embeddedTooLarge = L10n.Template(
        L10n.tr("Embedded image too large (\(L10n.Template.slot(0)))"))
    private static let embeddedNotShown = L10n.Template(
        L10n.tr("Embedded image could not be shown (\(L10n.Template.slot(0)))"))
    private static let embeddedNotShownBare = L10n.tr("Embedded image could not be shown")
}

enum DisplayString {
    /// `head…tail` with at most `maxLength` characters including the ellipsis.
    /// The common case — a short string — is answered from the UTF-8 byte
    /// count without counting characters, so this is safe (O(maxLength)) on a
    /// multi-megabyte string.
    static func middleTruncated(_ text: String, maxLength: Int) -> String {
        guard maxLength > 1 else { return maxLength == 1 ? "\u{2026}" : "" }
        if text.utf8.count <= maxLength { return text }
        let keep = maxLength - 1
        let headCount = (keep + 1) / 2
        let tailCount = keep - headCount
        let head = text.prefix(headCount)
        // A long-in-bytes but short-in-characters string (e.g. non-Latin
        // text) may not need truncating after all — checked on the bounded
        // head/tail walks, never with a full `count`: it fits iff at most
        // `tailCount + 1` characters follow the head.
        guard text.index(head.endIndex, offsetBy: tailCount + 2, limitedBy: text.endIndex) != nil else {
            return text
        }
        return String(head) + "\u{2026}" + String(text.suffix(tailCount))
    }
}

// MARK: - Remote fetches while editing

/// A remote picture in the Source Edit preview is fetched only once its URL
/// has been in the preview for `stableInterval`: the preview re-parses after
/// every typing pause, and each half-typed URL would otherwise be a GET.
/// "In the preview since" is remembered per URL across re-parses (the rows
/// are re-created, the URL is the same); reading mode never waits.
@MainActor
enum RemoteFetchGate {
    static let stableInterval: TimeInterval = 1
    private static var firstSeen: [String: Date] = [:]

    /// False when the waiting task was cancelled (the URL changed, the row
    /// went away): nothing is fetched then.
    static func waitUntilStable(_ url: String, now: Date = Date()) async -> Bool {
        if firstSeen.count > 256 { firstSeen.removeAll() }
        let since = firstSeen[url] ?? now
        firstSeen[url] = since
        let remaining = stableInterval - now.timeIntervalSince(since)
        if remaining > 0 {
            try? await Task.sleep(nanoseconds: UInt64(remaining * 1_000_000_000))
        }
        return !Task.isCancelled
    }
}
