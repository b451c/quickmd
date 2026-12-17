import XCTest
import AppKit

/// #32 — image loading: `data:` URLs, one loader + cache for every source,
/// and the "no payload in any visible string" rule. All offline: remote
/// sources are only resolved, never fetched (`loadSync` must not touch the
/// network, which is exactly what one test pins).
final class ImageLoadingTests: XCTestCase {

    /// A valid 1×1 PNG.
    private let pngBase64 = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
    private var pngData: Data { Data(base64Encoded: pngBase64)! }
    private var pngURI: String { "data:image/png;base64,\(pngBase64)" }

    /// Every test runs against caches that never evict (Debug-only seam,
    /// `ImageCache.retainEntriesForTesting`), so "the second lookup is a cache
    /// hit" cannot fail because the system reclaimed memory mid-test (observed
    /// 2026-10-22 on a loaded machine), and every test starts with empty
    /// caches. The loader code under test is the code that ships.
    override func setUp() {
        super.setUp()
        ImageLoader.retainCachedEntriesForTesting(true)
    }

    override func tearDown() {
        ImageLoader.retainCachedEntriesForTesting(false)
        super.tearDown()
    }

    // MARK: - DataImageURI parsing / decoding

    func testBase64PNGRoundTrip() throws {
        let uri = try XCTUnwrap(DataImageURI.parse(pngURI))
        XCTAssertEqual(uri.mediaType, "image/png")
        XCTAssertTrue(uri.isBase64)
        XCTAssertTrue(uri.isImage)
        XCTAssertEqual(uri.encodedByteCount, pngBase64.utf8.count)
        XCTAssertEqual(try uri.decodeData().get(), pngData)
    }

    func testSchemeAndMediaTypeAreCaseInsensitive() throws {
        let uri = try XCTUnwrap(DataImageURI.parse("DATA:Image/PNG;BASE64,\(pngBase64)"))
        XCTAssertEqual(uri.mediaType, "image/png")
        XCTAssertTrue(uri.isBase64)
        XCTAssertEqual(try uri.decodeData().get(), pngData)
    }

    func testBase64ToleratesSpacesAndNewlines() throws {
        var wrapped = ""
        for (offset, character) in pngBase64.enumerated() {
            wrapped.append(character)
            if offset % 7 == 6 { wrapped.append(offset % 2 == 0 ? " " : "\n") }
        }
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/png;base64, \(wrapped)\n"))
        XCTAssertEqual(try uri.decodeData().get(), pngData)
    }

    func testBase64URLAlphabet() throws {
        // 0xFB 0xFF 0xBF encodes to "+/+/" — the characters base64url replaces.
        let bytes = Data([0xFB, 0xFF, 0xBF, 0x01])
        XCTAssertEqual(bytes.base64EncodedString(), "+/+/AQ==")
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/png;base64,-_-_AQ"))
        XCTAssertEqual(try uri.decodeData().get(), bytes)
    }

    func testBase64MissingPadding() throws {
        let unpadded = pngBase64.replacingOccurrences(of: "=", with: "")
        XCTAssertNotEqual(unpadded.utf8.count % 4, 0, "fixture must actually lack padding")
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/png;base64,\(unpadded)"))
        XCTAssertEqual(try uri.decodeData().get(), pngData)
        XCTAssertEqual(try DataImageURI.parse("data:image/png;base64,AQ")?.decodeData().get(), Data([1]))
    }

    func testPercentEncodedSVG() throws {
        let raw = "data:image/svg+xml;utf8,%3Csvg xmlns=%22http://www.w3.org/2000/svg%22 width=%2240%22 height=%2220%22%3E%3Crect width=%2240%22 height=%2220%22/%3E%3C/svg%3E"
        let uri = try XCTUnwrap(DataImageURI.parse(raw))
        XCTAssertEqual(uri.mediaType, "image/svg+xml")
        XCTAssertFalse(uri.isBase64)
        let data = try uri.decodeData().get()
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.hasPrefix("<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"40\""), text)

        let image = try XCTUnwrap(ImageLoader.decodeImage(data: data, mediaType: uri.mediaType,
                                                          maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertEqual(image.size, NSSize(width: 40, height: 20))
    }

    func testRawSVGWithSpacesAndPlusSigns() throws {
        let markup = "<svg xmlns='http://www.w3.org/2000/svg' width='30' height='10'><rect width='30' height='10'/></svg>"
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/svg+xml,\(markup)"))
        XCTAssertEqual(try uri.decodeData().get(), Data(markup.utf8))
        // '+' is NOT a space in a URL; `%41` is 'A'; a stray '%' stays literal.
        let plus = try XCTUnwrap(DataImageURI.parse("data:image/svg+xml,a+b%41%zz%4"))
        XCTAssertEqual(try plus.decodeData().get(), Data("a+bA%zz%4".utf8))
    }

    func testPercentDecodingProducesBytesNotUTF8() throws {
        // %FF%D8 is not valid UTF-8 — it must survive as raw bytes.
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/jpeg,%FF%D8%FF"))
        XCTAssertEqual(try uri.decodeData().get(), Data([0xFF, 0xD8, 0xFF]))
    }

    func testMissingCommaIsNotADataURI() {
        XCTAssertNil(DataImageURI.parse("data:image/png;base64"))
        XCTAssertNil(DataImageURI.parse("http://example.com/a.png"))
        XCTAssertNil(DataImageURI.parse("dat"))
    }

    func testCommaSplitsAtTheFirstOne() throws {
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/svg+xml,a,b,c"))
        XCTAssertEqual(try uri.decodeData().get(), Data("a,b,c".utf8))
    }

    func testTextPlainIsNotAnImage() throws {
        let defaulted = try XCTUnwrap(DataImageURI.parse("data:,hello"))
        XCTAssertEqual(defaulted.mediaType, "text/plain")
        XCTAssertEqual(defaulted.decodeData(), .failure(.notAnImage))

        let explicit = try XCTUnwrap(DataImageURI.parse("data:text/plain;base64,aGk="))
        XCTAssertEqual(explicit.decodeData(), .failure(.notAnImage))

        // Parameters without a type still default to text/plain (RFC 2397).
        let paramsOnly = try XCTUnwrap(DataImageURI.parse("data:;base64,aGk="))
        XCTAssertEqual(paramsOnly.mediaType, "text/plain")
        XCTAssertEqual(paramsOnly.decodeData(), .failure(.notAnImage))
    }

    func testOverCapIsTooLargeBeforeDecoding() throws {
        // Garbage that would be .undecodable: the cap must win, i.e. be checked first.
        let uri = try XCTUnwrap(DataImageURI.parse("data:image/png;base64,A"))
        XCTAssertEqual(uri.decodeData(maxEncodedBytes: 0), .failure(.tooLarge))

        let png = try XCTUnwrap(DataImageURI.parse(pngURI))
        XCTAssertEqual(png.decodeData(maxEncodedBytes: pngBase64.utf8.count - 1), .failure(.tooLarge))
        XCTAssertNoThrow(try png.decodeData(maxEncodedBytes: pngBase64.utf8.count).get())
    }

    func testUndecodablePayloads() throws {
        // A single leftover base64 character cannot encode a byte.
        XCTAssertEqual(DataImageURI.parse("data:image/png;base64,A")?.decodeData(), .failure(.undecodable))
        XCTAssertEqual(DataImageURI.parse("data:image/png;base64,")?.decodeData(), .failure(.undecodable))
        XCTAssertEqual(DataImageURI.parse("data:image/png,")?.decodeData(), .failure(.undecodable))
    }

    func testDisplayLabelNeverContainsPayload() throws {
        let marker = "QUICKMDPAYLOADMARKER"
        let raw = "data:image/jpeg;base64,\(marker)\(String(repeating: "A", count: 4000))"
        let uri = try XCTUnwrap(DataImageURI.parse(raw))
        let label = uri.displayLabel
        XCTAssertTrue(label.hasPrefix("embedded JPEG image, "), label)
        XCTAssertFalse(label.contains(marker), label)
        XCTAssertLessThan(label.count, 60, label)

        let svg = try XCTUnwrap(DataImageURI.parse("data:image/svg+xml;utf8,\(marker)"))
        XCTAssertTrue(svg.displayLabel.hasPrefix("embedded SVG image, "), svg.displayLabel)
        XCTAssertFalse(svg.displayLabel.contains(marker))

        // A hostile "subtype" is not echoed either.
        let hostile = try XCTUnwrap(DataImageURI.parse("data:image/\(marker)<script>;base64,AAAA"))
        XCTAssertEqual(hostile.displayLabel.hasPrefix("embedded image, "), true, hostile.displayLabel)
        XCTAssertFalse(hostile.displayLabel.contains(marker))

        // An over-long header is refused outright.
        let longHeader = "data:image/png;" + String(repeating: "x", count: DataImageURI.maxHeaderBytes + 10) + ",AAAA"
        XCTAssertNil(DataImageURI.parse(longHeader))
    }

    // MARK: - ImageSource.resolve

    func testResolveTable() throws {
        let doc = URL(fileURLWithPath: "/docs/notes/readme.md")

        guard case .data(let uri)? = ImageSource.resolve(pngURI, documentURL: doc) else {
            return XCTFail("data: → .data")
        }
        XCTAssertEqual(uri.mediaType, "image/png")
        XCTAssertNil(ImageSource.resolve("data:image/png;base64", documentURL: doc), "no comma → nil")

        guard case .remote(let http)? = ImageSource.resolve("http://example.com/a.png", documentURL: doc),
              case .remote(let https)? = ImageSource.resolve("HTTPS://example.com/b.svg", documentURL: nil) else {
            return XCTFail("http/https → .remote")
        }
        XCTAssertEqual(http.absoluteString, "http://example.com/a.png")
        XCTAssertEqual(https.host, "example.com")

        XCTAssertEqual(filePath(ImageSource.resolve("file:///tmp/pic%20one.png", documentURL: nil)),
                       "/tmp/pic one.png")
        XCTAssertEqual(filePath(ImageSource.resolve("/abs/pic.png", documentURL: nil)), "/abs/pic.png")
        XCTAssertEqual(filePath(ImageSource.resolve("/abs/a%20b.png", documentURL: nil)), "/abs/a b.png")
        XCTAssertEqual(filePath(ImageSource.resolve("img/a%20b.png", documentURL: doc)),
                       "/docs/notes/img/a b.png")
        XCTAssertEqual(filePath(ImageSource.resolve("pic.png", documentURL: doc)), "/docs/notes/pic.png")
        // Not a valid escape — kept as written.
        XCTAssertEqual(filePath(ImageSource.resolve("100%.png", documentURL: doc)), "/docs/notes/100%.png")
        // Relative with no document → nothing to resolve against.
        XCTAssertNil(ImageSource.resolve("pic.png", documentURL: nil))
    }

    func testFileCandidatesAddUndecodedFallback() {
        let doc = URL(fileURLWithPath: "/docs/readme.md")
        guard case .file(let url)? = ImageSource.resolve("img/a%20b.png", documentURL: doc) else {
            return XCTFail()
        }
        XCTAssertEqual(ImageLoader.fileCandidates(for: url, raw: "img/a%20b.png").map(\.path),
                       ["/docs/img/a b.png", "/docs/img/a%20b.png"])

        let plain = URL(fileURLWithPath: "/docs/pic.png")
        XCTAssertEqual(ImageLoader.fileCandidates(for: plain, raw: "pic.png"), [plain])
        let fileURL = URL(string: "file:///docs/a%20b.png")!
        XCTAssertEqual(ImageLoader.fileCandidates(for: fileURL, raw: "file:///docs/a%20b.png"), [fileURL])
    }

    // MARK: - Decoder

    func testDataDecoderPNGIsPixelSized() throws {
        let image = try XCTUnwrap(ImageLoader.decodeImage(data: pngData, mediaType: "image/png",
                                                          maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertEqual(image.size, NSSize(width: 1, height: 1))
    }

    func testDataDecoderSVGKeepsDeclaredSize() throws {
        let markup = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"120\" height=\"20\"><rect width=\"120\" height=\"20\" fill=\"#4c1\"/></svg>"
        // Sniffed from the bytes (no media type — e.g. a server sending text/plain).
        let sniffed = try XCTUnwrap(ImageLoader.decodeImage(data: Data(markup.utf8), mediaType: nil,
                                                            maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertEqual(sniffed.size, NSSize(width: 120, height: 20))
        XCTAssertNil(ImageLoader.decodeImage(data: Data("not an image".utf8), mediaType: "image/png",
                                             maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertNil(SVGImageDecoder.decode(data: Data("plain text".utf8)))
    }

    // MARK: - Loader

    func testLoadSyncDataURIAndCache() throws {
        // Empty, non-evicting caches per test (setUp): the cache state is this test's own.
        let raw = "data:image/png;base64,\(pngBase64)\n"
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))
        let image = try XCTUnwrap(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel))
        XCTAssertEqual(image.size, NSSize(width: 1, height: 1))
        XCTAssertTrue(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel) === image,
                      "second call is a cache hit")

        // The display tier is a separate cache: seeded only once something loads at that tier.
        XCTAssertNil(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.displayMaxPixel))
        let shown = try XCTUnwrap(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertTrue(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.displayMaxPixel) === shown)
        // The preview tier is never cached.
        _ = ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.previewMaxPixel)
        XCTAssertNil(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.previewMaxPixel))
    }

