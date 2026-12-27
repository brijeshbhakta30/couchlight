import Foundation

/// A show or movie as TMDB describes it.
public struct TMDBTitle: Equatable, Identifiable, Sendable {
    public let id: Int
    public let title: String
    public let originalTitle: String?
    public let year: Int?
    public let overview: String?
    public let posterPath: String?
    public let backdropPath: String?
    public let votes: Int
}

public enum TMDBError: Error, Equatable {
    case invalidKey
    case notFound
    case offline
    /// Too busy, or an answer that makes no sense.
    case unavailable
}

/// Asks TMDB about titles, years, and season and episode numbers. Nothing else is ever sent.
public actor TMDBClient {
    private let key: String
    private let api: URL
    private let session: URLSession
    private let limiter = Limiter(4)
    private var imageBase: URL?

    /// - Parameter key: either kind that TMDB gives out: an API key or a read access token.
    public init(
        key: String, api: URL = URL(string: "https://api.themoviedb.org/3/")!,
        session: URLSession = TMDBClient.makeSession()
    ) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.api = api
        self.session = session
    }

    /// Keeps no cookies, and no cache, which would hold the key in its addresses.
    public static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }

    // MARK: - Asking

    /// Throws `invalidKey` if TMDB does not accept the key.
    public func checkKey() async throws { _ = try await findImageBase() }

    public func search(_ kind: TitleKind, _ title: String, year: Int? = nil) async throws -> [TMDBTitle] {
        var query = ["query": title, "include_adult": "false"]
        if let year { query[kind == .show ? "first_air_date_year" : "year"] = String(year) }
        let page: Page = try await get(kind == .show ? "search/tv" : "search/movie", query)
        return page.results.map(\.asTitle)
    }

    /// - Returns: the title, and the numbers of its seasons if it is a show.
    public func details(_ kind: TitleKind, _ id: Int) async throws -> (title: TMDBTitle, seasons: Set<Int>) {
        let answer: Title = try await get(kind == .show ? "tv/\(id)" : "movie/\(id)")
        return (answer.asTitle, Set((answer.seasons ?? []).map(\.seasonNumber)))
    }

    public func season(_ number: Int, ofShow id: Int) async throws -> (season: SeasonInfo, episodes: [EpisodeInfo]) {
        let answer: Season = try await get("tv/\(id)/season/\(number)")
        let season = SeasonInfo(
            tmdbID: id, number: number, title: answer.name?.nonEmpty,
            overview: answer.overview?.nonEmpty, posterPath: answer.posterPath, checked: .now)
        let episodes = (answer.episodes ?? []).map {
            EpisodeInfo(
                tmdbID: id, season: number, number: $0.episodeNumber, title: $0.name?.nonEmpty,
                overview: $0.overview?.nonEmpty, stillPath: $0.stillPath, airDate: $0.airDate?.nonEmpty)
        }
        return (season, episodes)
    }

    /// Downloads a picture. TMDB's picture server needs no key and is not sent one.
    func image(_ path: String, size: String) async throws -> Data {
        let url = try await findImageBase().appending(path: size + path)
        return try await send(URLRequest(url: url))
    }

    private func findImageBase() async throws -> URL {
        if let imageBase { return imageBase }
        let answer: Configuration = try await get("configuration")
        guard let base = URL(string: answer.images.secureBaseUrl) else { throw TMDBError.unavailable }
        imageBase = base
        return base
    }

    // MARK: - Requests

    private func get<Answer: Decodable>(_ path: String, _ query: [String: String] = [:]) async throws -> Answer {
        var query = query
        // Read access tokens are long and have dots. API keys are 32 letters and digits.
        let isToken = key.contains(".")
        if !isToken { query["api_key"] = key }
        let url = api.appending(path: path)
            .appending(queryItems: query.sorted { $0.key < $1.key }.map(URLQueryItem.init))
        var request = URLRequest(url: url)
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        let data = try await send(request)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(Answer.self, from: data) } catch { throw TMDBError.unavailable }
    }

    private func send(_ request: URLRequest) async throws -> Data {
        await limiter.enter()
        defer { Task { [limiter] in await limiter.leave() } }
        for attempt in 0..<4 {
            try Task.checkCancellation()
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is URLError {
                throw TMDBError.offline
            }
            guard let response = response as? HTTPURLResponse else { throw TMDBError.unavailable }
            switch response.statusCode {
            case 200..<300: return data
            case 401: throw TMDBError.invalidKey
            case 404: throw TMDBError.notFound
            case 429, 500...:
                let asked = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                try await Task.sleep(for: .seconds(min(asked ?? pow(2, Double(attempt)), 60)))
            default: throw TMDBError.unavailable
            }
        }
        throw TMDBError.unavailable
    }

    // MARK: - Answers

    private struct Page: Decodable { let results: [Title] }

    /// Shows have a name and an air date where movies have a title and a release date.
    private struct Title: Decodable {
        struct Season: Decodable { let seasonNumber: Int }
        let id: Int
        let name, title, originalName, originalTitle: String?
        let firstAirDate, releaseDate: String?
        let overview, posterPath, backdropPath: String?
        let voteCount: Int?
        let seasons: [Season]?

        var asTitle: TMDBTitle {
            TMDBTitle(
                id: id, title: name ?? title ?? "", originalTitle: originalName ?? originalTitle,
                year: (firstAirDate ?? releaseDate).flatMap { Int($0.prefix(4)) },
                overview: overview?.nonEmpty, posterPath: posterPath, backdropPath: backdropPath,
                votes: voteCount ?? 0)
        }
    }

    private struct Season: Decodable {
        struct Episode: Decodable {
            let episodeNumber: Int
            let name, overview, stillPath, airDate: String?
        }
        let name, overview, posterPath: String?
        let episodes: [Episode]?
    }

    private struct Configuration: Decodable {
        struct Images: Decodable { let secureBaseUrl: String }
        let images: Images
    }
}

extension String {
    fileprivate var nonEmpty: String? { isEmpty ? nil : self }
}

/// Lets a few through at once. The others wait their turn.
public actor Limiter {
    private var free: Int
    private var waiting: [CheckedContinuation<Void, Never>] = []

    public init(_ limit: Int) { free = limit }

    public func enter() async {
        if free > 0 { free -= 1 } else { await withCheckedContinuation { waiting.append($0) } }
    }

    public func leave() {
        if waiting.isEmpty { free += 1 } else { waiting.removeFirst().resume() }
    }
}
