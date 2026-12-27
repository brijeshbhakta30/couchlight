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

/// Finds out from the metadata services what is in the library, and keeps it for when there is no connection.
public actor Metadata {
    /// Just under the six months that TMDB's terms allow.
    static let longestAge: TimeInterval = 175 * 24 * 60 * 60
    /// New titles are added all the time, so one that was not found is tried again.
    static let retryAfter: TimeInterval = 14 * 24 * 60 * 60

    private let writer: any DatabaseWriter
    private let images: ImageStore
    private var clients: [MetadataService: any MetadataClient] = [:]
    private var isKeyRejected = false
    private var isPaused = false

    public init(database: LibraryDatabase, images: ImageStore) {
        writer = database.writer
        self.images = images
    }

    /// The services that may be asked. The user agrees to each of them in the app.
    public func use(tvmaze: TVmazeClient? = nil, wikipedia: WikipediaClient? = nil, tmdb: TMDBClient? = nil) async {
        let all: [(any MetadataClient)?] = [tvmaze, wikipedia, tmdb]
        clients = Dictionary(uniqueKeysWithValues: all.compactMap { $0 }.map { ($0.service, $0) })
        await images.use(clients)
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
        guard !clients.isEmpty else { return }
        isKeyRejected = false
        // Merging two shows can bring together seasons that were not asked about before.
        for _ in 0..<2 {
            let titles = try outdatedTitles()
            if titles.isEmpty { break }
            try await forEach(titles) { try await self.update($0) }
            try await writer.write { try LibrarySync.run($0) }
        }
        try await forEach(try picturesInUse()) { image in _ = await self.images.file(for: image) }
        // Only now, because the other services do not need the key.
        if isKeyRejected { throw MetadataError.invalidKey }
    }

    /// Four at a time. One title's trouble does not stop the others, but having no connection does.
    private func forEach<Item: Sendable>(
        _ items: [Item], _ work: @escaping @Sendable (Item) async throws -> Void
    ) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, item) in items.enumerated() {
                if index >= 4 { try await group.next() }
                try await waitWhilePaused()
                group.addTask {
                    do { try await work(item) } catch MetadataError.notFound, MetadataError.unavailable {}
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
        /// Where to look for it, best first. Empty if it only has to be brought up to date.
        var candidates: [MetadataService] = []
        var isStale = false
        var missingSeasons: Set<Int> = []
    }

    private func outdatedTitles(now: Date = .now) throws -> [LibraryTitle] {
        try writer.read { db in
            let seasons = Dictionary(grouping: try Season.fetchAll(db), by: \.showID)
            let known = Dictionary(
                grouping: try SeasonInfo.fetchAll(db).filter { $0.titleID.service.isFresh($0.checked, now) },
                by: \.titleID)
            var titles = try Show.fetchAll(db).map { show in
                (TitleKey(show), show.title, Set((show.id.flatMap { seasons[$0] } ?? []).map(\.number)))
            }
            titles += try Movie.fetchAll(db).map { (TitleKey($0), $0.title, []) }
            return try titles.compactMap { key, name, seasons in
                let match = try TitleMatch.find(key.kind, key.groupingKey, key.year, in: db)
                var title = LibraryTitle(
                    subject: .init(kind: key.kind, title: name, year: key.year, seasons: seasons.subtracting([0])),
                    key: key, seasons: seasons, match: match)
                title.candidates = candidates(for: key.kind, match, now)
                if let match, let id = match.titleID, clients[id.service] != nil {
                    title.isStale = !id.service.isFresh(match.checked, now)
                    title.missingSeasons = seasons.subtracting((known[id] ?? []).map(\.number))
                }
                return title.candidates.isEmpty && !title.isStale && title.missingSeasons.isEmpty ? nil : title
            }
        }
    }

    /// Where a title should be looked for now.
    private func candidates(for kind: TitleKind, _ match: TitleMatch?, _ now: Date) -> [MetadataService] {
        let order = MetadataService.order(for: kind)
        let available = order.filter { clients[$0] != nil }
        guard let match else { return available }
        if match.source == .manual { return [] }
        guard let current = match.titleID?.service else {
            let mayRetry = match.checked < now.addingTimeInterval(-Self.retryAfter)
            return mayRetry ? available : available.filter { !match.askedServices.contains($0) }
        }
        // What TMDB said is gone after six months without a key. Then anything else is better.
        let isGone = match.title == nil && clients[current] == nil
        let better = isGone ? order[...] : order.prefix { $0 != current }
        return available.filter { better.contains($0) && !match.askedServices.contains($0) }
    }

    private func update(_ title: LibraryTitle) async throws {
        if !title.candidates.isEmpty, try await look(for: title) { return }
        guard title.isStale || !title.missingSeasons.isEmpty, let match = title.match, let id = match.titleID,
            let client = clients[id.service]
        else { return }
        do {
            var details: TitleDetails?
            // TVmaze tells everything at once, so its ratings can be renewed along with a new season.
            if title.isStale || id.service == .tvmaze {
                details = try await client.details(match.kind, id.number)
                try save(title.key, replacing: match) { $0.use(details?.title) }
            }
            try await saveSeasons(title.isStale ? title.seasons : title.missingSeasons, of: id, details, client)
        } catch MetadataError.invalidKey {
            isKeyRejected = true
        } catch MetadataError.notFound {
            // Gone from there. What is known stays, and it is not asked for again until later.
            try save(title.key, replacing: match) { $0.checked = .now }
        }
    }

    /// Asks each service in turn until one has it.
    private func look(for title: LibraryTitle) async throws -> Bool {
        var asked = title.match?.titleID == nil ? [] : title.match?.askedServices ?? []
        for service in title.candidates {
            guard let client = clients[service] else { continue }
            let found: (choice: TitleMatcher.Choice, details: TitleDetails)?
            do { found = try await find(title.subject, with: client) } catch MetadataError.invalidKey {
                isKeyRejected = true
                continue
            }
            asked.insert(service)
            guard let found else { continue }
            try save(title.key, replacing: title.match) { match in
                match.source = .auto
                match.isConfident = found.choice.isConfident
                match.use(found.details.title)
                match.askedServices = asked
            }
            try await saveSeasons(title.seasons, of: found.details.title.id, found.details, client)
            return true
        }
        guard !asked.isEmpty else { return false }
        try save(title.key, replacing: title.match) { match in
            match.askedServices = match.askedServices.union(asked)
            if match.titleID == nil { match.checked = .now }
        }
        return false
    }

    private func find(
        _ subject: TitleMatcher.Subject, with client: any MetadataClient
    ) async throws -> (choice: TitleMatcher.Choice, details: TitleDetails)? {
        // With the year first, because a common name has more results than fit on one page.
        for year in subject.year == nil ? [nil] : [subject.year, nil] {
            let titles = try await client.search(subject.kind, subject.title, year: year)
            let shortlist = Array(TitleMatcher.shortlist(for: subject, from: titles).prefix(5))
            var details: [MetadataID: TitleDetails] = [:]
            if subject.kind == .show {
                for title in shortlist { details[title.id] = try await client.details(.show, title.id.number) }
            }
            let seasons = details.mapValues(\.seasons)
            if let choice = TitleMatcher.choose(for: subject, from: shortlist, seasons: seasons) {
                return (choice, details[choice.title.id] ?? TitleDetails(title: choice.title))
            }
            // TVmaze cannot search by year, so the answer would be the same.
            if client.service == .tvmaze { break }
        }
        return nil
    }

    private func saveSeasons(
        _ seasons: Set<Int>, of id: MetadataID, _ details: TitleDetails?, _ client: any MetadataClient
    ) async throws {
        for number in seasons.sorted() {
            var season = SeasonInfo(titleID: id, number: number, checked: .now)
            var episodes: [EpisodeInfo] = []
            if let all = details?.episodes {
                episodes = all.filter { $0.season == number }
            } else {
                // A season that is not there is remembered too, so it is not asked for every time.
                do { (season, episodes) = try await client.season(number, ofShow: id.number) } catch MetadataError.notFound {}
            }
            try await writer.write { [season, episodes] db in
                try season.save(db)
                try EpisodeInfo.filter(Column("titleID") == id && Column("season") == number).deleteAll(db)
                for episode in episodes { try episode.insert(db, onConflict: .replace) }
            }
        }
    }

    /// Changes a match, unless the user changed it while a service was being asked.
    private func save(
        _ key: TitleKey, replacing old: TitleMatch?, _ change: (inout TitleMatch) -> Void
    ) throws {
        try writer.write { db in
            let current = try TitleMatch.find(key.kind, key.groupingKey, key.year, in: db)
            guard current?.source == old?.source, current?.titleID == old?.titleID else { return }
            var match =
                current
                ?? TitleMatch(kind: key.kind, groupingKey: key.groupingKey, year: key.year, source: .none)
            change(&match)
            try match.save(db)
        }
    }

    /// Everything the screens show, so that it is all there without a connection.
    private func picturesInUse() throws -> [RemoteImage] {
        try writer.read { db in
            let outline = try LibraryOutline(db)
            var images: [RemoteImage?] = []
            for title in outline.shows.map(LibraryOutline.Title.show) + outline.movies.map(LibraryOutline.Title.movie) {
                images += [RemoteImage(title.match?.posterPath, .poster), RemoteImage(title.match?.backdropPath, .backdrop)]
            }
            for episode in outline.shows.flatMap(\.seasons).flatMap(\.episodes) {
                images.append(RemoteImage(episode.info?.stillPath, .still))
            }
            var seen: Set<RemoteImage> = []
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
                        posterPath = NULL, backdropPath = NULL, rating = NULL
                    WHERE checked < ? AND title IS NOT NULL AND titleID LIKE 'tmdb:%'
                    """, arguments: [oldest])
            try db.execute(
                sql: """
                    DELETE FROM episodeInfo WHERE EXISTS (SELECT 1 FROM seasonInfo WHERE checked < ?
                        AND seasonInfo.titleID = episodeInfo.titleID AND number = episodeInfo.season)
                        AND titleID LIKE 'tmdb:%'
                    """, arguments: [oldest])
            try db.execute(sql: "DELETE FROM seasonInfo WHERE checked < ? AND titleID LIKE 'tmdb:%'", arguments: [oldest])
        }
    }

    // MARK: - Choosing by hand

    /// Asks the best service first, and the others only if that one has nothing.
    public func search(_ kind: TitleKind, _ title: String, year: Int?) async throws -> [FoundTitle] {
        var problem: (any Error)?
        for client in MetadataService.order(for: kind).compactMap({ clients[$0] }) {
            do {
                let found = try await client.search(kind, title, year: year)
                // TVmaze cannot search by year.
                let sameYear = found.filter { $0.year == year }
                if !found.isEmpty { return sameYear.isEmpty ? found : sameYear }
            } catch let error as MetadataError { problem = error }
        }
        if let problem { throw problem }
        return []
    }

    /// Uses this title from now on, or none at all. Automatic matching leaves it alone.
    public func choose(_ title: FoundTitle?, for key: TitleKey) async throws {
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
            if key.kind == .show, let id = match.titleID, match.isConfident {
                matches = try TitleMatch
                    .filter(Column("kind") == key.kind.rawValue && Column("titleID") == id && Column("isConfident"))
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

extension MetadataService {
    fileprivate func isFresh(_ checked: Date, _ now: Date) -> Bool { now.timeIntervalSince(checked) < freshFor }
}
