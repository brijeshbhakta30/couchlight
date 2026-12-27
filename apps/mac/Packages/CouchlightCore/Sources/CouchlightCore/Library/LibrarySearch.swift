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

    fileprivate var showID: String? {
        switch self {
        case .title(.show(let show)): show.id
        case .title: nil
        case .episode(let show, _, _): show.id
        }
    }
}

public struct LibrarySearchResults: Equatable, Sendable {
    /// From the show whose page is open: the show itself, then its episodes.
    public var inShow: [LibraryFind] = []
    /// From the rest of the library: shows and movies first, then episodes.
    public var elsewhere: [LibraryFind] = []
    /// In the order they are listed.
    public var all: [LibraryFind] { inShow + elsewhere }
}

extension LibraryOutline {
    /// Every word must begin a word of the name, so "sh cr" finds "Short Crossing" and "art" does not
    /// find "Heart". One wrong letter in a longer word is forgiven, but such finds come last.
    ///
    /// Episodes are also found by number, such as "s2e5" or "crossing season 2".
    /// - Parameter showID: the show whose page is open. There a number alone finds an episode.
    public func search(_ text: String, inShow showID: String? = nil, limit: Int = 40) -> LibrarySearchResults {
        let query = SearchQuery(text)
        guard !query.words.isEmpty else { return LibrarySearchResults() }
        var titles: [(rank: Int, name: String, find: LibraryFind)] = []
        var episodes: [(rank: Int, find: LibraryFind)] = []
        for show in shows {
            let names = [show.name, show.show.title] + show.parts.map(\.title)
            if let rank = query.rank(names) { titles.append((rank, show.name, .title(.show(show)))) }
            for season in show.seasons {
                for episode in season.episodes {
                    let rank = query.rank(
                        episode: episode.episode.number, ofSeason: season.season.number,
                        titles: [episode.title, episode.episode.title].compactMap { $0 }, showNames: names,
                        isOpen: show.id == showID)
                    if let rank { episodes.append((rank, .episode(show: show, season: season, episode: episode))) }
                }
            }
        }
        for movie in movies {
            if let rank = query.rank([movie.name, movie.movie.title]) {
                titles.append((rank, movie.name, .title(.movie(movie))))
            }
        }
        titles.sort { ($0.rank, $0.name.lowercased()) < ($1.rank, $1.name.lowercased()) }
        // Sorting keeps episodes of one show in order only if their places count too.
        let ordered = episodes.enumerated().sorted { ($0.element.rank, $0.offset) < ($1.element.rank, $1.offset) }
        let finds = titles.map(\.find) + ordered.map(\.element.find)
        return LibrarySearchResults(
            inShow: Array(finds.filter { showID != nil && $0.showID == showID }.prefix(limit)),
            elsewhere: Array(finds.filter { showID == nil || $0.showID != showID }.prefix(limit)))
    }
}

/// What somebody typed, taken apart. Lower ranks are better, and `nil` is no match.
private struct SearchQuery {
    let words: [String]
    /// The words without those that name a season or an episode.
    private var nameWords: [String] = []
    private var season: Int?
    private var episode: Int?

    init(_ text: String) {
        words = Self.words(text)
        var rest = words[...]
        while let word = rest.popFirst() {
            if let match = word.wholeMatch(of: /s(\d{1,3})(?:e(\d{1,4}))?/) {
                season = Int(match.1)
                if let number = match.2 { episode = Int(number) }
            } else if let match = word.wholeMatch(of: /(\d{1,3})x(\d{1,4})/) {
                (season, episode) = (Int(match.1), Int(match.2))
            } else if let match = word.wholeMatch(of: /e(?:p)?(\d{1,4})/) {
                episode = Int(match.1)
            } else if word == "season", let number = rest.first.flatMap(Int.init) {
                season = number
                rest.removeFirst()
            } else if ["episode", "ep"].contains(word), let number = rest.first.flatMap(Int.init) {
                episode = number
                rest.removeFirst()
            } else {
                nameWords.append(word)
            }
        }
    }

    func rank(_ names: [String]) -> Int? {
        names.compactMap { name -> Int? in
            let name = Self.words(name)
            if name == words { return 0 }
            guard let isExact = Self.match(words, name) else { return nil }
            guard isExact else { return 3 }
            return name.first?.hasPrefix(words[0]) == true ? 1 : 2
        }.min()
    }

    func rank(
        episode number: Int, ofSeason seasonNumber: Int, titles: [String], showNames: [String], isOpen: Bool
    ) -> Int? {
        if let rank = rank(titles) { return rank }
        if season != nil || episode != nil {
            guard season ?? seasonNumber == seasonNumber, episode ?? number == number else { return nil }
            // "Season 2" by itself would list half the library.
            if nameWords.isEmpty { return isOpen ? 0 : nil }
            return Self.best(nameWords, in: titles + showNames)
        }
        if isOpen, words.count == 1, Int(words[0]) == number { return 1 }
        // "Crossing heart" names both the show and the episode.
        guard words.count > 1 else { return nil }
        let title = titles.flatMap(Self.words), show = showNames.flatMap(Self.words)
        guard Self.match(words, title + show) == true, words.contains(where: { Self.match([$0], title) == true }),
            words.contains(where: { Self.match([$0], show) == true && Self.match([$0], title) != true })
        else { return nil }
        return 2
    }

    private static func best(_ words: [String], in names: [String]) -> Int? {
        names.compactMap { match(words, Self.words($0)).map { $0 ? 1 : 3 } }.min()
    }

    /// Whether every word begins one of the name's. `true` if letter for letter, `false` if nearly.
    private static func match(_ words: [String], _ name: [String]) -> Bool? {
        var isExact = true
        for word in words where !name.contains(where: { $0.hasPrefix(word) }) {
            guard word.count >= 4, name.contains(where: { nearlyBegins($0, with: word) }) else { return nil }
            isExact = false
        }
        return isExact
    }

    /// Allows one letter to be wrong, missing, extra or swapped with the next. The first must be right.
    private static func nearlyBegins(_ name: String, with word: String) -> Bool {
        let (name, word) = (Array(name), Array(word))
        guard name.first == word.first, !word.contains(where: \.isNumber) else { return false }
        guard let place = word.indices.first(where: { $0 >= name.count || name[$0] != word[$0] }) else { return true }
        let left = word[place...]
        func begins(_ rest: ArraySlice<Character>, at start: Int) -> Bool {
            start <= name.count && name[start...].starts(with: rest)
        }
        return begins(left.dropFirst(), at: place + 1) || begins(left, at: place + 1) || begins(left.dropFirst(), at: place)
            || (left.count > 1 && place + 1 < name.count && name[place] == word[place + 1]
                && name[place + 1] == word[place] && begins(left.dropFirst(2), at: place + 2))
    }

    private static func words(_ text: String) -> [String] {
        GroupingKey.make(text).split(separator: " ").map(String.init)
    }
}
