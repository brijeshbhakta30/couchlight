import Foundation
import GRDB
import Testing

@testable import CouchlightCore

// MARK: - Matching

private func title(_ id: Int, _ name: String, _ year: Int?, votes: Int = 500) -> FoundTitle {
    FoundTitle(id: MetadataID(.tmdb, id), title: name, year: year, popularity: votes)
}

private func match(
    _ kind: TitleKind, _ name: String, _ year: Int? = nil, seasons: Set<Int> = [],
    in titles: [FoundTitle], known: [Int: Set<Int>] = [:]
) -> TitleMatcher.Choice? {
    let subject = TitleMatcher.Subject(kind: kind, title: name, year: year, seasons: seasons)
    return TitleMatcher.choose(
        for: subject, from: TitleMatcher.shortlist(for: subject, from: titles),
        seasons: Dictionary(uniqueKeysWithValues: known.map { (MetadataID(.tmdb, $0.key), $0.value) }))
}

@Test func matchesTitles() {
    // Punctuation, accents, studio names and a leading "The" do not matter.
    #expect(match(.show, "Harbour Lights", in: [title(1, "Harbour Lights", 2015)])?.isConfident == true)
    #expect(match(.show, "Quiet Mans Dreams", in: [title(1, "Quiet Man's Dreams", 2015)])?.title.id.number == 1)
    #expect(match(.show, "The Lantern", in: [title(1, "Marvel's The Lantern", 2015)])?.title.id.number == 1)
    // One wrong letter needs the right year to be believed.
    #expect(match(.movie, "Midnight Harbor", 2010, in: [title(1, "Midnight Harbour", 2010)])?.title.id.number == 1)
    #expect(match(.movie, "Midnight Harbor", in: [title(1, "Midnight Harbour", 2010)]) == nil)
}

@Test func leavesDoubtfulTitlesUnmatched() {
    #expect(match(.movie, "Iron Sparrow", in: [title(1, "Iron Sparrow 2", 2010)]) == nil)
    #expect(match(.movie, "Iron Sparrow", 1987, in: [title(1, "Iron Sparrow", 2010)]) == nil)
    #expect(match(.movie, "Lanterns", in: [title(1, "Lantern", 2010)]) == nil)
    #expect(match(.movie, "Movie", in: [title(1, "Movie", 2010, votes: 2)]) == nil)
    // Two shows with one name, both well known.
    let remakes = [title(1, "Lantern", 1978, votes: 700), title(2, "Lantern", 2003, votes: 900)]
    #expect(match(.show, "Lantern", in: remakes) == nil)
    #expect(match(.show, "Lantern", 2003, in: remakes)?.title.id.number == 2)
    // Only one of them has a fourth season.
    let known: [Int: Set<Int>] = [1: [1], 2: [0, 1, 2, 3, 4]]
    #expect(match(.show, "Lantern", seasons: [1, 4], in: remakes, known: known)?.title.id.number == 2)
    #expect(match(.show, "Lantern", seasons: [7], in: remakes, known: known) == nil)
}

@Test func guessesOnlyTheFarBetterKnownTitle() {
    let choice = match(.movie, "Lantern", in: [title(1, "Lantern", 2003, votes: 30), title(2, "Lantern", 1999, votes: 4000)])
    #expect(choice?.title.id.number == 2)
    #expect(choice?.isConfident == false)
    // Otherwise only the very same name settles it.
    let similar = [title(1, "The Lantern", 2026, votes: 98), title(2, "Lantern", 2017, votes: 99)]
    #expect(match(.show, "Lantern", in: similar)?.title.id.number == 2)
    #expect(match(.show, "The Lantern", in: similar)?.title.id.number == 1)
}

// MARK: - A TMDB of our own

/// Answers requests without a network, and remembers what was asked.
private final class FakeTMDB: URLProtocol, @unchecked Sendable {
    typealias Answer = (status: Int, headers: [String: String], body: Data)
    struct Server {
        var answers: [String: [Answer]] = [:]
        var asked: [URL] = []
        var isOffline = false
    }
    nonisolated(unsafe) private static var servers: [String: Server] = [:]
    private static let lock = NSLock()

