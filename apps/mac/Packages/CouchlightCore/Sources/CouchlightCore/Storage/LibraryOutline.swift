import GRDB

/// The whole library, ready to show. IDs name their kind, because every table counts from 1 and a
/// list would take two rows with the same ID for one.
public struct LibraryOutline: Equatable, Sendable {
    public struct Show: Identifiable, Equatable, Sendable {
        public let show: CouchlightCore.Show
        public let seasons: [Season]
        public let match: TitleMatch?
        /// The shows it was joined from, itself first. Empty if it was not joined.
        public let parts: [ShowPart]
        /// Files that were moved here from another show.
        public let movedFiles: [MediaFile]
        public var name: String { match?.title ?? show.title }
        public var id: String { "show \(show.id ?? 0)" }
        /// What every episode has.
        public var quality: VideoQuality? {
            VideoQuality.common(to: seasons.flatMap(\.episodes).compactMap { $0.files.first?.quality })
        }
        public var files: [MediaFile] {
            seasons.flatMap { $0.episodes.flatMap(\.files) + $0.unnumbered }
        }
        /// The season to open the page on: the first that is not specials.
        public var firstSeason: Season? { seasons.first { $0.season.number > 0 } ?? seasons.first }
    }

    public struct Season: Identifiable, Equatable, Sendable {
        public let season: CouchlightCore.Season
        public let info: SeasonInfo?
        public let episodes: [Episode]
        public let unnumbered: [MediaFile]
        public var id: String { "season \(season.id ?? 0)" }
        public var name: String { season.number == 0 ? "Specials" : "Season \(season.number)" }
        /// Gaps in the numbering. Specials rarely start at 1, so theirs mean nothing.
        public var missingEpisodes: [Int] {
            let numbers = Set(episodes.map(\.episode.number))
            guard season.number > 0, let last = numbers.max(), last > 0 else { return [] }
            return (1...last).filter { !numbers.contains($0) }
        }
    }

    /// In both of these the files are versions of the same video, best first.
    public struct Episode: Identifiable, Equatable, Sendable {
        public let episode: CouchlightCore.Episode
        public let info: EpisodeInfo?
        public var title: String? { info?.title ?? episode.title }
        public let files: [MediaFile]
        public let state: WatchState?
        public var id: String { "episode \(episode.id ?? 0)" }
    }

    public struct Movie: Identifiable, Equatable, Sendable {
        public let movie: CouchlightCore.Movie
        public let match: TitleMatch?
        public var name: String { match?.title ?? movie.title }
        public let files: [MediaFile]
        public let state: WatchState?
        public var id: String { "movie \(movie.id ?? 0)" }
    }

    public var folders: [LibraryFolder] = []
    public var shows: [Show] = []
    public var movies: [Movie] = []
    /// Whether any title has a poster, which changes how they are all captioned.
    public private(set) var hasPosters = false
    public var fileCount = 0
    /// Files whose length and quality have not been read yet.
    public var unreadCount = 0

    /// Something on the home screen.
    public enum Title: Identifiable, Equatable, Sendable {
        case show(Show)
        case movie(Movie)

        public var id: String {
            switch self {
            case .show(let show): show.id
            case .movie(let movie): movie.id
            }
        }
        public var name: String {
            switch self {
            case .show(let show): show.name
            case .movie(let movie): movie.name
            }
        }
        public var year: Int? {
            switch self {
            case .show(let show): show.show.year ?? show.match?.releaseYear
            case .movie(let movie): movie.movie.year ?? movie.match?.releaseYear
            }
        }
        public var quality: VideoQuality? {
            switch self {
            case .show(let show): show.quality
            case .movie(let movie): movie.files.first?.quality
            }
        }
        public var match: TitleMatch? {
            switch self {
            case .show(let show): show.match
            case .movie(let movie): movie.match
            }
        }
        public var key: TitleKey {
            switch self {
            case .show(let show): TitleKey(show.show)
            case .movie(let movie): TitleKey(movie.movie)
            }
        }
        public var files: [MediaFile] {
            switch self {
            case .show(let show): show.files
            case .movie(let movie): movie.files
            }
        }
    }

