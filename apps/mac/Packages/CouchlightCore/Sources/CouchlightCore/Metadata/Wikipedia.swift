import Foundation

/// Asks Wikipedia about movies. It is sent the title and year and nothing else.
///
/// Its posters are copyrighted and only fair to use there, so they are left alone.
public struct WikipediaClient: MetadataClient {
    let service = MetadataService.wikipedia
    private let api: URL
    private let requests: MetadataRequests

    /// - Parameter userAgent: the app's name and version, which Wikipedia asks for.
    public init(
        userAgent: String, api: URL = URL(string: "https://en.wikipedia.org/w/api.php")!,
        session: URLSession? = nil
    ) {
        self.api = api
        requests = MetadataRequests(
            session: session ?? MetadataRequests.makeSession(), atOnce: 2, userAgent: userAgent)
    }

    func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [FoundTitle] {
        guard kind == .movie else { return [] }
        return try await pages([
            "generator": "search", "gsrlimit": "10",
            "gsrsearch": ([title] + (year.map { [String($0)] } ?? []) + ["film"]).joined(separator: " "),
        ])
    }

    func details(_ kind: TitleKind, _ id: Int) async throws -> TitleDetails {
        guard let title = try await pages(["pageids": String(id)]).first else { throw MetadataError.notFound }
        return TitleDetails(title: title)
    }

    private func pages(_ query: [String: String]) async throws -> [FoundTitle] {
        let query = query.merging([
            "action": "query", "format": "json", "formatversion": "2", "redirects": "1",
            "prop": "extracts|pageviews|info", "inprop": "url", "exintro": "1", "explaintext": "1",
            "exlimit": "10", "pvipdays": "30",
        ]) { first, _ in first }
        let url = api.appending(queryItems: query.sorted { $0.key < $1.key }.map(URLQueryItem.init))
        let answer: Answer = try await requests.get(URLRequest(url: url))
        return (answer.query?.pages ?? []).sorted { ($0.index ?? 0) < ($1.index ?? 0) }.compactMap(\.asFilm)
    }

    /// The year of a film, from the first words of its article, such as "Heat is a 1995 American epic
    /// crime drama film". `nil` for articles about anything else.
    static func filmYear(_ text: String) -> Int? {
        let opening = /\b(?:is|was) an? (?:[a-z]+ )?((?:18|19|20)\d\d)\b(.{0,140}?)\b(?:film|movie)\b/
        guard let found = text.prefix(700).firstMatch(of: opening) else { return nil }
        let other = /\b(?:novel|book|play|musical|album|soundtrack|song|game|series|miniseries|episode)\b/
        return found.2.contains(other) ? nil : Int(found.1)
    }

    // MARK: - Answers

    private struct Answer: Decodable {
        struct Query: Decodable { let pages: [Page]? }
        let query: Query?
    }

    private struct Page: Decodable {
        let pageid: Int?
        let index: Int?
        let title: String
        let extract, fullurl: String?
        let pageviews: [String: Int?]?

        var asFilm: FoundTitle? {
            guard let pageid, let extract, let year = WikipediaClient.filmYear(extract) else { return nil }
            // Films that share a name have "(1995 film)" after it.
            let name = title.replacing(/\ \([^)]*film\)$/, with: "")
            return FoundTitle(
                id: MetadataID(.wikipedia, pageid), title: name, year: year,
                overview: extract.split(separator: "\n").first?.split(separator: " ").joined(separator: " "), pageURL: fullurl,
                popularity: (pageviews ?? [:]).values.reduce(0) { $0 + ($1 ?? 0) })
        }
    }
}
