import GRDB

/// Makes the show and movie tables match the files. Rows that still apply keep their IDs.
enum LibrarySync {
    static func run(_ db: Database) throws {
        let folders = try Dictionary(
            uniqueKeysWithValues: LibraryFolder.fetchAll(db).map { ($0.id, $0.name) })
        let files = try MediaFile.fetchAll(db)
        let choices = try GroupingChoices(db)
        let titles = try choices.titles(of: files, db)
        let groups = LibraryGrouper.group(
            files.compactMap { file in
                guard let id = file.id else { return nil }
                let path = (folders[file.folderID] ?? "") + "/" + file.path
                var name = NameParser.parse(path)
                if let title = titles[id] { (name.title, name.year) = (title, nil) }
                return LibraryFile(id: String(id), name: name)
            })

        try keepMatches(for: groups, db)
        let mergeable = try mergeableShows(db).filter { !choices.isKeptApart($0.key) }
        let grouped = choices.apply(to: groups.merging(mergeable))

        var movieOf: [Int64: Int64] = [:]
        var seasonOf: [Int64: Int64] = [:]
        var links: Set<MediaFileEpisode> = []

        var movies = Existing(try Movie.fetchAll(db)) { .init(key: $0.groupingKey, year: $0.year) }
        for group in grouped.movies {
            var movie =
                movies.take(group.id)
                ?? Movie(title: group.title, groupingKey: group.id.key, year: group.year)
            let old = movie
            (movie.title, movie.year) = (group.title, group.year)
            if movie.id == nil || movie != old { try movie.save(db) }
            for file in group.files { if let file = Int64(file) { movieOf[file] = movie.id } }
        }

        var shows = Existing(try Show.fetchAll(db)) { .init(key: $0.groupingKey, year: $0.year) }
        let seasons = Dictionary(grouping: try Season.fetchAll(db), by: \.showID)
        let episodes = Dictionary(grouping: try Episode.fetchAll(db), by: \.seasonID)
        var parts: Set<ShowPart> = []
        var usedSeasons: Set<Int64> = []
        var usedEpisodes: Set<Int64> = []
        for group in grouped.shows {
            var show =
                shows.take(group.id)
                ?? Show(title: group.title, groupingKey: group.id.key, year: group.year)
            let old = show
            (show.title, show.year) = (group.title, group.year)
            if show.id == nil || show != old { try show.save(db) }
            guard let showID = show.id else { continue }
            if group.parts.count > 1 {
                for part in group.parts {
                    parts.insert(
                        ShowPart(showID: showID, groupingKey: part.id.key, year: part.id.year ?? 0, title: part.title))
                }
            }
            for seasonGroup in group.seasons {
                var season =
                    seasons[showID]?.first { $0.number == seasonGroup.number }
                    ?? Season(showID: showID, number: seasonGroup.number)
                if season.id == nil { try season.insert(db) }
                guard let seasonID = season.id else { continue }
                usedSeasons.insert(seasonID)
                for file in seasonGroup.unnumbered.compactMap(Int64.init) { seasonOf[file] = seasonID }
                for episodeGroup in seasonGroup.episodes {
                    var episode =
                        episodes[seasonID]?.first { $0.number == episodeGroup.number }
                        ?? Episode(seasonID: seasonID, number: episodeGroup.number)
                    let old = episode
                    episode.title = episodeGroup.title
                    if episode.id == nil || episode != old { try episode.save(db) }
                    guard let episodeID = episode.id else { continue }
                    usedEpisodes.insert(episodeID)
                    for file in episodeGroup.files.compactMap(Int64.init) {
                        links.insert(MediaFileEpisode(fileID: file, episodeID: episodeID))
                    }
                }
            }
        }

        for var file in files {
            guard let id = file.id, file.movieID != movieOf[id] || file.seasonID != seasonOf[id]
            else { continue }
            (file.movieID, file.seasonID) = (movieOf[id], seasonOf[id])
            try file.update(db, columns: ["movieID", "seasonID"])
        }
        let oldLinks = try Set(MediaFileEpisode.fetchAll(db))
        for link in oldLinks.subtracting(links) { try link.delete(db) }
        for link in links.subtracting(oldLinks) { try link.insert(db) }

        if try Set(ShowPart.fetchAll(db)) != parts {
            try ShowPart.deleteAll(db)
            for part in parts { try part.insert(db) }
        }

        // Whatever no file belongs to any more. Watch history is stored elsewhere.
        try Episode.deleteAll(db, keys: episodes.values.joined().compactMap(\.id).filter { !usedEpisodes.contains($0) })
        try Season.deleteAll(db, keys: seasons.values.joined().compactMap(\.id).filter { !usedSeasons.contains($0) })
        try Show.deleteAll(db, keys: shows.unused.compactMap(\.id))
        try Movie.deleteAll(db, keys: movies.unused.compactMap(\.id))
    }

    /// A new file can reveal a title's year, and a removed one can hide it. What was matched, or
    /// chosen by hand, moves along with the title.
    private static func keepMatches(for groups: GroupedLibrary, _ db: Database) throws {
        let matches = try TitleMatch.fetchAll(db)
        for (kind, ids) in [(TitleKind.show, groups.shows.map(\.id)), (.movie, groups.movies.map(\.id))] {
            let current = Set(ids)
            let matches = matches.filter { $0.kind == kind }
            let known = Set(matches.map(\.groupID))
            let unclaimed = Dictionary(
                grouping: matches.filter { !current.contains($0.groupID) }, by: \.groupingKey)
            for id in ids where !known.contains(id) {
                let candidates = (unclaimed[id.key] ?? []).filter { id.year == nil || $0.year == 0 }
                guard candidates.count == 1, var match = candidates.first else { continue }
                try match.delete(db)
                match.year = id.year ?? 0
                try match.insert(db, onConflict: .ignore)
            }
        }
    }

    /// Shows that are certainly the same one, by their matches, such as "tv series" and "TvSeries".
    private static func mergeableShows(_ db: Database) throws -> [GroupedLibrary.ID: MetadataID] {
        let matches = try TitleMatch.filter(Column("kind") == TitleKind.show.rawValue && Column("isConfident"))
            .fetchAll(db)
        return Dictionary(
            uniqueKeysWithValues: matches.compactMap { match in match.titleID.map { (match.groupID, $0) } })
    }

    /// Rows not yet claimed by a group.
    private struct Existing<Row> {
        private var rows: [GroupedLibrary.ID: Row]
        var unused: [Row] { Array(rows.values) }

        init(_ rows: [Row], id: (Row) -> GroupedLibrary.ID) {
            self.rows = Dictionary(rows.map { (id($0), $0) }, uniquingKeysWith: { first, _ in first })
        }

        /// Falls back to the undated row, for when a newly added file reveals the year.
        mutating func take(_ id: GroupedLibrary.ID) -> Row? {
            rows.removeValue(forKey: id) ?? rows.removeValue(forKey: .init(key: id.key, year: nil))
        }
    }
}

extension TitleMatch {
    fileprivate var groupID: GroupedLibrary.ID { .init(key: groupingKey, year: year == 0 ? nil : year) }
}