    /// `ImageBlockView.init` runs `resolve` + `cachedImage` on the main thread on
    /// every body evaluation of its row. On a 5 MB `data:` URL both must stay
    /// independent of the payload size (header-only parse, O(1) byte count,
    /// NSString-bridged cache key on the same storage).
    func testMainThreadPathIsCheapOnHugeDataURI() throws {
        // 5 MB of payload that still decodes (base64 ignores whitespace), so it gets cached.
        let raw = "data:image/png;base64," + pngBase64 + String(repeating: " ", count: 5_000_000)
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))
        _ = ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel)

        func lookups(_ raw: String) -> Int {
            var hits = 0
            for _ in 0..<200 {
                guard let resolved = ImageSource.resolve(raw, documentURL: nil) else { continue }
                if ImageLoader.cachedImage(for: raw, source: resolved, maxPixel: ImageLoader.displayMaxPixel) != nil {
                    hits += 1
                }
            }
            return hits
        }
        XCTAssertEqual(lookups(raw), 200)
        // Independent of the payload: 8× the payload costs about the same
        // CPU time (a scan of it would cost ~8×) — `CostScaling`. Sizes other
        // than the 5 MB above: an equal string in OTHER storage is a real
        // key comparison of every byte (the app always looks up with the
        // parser's own storage, as `lookups(raw)` above does).
        let cost = CostScaling.compare(small: 600_000, limit: 3) { spaces in
            let raw = "data:image/png;base64," + self.pngBase64 + String(repeating: " ", count: spaces)
            if let source = ImageSource.resolve(raw, documentURL: nil) {
                _ = ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel)
            }
            return { XCTAssertEqual(lookups(raw), 200) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 3, "200 × (resolve + lookup) on a data: URL: \(cost)")
    }

    func testLoadSyncRemoteNeverFetches() throws {
        // An address that would fail anyway; the point is that nothing is attempted.
        let raw = "https://quickmd.invalid/never-fetched.png"
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))
        XCTAssertNil(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel))
    }

    /// Print / Export draw a picture from the network that the window
    /// already shows from the window's own cache — no request at print time,
    /// no waiting — and one the window never loaded keeps its placeholder
    /// text (`loadSync` → nil). The window's fetch is answered by a stub
    /// protocol for `quickmd.test` only, registered for this test alone: no
    /// network.
    func testPrintDrawsThePictureTheWindowLoaded() async throws {
        URLProtocol.registerClass(StubImageProtocol.self)
        StubImageProtocol.reset(body: pngData)
        defer {
            URLProtocol.unregisterClass(StubImageProtocol.self)
            StubImageProtocol.reset(body: nil)
        }
        let raw = "https://quickmd.test/shown.png"
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))
        XCTAssertNil(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel),
                     "not shown yet: the placeholder")

        let shown = try await ImageLoader.load(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel).get()
        XCTAssertEqual(StubImageProtocol.requests, ["/shown.png"], "the window's one request")

        let printed = ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel)
        XCTAssertTrue(printed === shown, "print draws the window's picture")
        let never = "https://quickmd.test/never.png"
        XCTAssertNil(ImageLoader.loadSync(raw: never, source: try XCTUnwrap(ImageSource.resolve(never, documentURL: nil)),
                                          maxPixel: ImageLoader.printMaxPixel), "never shown: the placeholder")
        XCTAssertEqual(StubImageProtocol.requests, ["/shown.png"], "no request at print time")
    }

    func testAsyncLoadOfDataURIAndFailures() async throws {
        let raw = "data:image/png;base64,\(pngBase64) "
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))
        let image = try await ImageLoader.load(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel).get()
        XCTAssertEqual(image.size, NSSize(width: 1, height: 1))

        let textRaw = "data:text/plain,hello"
        let textSource = try XCTUnwrap(ImageSource.resolve(textRaw, documentURL: nil))
        let textResult = await ImageLoader.load(raw: textRaw, source: textSource, maxPixel: ImageLoader.displayMaxPixel)
        XCTAssertEqual(textResult.failureValue, .notAnImage)

        let missing = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quickmd-missing-\(UUID().uuidString).png")
        let missingResult = await ImageLoader.load(raw: missing.path, source: .file(missing),
                                                   maxPixel: ImageLoader.displayMaxPixel)
        XCTAssertEqual(missingResult.failureValue, .notFound)
    }

    /// Seam review S1: only a file that exists AND cannot be read is
    /// `.unreadable` (the folder-access request). A folder — also what an
    /// empty destination `![x]()` resolves to, and what the Source Edit
    /// preview renders for `![l](assets/)` — is `.notFound`; readable bytes
    /// that do not decode are `.undecodable`. Neither may ever ask.
    func testOnlyAnUnreadableFileAsksForAccess() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-s1-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("assets"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let document = dir.appendingPathComponent("doc.md")
        func load(_ raw: String) async throws -> ImageLoadFailure? {
            let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: document), raw)
            return await ImageLoader.load(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel).failureValue
        }
        let emptyDestination = try await load("")
        XCTAssertEqual(emptyDestination, .notFound, "![x]() = the document's folder")
        let folder = try await load("assets/")
        XCTAssertEqual(folder, .notFound)
        let folderNoSlash = try await load("assets")
        XCTAssertEqual(folderNoSlash, .notFound)
        try Data("not a picture".utf8).write(to: dir.appendingPathComponent("notes.png"))
        let garbage = try await load("notes.png")
        XCTAssertEqual(garbage, .undecodable)
        let locked = dir.appendingPathComponent("locked.png")
        try Data("x".utf8).write(to: locked)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: locked.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: locked.path) }
        let unreadable = try await load("locked.png")
        XCTAssertEqual(unreadable, .unreadable(locked))
    }

    /// Final review S2: only the sandbox turns an unreadable file into a
    /// folder-access request (card, chip menu, panel). Unsandboxed it is a
    /// POSIX permission the broker never asks for: the plain error, no
    /// Grant button that does nothing.
    func testFolderAccessIsAskedForOnlyInTheSandbox() {
        let file = URL(fileURLWithPath: "/tmp/locked.png")
        XCTAssertEqual(ImageLoadFailure.unreadable(file).folderAccessFile(isSandboxed: true), file)
        XCTAssertNil(ImageLoadFailure.unreadable(file).folderAccessFile(isSandboxed: false))
        for final in [ImageLoadFailure.notFound, .undecodable, .tooLarge, .notAnImage, .network] {
            XCTAssertNil(final.folderAccessFile(isSandboxed: true), "\(final)")
        }
    }

    /// While editing, a remote URL is fetched only once it stood in the
    /// preview for `stableInterval`; a cancelled wait (the URL changed)
    /// fetches nothing.
    @MainActor
    func testRemoteFetchGateWaitsForAStableURL() async {
        let url = "https://quickmd.invalid/\(UUID().uuidString).png"
        // First seen long ago: no wait.
        let past = Date().addingTimeInterval(-5)
        let stable = await RemoteFetchGate.waitUntilStable(url, now: past)
        XCTAssertTrue(stable)
        // A new URL whose wait is cancelled (typing went on): false.
        let typing = Task { @MainActor in
            await RemoteFetchGate.waitUntilStable("https://quickmd.invalid/partial-\(UUID().uuidString)")
        }
        typing.cancel()
        let result = await typing.value
        XCTAssertFalse(result)
    }

    func testLocalFileLiterallyNamedWithPercentEscape() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quickmd-img-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try pngData.write(to: dir.appendingPathComponent("a%20b.png"))
        try pngData.write(to: dir.appendingPathComponent("c d.png"))
        let doc = dir.appendingPathComponent("doc.md")

        for raw in ["a%20b.png", "c%20d.png"] {
            let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: doc))
            let image = ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel)
            XCTAssertEqual(image?.size, NSSize(width: 1, height: 1), raw)
        }
    }

    // MARK: - Review fixes (original size, normalisation, known failures, sniffing, print cache)

    /// `kCGImageSourceThumbnailMaxPixelSize` caps the LONGER side: an 800×4000
    /// bitmap is decoded at 240×1200, but `size` must stay 800×4000 so D4 caps
    /// its width at the column, and the screen and print tiers agree.
    func testDownsampledBitmapKeepsOriginalPixelSize() throws {
        let png = try makeImageData(width: 800, height: 4000, type: "public.png")
        let raw = "data:image/png;base64,\(png.base64EncodedString())"
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))

        let shown = try XCTUnwrap(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertEqual(shown.size, NSSize(width: 800, height: 4000))
        let held = shown.representations.map { max($0.pixelsWide, $0.pixelsHigh) }.max() ?? 0
        XCTAssertLessThanOrEqual(held, ImageLoader.displayMaxPixel, "the bitmap itself stays downsampled")

        let printed = try XCTUnwrap(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel))
        XCTAssertEqual(printed.size, shown.size, "screen and print tiers agree")
        ImageLoader.clearPrintCache()
    }

    /// EXIF orientation 6 (rotate 90°): the thumbnail is created with the
    /// transform applied, so the reported size is swapped too.
    func testEXIFRotationSwapsOriginalSize() throws {
        let jpeg = try makeImageData(width: 200, height: 100, type: "public.jpeg", orientation: 6)
        let image = try XCTUnwrap(ImageLoader.decodeImage(data: jpeg, mediaType: "image/jpeg",
                                                          maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertEqual(image.size, NSSize(width: 100, height: 200))
    }

    func testResolveNormalisesWhitespaceAndAngleBrackets() throws {
        let doc = URL(fileURLWithPath: "/docs/readme.md")
        guard case .data(let spaced)? = ImageSource.resolve("  \(pngURI) \n", documentURL: doc),
              case .data(let bracketed)? = ImageSource.resolve("<\(pngURI)>", documentURL: doc) else {
            return XCTFail("leading space / <…> data: URLs must still classify as .data")
        }
        XCTAssertEqual(try spaced.decodeData().get(), pngData)
        XCTAssertEqual(try bracketed.decodeData().get(), pngData)
        XCTAssertEqual(filePath(ImageSource.resolve("<img/a b.png>", documentURL: doc)), "/docs/img/a b.png")
        XCTAssertEqual(filePath(ImageSource.resolve(" pic.png ", documentURL: doc)), "/docs/pic.png")
        XCTAssertEqual(ImageLoader.fileCandidates(for: URL(fileURLWithPath: "/docs/a b.png"), raw: "<a%20b.png>").map(\.path),
                       ["/docs/a b.png", "/docs/a%20b.png"])

        // No real path is megabytes long: refused, not percent-decoded on main.
        let huge = String(repeating: "A", count: 5_000_000)
        XCTAssertNil(ImageSource.resolve(huge, documentURL: doc))
        XCTAssertNil(ImageSource.resolve("https://x/" + huge, documentURL: doc))
    }

    func testMalformedDataURIsAreCheapAndNeverLabelledWithPayload() throws {
        let marker = "QUICKMDPAYLOADMARKER"
        let payload = marker + String(repeating: "A", count: 5_000_000)
        let doc = URL(fileURLWithPath: "/docs/readme.md")

        for raw in [" data:image/png;base64,\(payload)", "<data:image/png;base64,\(payload)>"] {
            let label = ImageLabel.errorText(alt: "", raw: raw, source: ImageSource.resolve(raw, documentURL: doc))
            XCTAssertFalse(label.contains(marker), label)
            XCTAssertFalse(label.contains("AAAAAAAA"), label)
        }
        // No comma at all, behind a space: still recognised as data:, no payload shown.
        let unparsed = " data:image/png;base64" + payload
        XCTAssertNil(ImageSource.resolve(unparsed, documentURL: doc))
        XCTAssertEqual(ImageLabel.errorText(alt: "", raw: unparsed, source: nil), "Embedded image could not be shown")

        // Cheap: the cost does not grow with the payload (`CostScaling`).
        let cost = CostScaling.compare(small: 625_000, limit: 3) { count in
            let payload = marker + String(repeating: "A", count: count)
            let raws = [" data:image/png;base64,\(payload)", "<data:image/png;base64,\(payload)>"]
            let unparsed = " data:image/png;base64" + payload
            return {
                for raw in raws {
                    for _ in 0..<50 { _ = ImageSource.resolve(raw, documentURL: doc) }
                    _ = ImageLabel.errorText(alt: "", raw: raw, source: ImageSource.resolve(raw, documentURL: doc))
                }
                _ = ImageSource.resolve(unparsed, documentURL: doc)
                _ = ImageLabel.errorText(alt: "", raw: unparsed, source: nil)
            }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 3, cost.description)
    }

    func testKnownFailuresWithoutIO() async throws {
        let text = "data:text/plain,hello"
        XCTAssertEqual(ImageLoader.knownFailure(for: text, source: try XCTUnwrap(ImageSource.resolve(text, documentURL: nil))),
                       .notAnImage)

        // Decode failures of data: URLs are remembered (negative cache)…
        let garbage = "data:image/png;base64,\(Data("not a png at all".utf8).base64EncodedString())"
        let garbageSource = try XCTUnwrap(ImageSource.resolve(garbage, documentURL: nil))
        XCTAssertNil(ImageLoader.knownFailure(for: garbage, source: garbageSource))
        let result = await ImageLoader.load(raw: garbage, source: garbageSource, maxPixel: ImageLoader.displayMaxPixel)
        XCTAssertEqual(result.failureValue, .undecodable)
        XCTAssertEqual(ImageLoader.knownFailure(for: garbage, source: garbageSource), .undecodable)

        // …local files never are: the file may appear later.
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-\(UUID().uuidString).png")
        _ = await ImageLoader.load(raw: missing.path, source: .file(missing), maxPixel: ImageLoader.displayMaxPixel)
        XCTAssertNil(ImageLoader.knownFailure(for: missing.path, source: .file(missing)))
    }

    func testSVGSniffingRequiresMarkupAtTheStart() {
        let svg = "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"12\" height=\"8\"><rect width=\"12\" height=\"8\"/></svg>"
        let accepted: [Data] = [
            Data(svg.utf8),
            Data(" \n\t\(svg)".utf8),
            Data([0xEF, 0xBB, 0xBF]) + Data("<?xml version=\"1.0\"?>\(svg)".utf8),
            Data("<!-- badge -->\(svg)".utf8),
            Data("<!doctype SVG PUBLIC \"-//W3C//DTD SVG 1.1//EN\" \"x\">\(svg)".utf8),
            Data("<SVG".utf8),
        ]
        for data in accepted {
            XCTAssertTrue(SVGImageDecoder.looksLikeSVG(data), String(decoding: data, as: UTF8.self))
        }
        XCTAssertEqual(SVGImageDecoder.decode(data: Data(" \n\(svg)".utf8))?.size, NSSize(width: 12, height: 8))

        let rejected: [Data] = [
            Data("<html><body>error page mentioning \(svg)</body></html>".utf8),
            Data("hello \(svg)".utf8),
            Data("<!DOCTYPE html>\(svg)".utf8),
            Data(),
        ]
        for data in rejected {
            XCTAssertFalse(SVGImageDecoder.looksLikeSVG(data), String(decoding: data, as: UTF8.self))
            XCTAssertNil(ImageLoader.decodeImage(data: data, mediaType: "image/svg+xml",
                                                 maxPixel: ImageLoader.displayMaxPixel))
        }
    }

    func testPrintCacheIsClearedAfterExport() throws {
        let raw = "data:image/png;base64,\(pngBase64)\t"
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: nil))
        let first = try XCTUnwrap(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.printMaxPixel))
        XCTAssertTrue(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.printMaxPixel) === first)
        ImageLoader.clearPrintCache()
        XCTAssertNil(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.printMaxPixel))
    }

    // MARK: - Labels

    func testMiddleTruncation() {
        XCTAssertEqual(DisplayString.middleTruncated("short", maxLength: 80), "short")
        let exact = String(repeating: "a", count: 80)
        XCTAssertEqual(DisplayString.middleTruncated(exact, maxLength: 80), exact)

        let long = String(repeating: "a", count: 50) + String(repeating: "b", count: 950) + String(repeating: "c", count: 50)
        let truncated = DisplayString.middleTruncated(long, maxLength: 80)
        XCTAssertEqual(truncated.count, 80)
        XCTAssertTrue(truncated.hasPrefix(String(repeating: "a", count: 40)))
        XCTAssertTrue(truncated.hasSuffix(String(repeating: "c", count: 39)))
        XCTAssertTrue(truncated.contains("\u{2026}"))

        let eightyOne = String(repeating: "x", count: 81)
        XCTAssertEqual(DisplayString.middleTruncated(eightyOne, maxLength: 80).count, 80)

        // More than 80 UTF-8 bytes but only 50 characters: not truncated.
        let polish = String(repeating: "ż", count: 50)
        XCTAssertEqual(DisplayString.middleTruncated(polish, maxLength: 80), polish)
        let polishLong = String(repeating: "ż", count: 300)
        XCTAssertEqual(DisplayString.middleTruncated(polishLong, maxLength: 200).count, 200)
    }

    func testMiddleTruncationIsBoundedOnHugeStrings() {
        let huge = "data:image/png;base64," + String(repeating: "A", count: 5_000_000)
        let truncated = DisplayString.middleTruncated(huge, maxLength: 200)
        XCTAssertEqual(truncated.count, 200)
        // Bounded: the cost does not grow with the string (`CostScaling`).
        let cost = CostScaling.compare(small: 625_000, limit: 3) { count in
            let huge = "data:image/png;base64," + String(repeating: "A", count: count)
            return { _ = DisplayString.middleTruncated(huge, maxLength: 200) }
        }
        XCTAssertLessThanOrEqual(cost.ratio, 3, cost.description)
    }

    func testErrorTextNeverShowsPayload() throws {
        let marker = "QUICKMDPAYLOADMARKER"
        let raw = "data:image/png;base64,\(marker)"
        let source = ImageSource.resolve(raw, documentURL: nil)

        XCTAssertEqual(ImageLabel.errorText(alt: "Logo", raw: raw, source: source), "Image: Logo")

        let failed = ImageLabel.errorText(alt: "", raw: raw, source: source, failure: .undecodable)
        XCTAssertTrue(failed.hasPrefix("Embedded image could not be shown (embedded PNG image, "), failed)
        XCTAssertFalse(failed.contains(marker))

        let tooLarge = ImageLabel.errorText(alt: "", raw: raw, source: source, failure: .tooLarge)
        XCTAssertTrue(tooLarge.hasPrefix("Embedded image too large (embedded PNG image, "), tooLarge)

        let unparsed = "data:image/png;base64\(marker)"  // no comma
        XCTAssertEqual(ImageLabel.errorText(alt: "", raw: unparsed, source: nil), "Embedded image could not be shown")

        let longURL = "https://example.com/" + String(repeating: "x", count: 500) + ".png"
        let urlText = ImageLabel.errorText(alt: "", raw: longURL, source: ImageSource.resolve(longURL, documentURL: nil))
        XCTAssertEqual(urlText.count, "Image: ".count + ImageLabel.maxURLLength)
        XCTAssertTrue(urlText.hasSuffix(".png"))
    }

    // MARK: - Looking again after a reload (1.18 item 71)

    /// A cached local picture is served again only when its file is that
    /// file, unchanged (`FileStamp`, read fresh with `stat`): untouched, no
    /// decode and the same instance (nothing for the row to redraw); its date
    /// moved (an edit within the same size and inode), or the file replaced by
    /// another one carrying the SAME date (a package swap): decoded again;
    /// gone: the error, and no later row seeds the old picture. Counted by
    /// `fileDecodes` (constraint 28), never timed.
    func testAPictureLooksAgainByItsFileStamp() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-71-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ImageLoader.fileDecodes.watch(dir)
        defer {
            ImageLoader.fileDecodes.unwatch(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        let file = dir.appendingPathComponent("pic.png")
        try pngData.write(to: file)
        // Dated well before the stamps (`FileStamp.isRacy`): trusted.
        let old = Date(timeIntervalSinceNow: -7200)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: file.path)
        let raw = "pic.png"
        let source = ImageSource.file(file)
        func load() async throws -> NSImage {
            try await ImageLoader.load(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel).get()
        }
        func decodes() -> Int { ImageLoader.fileDecodes.decodes(in: dir) }
        let first = try await load()
        XCTAssertEqual(decodes(), 1)
        let again = try await load()
        XCTAssertTrue(again === first, "unchanged: the cached instance")
        XCTAssertEqual(decodes(), 1, "unchanged: no decode")

        let later = Date(timeIntervalSinceNow: -3600)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: file.path)
        let edited = try await load()
        XCTAssertFalse(edited === first, "the date moved: decoded again")
        XCTAssertEqual(decodes(), 2)
        let editedAgain = try await load()
        XCTAssertTrue(editedAgain === edited)
        XCTAssertEqual(decodes(), 2)

        let other = dir.appendingPathComponent("other.png")
        try makeImageData(width: 2, height: 2, type: "public.png").write(to: other)
        try FileManager.default.setAttributes([.modificationDate: later], ofItemAtPath: other.path)
        _ = try FileManager.default.replaceItemAt(file, withItemAt: other)
        let swapped = try await load()
        XCTAssertEqual(swapped.size, NSSize(width: 2, height: 2), "replaced with the same date: the new picture")
        XCTAssertEqual(decodes(), 3)

        XCTAssertNotNil(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.displayMaxPixel))
        try FileManager.default.removeItem(at: file)
        let gone = await ImageLoader.load(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel)
        XCTAssertEqual(gone.failureValue, .notFound)
        XCTAssertNil(ImageLoader.cachedImage(for: raw, source: source, maxPixel: ImageLoader.displayMaxPixel),
                     "a gone picture is seeded by no row (what a fresh open shows)")
    }

    /// A stamp taken within the racy window of its file's date is never
    /// trusted (git's rule): a file written in the same timestamp tick as a
    /// decode, after its stamp, would look unchanged. Such a picture decodes
    /// again on every look, stamping anew, until its date is old: then one
    /// `stat` and no decode, as for every unchanged old file. A date two
    /// minutes ahead (within `clockSkew`) is racy for minutes whatever the
    /// delay, so no clock decides this test.
    func testAJustWrittenPictureIsNotTrustedUntilItsDateIsOld() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-racy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ImageLoader.fileDecodes.watch(dir)
        defer {
            ImageLoader.fileDecodes.unwatch(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        let file = dir.appendingPathComponent("pic.png")
        try pngData.write(to: file)
        let source = ImageSource.file(file)
        func load() async throws -> NSImage {
            try await ImageLoader.load(raw: "pic.png", source: source, maxPixel: ImageLoader.displayMaxPixel).get()
        }
        func decodes() -> Int { ImageLoader.fileDecodes.decodes(in: dir) }
        let racyDate = Date(timeIntervalSinceNow: 120)
        try FileManager.default.setAttributes([.modificationDate: racyDate], ofItemAtPath: file.path)
        _ = try await load()
        _ = try await load()
        XCTAssertEqual(decodes(), 2, "a racy stamp is not trusted: the second look decodes again")
        _ = try await load()
        XCTAssertEqual(decodes(), 3, "and the third: each look stamps anew while the date is racy")

        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: file.path)
        let settled = try await load()
        XCTAssertEqual(decodes(), 4, "the date moved: decoded, stamped safely after it")
        let again = try await load()
        XCTAssertEqual(decodes(), 4, "an unchanged old file: one stat, no decode")
        XCTAssertTrue(again === settled)
    }

    /// Two looks at one file while its decode runs: one decode, and both
    /// get the same picture — the second waits for the running load, which
    /// looked at the file after the second look was asked. The decode is
    /// held at a gate, so "running" is a state, not a timing (constraint 28).
    func testTwoLooksAtOneFileShareOneDecode() async throws {
        let (dir, file) = try heldPictureFolder()
        defer { ImageLoader.fileDecodes.unwatch(dir); try? FileManager.default.removeItem(at: dir) }
        let gate = ImageLoader.fileDecodes.hold(file)
        let asked = ImageLoader.now()
        let first = look(file, requestedAt: asked)
        try await waitUntil("the first decode running") { gate.arrivals == 1 }
        let second = look(file, requestedAt: asked)
        try await waitUntil("the second look waiting") { ImageLoader.fileDecodes.joins(in: dir) == 1 }
        gate.open()
        let (a, b) = (try await first.value.image, try await second.value.image)
        XCTAssertTrue(a === b, "both get the one decode's picture")
        XCTAssertEqual(ImageLoader.fileDecodes.decodes(in: dir), 1)
        XCTAssertEqual(gate.arrivals, 1)
    }

    /// A look asked after the running load looked at the file (the file was
    /// rewritten meanwhile) waits for it but does not take its answer: it
    /// loads itself — its own decode, another instance — and gets the new
    /// picture. (The running load decodes whatever the file holds once its
    /// gate opens, so its size proves nothing; the decode count does.)
    func testALookAskedAfterTheRunningLoadLookedLoadsItself() async throws {
        let (dir, file) = try heldPictureFolder()
        defer { ImageLoader.fileDecodes.unwatch(dir); try? FileManager.default.removeItem(at: dir) }
        let gate = ImageLoader.fileDecodes.hold(file)
        let first = look(file)
        try await waitUntil("the first decode running") { gate.arrivals == 1 }
        try makeImageData(width: 2, height: 2, type: "public.png").write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3000)],
                                              ofItemAtPath: file.path)
        let second = look(file)
        try await waitUntil("the second look waiting") { ImageLoader.fileDecodes.joins(in: dir) == 1 }
        gate.open()
        let (older, newer) = (try await first.value.image, try await second.value.image)
        XCTAssertFalse(newer === older, "not the running load's answer")
        XCTAssertEqual(newer.size, NSSize(width: 2, height: 2))
        XCTAssertEqual(ImageLoader.fileDecodes.decodes(in: dir), 2, "the second look's own decode")
        XCTAssertEqual(gate.arrivals, 2)
    }

    /// The racy window itself, on numbers.
    func testTheRacyWindow() {
        let taken: TimeInterval = 1_000_000
        XCTAssertTrue(ImageLoader.FileStamp.isRacy(modified: taken, takenAt: taken), "the same tick")
        XCTAssertTrue(ImageLoader.FileStamp.isRacy(modified: taken - 2.5, takenAt: taken), "within exFAT's 2 s and the margin")
        XCTAssertTrue(ImageLoader.FileStamp.isRacy(modified: taken + 60, takenAt: taken), "dated after the stamp")
        XCTAssertTrue(ImageLoader.FileStamp.isRacy(modified: taken + 299, takenAt: taken),
                      "ahead within the clock skew a network share may have")
        XCTAssertFalse(ImageLoader.FileStamp.isRacy(modified: taken - 3, takenAt: taken), "old enough")
        XCTAssertFalse(ImageLoader.FileStamp.isRacy(modified: taken - 3600, takenAt: taken))
        XCTAssertEqual(ImageLoader.FileStamp.clockSkew, 300)
        for ahead: TimeInterval in [300, 600, 86_400, 10 * 365 * 86_400] {
            XCTAssertFalse(ImageLoader.FileStamp.isRacy(modified: taken + ahead, takenAt: taken),
                           "a date \(ahead) s ahead was set, never written now: trusted")
        }
    }

    /// A picture dated AHEAD of this Mac's clock beyond `clockSkew` (a
    /// camera whose clock or time zone is ahead, a wrong camera year) is
    /// served from the cache like any old file: before, every look decoded
    /// it again for as long as its date stayed ahead (5 rows scrolled back
    /// in = 5 decodes of a 12 MP photo). Within the skew it is still racy.
    /// Counted by decodes per folder (constraint 28): two looks at each date.
    /// The racy cases one second either side of now are asserted only while
    /// their window provably lasted (the first look's stamp was taken before
    /// `modified + racyWindow`); the others hold for minutes.
    func testAPictureDatedAheadIsTrustedBeyondTheClockSkew() async throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-ahead-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        ImageLoader.fileDecodes.watch(dir)
        defer {
            ImageLoader.fileDecodes.unwatch(dir)
            try? FileManager.default.removeItem(at: dir)
        }
        let cases: [(name: String, offset: TimeInterval, decodes: Int)] = [
            ("-1h", -3600, 1), ("-1s", -1, 2), ("+1s", 1, 2),
            ("+10min", 600, 1), ("+1day", 86_400, 1), ("+10years", 10 * 365 * 86_400, 1),
        ]
        for (index, entry) in cases.enumerated() {
            let file = dir.appendingPathComponent("p\(index).png")
            try pngData.write(to: file)
            let modified = Date(timeIntervalSinceNow: entry.offset)
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: file.path)
            let before = ImageLoader.fileDecodes.decodes(in: dir)
            let raw = "p\(index).png"
            _ = try await ImageLoader.load(raw: raw, source: .file(file), maxPixel: ImageLoader.displayMaxPixel).get()
            let windowLasted = Date() < modified.addingTimeInterval(ImageLoader.FileStamp.racyWindow)
            _ = try await ImageLoader.load(raw: raw, source: .file(file), maxPixel: ImageLoader.displayMaxPixel).get()
            let decodes = ImageLoader.fileDecodes.decodes(in: dir) - before
            if entry.decodes == 2 && !windowLasted { continue }
            XCTAssertEqual(decodes, entry.decodes, "dated \(entry.name): decodes for two looks")
        }
    }

    /// A decode count is the test's own (constraint 28): only files under the
    /// folder the test watches count, so a decode another test left running
    /// elsewhere (a detached decode outlives its test) never moves it — not
    /// even in a sibling folder whose name starts like the watched one.
    func testADecodeCountCountsOnlyTheWatchedFolder() throws {
        let base = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-dc-\(UUID().uuidString)")
        let mine = base.appendingPathComponent("mine"), sibling = base.appendingPathComponent("mine-2")
        let elsewhere = base.appendingPathComponent("other")
        for folder in [mine, sibling, elsewhere] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try pngData.write(to: folder.appendingPathComponent("p.png"))
        }
        ImageLoader.fileDecodes.watch(mine)
        defer {
            ImageLoader.fileDecodes.unwatch(mine)
            try? FileManager.default.removeItem(at: base)
        }
        func decode(_ folder: URL) {
            let file = folder.appendingPathComponent("p.png")
            XCTAssertNotNil(ImageLoader.loadSync(raw: "p.png", source: .file(file), maxPixel: ImageLoader.previewMaxPixel))
        }
        decode(elsewhere)
        decode(sibling)
        XCTAssertEqual(ImageLoader.fileDecodes.decodes(in: mine), 0, "decodes elsewhere are not this test's")
        decode(mine)
        XCTAssertEqual(ImageLoader.fileDecodes.decodes(in: mine), 1, "control: its own decode counts")
        XCTAssertEqual(ImageLoader.fileDecodes.decodes(in: elsewhere), 0, "an unwatched folder counts nothing")
    }

    /// The pure parts of the decision: equal stamps of one untouched file
    /// are current, anything unknown is not; a notification is for the
    /// document whose standardized path it names, nothing else.
    func testTheLookAgainDecision() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-71-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("a.png")
        try pngData.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: 120)],
                                              ofItemAtPath: file.path)
        let racy = ImageLoader.FileStamp(path: file.path)
        XCTAssertEqual(racy?.isRacy, true)
        XCTAssertFalse(ImageLoader.isCurrent(cached: racy, now: ImageLoader.FileStamp(path: file.path)),
                       "dated after its stamp: not trusted (racy), equal or not")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -3600)],
                                              ofItemAtPath: file.path)
        let stamp = ImageLoader.FileStamp(path: file.path)
        XCTAssertNotNil(stamp)
        XCTAssertEqual(stamp?.isRacy, false)
        XCTAssertTrue(ImageLoader.isCurrent(cached: stamp, now: ImageLoader.FileStamp(path: file.path)))
        XCTAssertFalse(ImageLoader.isCurrent(cached: stamp, now: nil), "gone now")
        XCTAssertFalse(ImageLoader.isCurrent(cached: nil, now: stamp), "no stamp recorded")
        XCTAssertNil(ImageLoader.FileStamp(path: dir.appendingPathComponent("none.png").path))
        try Data(pngData + [0]).write(to: file)
        XCTAssertFalse(ImageLoader.isCurrent(cached: stamp, now: ImageLoader.FileStamp(path: file.path)),
                       "rewritten (another size)")

        // Addressed by the folder pictures resolve from: a bundle's rows hold
        // the text file they were rendered with, and a reload that picked
        // the text file again (text.md -> text.markdown) still reaches them.
        let bundle = URL(fileURLWithPath: "/Users/reader/Notes/X.textbundle")
        let document = DocumentLocation(documentURL: bundle, textFileName: "text.md").contentURL
        let repicked = DocumentLocation(documentURL: bundle, textFileName: "text.markdown")
        XCTAssertTrue(ImageLoader.isBaseFolder(repicked.baseFolder, of: document), "after a re-pick")
        XCTAssertTrue(ImageLoader.isBaseFolder(DocumentLocation(documentURL: bundle, textFileName: "text.md").baseFolder,
                                               of: document))
        XCTAssertTrue(ImageLoader.isBaseFolder(URL(fileURLWithPath: "/Users/reader/Notes/../Notes/X.textbundle"),
                                               of: document))
        let plain = URL(fileURLWithPath: "/Users/reader/Notes/doc.md")
        XCTAssertTrue(ImageLoader.isBaseFolder(DocumentLocation(documentURL: plain).baseFolder, of: plain))
        XCTAssertFalse(ImageLoader.isBaseFolder(DocumentLocation(documentURL: plain).baseFolder, of: document),
                       "the folder that holds the bundle is not the bundle")
        XCTAssertFalse(ImageLoader.isBaseFolder(document, of: document), "a text file is no folder")
        XCTAssertFalse(ImageLoader.isBaseFolder(nil, of: document))
        XCTAssertFalse(ImageLoader.isBaseFolder(bundle.path, of: document), "a URL, never a string")
        XCTAssertFalse(ImageLoader.isBaseFolder(bundle, of: nil), "an untitled window looks at nothing")

        // The window posts it on EVERY reload, reading or editing (rev-b5
        // finding 1): once, at the top level of `reloadFromDisk`, before it
        // branches on the Source Edit session, so both branches post, the
        // session's own save echo included. The echo may post: a look never
        // raises the folder panel (`PictureViewTests.
        // testALookAgainNeverAsksForFolderAccess`), so it costs one `stat`
        // per picture row; and another program writing the SAME text (a
        // generator re-run that redrew a picture) cannot be told from it.
        // Reading posts before the read. The picture listens for its own
        // document's folder. Pinned on the sources by role (the window's view
        // cannot run in a test); the rows that hear it look with "now":
        // `PictureViewTests.testAReloadWhileEditingReachesThePreviewAndAnotherWindowWithNow`.
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("QuickMD")
        let view = try String(contentsOf: sources.appendingPathComponent("MarkdownView.swift"), encoding: .utf8)
        let post = "NotificationCenter.default.post(name: ImageLoader.picturesMayHaveChanged, object: reloaded.baseFolder)"
        let reload = try XCTUnwrap(view.range(of: "private func reloadFromDisk("))
        let bodyStart = try XCTUnwrap(view.range(of: "{", range: reload.upperBound..<view.endIndex))
        let bodyEnd = try XCTUnwrap(view.range(of: "\n    }\n", range: bodyStart.upperBound..<view.endIndex))
        let function = view[bodyStart.upperBound..<bodyEnd.lowerBound]
        let branch = try XCTUnwrap(function.range(of: "if editSession.isActive {"), "the branch on the session")
        let read = try XCTUnwrap(function.range(of: "guard let data = try? Data(contentsOf: url)"), "the reading path's read")
        XCTAssertEqual(function.components(separatedBy: post).count, 2, "one post serves both branches")
        let posted = try XCTUnwrap(function.range(of: post))
        XCTAssertTrue(posted.upperBound <= branch.lowerBound,
                      "posted before the session branch: editing posts too, its own save's echo included")
        XCTAssertTrue(branch.upperBound <= read.lowerBound, "control: the read follows the branch, so it follows the post")
        // Under no condition and after no exit but the missing location's.
        let code = function[..<posted.lowerBound].split(separator: "\n")
            .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }.joined(separator: "\n")
        XCTAssertEqual(code.filter { $0 == "{" }.count, code.filter { $0 == "}" }.count,
                       "the post sits at the function's top level, inside no if / guard body")
        XCTAssertEqual(code.components(separatedBy: "return ").count, 2, "only the missing location returns before it")
        let picture = try String(contentsOf: sources.appendingPathComponent("Views/ImageBlockView.swift"), encoding: .utf8)
        XCTAssertTrue(picture.contains(".onReceive(NotificationCenter.default.publisher(for: ImageLoader.picturesMayHaveChanged))"))
        XCTAssertTrue(picture.contains("guard ImageLoader.isBaseFolder(note.object, of: documentURL),"))
        XCTAssertTrue(picture.contains("ask(.lookAgain)"))
    }

    // MARK: - Helpers

    /// A watched folder holding `p.png` (1×1), dated long ago (its stamps
    /// are trusted, `FileStamp.isRacy`).
    private func heldPictureFolder() throws -> (URL, URL) {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("quickmd-share-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("p.png")
        try pngData.write(to: file)
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)],
                                              ofItemAtPath: file.path)
        ImageLoader.fileDecodes.watch(dir)
        return (dir, file)
    }

    /// A picture handed out of a test's task (`NSImage` is `Sendable` only
    /// from macOS 14 on).
    private struct Loaded: @unchecked Sendable {
        let image: NSImage
    }

    /// `p.png` in `file`'s folder, loaded at the window's tier in a task of
    /// its own, asked at `requestedAt` (by default when called).
    private func look(_ file: URL, requestedAt: UInt64 = ImageLoader.now()) -> Task<Loaded, Error> {
        Task {
            Loaded(image: try await ImageLoader.load(raw: "p.png", source: .file(file),
                                                     maxPixel: ImageLoader.displayMaxPixel, requestedAt: requestedAt).get())
        }
    }

    /// Waits until `condition` holds (15 s at most: a bound for a failing
    /// test, never a measurement).
    private func waitUntil(_ what: String, _ condition: () -> Bool) async throws {
        let deadline = Date(timeIntervalSinceNow: 15)
        while !condition(), Date() < deadline {
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTAssertTrue(condition(), "timed out waiting for: \(what)")
    }

    /// A solid-colour bitmap encoded with ImageIO, optionally tagged with an
    /// EXIF orientation.
    private func makeImageData(width: Int, height: Int, type: String, orientation: Int? = nil) throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output, type as CFString, 1, nil))
        var properties: [CFString: Any] = [:]
        if let orientation { properties[kCGImagePropertyOrientation] = orientation }
        CGImageDestinationAddImage(destination, cgImage, properties as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func filePath(_ source: ImageSource?, file: StaticString = #filePath, line: UInt = #line) -> String? {
        guard case .file(let url)? = source else {
            XCTFail("expected .file, got \(String(describing: source))", file: file, line: line)
            return nil
        }
        return url.path
    }
}

