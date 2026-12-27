import Foundation
import GRDB

/// Names a show or movie in the library.
public struct TitleKey: Hashable, Sendable {
    public let kind: TitleKind
    public let groupingKey: String
    public let year: Int?

    init(kind: TitleKind, groupingKey: String, year: Int?) {
        (self.kind, self.groupingKey, self.year) = (kind, groupingKey, year)
    }
    public init(_ show: Show) { (kind, groupingKey, year) = (.show, show.groupingKey, show.year) }
    init(_ match: TitleMatch) {
        (kind, groupingKey, year) = (match.kind, match.groupingKey, match.year == 0 ? nil : match.year)
    }
    public init(_ movie: Movie) { (kind, groupingKey, year) = (.movie, movie.groupingKey, movie.year) }
}

/// Finds out from TMDB what is in the library, and keeps it for when there is no connection.
public actor Metadata {
    /// Asked again well before the six months that TMDB's terms allow.
    static let freshFor: TimeInterval = 150 * 24 * 60 * 60
    static let longestAge: TimeInterval = 175 * 24 * 60 * 60
    /// New titles are added to TMDB all the time, so one that was not found is tried again.
    static let retryAfter: TimeInterval = 14 * 24 * 60 * 60

    private let writer: any DatabaseWriter
    private let images: ImageStore
    private var client: TMDBClient?
    private var isPaused = false

    public init(database: LibraryDatabase, images: ImageStore) {
        writer = database.writer
        self.images = images
    }

    public func use(_ client: TMDBClient?) async {
        self.client = client
        await images.use(client)
    }

    /// Holds back the network while a video plays.
    public func setPaused(_ paused: Bool) { isPaused = paused }

    private func waitWhilePaused() async throws {
        while isPaused { try await Task.sleep(for: .milliseconds(500)) }
        try Task.checkCancellation()
    }

    // MARK: - Keeping up to date

    /// Matches new titles, refreshes old ones, and downloads the pictures the screens use.
    public func update() async throws {
        try removeExpired()
        await images.removeExpired()
        guard let client else { return }
        // Merging two shows can bring together seasons that were not asked about before.
        for _ in 0..<2 {
            let titles = try outdatedTitles()
            if titles.isEmpty { break }
            try await forEach(titles) { try await self.update($0, with: client) }
            try await writer.write { try LibrarySync.run($0) }
        }
        try await forEach(try picturesInUse()) { image in _ = await self.images.file(for: image) }
    }

    /// Four at a time. One title's trouble does not stop the others, but a bad key or no connection does.
    private func forEach<Item: Sendable>(
        _ items: [Item], _ work: @escaping @Sendable (Item) async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, item) in items.enumerated() {
                if index >= 4 { try await group.next() }
                try await waitWhilePaused()
                group.addTask {
                    do { try await work(item) } catch TMDBError.notFound, TMDBError.unavailable {}
                }
            }
            try await group.waitForAll()
        }
    }

    struct LibraryTitle: Sendable {
        let subject: TitleMatcher.Subject
        let key: TitleKey
        /// With specials.
        let seasons: Set<Int>
        let match: TitleMatch?
        let missingSeasons: Set<Int>
    }

    private func outdatedTitles(now: Date = .now) throws -> [LibraryTitle] {
        try writer.read { db in
            let seasons = Dictionary(grouping: try Season.fetchAll(db), by: \.showID)
            let fresh = now.addingTimeInterval(-Self.freshFor)
            let known = Dictionary(
                grouping: try SeasonInfo.filter(Column("checked") > fresh).fetchAll(db), by: \.tmdbID)
            var titles = try Show.fetchAll(db).map { show in
                (TitleKey(show), show.title, Set((show.id.flatMap { seasons[$0] } ?? []).map(\.number)))
            }
            titles += try Movie.fetchAll(db).map { (TitleKey($0), $0.title, []) }
            return try titles.compactMap { key, title, seasons in
                let match = try TitleMatch.find(key.kind, key.groupingKey, key.year, in: db)
                let missing = match?.tmdbID.map { id in seasons.subtracting((known[id] ?? []).map(\.number)) } ?? []
                let title = LibraryTitle(
                    subject: .init(
                        kind: key.kind, title: title, year: key.year, seasons: seasons.subtracting([0])),
                    key: key, seasons: seasons, match: match, missingSeasons: missing)
                guard let match else { return title }
                if match.tmdbID != nil { return match.checked < fresh || !missing.isEmpty ? title : nil }
                guard match.source == .none else { return nil }
                return match.checked < now.addingTimeInterval(-Self.retryAfter) ? title : nil
            }
        }
    }

    private func update(_ title: LibraryTitle, with client: TMDBClient) async throws {
        var missingSeasons = title.missingSeasons
        if let match = title.match, let id = match.tmdbID {
            if match.checked < .now.addingTimeInterval(-Self.freshFor) {
                let details = try await client.details(match.kind, id).title
                try save(title.key, replacing: match) { $0.use(details) }
            }
        } else {
            let choice = try await find(title.subject, with: client)
            try save(title.key, replacing: title.match) { match in
                match.source = choice == nil ? .none : .auto
                match.isConfident = choice?.isConfident ?? false
                match.use(choice?.title)
            }
            if choice != nil { missingSeasons = title.seasons }
            guard let id = choice?.title.id else { return }
            return try await fetch(missingSeasons, ofShow: id, with: client)
        }
        if let id = title.match?.tmdbID { try await fetch(missingSeasons, ofShow: id, with: client) }
    }

    private func find(_ subject: TitleMatcher.Subject, with client: TMDBClient) async throws -> TitleMatcher.Choice? {
        // With the year first, because a common name has more results than fit on one page.
        for year in subject.year == nil ? [nil] : [subject.year, nil] {
            let titles = try await client.search(subject.kind, subject.title, year: year)
            let shortlist = Array(TitleMatcher.shortlist(for: subject, from: titles).prefix(5))
            var seasons: [Int: Set<Int>] = [:]
            if subject.kind == .show {
                for title in shortlist { seasons[title.id] = try await client.details(.show, title.id).seasons }
            }
            if let choice = TitleMatcher.choose(for: subject, from: shortlist, seasons: seasons) { return choice }
        }
        return nil
    }

    private func fetch(_ seasons: Set<Int>, ofShow id: Int, with client: TMDBClient) async throws {
        for number in seasons.sorted() {
            var season = SeasonInfo(tmdbID: id, number: number, checked: .now)
            var episodes: [EpisodeInfo] = []
            // A season that TMDB does not have is remembered too, so it is not asked for every time.
            do { (season, episodes) = try await client.season(number, ofShow: id) } catch TMDBError.notFound {}
            try await writer.write { [season, episodes] db in
                try season.save(db)
                try EpisodeInfo.filter(Column("tmdbID") == id && Column("season") == number).deleteAll(db)
                for episode in episodes { try episode.insert(db, onConflict: .replace) }
            }
        }
    }

    /// Changes a match, unless the user changed it while TMDB was being asked.
    private func save(
        _ key: TitleKey, replacing old: TitleMatch?, _ change: (inout TitleMatch) -> Void
    ) throws {
        try writer.write { db in
            let current = try TitleMatch.find(key.kind, key.groupingKey, key.year, in: db)
            guard current?.source == old?.source, current?.tmdbID == old?.tmdbID else { return }
            var match =
                current
                ?? TitleMatch(kind: key.kind, groupingKey: key.groupingKey, year: key.year, source: .none)
            change(&match)
            try match.save(db)
        }
    }

    /// Everything the screens show, so that it is all there without a connection.
    private func picturesInUse() throws -> [TMDBImage] {
        try writer.read { db in
            let outline = try LibraryOutline(db)
            var images: [TMDBImage?] = []
            for title in outline.shows.map(LibraryOutline.Title.show) + outline.movies.map(LibraryOutline.Title.movie) {
                images += [TMDBImage(title.match?.posterPath, .poster), TMDBImage(title.match?.backdropPath, .backdrop)]
            }
            for episode in outline.shows.flatMap(\.seasons).flatMap(\.episodes) {
                images.append(TMDBImage(episode.info?.stillPath, .still))
            }
            var seen: Set<TMDBImage> = []
            return images.compactMap { $0 }.filter { seen.insert($0).inserted }
        }
    }

    /// TMDB's terms forbid keeping what it says for longer than six months. The IDs stay, because
    /// they hold the user's choices.
    func removeExpired(now: Date = .now) throws {
        let oldest = now.addingTimeInterval(-Self.longestAge)
        try writer.write { db in
            try db.execute(
                sql: """
                    UPDATE titleMatch SET title = NULL, releaseYear = NULL, overview = NULL,
                        posterPath = NULL, backdropPath = NULL
                    WHERE checked < ? AND title IS NOT NULL
                    """, arguments: [oldest])
            try db.execute(
                sql: """
                    DELETE FROM episodeInfo WHERE EXISTS (SELECT 1 FROM seasonInfo WHERE checked < ?
                        AND seasonInfo.tmdbID = episodeInfo.tmdbID AND number = episodeInfo.season)
                    """, arguments: [oldest])
            try db.execute(sql: "DELETE FROM seasonInfo WHERE checked < ?", arguments: [oldest])
        }
    }

    // MARK: - Choosing by hand

    public func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [TMDBTitle] {
        guard let client else { throw TMDBError.invalidKey }
        return try await client.search(kind, title, year: year)
    }

    /// Uses this title from now on, or none at all. Automatic matching leaves it alone.
    public func choose(_ title: TMDBTitle?, for key: TitleKey) async throws {
        try await change(key) { match in
            match.source = .manual
            match.isConfident = title != nil
            match.use(title)
        }
    }

    /// Forgets the user's choice, so the title is matched again.
    public func matchAutomatically(_ key: TitleKey) async throws { try await change(key, nil) }

    /// Shows that were merged change together, or fixing one would split them.
    private func change(_ key: TitleKey, _ change: (@Sendable (inout TitleMatch) -> Void)?) async throws {
        try await writer.write { db in
            var match =
                try TitleMatch.find(key.kind, key.groupingKey, key.year, in: db)
                ?? TitleMatch(kind: key.kind, groupingKey: key.groupingKey, year: key.year, source: .none)
            var matches = [match]
            if key.kind == .show, let id = match.tmdbID, match.isConfident {
                matches = try TitleMatch
                    .filter(Column("kind") == key.kind.rawValue && Column("tmdbID") == id && Column("isConfident"))
                    .fetchAll(db)
            }
            for old in matches {
                match = old
                if let change {
                    change(&match)
                    try match.save(db)
                } else {
                    try match.delete(db)
                }
            }
            try LibrarySync.run(db)
        }
    }
}
