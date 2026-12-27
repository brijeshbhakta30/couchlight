import Foundation

/// What to watch next.
extension LibraryOutline {
    public struct EpisodeInShow: Equatable, Sendable {
        public let show: Show
        public let season: Season
        public let episode: Episode

        /// Such as "S1 E4".
        public var label: String {
            season.season.number == 0
                ? "Special \(episode.episode.number)"
                : "S\(season.season.number) E\(episode.episode.number)"
        }
    }

    /// A card in Continue Watching.
    public enum UpNext: Identifiable, Equatable, Sendable {
        case episode(EpisodeInShow)
        case movie(Movie)

        public var id: String {
            switch self {
            case .episode(let next): next.show.id
            case .movie(let movie): movie.id
            }
        }
        public var title: Title {
            switch self {
            case .episode(let next): .show(next.show)
            case .movie(let movie): .movie(movie)
            }
        }
        public var files: [MediaFile] {
            switch self {
            case .episode(let next): next.episode.files
            case .movie(let movie): movie.files
            }
        }
        public var state: WatchState? {
            switch self {
            case .episode(let next): next.episode.state
            case .movie(let movie): movie.state
            }
        }
    }

    /// One card for each show and film being watched, most recent first.
    public var continueWatching: [UpNext] {
        var items: [(item: UpNext, lastPlayed: Date)] = []
        for show in shows {
            if let (next, date) = upNext(in: show) { items.append((.episode(next), date)) }
        }
        for movie in movies {
            if let state = movie.state, state.resumePosition != nil {
                items.append((.movie(movie), state.lastPlayed))
            }
        }
        items.sort { $0.lastPlayed > $1.lastPlayed }
        return items.map(\.item)
    }

    /// The part-watched episode, or the next unwatched one if the last was finished.
    private func upNext(in show: Show) -> (EpisodeInShow, Date)? {
        let all = show.seasons.flatMap { season in
            season.episodes.map { EpisodeInShow(show: show, season: season, episode: $0) }
        }
        // An episode opened only for a moment says nothing. A finished special has no next one.
        let latest = all.filter {
            guard let state = $0.episode.state else { return false }
            return state.resumePosition != nil || (state.isWatched && $0.season.season.number > 0)
        }.max { ($0.episode.state?.lastPlayed ?? .distantPast) < ($1.episode.state?.lastPlayed ?? .distantPast) }
        guard let latest, let state = latest.episode.state else { return nil }
        if state.resumePosition != nil { return (latest, state.lastPlayed) }

        // Seasons and episodes are in order, so the next season follows the finale.
        let numbered = all.filter { $0.season.season.number > 0 }
        guard let index = numbered.firstIndex(where: { $0.episode.id == latest.episode.id }) else { return nil }
        return numbered[(index + 1)...].first { $0.episode.state?.isWatched != true }
            .map { ($0, state.lastPlayed) }
    }

    /// The episode to play after a video, whether or not it has been watched. Follows the season's
    /// last episode with the next season, and nothing after a special.
    public func episode(after file: MediaFile) -> EpisodeInShow? {
        for show in shows {
            let numbered = show.seasons.filter { $0.season.number > 0 }.flatMap { season in
                season.episodes.map { EpisodeInShow(show: show, season: season, episode: $0) }
            }
            // The last one, because a file can hold two episodes.
            if let index = numbered.lastIndex(where: { $0.episode.files.contains { $0.id == file.id } }) {
                return numbered[(index + 1)...].first { $0.episode.files.contains(where: isAvailable) }
            }
        }
        return nil
    }

    /// The library's file at a place on disk.
    public func file(at url: URL) -> MediaFile? {
        let path = url.standardizedFileURL.path
        for folder in folders where path.hasPrefix(folder.lastPath + "/") {
            let inside = path.dropFirst(folder.lastPath.count + 1)
            let files = shows.flatMap(\.files) + movies.flatMap(\.files)
            if let file = files.first(where: { $0.folderID == folder.id && $0.path == inside }) { return file }
        }
        return nil
    }

    /// What the main button on a show's page plays.
    public func mainEpisode(of show: Show) -> EpisodeInShow? {
        if let (next, _) = upNext(in: show), next.episode.files.contains(where: isAvailable) {
            return next
        }
        return firstEpisode(of: show).map {
            EpisodeInShow(show: show, season: $0.season, episode: $0.episode)
        }
    }
}

extension LibraryOutline.Show {
    /// Whether every episode has been watched, not counting specials.
    public var isWatched: Bool {
        let episodes = seasons.filter { $0.season.number > 0 }.flatMap(\.episodes)
        return !episodes.isEmpty && episodes.allSatisfy { $0.state?.isWatched == true }
    }
}

extension LibraryOutline.Title {
    public var isWatched: Bool {
        switch self {
        case .show(let show): show.isWatched
        case .movie(let movie): movie.state?.isWatched == true
        }
    }
}
