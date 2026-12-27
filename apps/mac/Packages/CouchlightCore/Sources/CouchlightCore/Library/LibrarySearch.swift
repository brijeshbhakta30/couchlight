import Foundation

/// Something found in the library by name.
public enum LibraryFind: Identifiable, Equatable, Sendable {
    case title(LibraryOutline.Title)
    case episode(show: LibraryOutline.Show, season: LibraryOutline.Season, episode: LibraryOutline.Episode)

    public var id: String {
        switch self {
        case .title(let title): title.id
        case .episode(_, _, let episode): episode.id
        }
    }
}

extension LibraryOutline {
    /// Shows and movies first, then episodes. Every word must begin a word of the name, so "sh cr"
    /// finds "Short Crossing" and "art" does not find "Heart".
    public func search(_ text: String, limit: Int = 40) -> [LibraryFind] {
        let wanted = Self.words(text)
        guard !wanted.isEmpty else { return [] }
        /// Lower is better. `nil` if it does not match.
        func rank(_ names: [String?]) -> Int? {
            names.compactMap { $0 }.compactMap { name -> Int? in
                let words = Self.words(name)
                guard wanted.allSatisfy({ part in words.contains { $0.hasPrefix(part) } }) else { return nil }
                if words == wanted { return 0 }
                return words.first?.hasPrefix(wanted[0]) == true ? 1 : 2
            }.min()
        }
        var titles: [(rank: Int, name: String, find: LibraryFind)] = []
        var episodes: [(rank: Int, find: LibraryFind)] = []
        for show in shows {
            if let rank = rank([show.name, show.show.title] + show.parts.map(\.title)) {
                titles.append((rank, show.name, .title(.show(show))))
            }
            for season in show.seasons {
                for episode in season.episodes {
                    if let rank = rank([episode.title, episode.episode.title]) {
                        episodes.append((rank, .episode(show: show, season: season, episode: episode)))
                    }
                }
            }
        }
        for movie in movies {
            if let rank = rank([movie.name, movie.movie.title]) {
                titles.append((rank, movie.name, .title(.movie(movie))))
            }
        }
        titles.sort { ($0.rank, $0.name.lowercased()) < ($1.rank, $1.name.lowercased()) }
        // Sorting keeps episodes of one show in order only if their places count too.
        let ordered = episodes.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
        return Array((titles.map(\.find) + ordered.map(\.element.find)).prefix(limit))
    }

    private static func words(_ text: String) -> [String] {
        GroupingKey.make(text).split(separator: " ").map(String.init)
    }
}
