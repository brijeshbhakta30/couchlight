import Foundation

/// A subtitle that can be downloaded.
public struct OnlineSubtitle: Equatable, Identifiable, Sendable {
    /// The file's number, which is what gets downloaded.
    public let id: Int
    public let release: String
    /// Such as "en" or "pt-BR".
    public let language: String?
    public let downloads: Int
    public let isHearingImpaired: Bool
    public let isForced: Bool
    /// Translated by a machine, which is usually worse.
    public let isMachineMade: Bool
    /// The show or film, and the episode, that it was made for.
    public let title: String?
    /// Made for exactly this file, going by its contents.
    public let isExactMatch: Bool
}

/// What to look for. Holds everything that is ever sent.
public struct SubtitleQuery: Equatable, Sendable {
    /// Of the file's contents. See `OpenSubtitles.hash`.
    public var hash: String?
    /// The filename without its extension, or what the user typed instead.
    public var text: String
    public var title: String?
    public var year: Int?
    public var season: Int?
    public var episode: Int?
    /// Codes as OpenSubtitles writes them. Empty for every language.
    public var languages: [String]

    public init(hash: String? = nil, text: String, languages: [String] = []) {
        self.hash = hash
        self.text = text
        self.languages = languages
    }

    /// Fills in the show, season and episode from the name of the file, never its folders.
    public init(file: URL, hash: String?, languages: [String]) {
        self.init(
            hash: hash, text: file.deletingPathExtension().lastPathComponent, languages: languages)
        let name = NameParser.parse(file.path)
        title = name.title.isEmpty ? nil : name.title
        year = name.year
        season = name.season
        episode = name.episodes.first
    }
}

public enum OpenSubtitlesError: Error, Equatable {
    case invalidKey
    case wrongPassword
    case offline
    case unavailable
    /// No downloads left. The text says when there will be more, in OpenSubtitles' words.
    case limitReached(resets: String?)
}