    /// The other shows, those that may well be the same one first.
    public func mergeCandidates(for show: Show) -> (likely: [Show], others: [Show]) {
        func id(_ show: Show) -> GroupedLibrary.ID { .init(key: show.show.groupingKey, year: show.show.year) }
        let near = Set(
            LibraryGrouper.suggestions(shows.map(id)).flatMap { suggestion -> [GroupedLibrary.ID] in
                suggestion.first == id(show) ? [suggestion.second] : suggestion.second == id(show) ? [suggestion.first] : []
            })
        let others = shows.filter { $0.id != show.id }
        return (others.filter { near.contains(id($0)) }, others.filter { !near.contains(id($0)) })
    }

    public func recentlyAdded(limit: Int = 20) -> [Title] {
        var titles: [Title] = shows.map { .show($0) }
        titles += movies.map { .movie($0) }
        var dated: [(title: Title, added: Double)] = titles.map { title in
            (title, title.files.map(\.added).max() ?? 0)
        }
        dated.sort { a, b in a.added != b.added ? a.added > b.added : a.title.id < b.title.id }
        return dated.prefix(limit).map(\.title)
    }

    /// Whether the file's drive is connected.
    public func isAvailable(_ file: MediaFile) -> Bool {
        folders.contains { $0.id == file.folderID && $0.isAvailable }
    }

    /// Where Play starts: the first episode that can be played, leaving specials for last.
    public func firstEpisode(of show: Show) -> (season: Season, episode: Episode)? {
        let seasons = show.seasons.filter { $0.season.number > 0 } + show.seasons.filter { $0.season.number == 0 }
        for season in seasons {
            if let episode = season.episodes.first(where: { $0.files.first.map(isAvailable) == true }) {
                return (season, episode)
            }
        }
        return nil
    }

    public init() {}

