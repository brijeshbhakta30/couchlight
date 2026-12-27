import Foundation
import Testing

@testable import CouchlightCore

/// Answers requests without a network, and remembers what was asked.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    struct Request { let url: URL, headers: [String: String], body: String }
    typealias Reply = @Sendable (Request) -> (Int, [String: String], String)
    nonisolated(unsafe) private static var replies: [String: Reply] = [:]
    nonisolated(unsafe) private static var asked: [String: [Request]] = [:]
    private static let lock = NSLock()

    static func client(login: OpenSubtitles.Login? = nil, _ reply: @escaping Reply) -> (OpenSubtitles, String) {
        let host = UUID().uuidString.lowercased() + ".test"
        lock.withLock { replies[host] = reply }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        let client = OpenSubtitles(
            key: "secret", login: login, userAgent: "Couchlight v1.0",
            api: URL(string: "https://\(host)/api/v1/")!, session: URLSession(configuration: configuration))
        return (client, host)
    }

    static func requests(_ host: String) -> [Request] { lock.withLock { asked[host] ?? [] } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        let url = request.url!, host = url.host()!
        var body = Data()
        if let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while case let count = stream.read(&buffer, maxLength: 4096), count > 0 { body += buffer[..<count] }
        }
        let asked = Request(
            url: url, headers: request.allHTTPHeaderFields ?? [:], body: String(decoding: body, as: UTF8.self))
        let reply = Self.lock.withLock {
            Self.asked[host, default: []].append(asked)
            return Self.replies[host]!
        }
        let (status, headers, text) = reply(asked)
        client?.urlProtocol(
            self,
            didReceive: HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!,
            cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

private func entry(_ id: Int, downloads: Int = 1, exact: Bool? = nil) -> String {
    """
    {"attributes":{"language":"en","release":"Release \(id)","download_count":\(downloads),
    "hearing_impaired":false,"foreign_parts_only":false,"ai_translated":false,"machine_translated":false,
    \(exact.map { "\"moviehash_match\":\($0)," } ?? "")
    "feature_details":{"parent_title":"Night Shift","title":"Pilot","season_number":1,"episode_number":2},
    "files":[{"file_id":\(id),"cd_number":1,"file_name":"x.srt"}]}}
    """
}

@Test func searchesByContentsThenNameThenTitle() async throws {
    let (client, host) = FakeServer.client { request in
        let query = request.url.query() ?? ""
        if query.contains("moviehash") {
            return (200, [:], #"{"data":["# + entry(1, exact: true) + "," + entry(9, exact: false) + "]}")
        }
        if query.contains("season_number") { return (200, [:], #"{"data":["# + entry(4) + "]}") }
        // Even if it claims so, a name can never be an exact match.
        return (200, [:], #"{"data":["# + [entry(2, downloads: 5), entry(3, downloads: 50, exact: true), entry(1)]
            .joined(separator: ",") + "]}")
    }
    let file = URL(filePath: "/Volumes/Private Drive/Secret Folder/Night.Shift.S01E02.720p+x.mkv")
    let query = SubtitleQuery(file: file, hash: "00ff", languages: ["pt-pt", "en"])
    let found = try await client.search(query)
    #expect(found.map(\.id) == [1, 3, 2, 4])
    #expect(found.map(\.isExactMatch) == [true, false, false, false])
    #expect(found[0].title == "Night Shift S1 E2")

    let requests = FakeServer.requests(host)
    #expect(requests.map { $0.url.query(percentEncoded: true) ?? "" } == [
        "languages=en,pt-pt&moviehash=00ff",
        "languages=en,pt-pt&query=night.shift.s01e02.720p%2Bx",
        "episode_number=2&languages=en,pt-pt&query=night%20shift&season_number=1&type=episode",
    ])
    for request in requests {
        #expect(request.headers["Api-Key"] == "secret")
        #expect(request.headers["User-Agent"] == "Couchlight v1.0")
        #expect(!request.url.absoluteString.lowercased().contains("private"))
        #expect(!request.url.absoluteString.lowercased().contains("secret"))
    }
}

private let wanted = OnlineSubtitle(
    id: 7, release: "../../Night/Shift", language: "en", downloads: 1, isHearingImpaired: false,
    isForced: false, isMachineMade: false, title: nil, isExactMatch: true)

@Test func downloadsWithoutSendingTheKeyToTheFileServer() async throws {
    let (client, host) = FakeServer.client(login: .init(name: "me", password: "pw")) { request in
        switch request.url.lastPathComponent {
        case "login": (200, [:], #"{"token":"abc","base_url":"evil.example.com"}"#)
        case "download":
            (200, [:], #"{"link":"https://\#(request.url.host()!)/file/x.srt","file_name":"x.srt","remaining":19}"#)
        default: (200, [:], "1\n00:00:01,000 --> 00:00:02,000\nHi\n")
        }
    }
    let download = try await client.download(wanted)
    #expect(download.remaining == 19)
    let requests = FakeServer.requests(host)
    #expect(requests.map(\.url.lastPathComponent) == ["login", "download", "x.srt"])
    #expect(requests[1].headers["Authorization"] == "Bearer abc")
    #expect(requests[1].body == #"{"file_id":7}"#)
    #expect(requests[2].headers["Api-Key"] == nil)
    #expect(requests[2].headers["Authorization"] == nil)
}

@Test func explainsRefusals() async throws {
    let (used, _) = FakeServer.client { _ in (406, [:], #"{"remaining":-1,"reset_time":"5 hours"}"#) }
    await #expect(throws: OpenSubtitlesError.limitReached(resets: "5 hours")) { try await used.download(wanted) }
    let (wrong, _) = FakeServer.client { _ in (403, [:], "{}") }
    await #expect(throws: OpenSubtitlesError.invalidKey) { try await wrong.check() }
    let (password, _) = FakeServer.client(login: .init(name: "a", password: "b")) {
        $0.url.lastPathComponent == "login" ? (401, [:], "{}") : (200, [:], "{}")
    }
    await #expect(throws: OpenSubtitlesError.wrongPassword) { try await password.check() }
    let count = Counter()
    let (busy, _) = FakeServer.client { _ in
        count.next() == 1 ? (429, ["ratelimit-reset": "1"], "") : (200, [:], "{}")
    }
    try await busy.check()
}

private final class Counter: @unchecked Sendable {
    private var value = 0
    private let lock = NSLock()
    func next() -> Int { lock.withLock { value += 1; return value } }
}

@Test func hashesLikeOpenSubtitles() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: url) }
    // Ones at the start and twos at the end, in whole numbers of eight bytes.
    var data = Data()
    for value in [1, 0, 2] as [UInt64] {
        for _ in 0..<8192 { withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) } }
    }
    try data.write(to: url)
    #expect(try OpenSubtitles.hash(of: url) == String(format: "%016x", 196_608 + 8192 + 16384))
    try Data([1, 2]).write(to: url)
    #expect(try OpenSubtitles.hash(of: url) == nil)
}

@Test func keepsDownloadsPerVideo() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = DownloadedSubtitles(directory: folder.appending(path: "Subtitles"))
    let saved = try store.save(Data("x".utf8), for: wanted, named: "a.exe", fingerprint: "abc")
    #expect(saved.deletingLastPathComponent().lastPathComponent == "abc")
    #expect(saved.pathExtension == "srt")
    let files = store.files(for: "abc")
    #expect(files.map(\.language) == ["en"])
    #expect(SubtitleFinder.best(of: files, languages: ["fr"])?.match == .downloaded)
    #expect(store.files(for: "other").isEmpty)

    let video = folder.appending(path: "Film.One.mkv")
    let beside = try DownloadedSubtitles.save(Data("new".utf8), for: wanted, named: "a.srt", beside: video)
    #expect(beside?.lastPathComponent == "Film.One.en.srt")
    // A file that is already there is never replaced.
    #expect(try DownloadedSubtitles.save(Data("other".utf8), for: wanted, named: "a.srt", beside: video) == nil)
    #expect(try String(contentsOf: beside!, encoding: .utf8) == "new")
}
