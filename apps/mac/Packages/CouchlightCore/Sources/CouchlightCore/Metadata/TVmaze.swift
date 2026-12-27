import Foundation

/// Asks TVmaze about shows. It is sent the title and nothing else.
public struct TVmazeClient: MetadataClient {
    let service = MetadataService.tvmaze
    private let api: URL
    private let requests: MetadataRequests
    private let pictures: MetadataRequests

    /// - Parameter userAgent: the app's name and version, which TVmaze asks for.
    public init(
        userAgent: String, api: URL = URL(string: "https://api.tvmaze.com/")!, session: URLSession? = nil
    ) {
        self.api = api
        let session = session ?? MetadataRequests.makeSession()
        // It allows 20 requests in 10 seconds. Pictures come from another server and do not count.
        requests = MetadataRequests(session: session, interval: .milliseconds(550), userAgent: userAgent)
        pictures = MetadataRequests(session: session, userAgent: userAgent)
    }

    func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [FoundTitle] {
        guard kind == .show else { return [] }
        let url = api.appending(path: "search/shows").appending(queryItems: [URLQueryItem(name: "q", value: title)])
        let results: [Result] = try await requests.get(URLRequest(url: url))
        return results.map(\.show.asTitle)
    }

    func details(_ kind: TitleKind, _ id: Int) async throws -> TitleDetails {
        let url = api.appending(path: "shows/\(id)")
            .appending(queryItems: ["seasons", "episodes", "images"].map { URLQueryItem(name: "embed[]", value: $0) })
        let show: Show = try await requests.get(URLRequest(url: url))
        var title = show.asTitle
        let wide = (show._embedded?.images ?? []).filter { $0.type == "background" }
        title.backdropPath = (wide.first { $0.main == true } ?? wide.first)?.resolutions.original?.url
        let episodes = (show._embedded?.episodes ?? []).compactMap { episode in
            episode.number.map {
                EpisodeInfo(
                    titleID: title.id, season: episode.season, number: $0, title: episode.name?.nonEmpty,
                    overview: episode.summary?.withoutHTML.nonEmpty, stillPath: episode.image?.medium,
                    airDate: episode.airdate?.nonEmpty, rating: episode.rating?.average)
            }
        }
        let seasons = Set((show._embedded?.seasons ?? []).map(\.number)).union(episodes.map(\.season))
        return TitleDetails(title: title, seasons: seasons, episodes: episodes)
    }

    func image(_ image: RemoteImage) async throws -> Data {
        // Small ones are ready made, 210 pixels wide.
        let path = image.size == .smallPoster
            ? image.path.replacing("/original_untouched/", with: "/medium_portrait/") : image.path
        guard let url = URL(string: path) else { throw MetadataError.notFound }
        return try await pictures.send(URLRequest(url: url))
    }

    // MARK: - Answers

    private struct Result: Decodable { let show: Show }
    private struct Rating: Decodable { let average: Double? }
    private struct Picture: Decodable { let medium, original: String? }

    private struct Show: Decodable {
        struct Season: Decodable { let number: Int }
        struct Episode: Decodable {
            let season: Int
            /// Specials have none.
            let number: Int?
            let name, summary, airdate: String?
            let rating: Rating?
            let image: Picture?
        }
        struct Image: Decodable {
            struct Resolutions: Decodable {
                struct File: Decodable { let url: String }
                let original: File?
            }
            let type: String?
            let main: Bool?
            let resolutions: Resolutions
        }
        struct Embedded: Decodable {
            let seasons: [Season]?
            let episodes: [Episode]?
            let images: [Image]?
        }
        let id: Int
        let name: String
        let url, premiered, summary: String?
        let weight: Int?
        let rating: Rating?
        let image: Picture?
        let _embedded: Embedded?

        var asTitle: FoundTitle {
            FoundTitle(
                id: MetadataID(.tvmaze, id), title: name, year: premiered.flatMap { Int($0.prefix(4)) },
                overview: summary?.withoutHTML.nonEmpty, posterPath: image?.original, rating: rating?.average,
                // From 0 to 100, and nearly the same for all well known shows. So it never settles which
                // of two shows is meant, only whether anybody has heard of one.
                pageURL: url, popularity: weight ?? 0)
        }
    }
}