    public init(_ db: Database) throws {
        folders = try LibraryFolder.order(Column("id")).fetchAll(db)
        let available = Set(folders.filter(\.isAvailable).map(\.id))
        // A version on a connected drive comes before a better one that cannot be played.
        let files = try MediaFile.order(Column("path")).fetchAll(db).map { ($0, $0.quality) }
            .sorted { a, b in
                let (first, second) = (available.contains(a.0.folderID), available.contains(b.0.folderID))
                return first != second ? first : VideoQuality.isBetter(a.1, b.1)
            }.map(\.0)
        fileCount = files.count
        unreadCount = files.count {
            !$0.hasDetails && $0.detailAttempts < 2 && available.contains($0.folderID)
        }

        let records = Dictionary(
            uniqueKeysWithValues: try PlaybackRecord.fetchAll(db).map { ($0.fingerprint, $0.state) })
        func state(of files: [MediaFile]) -> WatchState? {
            WatchState.combined(files.compactMap { $0.fingerprint.flatMap { records[$0] } })
        }

        let byID = Dictionary(uniqueKeysWithValues: files.enumerated().map { ($1.id, $0) })
        let links = Dictionary(grouping: try MediaFileEpisode.fetchAll(db), by: \.episodeID)
        let episodes = Dictionary(
            grouping: try CouchlightCore.Episode.order(Column("number")).fetchAll(db), by: \.seasonID)
        let seasons = Dictionary(
            grouping: try CouchlightCore.Season.order(Column("number")).fetchAll(db), by: \.showID)
        let bySeason = Dictionary(grouping: files) { $0.seasonID }
        let byMovie = Dictionary(grouping: files) { $0.movieID }

        let matches = Dictionary(
            uniqueKeysWithValues: try TitleMatch.fetchAll(db).map { match in
                (TitleKey(match), match)
            })
        hasPosters = matches.values.contains { $0.posterPath != nil }
        let seasonInfo = Dictionary(grouping: try SeasonInfo.fetchAll(db), by: \.titleID)
        let episodeInfo = Dictionary(grouping: try EpisodeInfo.fetchAll(db)) { SeasonID(title: $0.titleID, number: $0.season) }

        let parts = Dictionary(grouping: try ShowPart.order(Column("groupingKey")).fetchAll(db), by: \.showID)
        let moved = try Set(SplitChoice.fetchAll(db).map(\.fingerprint))

        shows = try CouchlightCore.Show.order(Column("groupingKey"), Column("year")).fetchAll(db)
            .map { show in
                let match = matches[TitleKey(show)]
                let shown = (show.id.flatMap { seasons[$0] } ?? []).map { season in
                        let known = match?.titleID.flatMap { episodeInfo[SeasonID(title: $0, number: season.number)] } ?? []
                        return Season(
                            season: season,
                            info: match?.titleID.flatMap { seasonInfo[$0] }?.first { $0.number == season.number },
                            episodes: (season.id.flatMap { episodes[$0] } ?? []).map { episode in
                                let indexes = (episode.id.flatMap { links[$0] } ?? [])
                                    .compactMap { byID[$0.fileID] }.sorted()
                                let versions = indexes.map { files[$0] }
                                return Episode(
                                    episode: episode, info: known.first { $0.number == episode.number },
                                    files: versions, state: state(of: versions))
                            },
                            unnumbered: season.id.flatMap { bySeason[$0] } ?? [])
                    }
                let videos = moved.isEmpty ? [] : shown.flatMap { $0.episodes.flatMap(\.files) + $0.unnumbered }
                let own = TitleKey(show)
                return Show(
                    show: show, seasons: shown, match: match,
                    parts: (show.id.flatMap { parts[$0] } ?? []).sorted { a, _ in a.key == own },
                    movedFiles: videos.filter { $0.fingerprint.map(moved.contains) == true })
            }
        movies = try CouchlightCore.Movie.order(Column("groupingKey"), Column("year")).fetchAll(db)
            .map { movie in
                let versions = movie.id.flatMap { byMovie[$0] } ?? []
                return Movie(
                    movie: movie, match: matches[TitleKey(movie)], files: versions,
                    state: state(of: versions))
            }
    }
}

private struct SeasonID: Hashable {
    let title: MetadataID
    let number: Int
}

extension LibraryFolder {
    public var rowID: String { "folder \(id ?? 0)" }
}

extension MediaFile {
    public var rowID: String { "file \(id ?? 0)" }
}

extension LibraryDatabase {
    private static let libraryTables: [any DatabaseRegionConvertible] = [
        "libraryFolder", "mediaFile", "mediaFileEpisode", "show", "season", "episode", "movie",
        "titleMatch", "seasonInfo", "episodeInfo", "showPart", "splitChoice",
    ].map { Table($0) }

    /// The library now, and again whenever it changes. Quick changes are combined, because reading a
    /// new folder saves something for every file.
    /// - Parameter refreshes: asks for it again. Watch history needs this, because it is saved every
    ///   few seconds during playback, when nobody is looking at the library.
    public func outlines(
        refreshes: AsyncStream<Void> = AsyncStream { $0.finish() },
        every interval: Duration = .milliseconds(500)
    ) -> AsyncThrowingStream<LibraryOutline, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let (changes, changed) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
            changed.yield()
            let observation = DatabaseRegionObservation(tracking: Self.libraryTables).start(
                in: writer, onError: { continuation.finish(throwing: $0) }, onChange: { _ in changed.yield() })
            let task = Task.detached(priority: .userInitiated) {
                do {
                    for await _ in changes {
                        continuation.yield(try await writer.read { try LibraryOutline($0) })
                        try await Task.sleep(for: interval)
                    }
                } catch { continuation.finish(throwing: error) }
            }
            let forwarding = Task { for await _ in refreshes { changed.yield() } }
            continuation.onTermination = { _ in
                observation.cancel()
                forwarding.cancel()
                task.cancel()
            }
        }
    }
}