private extension Result {
    var failureValue: Failure? {
        if case .failure(let failure) = self { return failure }
        return nil
    }
}

/// Answers `https://quickmd.test/…` with `body` (a PNG) and records each
/// request's path; any other host is not its business.
private final class StubImageProtocol: URLProtocol {
    private static let lock = NSLock()
    private static var body: Data?
    private static var paths: [String] = []

    static var requests: [String] {
        lock.lock(); defer { lock.unlock() }
        return paths
    }

    static func reset(body: Data?) {
        lock.lock(); defer { lock.unlock() }
        self.body = body
        paths = []
    }

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "quickmd.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url else { return }
        Self.lock.lock()
        Self.paths.append(url.path)
        let body = Self.body ?? Data()
        Self.lock.unlock()
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                                       headerFields: ["Content-Type": "image/png", "Content-Length": "\(body.count)"])
        if let response {
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        }
        client?.urlProtocol(self, didLoad: body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

/// 1.18: what CoreSVG draws wrong in the most common README pictures, cured by
/// `SVGMarkupRepair` in the one decode both SVG paths share. Pixel pins pin a
/// ROLE (the text's box lies in the badge's middle band, two lines are drawn
/// apart, a 30 % ink is not solid), never an exact image: every macOS draws
/// glyphs a little differently. Byte pins pin the rewrite itself, which is a
/// pure function of the markup.
final class SVGMarkupRepairTests: XCTestCase {

    // MARK: Fixtures

    /// The shape of GitHub's own workflow badge (`…/actions/workflows/…/badge.svg`):
    /// the position is on the `<tspan>` only, the shadow is `fill-opacity`.
    private let workflowBadge = """
        <svg xmlns="http://www.w3.org/2000/svg" width="144" height="20">
          <title>Build &amp; Test - passing</title>
          <defs>
            <linearGradient id="workflow-fill" x1="50%" y1="0%" x2="50%" y2="100%">
              <stop stop-color="#444D56" offset="0%"></stop>
              <stop stop-color="#24292E" offset="100%"></stop>
            </linearGradient>
            <linearGradient id="state-fill" x1="50%" y1="0%" x2="50%" y2="100%">
              <stop stop-color="#34D058" offset="0%"></stop>
              <stop stop-color="#28A745" offset="100%"></stop>
            </linearGradient>
          </defs>
          <g fill="none" fill-rule="evenodd">
            <g font-family="&#39;DejaVu Sans&#39;,Verdana,Geneva,sans-serif" font-size="11">
              <path id="workflow-bg" d="M0,3 C0,1.3431 1.3552,0 3.02702703,0 L94,0 L94,20 L3.02702703,20 C1.3552,20 0,18.6569 0,17 L0,3 Z" fill="url(#workflow-fill)" fill-rule="nonzero"></path>
              <text fill="#010101" fill-opacity=".3">
                <tspan x="22.1981982" y="15" aria-hidden="true">Build &amp; Test</tspan>
              </text>
              <text fill="#FFFFFF">
                <tspan x="22.1981982" y="14">Build &amp; Test</tspan>
              </text>
            </g>
            <g transform="translate(94)" font-family="&#39;DejaVu Sans&#39;,Verdana,Geneva,sans-serif" font-size="11">
              <path d="M0 0h46.939C48.629 0 50 1.343 50 3v14c0 1.657-1.37 3-3.061 3H0V0z" id="state-bg" fill="url(#state-fill)" fill-rule="nonzero"></path>
              <text fill="#010101" fill-opacity=".3" aria-hidden="true">
                <tspan x="4" y="15">passing</tspan>
              </text>
              <text fill="#FFFFFF">
                <tspan x="4" y="14">passing</tspan>
              </text>
            </g>
            <path fill="#959DA5" d="M11 3c-3.868 0-7 3.132-7 7s3.132 7 7 7 7-3.132 7-7-3.132-7-7-7z"></path>
          </g>
        </svg>
        """

    private func svg(_ body: String, width: Int = 200, height: Int = 100) -> String {
        "<svg xmlns=\"http://www.w3.org/2000/svg\" width=\"\(width)\" height=\"\(height)\" font-family=\"Helvetica\">"
            + "<rect width=\"\(width)\" height=\"\(height)\" fill=\"#fff\"/>\(body)</svg>"
    }

    private func repaired(_ markup: String) -> String {
        String(decoding: SVGMarkupRepair.repaired(Data(markup.utf8)), as: UTF8.self)
    }

    // MARK: Pixels

    /// `image` drawn at `scale` over white: RGBA bytes, the top row first, so
    /// row / scale is the SVG's own y.
    private struct Drawn {
        let width: Int, height: Int, scale: Int
        let rgba: [UInt8]

        init(_ image: NSImage, scale: Int = 4) throws {
            self.scale = scale
            width = Int(image.size.width) * scale
            height = Int(image.size.height) * scale
            let bitmap = try XCTUnwrap(NSBitmapImageRep(
                bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                bytesPerRow: width * 4, bitsPerPixel: 32))
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
            NSColor.white.setFill()
            NSRect(x: 0, y: 0, width: width, height: height).fill()
            image.draw(in: NSRect(x: 0, y: 0, width: width, height: height))
            NSGraphicsContext.restoreGraphicsState()
            let bytes = try XCTUnwrap(bitmap.bitmapData)
            rgba = Array(UnsafeBufferPointer(start: bytes, count: width * height * 4))
        }

        /// The box (in SVG units) of the pixels in the columns `xs` (SVG
        /// units) that `matches`, nil when there are none.
        func box(xs: ClosedRange<Double>, _ matches: (_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool)
            -> (minX: Double, maxX: Double, minY: Double, maxY: Double)? {
            var found: (minX: Int, maxX: Int, minY: Int, maxY: Int)?
            let columns = Int(xs.lowerBound * Double(scale))...min(width - 1, Int(xs.upperBound * Double(scale)))
            for row in 0..<height {
                for column in columns {
                    let p = (row * width + column) * 4
                    guard matches(rgba[p], rgba[p + 1], rgba[p + 2]) else { continue }
                    found = (min(found?.minX ?? column, column), max(found?.maxX ?? column, column),
                             min(found?.minY ?? row, row), max(found?.maxY ?? row, row))
                }
            }
            let s = Double(scale)
            return found.map { (Double($0.minX) / s, Double($0.maxX + 1) / s, Double($0.minY) / s, Double($0.maxY + 1) / s) }
        }

        /// The darkest channel drawn in the columns `xs` (SVG units; all of
        /// them by default): 0 black … 255 white.
        func darkest(xs: ClosedRange<Double>? = nil) -> UInt8 {
            let columns = xs.map { Int($0.lowerBound * Double(scale))...min(width - 1, Int($0.upperBound * Double(scale))) }
                ?? 0...(width - 1)
            var darkest: UInt8 = 255
            for row in 0..<height {
                for column in columns {
                    let p = (row * width + column) * 4
                    darkest = min(darkest, rgba[p], rgba[p + 1], rgba[p + 2])
                }
            }
            return darkest
        }
    }

    private static func light(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool { r > 225 && g > 225 && b > 225 }
    private static func dark(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool { r < 110 && g < 110 && b < 110 }

    // MARK: The workflow badge

    /// The defect as the lead found it in QuickMD's own README: only the feet
    /// of the letters at the top edge. Now the white text of both halves lies
    /// in the badge's middle band, through every decode path (fenced block,
    /// remote / `data:` bytes, the loader's sniffing), at the same size.
    func testWorkflowBadgeTextIsDrawnInTheMiddleBand() throws {
        let images = [
            try XCTUnwrap(SVGImageDecoder.decode(workflowBadge)),
            try XCTUnwrap(SVGImageDecoder.decode(data: Data(workflowBadge.utf8))),
            try XCTUnwrap(ImageLoader.decodeImage(data: Data(workflowBadge.utf8), mediaType: "image/svg+xml",
                                                  maxPixel: ImageLoader.displayMaxPixel)),
        ]
        for image in images {
            try assertBadgeTextDrawn(image)
        }
    }

    /// The badge as a LOCAL file (`![build](badge.svg)` next to the README):
    /// `ImageLoader.decodeFile` sends markup ImageIO declines to the same
    /// decoder, so it is drawn with its text too, at the size
    /// `NSImage(contentsOf:)` gave it before, and cached under its path like
    /// any picture file.
    func testLocalBadgeFileIsDrawnWithItsText() throws {
        let dir = URL(fileURLWithPath: NSTemporaryDirectory())
            .appendingPathComponent("quickmd-svg-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        ImageLoader.retainCachedEntriesForTesting(true)
        ImageLoader.fileDecodes.watch(dir)
        defer {
            ImageLoader.fileDecodes.unwatch(dir)
            ImageLoader.retainCachedEntriesForTesting(false)
        }
        let file = dir.appendingPathComponent("badge.svg")
        try Data(workflowBadge.utf8).write(to: file)
        // Dated well before the stamps (`FileStamp.isRacy`): a cache hit is trusted.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -7200)],
                                              ofItemAtPath: file.path)
        let doc = dir.appendingPathComponent("README.md")

        let raw = "badge.svg"
        let source = try XCTUnwrap(ImageSource.resolve(raw, documentURL: doc))
        let image = try XCTUnwrap(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel))
        XCTAssertEqual(image.size, try XCTUnwrap(NSImage(contentsOf: file)).size, "the size it had before")
        try assertBadgeTextDrawn(image)
        XCTAssertTrue(ImageLoader.loadSync(raw: raw, source: source, maxPixel: ImageLoader.displayMaxPixel) === image,
                      "an unchanged file is served from the cache")
        XCTAssertEqual(ImageLoader.fileDecodes.decodes(in: dir), 1, "decoded once")
    }

    /// GitHub's badge drawn with its text: both halves, in the middle band,
    /// with the shadow at its 30 %.
    private func assertBadgeTextDrawn(_ image: NSImage, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(image.size, NSSize(width: 144, height: 20), "the size comes from the same <svg>",
                       file: file, line: line)
        let drawn = try Drawn(image)
        // The label half (after the logo) and the state half, inside their rounded corners.
        for half in [22.0...92.0, 96.0...139.0] {
            let text = try XCTUnwrap(drawn.box(xs: half, Self.light), "no text drawn in \(half)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(text.minY, 3, "text pushed to the top edge in \(half): \(text)",
                                        file: file, line: line)
            XCTAssertLessThanOrEqual(text.maxY, 17, "\(half): \(text)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(text.maxY - text.minY, 5, "only part of the letters in \(half): \(text)",
                                        file: file, line: line)
            XCTAssertGreaterThanOrEqual(text.maxX - text.minX, 20, "\(half): \(text)", file: file, line: line)
            // The 30 % shadow over the dark gradient (#24292E at its darkest), not solid #010101.
            XCTAssertGreaterThan(drawn.darkest(xs: half), 15, "the text's shadow drawn solid in \(half)",
                                 file: file, line: line)
        }
    }

    /// `fill-opacity` on `<text>` (the shadow under every shields.io and
    /// GitHub badge text) is drawn at its opacity, not solid.
    func testTextFillOpacityIsHonoured() throws {
        for body in [
            ##"<text x="10" y="45" font-size="40" fill="#000" fill-opacity=".3">HH</text>"##,
            ##"<text fill="#000" fill-opacity=".3"><tspan x="10" y="45" font-size="40">HH</tspan></text>"##,
        ] {
            let markup = svg(##"<g font-size="40">\##(body)</g>"##, width: 120, height: 60)
            let drawn = try Drawn(try XCTUnwrap(SVGImageDecoder.decode(markup)))
            let darkest = drawn.darkest()
            XCTAssertLessThan(darkest, 225, "nothing drawn: \(body)")
            XCTAssertGreaterThan(darkest, 140, "30 % black drawn solid (\(darkest)): \(body)")
        }
    }

    /// Lines placed by their tspans (Figma and Inkscape exports, star-history
    /// style cards) are drawn where they are placed, not run together on one
    /// line at the text's own position or at 0,0.
    func testTspansPlacedOnLinesAreDrawnApart() throws {
        for body in [
            ##"<text font-size="20"><tspan x="10" y="30">HHHH</tspan><tspan x="10" y="80">HHHH</tspan></text>"##,
            ##"<text x="10" y="30" font-size="20"><tspan x="10" y="30">HHHH</tspan><tspan x="10" y="80">HHHH</tspan></text>"##,
            ##"<text font-size="20" xml:space="preserve">  <tspan x="10" y="30">HHHH</tspan> <tspan x="10" y="80">HHHH</tspan></text>"##,
        ] {
            let drawn = try Drawn(try XCTUnwrap(SVGImageDecoder.decode(svg(body))))
            let text = try XCTUnwrap(drawn.box(xs: 0...200, Self.dark), "nothing drawn: \(body)")
            XCTAssertLessThanOrEqual(text.maxX, 100, "the lines ran together: \(text) \(body)")
            XCTAssertGreaterThanOrEqual(text.minY, 10, "\(text) \(body)")
            // Something on each line, nothing between them.
            let rows = (0..<drawn.height).filter { row in
                (0..<drawn.width).contains { column in
                    let p = (row * drawn.width + column) * 4
                    return Self.dark(drawn.rgba[p], drawn.rgba[p + 1], drawn.rgba[p + 2])
                }
            }.map { Double($0) / Double(drawn.scale) }
            XCTAssertTrue(rows.contains { (12...31).contains($0) }, "no first line: \(body)")
            XCTAssertTrue(rows.contains { (62...81).contains($0) }, "no second line: \(body)")
            XCTAssertFalse(rows.contains { (35...58).contains($0) }, "drawn between the lines: \(body)")
        }
    }

    // MARK: Links

    /// Everything inside an `<a>` (shields.io's social and linked badges) is
    /// drawn: the `<a>` becomes a `<g>` with the same attributes. Inside text,
    /// in HTML and in names that merely start with "a" nothing changes.
    func testLinkedContentIsDrawn() throws {
        let markup = svg(##"<a href="https://example.com" target="_blank"><rect x="10" y="10" width="30" height="30" fill="#000"/><text x="50" y="35" font-size="20">HH</text></a>"##)
        let drawn = try Drawn(try XCTUnwrap(SVGImageDecoder.decode(markup)))
        let square = try XCTUnwrap(drawn.box(xs: 0...45, Self.dark), "the linked square is not drawn")
        XCTAssertEqual(square.minX, 10, accuracy: 1, "\(square)")
        XCTAssertEqual(square.maxY, 40, accuracy: 1, "\(square)")
        XCTAssertNotNil(drawn.box(xs: 48...200, Self.dark), "the linked text is not drawn")

        XCTAssertEqual(repaired(##"<svg><a href="x" target="_blank"><text x="1" y="2">a</text></a><a/></svg>"##),
                       ##"<svg><g href="x" target="_blank"><text x="1" y="2">a</text></g><g/></svg>"##)
        for markup in [
            svg(##"<text x="1" y="2"><a href="x">a</a></text>"##),
            svg(##"<rect width="9" height="9"><animate attributeName="x" to="5"/></rect>"##),
            svg(##"<foreignObject width="9" height="9"><a xmlns="http://www.w3.org/1999/xhtml" href="x">a</a></foreignObject>"##),
        ] {
            XCTAssertEqual(SVGMarkupRepair.repaired(Data(markup.utf8)), Data(markup.utf8), markup)
        }
    }

    // MARK: Pictures it cannot show

    /// An `<image>` CoreSVG cannot show (a file or web reference, an empty or
    /// a hidden one — pepy.tech's badge) draws nothing, as in a browser,
    /// instead of a red crossed box; one with a `data:` picture stays as it is.
    func testImagesItCannotShowDrawNoPlaceholder() throws {
        func red(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Bool { r > 180 && g < 100 && b < 100 }
        for image in [
            ##"<image x="10" y="10" width="40" height="40" href=""/>"##,
            ##"<image x="10" y="10" width="40" height="40" xlink:href="https://example.com/logo.png"></image>"##,
            ##"<image x="10" y="10" width="40" height="40" href="logo.png"/>"##,
            ##"<image visibility="hidden" x="10" y="10" width="40" height="40" xlink:href=""/>"##,
            ##"<image display="none" x="10" y="10" width="40" height="40" href=""/>"##,
        ] {
            let markup = svg(image).replacingOccurrences(of: "<svg ", with: "<svg xmlns:xlink=\"http://www.w3.org/1999/xlink\" ")
            let drawn = try Drawn(try XCTUnwrap(SVGImageDecoder.decode(markup), image))
            XCTAssertNil(drawn.box(xs: 0...200, red), "a placeholder drawn for \(image)")
        }
        let png = "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNkYAAAAAYAAjCB0C8AAAAASUVORK5CYII="
        for shown in [
            svg(##"<image x="10" y="10" width="40" height="40" href="data:image/png;base64,\##(png)"/>"##),
            svg(##"<image x="10" y="10" width="40" height="40" href=" DATA:image/png;base64,\##(png)"/>"##),
        ] {
            XCTAssertEqual(SVGMarkupRepair.repaired(Data(shown.utf8)), Data(shown.utf8), shown)
        }
        XCTAssertEqual(repaired(##"<svg><image href="a.png" x="1"/><image xlink:href="b.png"></image></svg>"##),
                       ##"<svg><g href="a.png" x="1"/><g xlink:href="b.png"></g></svg>"##)
    }

    /// draw.io writes every label in HTML as a `<switch>`: a `<foreignObject>`
    /// (which CoreSVG cannot draw) and then a plain `<text>` or `<image>` for
    /// a renderer without one. CoreSVG drew no switch at all, so a diagram
    /// lost all its labels; now the fallback text is drawn, and the note draw.io
    /// adds at the bottom for such renderers ("Text is not SVG - cannot
    /// display", a switch whose first child is an empty `<g>`) stays undrawn.
    func testDrawioLabelsAreDrawn() throws {
        // The shape of a current draw.io export (diagrams.net), the label box outlined in light grey.
        let label = ##"""
            <svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" version="1.1" \##
            width="200px" height="100px" viewBox="-0.5 -0.5 200 100"><defs/><g><rect x="0" y="0" width="200" \##
            height="100" fill="#fff"/><rect x="20" y="10" width="120" height="40" rx="6" ry="6" \##
            fill="rgb(255, 255, 255)" stroke="rgb(200, 200, 200)" pointer-events="all"/><g \##
            transform="translate(-0.5 -0.5)"><switch><foreignObject pointer-events="none" width="100%" \##
            height="100%" requiredFeatures="http://www.w3.org/TR/SVG11/feature#Extensibility" \##
            style="overflow: visible; text-align: left;"><div xmlns="http://www.w3.org/1999/xhtml" \##
            style="display: flex; align-items: unsafe center; justify-content: unsafe center; width: 118px; \##
            height: 1px; padding-top: 30px; margin-left: 21px;"><div data-drawio-colors="color: rgb(0, 0, 0); " \##
            style="box-sizing: border-box; font-size: 0px; text-align: center;"><div style="display: \##
            inline-block; font-size: 12px; font-family: Helvetica; color: rgb(0, 0, 0); line-height: 1.2; \##
            pointer-events: all; white-space: normal; overflow-wrap: normal;">Lamp doesn&apos;t \##
            work</div></div></div></foreignObject><text x="80" y="34" fill="rgb(0, 0, 0)" \##
            font-family="Helvetica" font-size="12px" text-anchor="middle">Lamp doesn't \##
            work</text></switch></g></g><switch><g \##
            requiredFeatures="http://www.w3.org/TR/SVG11/feature#Extensibility"/><a transform="translate(0,-5)" \##
            xlink:href="https://www.diagrams.net/doc/faq/svg-export-text-problems" target="_blank"><text \##
            text-anchor="middle" font-size="10px" x="50%" y="100%">Text is not SVG - cannot \##
            display</text></a></switch></svg>
            """##
        let drawn = try Drawn(try XCTUnwrap(SVGImageDecoder.decode(label)))
        // Everything dark is the label, inside its box: not missing, and no note at the bottom.
        let text = try XCTUnwrap(drawn.box(xs: 0...199, Self.dark), "the label is not drawn")
        XCTAssertGreaterThanOrEqual(text.minX, 22, "\(text)")
        XCTAssertLessThanOrEqual(text.maxX, 138, "\(text)")
        XCTAssertGreaterThanOrEqual(text.maxX - text.minX, 60, "only part of the label: \(text)")
        XCTAssertGreaterThanOrEqual(text.minY, 18, "\(text)")
        XCTAssertLessThanOrEqual(text.maxY, 42, "drawn below the label box (the note?): \(text)")
    }

    /// A draw.io label whose fallback is a picture (`<image>` with a `data:`
    /// PNG) is drawn too.
    func testDrawioPictureFallbackIsDrawn() throws {
        let bitmap = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: 1, pixelsHigh: 1, bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
            isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
        bitmap.setColor(NSColor(deviceRed: 1, green: 0, blue: 0, alpha: 1), atX: 0, y: 0)
        let png = try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).base64EncodedString()
        let picture = svg(##"<switch><foreignObject width="100%" height="100%" "##
            + ##"requiredFeatures="http://www.w3.org/TR/SVG11/feature#Extensibility"><div "##
            + ##"xmlns="http://www.w3.org/1999/xhtml">Label</div></foreignObject><image x="150" y="60" width="30" "##
            + ##"height="30" xlink:href="data:image/png;base64,\##(png)"/></switch>"##)
            .replacingOccurrences(of: "<svg ", with: "<svg xmlns:xlink=\"http://www.w3.org/1999/xlink\" ")
        let shown = try Drawn(try XCTUnwrap(SVGImageDecoder.decode(picture)))
        let red = try XCTUnwrap(shown.box(xs: 0...199) { r, g, b in r > 180 && g < 100 && b < 100 },
                                "the picture fallback is not drawn")
        XCTAssertEqual(red.minX, 150, accuracy: 1)
        XCTAssertEqual(red.maxY, 90, accuracy: 1)
    }

    /// The switch rewrite, byte for byte, and every switch it leaves as it is
    /// (CoreSVG then draws nothing of it, as before): older draw.io's
    /// placeholder and HTML source as text, a fallback with conditions of its
    /// own, anything but foreignObjects and then one `<text>` / `<image>`.
    func testSwitchRewriteChangesOnlyWhatItMust() {
        let foreign = ##"<foreignObject requiredFeatures="f"><div xmlns="h">A &amp; <b>B</b></div></foreignObject>"##
        XCTAssertEqual(repaired("<svg><switch>\(foreign)<text x=\"1\" y=\"2\">A</text></switch></svg>"),
                       "<svg><g><text x=\"1\" y=\"2\">A</text></g></svg>")
        XCTAssertEqual(repaired(##"<svg><switch transform="translate(1 2)"> <foreignObject/> <!-- c -->"##
                                + "\(foreign)\n<image href=\"data:image/png;base64,AA\"/> </switch></svg>"),
                       ##"<svg><g transform="translate(1 2)">  <!-- c -->"##
                        + "\n<image href=\"data:image/png;base64,AA\"/> </g></svg>")
        XCTAssertEqual(repaired("<svg><switch>\(foreign)<text>a &lt; b</text></switch></svg>"),
                       "<svg><g><text>a &lt; b</text></g></svg>", "a less-than sign is no markup")
        for markup in [
            "<svg><switch>\(foreign)<text>[Not supported by viewer]</text></switch></svg>",
            "<svg><switch>\(foreign)<text>Schema&lt;br&gt;1</text></switch></svg>",
            "<svg><switch>\(foreign)<text>&lt;/b&gt;</text></switch></svg>",
            "<svg><switch>\(foreign)<text systemLanguage=\"pl\">A</text></switch></svg>",
            "<svg><switch>\(foreign)<text>A</text><text>B</text></switch></svg>",
            "<svg><switch>\(foreign)<g><text>A</text></g></switch></svg>",
            "<svg><switch><text>A</text>\(foreign)</switch></svg>",
            "<svg><switch><text>A</text></switch></svg>",
            "<svg><switch>\(foreign)</switch></svg>",
            "<svg><switch>x\(foreign)<text>A</text></switch></svg>",
            "<svg><switch>\(foreign)<![CDATA[x]]><text>A</text></switch></svg>",
            "<svg><switch>\(foreign)<text>A<switch/></text></switch></svg>",
            "<svg><switch><g requiredFeatures=\"f\"/><text>Text is not SVG - cannot display</text></switch></svg>",
            "<svg><switch><g requiredFeatures=\"f\"/><a href=\"x\"><text>Text is not SVG - cannot display</text></a></switch></svg>",
            "<svg><text>A<switch>\(foreign)<tspan>B</tspan></switch></text></svg>",
            "<svg><switch>\(foreign)<text>A</text></svg>",
            "<svg><switch>\(foreign)<text>A</text></switch>",
        ] {
            XCTAssertEqual(repaired(markup), markup)
        }
    }

    // MARK: The rewrite

    /// What changes, byte for byte: the position moves onto `<text>`, each
    /// further placed tspan starts a `<text>` of its own (without the `id`),
    /// `fill-opacity` is renamed; attribute values are copied as they are.
    func testRewriteChangesOnlyWhatItMust() {
        XCTAssertEqual(repaired(##"<svg><text fill="#fff"><tspan x="4" y='14'>passing</tspan></text></svg>"##),
                       ##"<svg><text fill="#fff" x="4" y='14'><tspan x="4" y='14'>passing</tspan></text></svg>"##)
        XCTAssertEqual(
            repaired(##"<svg><text id="t" x="0" y="0" class="c" fill-opacity=".5"><tspan x="1" y="2">a</tspan> <tspan x = "1" y="4.5em">b<tspan>c</tspan></tspan></text></svg>"##),
            ##"<svg><text id="t" class="c" opacity=".5" x="1" y="2"><tspan x="1" y="2">a</tspan> </text><text class="c" opacity=".5" x = "1" y="4.5em"><tspan x = "1" y="4.5em">b<tspan>c</tspan></tspan></text></svg>"##)
        // Something drawn before the first placed tspan stays at the text's own place.
        XCTAssertEqual(repaired(##"<svg><text x="5" y="6">Label: <tspan x="1" y="2">a</tspan></text></svg>"##),
                       ##"<svg><text x="5" y="6">Label: </text><text x="1" y="2"><tspan x="1" y="2">a</tspan></text></svg>"##)
        // Kept white space counts as something drawn.
        XCTAssertEqual(repaired(##"<svg><text xml:space="preserve"> <tspan x="1" y="2">a</tspan></text></svg>"##),
                       ##"<svg><text xml:space="preserve"> </text><text xml:space="preserve" x="1" y="2"><tspan x="1" y="2">a</tspan></text></svg>"##)
        XCTAssertEqual(repaired(##"<svg><text x="1" y="2" fill-opacity=".3" stroke="none">a</text></svg>"##),
                       ##"<svg><text x="1" y="2" opacity=".3" stroke="none">a</text></svg>"##)
    }

    /// The rewrite leaves these bytes exactly as they came — no shape, a shape
    /// it must not touch, or markup it does not understand.
    func testMarkupItMustNotTouchReachesTheDecoderUnchanged() {
        let unchanged: [String] = [
            // No shape at all (the cheap test).
            svg(##"<rect width="10" height="10"/><path d="M0 0h10v10z"/>"##),
            svg(##"<text x="10" y="20">plain text</text>"##),
            // Already where its tspan says; positions the rewrite cannot work out.
            svg(##"<text x="1" y="2"><tspan x="1" y="2">a</tspan></text>"##),
            svg(##"<text x="1" y="2"><tspan x="1" dy="1.2em">a</tspan><tspan x="1" dy="1.2em">b</tspan></text>"##),
            svg(##"<text><tspan x="1">a</tspan></text>"##),
            svg(##"<text dx="3"><tspan x="1" y="2">a</tspan></text>"##),
            svg(##"<text textLength="90"><tspan x="1" y="2">a</tspan><tspan x="1" y="9">b</tspan></text>"##),
            svg(##"<text><textPath href="#p"><tspan x="1" y="2">a</tspan></textPath></text>"##),
            // fill-opacity that must stay: in a style attribute (a value), with an opacity, with a stroke.
            svg(##"<text x="1" y="2" style="fill-opacity:.3">a</text>"##),
            svg(##"<text x="1" y="2" fill-opacity=".3" opacity=".5">a</text>"##),
            svg(##"<text x="1" y="2" fill-opacity=".3" stroke="#000">a</text>"##),
            svg(##"<g fill-opacity=".3"><text x="1" y="2">a</text></g>"##),
            // A stroke may reach the text: `opacity` would fade it too (a 0 would hide outlined text).
            svg(##"<g stroke="#000"><text x="1" y="2" fill-opacity="0">a</text></g>"##),
            svg(##"<text x="1" y="2" fill-opacity="0" style="stroke:#000">a</text>"##),
            // CoreSVG draws the data: picture of the LAST reference: an image with one stays.
            svg(##"<image href="x.png" xlink:href="data:image/png;base64,AA"/>"##),
            // The shape only inside a comment, CDATA, style, script, foreignObject or a value.
            svg(##"<!-- <text><tspan x="1" y="2">a</tspan></text> fill-opacity -->"##),
            svg(##"<style><![CDATA[ /* <text><tspan x="1" y="2"> */ ]]></style>"##),
            svg(##"<style>text { fill-opacity: .3 } /* <tspan x="1" y="2"> */</style>"##),
            svg(##"<script>if (a < b) { "<text><tspan x='1' y='2'>" }</script>"##),
            svg(##"<foreignObject width="9" height="9"><p xmlns="http://www.w3.org/1999/xhtml"><text><tspan x="1" y="2">a</tspan></text></p></foreignObject>"##),
            svg(##"<desc>&lt;text&gt;&lt;tspan x="1" y="2"&gt;</desc><rect aria-label="<tspan x='1' y='2'>"/>"##),
            // Markup the scanner does not understand.
            ##"<svg width="9" height="9"><text><tspan x="1" y="2">a</tspan></text>"##,
            ##"<svg width="9" height="9"><text><tspan x="1" y="2">a</tspan></text></svg"##,
            ##"<svg width="9" height="9"><text><tspan x="1" y="2">a</tspan></svg></text>"##,
            ##"<svg width="9" height="9"><text fill=#fff><tspan x="1" y="2">a</tspan></text></svg>"##,
            ##"<svg width="9" height="9"><text><tspan x="1"y="2">a</tspan></text></svg>"##,
            ##"<svg width="9" height="9"><text><text><tspan x="1" y="2">a</tspan></text></text></svg>"##,
            ##"<svg width="9" height="9"><!-- <text><tspan x="1" y="2">a</tspan></text></svg>"##,
            ##"<!DOCTYPE svg [<!ENTITY t "<tspan x='1' y='2'>a</tspan>">]><svg><text>&t;</text><text><tspan x="1" y="2">a</tspan></text></svg>"##,
            ##"<!DOCTYPE svg SYSTEM "a>b" [<!ENTITY t "<image href='u.png'/>">]><svg><text>&t;</text><image href="u.png"/></svg>"##,
        ]
        for markup in unchanged {
            let data = Data(markup.utf8)
            XCTAssertEqual(SVGMarkupRepair.repaired(data), data, markup)
        }
        // Bytes that are not UTF-8 (Latin-1 é in the title) are never scanned.
        let latin1 = Data(##"<svg><title>caf"##.utf8) + Data([0xE9])
            + Data(##"</title><text><tspan x="1" y="2">a</tspan></text></svg>"##.utf8)
        XCTAssertEqual(SVGMarkupRepair.repaired(latin1), latin1)
    }

    /// A `<text>` with a long attribute and many placed tspans: the copies of
    /// its start tag stay within the input's own size, so hostile markup cannot
    /// multiply itself (111 KB came out as 80 MB, a 2 MB file as tens of GB).
    func testTextCopiesAreBounded() {
        let markup = "<svg><text class=\"" + String(repeating: "a", count: 20_000) + "\">"
            + (0..<4_000).map { "<tspan x=\"1\" y=\"\($0)\"/>" }.joined() + "</text></svg>"
        let data = Data(markup.utf8)
        XCTAssertLessThanOrEqual(SVGMarkupRepair.repaired(data).count, 3 * data.count)
    }

    /// One linear pass: path-heavy markup (2 MB at the large side), texts to
    /// repair between the paths, one text of many lines and a deep nesting
    /// cost in proportion to their size (`CostScaling`, never the clock).
    func testRepairCostIsLinear() {
        let path = ##"<path fill="#123456" d="M0 0C1.5 2.5 3.5 4.5 5 6L7 8.25 9 10.5 11 12.75 13 15 17 19.25 21 23.5 25 27.75H14V16Z"/>"##
        let inputs: [(String, (Int) -> String)] = [
            ("paths and badge texts", { n in
                self.svg((0..<n).map { i in
                    i % 50 == 0 ? ##"<text fill-opacity=".3"><tspan x="1" y="2">a</tspan></text>"## : path
                }.joined())
            }),
            ("one text of many lines", { n in
                self.svg("<text>" + (0..<n).map { ##"<tspan x="1" y="\##($0)">line</tspan>"## }.joined() + "</text>")
            }),
            ("deep nesting", { n in
                self.svg(String(repeating: "<g>", count: n) + ##"<text><tspan x="1" y="2">a</tspan></text>"##
                    + String(repeating: "</g>", count: n))
            }),
            ("draw.io labels, one entity at the end", { n in
                self.svg(String(repeating: "<switch><foreignObject><p>x</p></foreignObject><text>label</text></switch>",
                                count: n) + "<text>&amp;</text>")
            }),
            ("nested switches", { n in
                self.svg(String(repeating: "<switch>", count: n) + "<foreignObject/><text>a</text>"
                    + String(repeating: "</switch>", count: n))
            }),
        ]
        for (name, build) in inputs {
            let cost = CostScaling.compare(small: 2_500, limit: 24) { n in
                let data = Data(build(n).utf8)
                return { _ = SVGMarkupRepair.repaired(data) }
            }
            XCTAssertLessThanOrEqual(cost.ratio, 24, "\(name): \(cost)")
        }
        // The large path-heavy input really is repaired, all of it.
        let large = Data(inputs[0].1(20_000).utf8)
        XCTAssertGreaterThan(large.count, 2_000_000)
        let out = SVGMarkupRepair.repaired(large)
        XCTAssertEqual(out.count, large.count + 400 * (##" x="1" y="2""##.utf8.count - ##"fill-"##.utf8.count))
    }
}
