import Foundation

/// Where titles, descriptions, ratings and pictures come from.
public enum MetadataService: String, CaseIterable, Codable, Hashable, Sendable {
    /// Shows. No key, and free to use under CC BY-SA if it is credited.
    case tvmaze
    /// Movies, without posters. No key, and CC BY-SA as well.
    case wikipedia
    /// Both, with a key of the user's own.
    case tmdb

    /// The services to ask, best first. TVmaze comes first for shows because of its ratings, and
    /// TMDB for movies because of its posters.
    static func order(for kind: TitleKind) -> [MetadataService] {
        kind == .show ? [.tvmaze, .tmdb] : [.tmdb, .wikipedia]
    }

    /// How long before it is asked again. Ratings and new episodes make TVmaze's answers age quickly.
    /// TMDB's terms allow six months, so its answers are replaced well before that.
    var freshFor: TimeInterval { (self == .tvmaze ? 14 : 150) * 24 * 60 * 60 }
}

/// A title's number at one of the services. Two services can use the same number for different titles.
public struct MetadataID: RawRepresentable, Codable, Hashable, Sendable {
    public let service: MetadataService
    public let number: Int

    public init(_ service: MetadataService, _ number: Int) { (self.service, self.number) = (service, number) }

    public init?(rawValue: String) {
        let parts = rawValue.split(separator: ":")
        guard parts.count == 2, let service = MetadataService(rawValue: String(parts[0])), let number = Int(parts[1])
        else { return nil }
        self.init(service, number)
    }
    public var rawValue: String { "\(service.rawValue):\(number)" }
}

/// A show or movie as one of the services describes it.
public struct FoundTitle: Equatable, Identifiable, Sendable {
    public let id: MetadataID
    public let title: String
    public var originalTitle: String?
    public var year: Int?
    public var overview: String?
    public var posterPath: String?
    public var backdropPath: String?
    /// Out of 10.
    public var rating: Double?
    /// The page to credit. The licence of TVmaze and Wikipedia asks for a link.
    public var pageURL: String?
    /// How well known it is, to compare with other titles from the same service.
    public var popularity = 0
}

public enum MetadataError: Error, Equatable {
    case invalidKey
    case notFound
    case offline
    /// Too busy, or an answer that makes no sense.
    case unavailable
}

/// Everything there is to know about one title.
struct TitleDetails: Sendable {
    var title: FoundTitle
    /// The numbers of a show's seasons.
    var seasons: Set<Int> = []
    /// `nil` if the service has to be asked for each season.
    var episodes: [EpisodeInfo]?
}

/// Is only ever sent titles and years, and the service's own numbers.
protocol MetadataClient: Sendable {
    var service: MetadataService { get }
    func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [FoundTitle]
    func details(_ kind: TitleKind, _ id: Int) async throws -> TitleDetails
    func season(_ number: Int, ofShow id: Int) async throws -> (season: SeasonInfo, episodes: [EpisodeInfo])
    func image(_ image: RemoteImage) async throws -> Data
}

extension MetadataClient {
    func season(_ number: Int, ofShow id: Int) async throws -> (season: SeasonInfo, episodes: [EpisodeInfo]) {
        throw MetadataError.notFound
    }
    func image(_ image: RemoteImage) async throws -> Data { throw MetadataError.notFound }
}

/// Sends requests to one service, a few at a time, and waits when it is told to.
actor MetadataRequests {
    private let session: URLSession
    private let limiter: Limiter
    private let userAgent: String?
    /// The shortest time between two requests.
    private let interval: Duration
    private var next = ContinuousClock.now

    init(session: URLSession, atOnce: Int = 4, interval: Duration = .zero, userAgent: String? = nil) {
        self.session = session
        self.interval = interval
        self.userAgent = userAgent
        limiter = Limiter(atOnce)
    }

    /// Keeps no cookies, and no cache, which would hold keys in its addresses.
    static func makeSession() -> URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.timeoutIntervalForRequest = 20
        return URLSession(configuration: configuration)
    }

    func get<Answer: Decodable & Sendable>(_ request: URLRequest) async throws -> Answer {
        let data = try await send(request)
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        do { return try decoder.decode(Answer.self, from: data) } catch { throw MetadataError.unavailable }
    }

    func send(_ request: URLRequest) async throws -> Data {
        await limiter.enter()
        defer { Task { [limiter] in await limiter.leave() } }
        var request = request
        if let userAgent { request.setValue(userAgent, forHTTPHeaderField: "User-Agent") }
        for attempt in 0..<4 {
            try await takeTurn()
            let data: Data
            let response: URLResponse
            do {
                (data, response) = try await session.data(for: request)
            } catch let error as URLError where error.code == .cancelled {
                throw CancellationError()
            } catch is URLError {
                throw MetadataError.offline
            }
            guard let response = response as? HTTPURLResponse else { throw MetadataError.unavailable }
            switch response.statusCode {
            case 200..<300: return data
            case 401: throw MetadataError.invalidKey
            case 404: throw MetadataError.notFound
            case 429, 500...:
                let asked = response.value(forHTTPHeaderField: "Retry-After").flatMap(Double.init)
                try await Task.sleep(for: .seconds(min(asked ?? pow(2, Double(attempt)), 60)))
            default: throw MetadataError.unavailable
            }
        }
        throw MetadataError.unavailable
    }

    private func takeTurn() async throws {
        try Task.checkCancellation()
        guard interval > .zero else { return }
        let turn = max(next, .now)
        next = turn + interval
        try await Task.sleep(until: turn)
    }
}

extension String {
    var nonEmpty: String? { isEmpty ? nil : self }

    /// Without the tags and codes of a web page.
    var withoutHTML: String {
        var text = replacing("</p><p>", with: " ").replacing(/<br ?\/?>/, with: " ").replacing(/<[^>]*>/, with: "")
        for (code, character) in [
            ("&nbsp;", " "), ("&quot;", "\""), ("&#39;", "'"), ("&apos;", "'"), ("&lt;", "<"), ("&gt;", ">"),
            ("&amp;", "&"),
        ] { text = text.replacing(code, with: character) }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