    static func change<Result>(_ host: String, _ body: (inout Server) -> Result) -> Result {
        lock.withLock { body(&servers[host, default: Server()]) }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        guard let url = request.url, let host = url.host() else { return }
        let year = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
            .first { $0.name.contains("year") }?.value
        let answer: Answer? = Self.change(host) { server in
            server.asked.append(url)
            if server.isOffline { return nil }
            let path = url.path() + (year.map { "?\($0)" } ?? "")
            guard var answers = server.answers[path], let first = answers.first else {
                return (url.path().contains("search") ? 200 : 404, [:], Data(#"{"results":[]}"#.utf8))
            }
            if answers.count > 1 { answers.removeFirst() }
            server.answers[path] = answers
            return first
        }
        guard let answer else {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        let response = HTTPURLResponse(
            url: url, statusCode: answer.status, httpVersion: nil, headerFields: answer.headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: answer.body)
        client?.urlProtocolDidFinishLoading(self)
    }
}

private struct Fixture {
    let host = UUID().uuidString.lowercased() + ".test"
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let database: LibraryDatabase
    let images: ImageStore
    let metadata: Metadata

    init(_ paths: [String]) async throws {
        database = try LibraryDatabase(at: folder.appending(path: "library.sqlite"))
        images = ImageStore(directory: folder.appending(path: "images"))
        metadata = Metadata(database: database, images: images)
        try await database.writer.write { [folder] db in
            var row = LibraryFolder(volumeID: "v", volumePath: "p", lastPath: folder.path, isAvailable: true)
            try row.insert(db)
        }
        try await setFiles(paths)
        await metadata.use(tmdb: client())
        answer("configuration", #"{"images":{"secure_base_url":"https://\#(host)/images/"}}"#)
        answer(
            "search/tv",
            """
            {"results":[{"id":7,"name":"Harbour Lights","first_air_date":"2015-03-01","vote_count":90,
            "overview":"Boats.","poster_path":"/poster.jpg","backdrop_path":"/wide.jpg"}]}
            """)
        answer("tv/7", #"{"id":7,"name":"Harbour Lights","first_air_date":"2015-03-01","overview":"Boats.","poster_path":"/poster.jpg","backdrop_path":"/wide.jpg","vote_count":90,"vote_average":7.5,"seasons":[{"season_number":1},{"season_number":2}]}"#)
        for season in [1, 2] {
            answer(
                "tv/7/season/\(season)",
                """
                {"name":"Season \(season)","episodes":[{"episode_number":1,"name":"Tide \(season)",
                "overview":"","still_path":"/still\(season).jpg","air_date":"2015-03-01"}]}
                """)
        }
        for picture in ["w500/poster", "w1280/wide", "w300/still1", "w300/still2"] {
            answer("/images/\(picture).jpg", picture)
        }
    }

    private var session: URLSession {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeTMDB.self]
        return URLSession(configuration: configuration)
    }

    func client(key: String = "abc") -> TMDBClient {
        TMDBClient(key: key, api: URL(string: "https://\(host)/3/")!, session: session)
    }
    var tvmaze: TVmazeClient {
        TVmazeClient(userAgent: "Test/1", api: URL(string: "https://\(host)/maze/")!, session: session)
    }
    var wikipedia: WikipediaClient {
        WikipediaClient(userAgent: "Test/1", api: URL(string: "https://\(host)/wiki")!, session: session)
    }

    /// The same show at TVmaze, and a film with its soundtrack at Wikipedia.
    func answerWithoutKey() {
        let show = """
            {"id":169,"name":"Harbour Lights","premiered":"2015-03-01","weight":90,"rating":{"average":8.4},
            "url":"https://maze/169","summary":"<p><b>Boats</b> &amp; fog.</p>",
            "image":{"medium":"https://\(host)/m.jpg","original":"https://\(host)/o.jpg"}
            """
        answer("/maze/search/shows", "[{\"score\":1,\"show\":\(show)}}]")
        answer(
            "/maze/shows/169",
            show + """
                ,"_embedded":{"seasons":[{"number":1},{"number":2}],"images":[],"episodes":[
                {"season":1,"number":1,"name":"Low Water","airdate":"2015-03-01","rating":{"average":7.9},
                "image":null,"summary":null},{"season":2,"number":1,"name":"Fog Signal","rating":{"average":null}},
                {"season":2,"number":null,"name":"Special"}]}}
                """)
        answer(
            "/wiki",
            """
            {"query":{"pages":[
            {"pageid":5,"index":2,"title":"Lantern (soundtrack)","extract":"Lantern is a 1999 soundtrack album to the film.","pageviews":{"a":9000}},
            {"pageid":4,"index":1,"title":"Lantern (1999 film)","fullurl":"https://wiki/Lantern","extract":"Lantern is a 1999 American drama film about light.","pageviews":{"a":900,"b":null}}]}}
            """)
    }

    func answer(_ path: String, _ body: String, status: Int = 200, headers: [String: String] = [:]) {
        FakeTMDB.change(host) {
            $0.answers[path.hasPrefix("/") ? path : "/3/" + path] = [(status, headers, Data(body.utf8))]
        }
    }

    /// Makes the library hold these files and no others, as a rescan does.
    func setFiles(_ paths: [String]) async throws {
        try await database.writer.write { db in
            try MediaFile.filter(!paths.contains(Column("path"))).deleteAll(db)
            let known = try Set(MediaFile.fetchAll(db).map(\.path))
            for path in paths where !known.contains(path) {
                var file = MediaFile(folderID: 1, path: path, size: 1, modified: 1)
                try file.insert(db)
            }
            try LibrarySync.run(db)
        }
    }

    var asked: [URL] { FakeTMDB.change(host) { $0.asked } }
    func setOffline(_ isOffline: Bool) { FakeTMDB.change(host) { $0.isOffline = isOffline } }
    func outline() throws -> LibraryOutline { try database.writer.read { try LibraryOutline($0) } }
}

@Test func findsArtworkAndKeepsItOffline() async throws {
    let library = try await Fixture(["Harbour.Lights.S01E01.mkv", "Harbour.Lights.S02E01.mkv"])
    try await library.metadata.update()
    let show = try #require(try library.outline().shows.first)
    #expect(show.name == "Harbour Lights")
    #expect(show.match?.overview == "Boats.")
    #expect(show.seasons.map { $0.episodes[0].title } == ["Tide 1", "Tide 2"])

    // Nothing is asked twice, and every picture is there without a connection.
    let count = library.asked.count
    try await library.metadata.update()
    #expect(library.asked.count == count)
    library.setOffline(true)
    for (path, size) in [("/poster.jpg", RemoteImage.Size.poster), ("/wide.jpg", .backdrop), ("/still1.jpg", .still), ("/still2.jpg", .still)] {
        let image = try #require(RemoteImage(path, size))
        #expect(await library.images.file(for: image) != nil)
    }
}

@Test func sendsOnlyTitlesYearsAndNumbers() async throws {
    let library = try await Fixture([
        "Private Folder/Harbour.Lights.S01E01.1080p.GROUP.mkv", "Private Folder/Lantern (1999) secret/Lantern.1999.mkv",
    ])
    try await library.metadata.update()
    let names = Set(library.asked.flatMap {
        URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems?.map(\.name) ?? []
    })
    #expect(names == ["query", "include_adult", "api_key", "year"])
    let text = library.asked.map(\.absoluteString).joined(separator: " ").lowercased()
    for word in ["private", "folder", "secret", "mkv", "1080", "group"] { #expect(!text.contains(word)) }
    // The picture server does not get the key.
    #expect(library.asked.filter { $0.path().hasPrefix("/images") }.allSatisfy { $0.query() == nil })
}

@Test func manualChoiceSurvivesRescans() async throws {
    let library = try await Fixture(["Harbour.Lights.S01E01.mkv"])
    try await library.metadata.update()
    let key = TitleKey(try library.outline().shows[0].show)
    try await library.metadata.choose(title(99, "Something Else", 2001), for: key)
    // A year appears, more files come, everything goes away, and it all comes back.
    for files in [
        ["Harbour.Lights.S01E01.mkv", "Harbour.Lights.2015.S01E02.mkv"], ["Harbour.Lights.S01E03.mkv"], [],
        ["Harbour.Lights.S01E01.mkv"],
    ] {
        try await library.setFiles(files)
        try await library.metadata.update()
        for show in try library.outline().shows {
            #expect(show.match?.titleID == MetadataID(.tmdb, 99))
            #expect(show.match?.source == .manual)
        }
    }
    // Saying that nothing fits counts as a choice too.
    try await library.metadata.choose(nil, for: key)
    try await library.metadata.update()
    #expect(try library.outline().shows[0].match?.titleID == nil)
    #expect(try library.outline().shows[0].name == "Harbour Lights")
    try await library.metadata.matchAutomatically(key)
    try await library.metadata.update()
    #expect(try library.outline().shows[0].match?.titleID == MetadataID(.tmdb, 7))
}

@Test func mergesShowsThatAreCertainlyTheSame() async throws {
    let library = try await Fixture(["HarbourLights.S01E01.mkv", "harbour_lights_s2e1.mkv"])
    #expect(try library.outline().shows.count == 2)
    try await library.metadata.update()
    let show = try library.outline().shows
    #expect(show.count == 1)
    #expect(show[0].seasons.map(\.season.number) == [1, 2])
    #expect(show[0].seasons.allSatisfy { $0.episodes[0].info != nil })
    // A rescan must not split them, and fixing the match must move both.
    try await library.setFiles(["HarbourLights.S01E01.mkv", "harbour_lights_s2e1.mkv", "Harbour Lights S02E02.mkv"])
    #expect(try library.outline().shows.count == 1)
    try await library.metadata.choose(title(99, "Other", 2001), for: TitleKey(show[0].show))
    #expect(try library.outline().shows.map(\.match?.titleID) == [MetadataID(.tmdb, 99)])
}

@Test func reportsTroubleAndTriesAgain() async throws {
    let library = try await Fixture(["Harbour.Lights.S01E01.mkv"])
    library.setOffline(true)
    await #expect(throws: MetadataError.offline) { try await library.metadata.update() }
    #expect(try library.outline().shows[0].match == nil)
    library.setOffline(false)
    // Busy once, then fine.
    FakeTMDB.change(library.host) {
        $0.answers["/3/search/tv"]?.insert((429, ["Retry-After": "1"], Data()), at: 0)
    }
    let began = ContinuousClock.now
    try await library.metadata.update()
    #expect(ContinuousClock.now - began >= .seconds(1))
    #expect(try library.outline().shows[0].match?.titleID == MetadataID(.tmdb, 7))

    library.answer("configuration", "{}", status: 401)
    await #expect(throws: MetadataError.invalidKey) { try await library.client().checkKey() }
}

@Test func forgetsWhatIsTooOldToKeep() async throws {
    let library = try await Fixture(["Harbour.Lights.S01E01.mkv"])
    try await library.metadata.update()
    let later = Date.now.addingTimeInterval(180 * 24 * 60 * 60)
    try await library.metadata.removeExpired(now: later)
    await library.images.removeExpired(now: later)
    library.setOffline(true)
    let show = try library.outline().shows[0]
    #expect(show.match?.overview == nil)
    #expect(show.match?.titleID == MetadataID(.tmdb, 7))
    #expect(show.seasons[0].episodes[0].info == nil)
    #expect(await library.images.file(for: RemoteImage("/poster.jpg", .poster)!) == nil)
}

// MARK: - Without a key

@Test func findsShowsAndMoviesWithoutAKey() async throws {
    let library = try await Fixture(["Harbour.Lights.S01E01.mkv", "Harbour.Lights.S02E01.mkv", "Lantern.1999.mkv"])
    library.answerWithoutKey()
    await library.metadata.use(tvmaze: library.tvmaze, wikipedia: library.wikipedia)
    try await library.metadata.update()
    let outline = try library.outline()
    let show = outline.shows[0]
    #expect(show.match?.titleID == MetadataID(.tvmaze, 169))
    #expect(show.match?.overview == "Boats & fog.")
    #expect(show.match?.rating == 8.4)
    #expect(show.match?.pageURL == "https://maze/169")
    #expect(show.seasons.map { $0.episodes[0].title } == ["Low Water", "Fog Signal"])
    #expect(show.seasons.map { $0.episodes[0].info?.rating } == [7.9, nil])
    let movie = outline.movies[0].match
    #expect(movie?.titleID == MetadataID(.wikipedia, 4))
    #expect(movie?.title == "Lantern")
    #expect(movie?.releaseYear == 1999)
    // Only titles and years are sent, and nothing is asked twice.
    let sent = library.asked.compactMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems }
        .joined().filter { ["q", "gsrsearch"].contains($0.name) }.compactMap(\.value)
    #expect(Set(sent) == ["Harbour Lights", "Lantern 1999 film"])
    let count = library.asked.filter { !$0.path().hasSuffix("jpg") }.count
    try await library.metadata.update()
    #expect(library.asked.filter { !$0.path().hasSuffix("jpg") }.count == count)
    // TVmaze and Wikipedia set no limit on how long this is kept.
    try await library.metadata.removeExpired(now: .now.addingTimeInterval(180 * 24 * 60 * 60))
    #expect(try library.outline().shows[0].seasons[0].episodes[0].info != nil)
}

@Test func movesToTheBetterServiceOnce() async throws {
    // Matched by TMDB before the others were allowed, and merged because of it.
    let library = try await Fixture(["HarbourLights.S01E01.mkv", "harbour_lights_s2e1.mkv", "Lantern.1999.mkv"])
    library.answerWithoutKey()
    try await library.metadata.update()
    #expect(try library.outline().shows.map(\.match?.titleID) == [MetadataID(.tmdb, 7)])
    #expect(try library.outline().movies[0].match?.source == TitleMatch.Source.none)

    await library.metadata.use(tvmaze: library.tvmaze, wikipedia: library.wikipedia, tmdb: library.client())
    try await library.metadata.update()
    #expect(try library.outline().shows.map(\.match?.titleID) == [MetadataID(.tvmaze, 169)])
    #expect(try library.outline().movies[0].match?.titleID == MetadataID(.wikipedia, 4))
    let count = library.asked.filter { !$0.path().hasSuffix("jpg") }.count
    try await library.metadata.update()
    #expect(library.asked.filter { !$0.path().hasSuffix("jpg") }.map(\.absoluteString).dropFirst(count) == [])
}

@Test func aNewKeyImprovesMoviesButNotChoicesByHand() async throws {
    let library = try await Fixture(["Lantern.1999.mkv"])
    library.answerWithoutKey()
    await library.metadata.use(wikipedia: library.wikipedia)
    try await library.metadata.update()
    library.answer(
        "search/movie?1999", #"{"results":[{"id":3,"title":"Lantern","release_date":"1999-01-01","vote_count":50,"vote_average":6.1}]}"#)
    // A key that is refused does not stop the services that need none.
    library.answer("search/movie?1999", "{}", status: 401)
    await library.metadata.use(wikipedia: library.wikipedia, tmdb: library.client())
    await #expect(throws: MetadataError.invalidKey) { try await library.metadata.update() }
    #expect(try library.outline().movies[0].match?.titleID?.service == .wikipedia)
    library.answer(
        "search/movie?1999", #"{"results":[{"id":3,"title":"Lantern","release_date":"1999-01-01","vote_count":50,"vote_average":6.1}]}"#)
    try await library.metadata.update()
    #expect(try library.outline().movies[0].match?.titleID == MetadataID(.tmdb, 3))
    #expect(try library.outline().movies[0].match?.rating == 6.1)

    let key = TitleKey(try library.outline().movies[0].movie)
    var choice = title(8, "Other", 1999)
    choice = FoundTitle(id: MetadataID(.wikipedia, 8), title: choice.title, year: 1999)
    try await library.metadata.choose(choice, for: key)
    try await library.metadata.update()
    #expect(try library.outline().movies[0].match?.titleID == MetadataID(.wikipedia, 8))
}

@Test func recognisesFilmsByTheirArticle() {
    let year = WikipediaClient.filmYear
    #expect(year("Heat is a 1995 American epic crime drama film written and directed by Michael Mann.") == 1995)
    #expect(year("Dune (titled onscreen as Dune: Part One) is a 2021 American epic space opera film") == 2021)
    #expect(year("Dune is a 1965 science fiction novel by Frank Herbert, made into a film") == nil)
    #expect(year("Heat is the soundtrack album to the 1995 film Heat.") == nil)
    #expect(year("Emma Thomas is a British film producer.") == nil)
}

@Test func oldMatchesKeepTheirNumbers() throws {
    let queue = try DatabaseQueue()
    try LibraryDatabase.migrator.migrate(queue, upTo: "6 merge and split")
    try queue.write { db in
        try db.execute(
            sql: """
                INSERT INTO titleMatch (kind, groupingKey, year, tmdbID, source, isConfident, title, checked)
                    VALUES ('show', 'lantern', 0, 7, 'manual', 1, 'Lantern', '2026-12-01'),
                        ('movie', 'dust', 0, NULL, 'none', 0, NULL, '2026-12-01');
                INSERT INTO seasonInfo (tmdbID, number, checked) VALUES (7, 1, '2026-12-01');
                INSERT INTO episodeInfo (tmdbID, season, number, title) VALUES (7, 1, 2, 'Oil');
                """)
    }
    try LibraryDatabase.migrator.migrate(queue)
    try queue.read { db in
        let match = try #require(try TitleMatch.find(.show, "lantern", nil, in: db))
        #expect(match.titleID == MetadataID(.tmdb, 7))
        #expect(match.source == .manual)
        #expect(match.askedServices == [.tmdb])
        #expect(try TitleMatch.find(.movie, "dust", nil, in: db)?.titleID == nil)
        #expect(try EpisodeInfo.fetchAll(db).map(\.titleID) == [MetadataID(.tmdb, 7)])
        #expect(try SeasonInfo.fetchCount(db) == 1)
    }
}