/// Searches OpenSubtitles and downloads the one file the user picks.
public actor OpenSubtitles {
    public struct Login: Equatable, Sendable {
        public let name, password: String
        public init(name: String, password: String) {
            self.name = name
            self.password = password
        }
    }

    public struct Download: Equatable, Sendable {
        public let data: Data
        public let fileName: String
        /// Downloads left today, as OpenSubtitles counts them.
        public let remaining: Int?
    }

    private let key: String
    private let login: Login?
    private let userAgent: String
    private let session: URLSession
    private var api: URL
    private var token: String?
    private let limiter = Limiter(1)
    private var lastRequest = ContinuousClock.now - .seconds(1)

    /// - Parameter userAgent: the app's name and version, which OpenSubtitles asks for.
    public init(
        key: String, login: Login? = nil, userAgent: String,
        api: URL = URL(string: "https://api.opensubtitles.com/api/v1/")!,
        session: URLSession? = nil
    ) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.login = login
        self.userAgent = userAgent
        self.api = api
        self.session = session ?? MetadataRequests.makeSession()
    }

    // MARK: - Asking

    /// Throws if the key, or the name and password, are not accepted.
    public func check() async throws {
        let _: Ignored = try await get("infos/formats")
        if login != nil { try await logIn() }
    }

    /// Looks by contents first, then by name, then by title. Searching uses up no downloads.
    public func search(_ query: SubtitleQuery) async throws -> [OnlineSubtitle] {
        var found: [OnlineSubtitle] = []
        var seen: Set<Int> = []
        func add(_ subtitles: [OnlineSubtitle]) {
            for subtitle in subtitles.sorted(by: { $0.downloads > $1.downloads })
            where seen.insert(subtitle.id).inserted { found.append(subtitle) }
        }
        let languages = query.languages.map { $0.lowercased() }.sorted().joined(separator: ",")
        let common = languages.isEmpty ? [:] : ["languages": languages]
        if let hash = query.hash {
            add(try await ask(common.merging(["moviehash": hash]) { $1 }).filter(\.isExactMatch))
        }
        let text = query.text.lowercased().trimmingCharacters(in: .whitespaces)
        if !text.isEmpty { add(try await ask(common.merging(["query": text]) { $1 }).map(\.inexact)) }
        if found.count < 20, let title = query.title?.lowercased(), !title.isEmpty, title != text {
            var asked = common.merging(["query": title]) { $1 }
            if let season = query.season, let episode = query.episode {
                asked["season_number"] = String(season)
                asked["episode_number"] = String(episode)
                asked["type"] = "episode"
            } else {
                asked["type"] = "movie"
                if let year = query.year { asked["year"] = String(year) }
            }
            add(try await ask(asked).map(\.inexact))
        }
        return found
    }

    /// Downloads one file, which uses up one of the day's downloads.
    public func download(_ subtitle: OnlineSubtitle) async throws -> Download {
        if login != nil, token == nil { try await logIn() }
        let link: Link = try await post("download", ["file_id": subtitle.id], loggedIn: true)
        guard let url = URL(string: link.link), ["https", api.scheme].contains(url.scheme) else {
            throw OpenSubtitlesError.unavailable
        }
        // The file is on another server, which is not sent the key.
        var request = URLRequest(url: url)
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        let data = try await send(request)
        guard !data.isEmpty, data.count < 30_000_000 else { throw OpenSubtitlesError.unavailable }
        return Download(data: data, fileName: link.fileName ?? "subtitle.srt", remaining: link.remaining)
    }

    /// What is left today, which can only be asked with an account.
    public func remainingDownloads() async throws -> Int? {
        guard login != nil else { return nil }
        if token == nil { try await logIn() }
        let user: User = try await get("infos/user", loggedIn: true)
        return user.data.remainingDownloads
    }

    private func logIn() async throws {
        guard let login else { return }
        do {
            let answer: LoginAnswer = try await post(
                "login", ["username": login.name, "password": login.password])
            token = answer.token
            // Some accounts get a server of their own. Only follow it to OpenSubtitles itself.
            if let host = answer.baseUrl, api.host()?.hasSuffix("opensubtitles.com") == true,
                host.hasSuffix(".opensubtitles.com"), let url = URL(string: "https://\(host)/api/v1/")
            { api = url }
        } catch OpenSubtitlesError.invalidKey {
            throw OpenSubtitlesError.wrongPassword
        }
    }

    private func ask(_ query: [String: String]) async throws -> [OnlineSubtitle] {
        let page: Page = try await get("subtitles", query)
        return page.data.flatMap(\.attributes.subtitles)
    }

    // MARK: - Requests

    private func get<Answer: Decodable>(
        _ path: String, _ query: [String: String] = [:], loggedIn: Bool = false
    ) async throws -> Answer {
        var parts = URLComponents(url: api.appending(path: path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            // OpenSubtitles asks for them in alphabetical order, which its cache relies on.
            parts.queryItems = query.sorted { $0.key < $1.key }.map(URLQueryItem.init)
            // A plus sign would be read as a space.
            parts.percentEncodedQuery = parts.percentEncodedQuery?.replacing("+", with: "%2B")
        }
        return try await answer(URLRequest(url: parts.url!), loggedIn: loggedIn)
    }

    private func post<Answer: Decodable>(
        _ path: String, _ body: [String: Any], loggedIn: Bool = false
    ) async throws -> Answer {
        var request = URLRequest(url: api.appending(path: path))
        request.httpMethod = "POST"
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        return try await answer(request, loggedIn: loggedIn)
    }

    private func answer<Answer: Decodable>(_ request: URLRequest, loggedIn: Bool) async throws -> Answer {
        var request = request
        request.setValue(key, forHTTPHeaderField: "Api-Key")
        request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if loggedIn, let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        let data = try await send(request)
        do { return try Self.decoder.decode(Answer.self, from: data) } catch {
            throw OpenSubtitlesError.unavailable
        }
    }

    private static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return decoder
    }

    /// One at a time, and at most four a second. The limit is five.
    private func send(_ request: URLRequest) async throws -> Data {
        await limiter.enter()
        defer { Task { [limiter] in await limiter.leave() } }
        for _ in 0..<3 {
            let wait = lastRequest + .milliseconds(250) - .now
            if wait > .zero { try await Task.sleep(for: wait) }
            lastRequest = .now
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is URLError {
                throw OpenSubtitlesError.offline
            }
            guard let response = response as? HTTPURLResponse else { throw OpenSubtitlesError.unavailable }
            switch response.statusCode {
            case 200..<300: return data
            case 401, 403: throw OpenSubtitlesError.invalidKey
            case 406:
                let link = try? Self.decoder.decode(Refusal.self, from: data)
                throw OpenSubtitlesError.limitReached(resets: link?.resetTime)
            case 429, 500...:
                let asked = ["ratelimit-reset", "Retry-After"].lazy
                    .compactMap { response.value(forHTTPHeaderField: $0).flatMap(Double.init) }.first
                try await Task.sleep(for: .seconds(min(max(asked ?? 1, 0.5), 10)))
            default: throw OpenSubtitlesError.unavailable
            }
        }
        throw OpenSubtitlesError.unavailable
    }

    // MARK: - The file's hash

    /// OpenSubtitles' own way of recognising a video: its size and its first and last 64 KB, added
    /// up as whole numbers. Reads the file, so call it off the main thread.
    public nonisolated static func hash(of file: URL) throws -> String? {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let part = 65536
        let size = try handle.seekToEnd()
        guard size >= UInt64(part) else { return nil }
        var sum = size
        for start in [0, size - UInt64(part)] {
            try handle.seek(toOffset: start)
            guard let data = try handle.read(upToCount: part), data.count == part else { return nil }
            data.withUnsafeBytes { bytes in
                for offset in stride(from: 0, to: part, by: 8) {
                    sum &+= UInt64(littleEndian: bytes.loadUnaligned(fromByteOffset: offset, as: UInt64.self))
                }
            }
        }
        return String(format: "%016llx", sum)
    }

    // MARK: - Languages

    /// OpenSubtitles splits these two by country.
    public static func codes(for language: String) -> [String] {
        switch language {
        case "pt": ["pt-pt", "pt-br"]
        case "zh": ["zh-cn", "zh-tw"]
        default: [language]
        }
    }

    // MARK: - Answers

    private struct Ignored: Decodable { init(from decoder: any Decoder) {} }
    private struct Refusal: Decodable { let resetTime: String? }
    private struct LoginAnswer: Decodable { let token: String; let baseUrl: String? }
    private struct Link: Decodable { let link: String; let fileName: String?; let remaining: Int? }
    private struct User: Decodable {
        struct Data: Decodable { let remainingDownloads: Int? }
        let data: Data
    }

    private struct Page: Decodable {
        struct Entry: Decodable { let attributes: Attributes }
        let data: [Entry]
    }

    private struct Attributes: Decodable {
        struct File: Decodable { let fileId: Int; let cdNumber: Int?; let fileName: String? }
        struct Feature: Decodable {
            let title, parentTitle: String?
            let seasonNumber, episodeNumber, year: Int?
        }
        let language, release: String?
        let downloadCount: Int?
        let hearingImpaired, foreignPartsOnly, aiTranslated, machineTranslated, moviehashMatch: Bool?
        let featureDetails: Feature?
        let files: [File]

        var subtitles: [OnlineSubtitle] {
            files.map { file in
                let name = [release, file.fileName].compactMap { $0 }.first { !$0.isEmpty } ?? "Unnamed"
                let part = files.count > 1 ? " (part \(file.cdNumber ?? 1) of \(files.count))" : ""
                return OnlineSubtitle(
                    id: file.fileId, release: name + part, language: language,
                    downloads: downloadCount ?? 0, isHearingImpaired: hearingImpaired == true,
                    isForced: foreignPartsOnly == true,
                    isMachineMade: aiTranslated == true || machineTranslated == true,
                    title: featureDetails.flatMap(Self.name), isExactMatch: moviehashMatch == true)
            }
        }

        private static func name(_ feature: Feature) -> String? {
            guard let season = feature.seasonNumber, let episode = feature.episodeNumber, episode > 0 else {
                return feature.title.map { title in feature.year.map { "\(title) (\($0))" } ?? title }
            }
            let show = feature.parentTitle ?? feature.title ?? ""
            return "\(show) S\(season) E\(episode)".trimmingCharacters(in: .whitespaces)
        }
    }
}

extension OnlineSubtitle {
    /// Only a search by contents may call something exact.
    fileprivate var inexact: OnlineSubtitle {
        OnlineSubtitle(
            id: id, release: release, language: language, downloads: downloads,
            isHearingImpaired: isHearingImpaired, isForced: isForced, isMachineMade: isMachineMade,
            title: title, isExactMatch: false)
    }
}
