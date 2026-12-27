import Foundation

/// Asks TMDB about titles, years, and season and episode numbers. Nothing else is ever sent.
public actor TMDBClient: MetadataClient {
    nonisolated let service = MetadataService.tmdb
    private let key: String
    private let api: URL
    private let requests: MetadataRequests
    private var imageBase: URL?

    /// - Parameter key: either kind that TMDB gives out: an API key or a read access token.
    public init(
        key: String, api: URL = URL(string: "https://api.themoviedb.org/3/")!,
        session: URLSession? = nil
    ) {
        self.key = key.trimmingCharacters(in: .whitespacesAndNewlines)
        self.api = api
        requests = MetadataRequests(session: session ?? MetadataRequests.makeSession())
    }

    // MARK: - Asking

    /// Throws `invalidKey` if TMDB does not accept the key.
    public func checkKey() async throws { _ = try await findImageBase() }

    func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [FoundTitle] {
        var query = ["query": title, "include_adult": "false"]
        if let year { query[kind == .show ? "first_air_date_year" : "year"] = String(year) }
        let page: Page = try await get(kind == .show ? "search/tv" : "search/movie", query)
        return page.results.map { $0.asTitle(kind) }
    }

    func details(_ kind: TitleKind, _ id: Int) async throws -> TitleDetails {
        let answer: Title = try await get(kind == .show ? "tv/\(id)" : "movie/\(id)")
        return TitleDetails(
            title: answer.asTitle(kind), seasons: Set((answer.seasons ?? []).map(\.seasonNumber)))
    }

    func season(_ number: Int, ofShow id: Int) async throws -> (season: SeasonInfo, episodes: [EpisodeInfo]) {
        let answer: Season = try await get("tv/\(id)/season/\(number)")
        let season = SeasonInfo(
            titleID: MetadataID(.tmdb, id), number: number, title: answer.name?.nonEmpty,
            overview: answer.overview?.nonEmpty, posterPath: answer.posterPath, checked: .now)
        let episodes = (answer.episodes ?? []).map {
            EpisodeInfo(
                titleID: MetadataID(.tmdb, id), season: number, number: $0.episodeNumber, title: $0.name?.nonEmpty,
                overview: $0.overview?.nonEmpty, stillPath: $0.stillPath, airDate: $0.airDate?.nonEmpty,
                rating: Self.rating($0.voteAverage, $0.voteCount))
        }
        return (season, episodes)
    }

    /// Downloads a picture. TMDB's picture server needs no key and is not sent one.
    func image(_ image: RemoteImage) async throws -> Data {
        let url = try await findImageBase().appending(path: image.size.rawValue + image.path)
        return try await requests.send(URLRequest(url: url))
    }

    private func findImageBase() async throws -> URL {
        if let imageBase { return imageBase }
        let answer: Configuration = try await get("configuration")
        guard let base = URL(string: answer.images.secureBaseUrl) else { throw MetadataError.unavailable }
        imageBase = base
        return base
    }

    // MARK: - Requests

    private func get<Answer: Decodable & Sendable>(_ path: String, _ query: [String: String] = [:]) async throws -> Answer {
        var query = query
        // Read access tokens are long and have dots. API keys are 32 letters and digits.
        let isToken = key.contains(".")
        if !isToken { query["api_key"] = key }
        let url = api.appending(path: path)
            .appending(queryItems: query.sorted { $0.key < $1.key }.map(URLQueryItem.init))
        var request = URLRequest(url: url)
        if isToken { request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return try await requests.get(request)
    }

    /// TMDB gives 0 when nobody has voted.
    private static func rating(_ average: Double?, _ votes: Int?) -> Double? {
        (votes ?? 0) > 0 ? average : nil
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
        let voteAverage: Double?
        let seasons: [Season]?

        func asTitle(_ kind: TitleKind) -> FoundTitle {
            FoundTitle(
                id: MetadataID(.tmdb, id), title: name ?? title ?? "", originalTitle: originalName ?? originalTitle,
                year: (firstAirDate ?? releaseDate).flatMap { Int($0.prefix(4)) },
                overview: overview?.nonEmpty, posterPath: posterPath, backdropPath: backdropPath,
                rating: TMDBClient.rating(voteAverage, voteCount),
                pageURL: "https://www.themoviedb.org/\(kind == .show ? "tv" : "movie")/\(id)",
                popularity: voteCount ?? 0)
        }
    }

    private struct Season: Decodable {
        struct Episode: Decodable {
            let episodeNumber: Int
            let name, overview, stillPath, airDate: String?
            let voteAverage: Double?
            let voteCount: Int?
        }
        let name, overview, posterPath: String?
        let episodes: [Episode]?
    }

    private struct Configuration: Decodable {
        struct Images: Decodable { let secureBaseUrl: String }
        let images: Images
    }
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
