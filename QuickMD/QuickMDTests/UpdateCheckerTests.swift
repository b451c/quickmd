#if !APPSTORE
import Network
import XCTest

/// What the request for the latest release number says about the reader:
/// nothing. Read off the wire by a server on 127.0.0.1, because the headers
/// URLSession adds by itself (User-Agent with the app's and macOS's versions,
/// Accept-Language with the user's languages) are added below the request
/// object and below `URLProtocol`: neither shows them.
final class UpdateCheckerTests: XCTestCase {

    private var server: LoopbackServer!

    override func setUp() async throws {
        server = try await LoopbackServer.start()
    }

    override func tearDown() {
        server.stop()
        server = nil
    }

    private static let release = #"{"tag_name": "v9.8.7", "name": "QuickMD 9.8.7"}"#

    func testTheRequestSaysNothingAboutTheReader() async throws {
        server.answers = ["/latest": .init(body: Self.release)]
        let version = await UpdateChecker.fetchLatestVersion(from: server.url("/latest"))
        XCTAssertEqual(version, "9.8.7")
        assertPlain(try XCTUnwrap(server.requests.first))
    }

    /// GitHub answers with a redirect when a repository was renamed: the
    /// request that follows it is as plain as the first.
    func testARedirectedRequestIsPlainToo() async throws {
        server.answers = ["/latest": .init(status: "301 Moved Permanently", headers: ["Location: /moved"], body: ""),
                          "/moved": .init(body: Self.release)]
        let version = await UpdateChecker.fetchLatestVersion(from: server.url("/latest"))
        XCTAssertEqual(version, "9.8.7")
        XCTAssertEqual(server.requests.map(\.path), ["/latest", "/moved"])
        for request in server.requests { assertPlain(request) }
    }

    /// Nothing links two checks: a cookie or an entity tag of the first
    /// answer never comes back with the second, and the second reaches the
    /// server (no cached answer).
    func testTwoChecksCannotBeLinked() async throws {
        server.answers = ["/latest": .init(headers: ["Set-Cookie: id=reader-1; Max-Age=600000; Path=/",
                                                     "ETag: \"tag-reader-1\"", "Cache-Control: max-age=600000"],
                                           body: Self.release)]
        for _ in 0..<2 {
            let version = await UpdateChecker.fetchLatestVersion(from: server.url("/latest"))
            XCTAssertEqual(version, "9.8.7")
        }
        XCTAssertEqual(server.requests.count, 2)
        for request in server.requests {
            assertPlain(request)
            XCTAssertFalse(request.head.contains("reader-1"), request.head)
        }
    }

    func testAnythingButAReleaseIsNoVersion() async {
        server.answers = ["/404": .init(status: "404 Not Found", body: Self.release),
                          "/text": .init(body: "not JSON"),
                          "/other": .init(body: #"{"message": "rate limited"}"#)]
        for path in ["/404", "/text", "/other"] {
            let version = await UpdateChecker.fetchLatestVersion(from: server.url(path))
            XCTAssertNil(version, path)
        }
    }

    /// The two headers URLSession would fill in by itself carry the fixed
    /// words; no header has the system's traces, whatever a later macOS adds.
    private func assertPlain(_ request: LoopbackServer.Request, line: UInt = #line) {
        XCTAssertEqual(request.values(of: "User-Agent"), ["QuickMD"], request.head, line: line)
        XCTAssertEqual(request.values(of: "Accept-Language"), ["en"], request.head, line: line)
        XCTAssertEqual(request.values(of: "Cookie"), [], request.head, line: line)
        let version = ProcessInfo.processInfo.operatingSystemVersion
        // Without Host: "127.0.0.1" holds "27.0".
        let sent = request.head.components(separatedBy: "\r\n").dropFirst()
            .filter { !$0.lowercased().hasPrefix("host:") }.joined(separator: "\n")
        for trace in ["CFNetwork", "Darwin", "Macintosh", "\(version.majorVersion).\(version.minorVersion)",
                      NSUserName(), ProcessInfo.processInfo.processName] {
            XCTAssertFalse(sent.localizedCaseInsensitiveContains(trace), "\(trace) in \(sent)", line: line)
        }
    }
}

/// A tiny HTTP server on 127.0.0.1 (a free port): keeps every request's head
/// as it came over the wire and answers by path.
private final class LoopbackServer: @unchecked Sendable {
    struct Request {
        let head: String
        var path: String { head.split(separator: " ").dropFirst().first.map(String.init) ?? "" }

        func values(of name: String) -> [String] {
            head.components(separatedBy: "\r\n").dropFirst().compactMap { line in
                guard let colon = line.firstIndex(of: ":"),
                      line[..<colon].caseInsensitiveCompare(name) == .orderedSame else { return nil }
                return line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            }
        }
    }

    struct Answer {
        var status = "200 OK"
        var headers: [String] = []
        var body: String
    }

    private let listener: NWListener
    private let queue = DispatchQueue(label: "UpdateCheckerTests.server")
    private var storedAnswers: [String: Answer] = [:]
    private var storedRequests: [Request] = []

    var answers: [String: Answer] {
        get { queue.sync { storedAnswers } }
        set { queue.sync { storedAnswers = newValue } }
    }
    var requests: [Request] { queue.sync { storedRequests } }

    private init() throws {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
    }

    static func start() async throws -> LoopbackServer {
        let server = try LoopbackServer()
        server.listener.newConnectionHandler = { [weak server] in server?.serve($0) }
        try await withCheckedThrowingContinuation { (ready: CheckedContinuation<Void, Error>) in
            server.listener.stateUpdateHandler = { [weak server] state in
                switch state {
                case .ready: ready.resume()
                case .failed(let error): ready.resume(throwing: error)
                default: return
                }
                server?.listener.stateUpdateHandler = nil
            }
            server.listener.start(queue: server.queue)
        }
        return server
    }

    func stop() { listener.cancel() }

    func url(_ path: String) -> URL {
        URL(string: "http://127.0.0.1:\(listener.port?.rawValue ?? 0)\(path)")!
    }

    private func serve(_ connection: NWConnection) {
        connection.start(queue: queue)
        read(connection, Data())
    }

    private func read(_ connection: NWConnection, _ received: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, ended, error in
            guard let self else { return connection.cancel() }
            let all = received + (data ?? Data())
            guard let end = all.range(of: Data("\r\n\r\n".utf8)) else {
                return ended || error != nil ? connection.cancel() : self.read(connection, all)
            }
            let request = Request(head: String(decoding: all[..<end.lowerBound], as: UTF8.self))
            self.storedRequests.append(request)
            let answer = self.storedAnswers[request.path] ?? Answer(status: "404 Not Found", body: "")
            let head = ["HTTP/1.1 \(answer.status)", "Content-Type: application/json",
                        "Content-Length: \(answer.body.utf8.count)", "Connection: close"] + answer.headers
            connection.send(content: Data((head.joined(separator: "\r\n") + "\r\n\r\n" + answer.body).utf8),
                            contentContext: .finalMessage, completion: .contentProcessed { _ in connection.cancel() })
        }
    }
}
#endif
