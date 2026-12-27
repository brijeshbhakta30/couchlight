/// A video file and what its name says.
public struct LibraryFile: Equatable, Sendable {
    public let id: String
    public let name: ParsedName

    public init(id: String, name: ParsedName) {
        self.id = id
        self.name = name
    }
}

/// Shows and movies made from a list of files. Every file ends up somewhere.
public struct GroupedLibrary: Equatable, Sendable {
    /// Tells apart titles that share a name.
    public struct ID: Hashable, Sendable {
        public let key: String
        public let year: Int?
    }

    public struct Show: Equatable, Sendable {
        public let id: ID
        public let title: String
        public let seasons: [Season]
        /// The shows it was joined from, itself included.
        public var parts: [Part]
        public var year: Int? { id.year }

        init(id: ID, title: String, seasons: [Season], parts: [Part]? = nil) {
            self.id = id
            self.title = title
            self.seasons = seasons
            self.parts = parts ?? [Part(id: id, title: title)]
        }
    }

    public struct Part: Equatable, Sendable {
        public let id: ID
        public let title: String
    }

    public struct Season: Equatable, Sendable {
        public let number: Int
        public let episodes: [Episode]
        /// Files in the season's folder that have no episode number.
        public let unnumbered: [String]
    }

    public struct Episode: Equatable, Sendable {
        public let number: Int
        public let title: String?
        /// More than one when there are several versions of the episode.
        public let files: [String]
    }

    public struct Movie: Equatable, Sendable {
        public let id: ID
        public let title: String
        public let files: [String]
        public var year: Int? { id.year }
    }

    /// Two shows that may be the same one. They are never merged without asking.
    public struct MergeSuggestion: Equatable, Sendable {
        public enum Reason: Sendable {
            /// One has no year, and several shows with that title do.
            case missingYear
            /// The titles differ only in spaces, such as "tv series" and "TvSeries".
            case similarTitle
        }

        public let first: ID
        public let second: ID
        public let reason: Reason
    }

    public let shows: [Show]
    public let movies: [Movie]
    public let suggestions: [MergeSuggestion]
}

extension GroupedLibrary {
    /// Joins the shows that have the same number. The first keeps its name and place.
    func merging<Number: Hashable>(_ numbers: [ID: Number]) -> GroupedLibrary {
        var merged: [Show] = []
        var places: [Number: Int] = [:]
        for show in shows {
            if let number = numbers[show.id], let place = places[number] {
                merged[place] = merged[place].joined(with: show)
            } else {
                if let number = numbers[show.id] { places[number] = merged.count }
                merged.append(show)
            }
        }
        return GroupedLibrary(shows: merged, movies: movies, suggestions: suggestions)
    }
}

extension GroupedLibrary.Show {
    /// Keeps this show's name.
    func joined(with other: Self) -> Self {
        let seasons = Dictionary(grouping: seasons + other.seasons, by: \.number)
        return Self(
            id: id, title: title,
            seasons: seasons.sorted { $0.key < $1.key }.map { number, halves in
                let episodes = Dictionary(grouping: halves.flatMap(\.episodes), by: \.number)
                return GroupedLibrary.Season(
                    number: number,
                    episodes: episodes.sorted { $0.key < $1.key }.map { number, versions in
                        GroupedLibrary.Episode(
                            number: number, title: versions.lazy.compactMap(\.title).first,
                            files: versions.flatMap(\.files))
                    },
                    unnumbered: halves.flatMap(\.unnumbered))
            }, parts: parts + other.parts)
    }
}

public enum LibraryGrouper {
    public static func group(_ files: [LibraryFile]) -> GroupedLibrary {
        let shows = split(files.filter { !$0.name.isMovie })
            .map { GroupedLibrary.Show(id: $0, title: title(of: $1), seasons: seasons($1)) }
        let movies = split(files.filter(\.name.isMovie))
            .map { GroupedLibrary.Movie(id: $0, title: title(of: $1), files: $1.map(\.id)) }
        return GroupedLibrary(shows: shows, movies: movies, suggestions: suggestions(shows.map(\.id)))
    }

    /// One group per title and year, sorted by both. Files without a year join the only year there
    /// is, but are left alone when there are several to choose from.
    private static func split(_ files: [LibraryFile]) -> [(GroupedLibrary.ID, [LibraryFile])] {
        var groups: [(GroupedLibrary.ID, [LibraryFile])] = []
        let titles = Dictionary(grouping: files) { GroupingKey.make($0.name.title) }
        for (key, files) in titles.sorted(by: { $0.key < $1.key }) {
            let years = Set(files.compactMap(\.name.year))
            let onlyYear = years.count == 1 ? years.first : nil
            let byYear = Dictionary(grouping: files) { $0.name.year ?? onlyYear }
            for (year, files) in byYear.sorted(by: { ($0.key ?? 0) < ($1.key ?? 0) }) {
                groups.append((GroupedLibrary.ID(key: key, year: year), files))
            }
        }
        return groups
    }

    /// The most common spelling. Ties go to the one that sorts first, so rescans agree.
    private static func title(of files: [LibraryFile]) -> String {
        let counts = Dictionary(grouping: files, by: \.name.title).mapValues(\.count)
        return counts.min { ($1.value, $0.key) < ($0.value, $1.key) }?.key ?? ""
    }

    private static func seasons(_ files: [LibraryFile]) -> [GroupedLibrary.Season] {
        Dictionary(grouping: files) { $0.name.season ?? 0 }.sorted { $0.key < $1.key }
            .map { number, files in
                var episodes: [Int: [LibraryFile]] = [:]
                for file in files {
                    for episode in file.name.episodes { episodes[episode, default: []].append(file) }
                }
                return GroupedLibrary.Season(
                    number: number,
                    episodes: episodes.sorted { $0.key < $1.key }.map { number, files in
                        GroupedLibrary.Episode(
                            number: number, title: files.lazy.compactMap(\.name.episodeTitle).first,
                            files: files.map(\.id))
                    },
                    unnumbered: files.filter(\.name.episodes.isEmpty).map(\.id))
            }
    }

    static func suggestions(_ ids: [GroupedLibrary.ID]) -> [GroupedLibrary.MergeSuggestion] {
        var suggestions: [GroupedLibrary.MergeSuggestion] = []
        let similar = Dictionary(grouping: ids) { $0.key.filter { $0 != " " } }
        for (_, ids) in similar.sorted(by: { $0.key < $1.key }) {
            for (index, first) in ids.enumerated() {
                for second in ids[(index + 1)...] where first.year == nil || second.year == nil || first.year == second.year {
                    suggestions.append(
                        .init(
                            first: first, second: second,
                            reason: first.key == second.key ? .missingYear : .similarTitle))
                }
            }
        }
        return suggestions
    }
}
