import Foundation

/// Works out the show, season and episode, or the movie, from a file's path. Never reads the disk.
public enum NameParser {
    /// - Parameters:
    ///   - path: the file's path inside the library. Start it with the library folder's own name,
    ///     which is the title when someone adds a single show's folder.
    ///   - latestYear: later numbers, as in "Blade Runner 2049", are part of the title.
    public static func parse(_ path: String, latestYear: Int = thisYear + 1) -> ParsedName {
        var folders = path.split(separator: "/").map(String.init)
        let file = folders.popLast() ?? ""
        let stem = withoutGroup((file as NSString).deletingPathExtension)
        let parents = folders.reversed().map { Folder($0, latestYear: latestYear) }
        let folderSeason = parents.lazy.compactMap(\.season).first

        var name: ParsedName
        let marker =
            EpisodeMarker(in: stem, folderSeason: folderSeason)
            ?? folderSeason.flatMap { season in
                // "Title - 04" in a season folder: look again after the title.
                parents.lazy.compactMap { withoutTitle($0.title, stem) }.first
                    .flatMap { EpisodeMarker(in: $0, folderSeason: season) }
            }
        if let marker {
            let (title, year) = splitYear(withoutReleaseTags(marker.before), latestYear)
            name = ParsedName(title: title, year: year, season: marker.season, episodes: marker.episodes)
            name.episodeTitle = episodeTitle(marker.after)
        } else if let folderSeason {
            name = ParsedName(title: "", season: folderSeason)
            name.episodeTitle = episodeTitle(stem)
        } else {
            let (title, year) = movieTitle(stem, latestYear)
            name = ParsedName(title: title, year: year)
        }

        if name.title.isEmpty, let parent = parents.first(where: { !$0.title.isEmpty }) {
            name.title = parent.title
            name.year = name.year ?? parent.year
        }
        if name.title.isEmpty { name.title = clean(stem) }
        if name.title.isEmpty { name.title = file }
        if name.year == nil {
            let key = GroupingKey.make(name.title)
            name.year = parents.first { $0.year != nil && GroupingKey.make($0.title) == key }?.year
        }
        return name
    }

    public static var thisYear: Int { Calendar(identifier: .gregorian).component(.year, from: .now) }

    // MARK: - Titles

    private struct Folder {
        var title = ""
        var year: Int?
        var season: Int?

        private static let seasonPattern = Pattern(
            #"(?<![a-z0-9])(?:S|(?:Season|Series)[\s._-]*)(\d{1,2})(?![a-z0-9])"#)
        /// Folders that sort a show's files, and are never its title.
        private static let inner = Pattern(
            #"^(?:(?:disc|disk|dvd|cd)[\s._-]*\d+|subs?|subtitles)$"#)

        init(_ name: String, latestYear: Int) {
            let name = withoutGroup(name)
            if name.lowercased() == "specials" {
                season = 0
            } else if let match = Self.seasonPattern.first(in: name) {
                season = match[1].flatMap { Int($0) }
                (title, year) = splitYear(withoutReleaseTags(match.before), latestYear)
            } else if Self.inner.first(in: name) == nil {
                (title, year) = movieTitle(name, latestYear)
            }
        }
    }

    private static let group = Pattern(#"^\s*\[[^\]]*\][\s._-]*"#)
    /// Words that are never part of a title, so the title must end before them.
    private static let releaseTag = Pattern(
        #"(?<![a-z0-9])(?:\d{3,4}[pi]|\d{3,4}x\d{3,4}|4k|uhd|hdr(?:10)?|blu-?ray|bd-?rip|br-?rip|dvd-?rip|hd-?rip|web-?rip|web-?dl|hdtv|remux|[xh][ .]?26[45]|hevc|xvid|divx)(?![a-z0-9])"#
    )
    private static let endingYear = Pattern(
        #"^(.*[^\s._(\[-])[\s._(\[-]+((?:19|20)\d{2})[\s._)\]-]*$"#)
    private static let year = Pattern(#"(?<![a-z0-9])(?:19|20)\d{2}(?![a-z0-9])"#)

    private static func withoutGroup(_ text: String) -> String {
        guard let match = group.first(in: text), !match.after.isEmpty else { return text }
        return match.after
    }

    /// The text after a title it starts with, or `nil` if it starts differently.
    private static func withoutTitle(_ title: String, _ text: String) -> String? {
        let words = title.split(separator: " ").map { NSRegularExpression.escapedPattern(for: String($0)) }
        guard !words.isEmpty else { return nil }
        return Pattern("^" + words.joined(separator: #"[\s._-]+"#) + #"[\s._-]+"#).first(in: text)?.after
    }

    private static func withoutReleaseTags(_ text: String) -> String {
        guard let match = releaseTag.first(in: text), !clean(match.before).isEmpty else { return text }
        return match.before
    }

    /// Separates a year at the end, unless the year is the whole title.
    private static func splitYear(_ text: String, _ latestYear: Int) -> (String, Int?) {
        if let match = endingYear.first(in: text), let title = match[1].map(clean), !title.isEmpty,
            let year = match[2].flatMap({ Int($0) }), year <= latestYear
        {
            return (title, year)
        }
        return (clean(text), nil)
    }

    /// A movie's title ends at its year. The last year wins, as in "2001 A Space Odyssey 1968".
    private static func movieTitle(_ text: String, _ latestYear: Int) -> (String, Int?) {
        let text = withoutReleaseTags(text)
        for match in year.all(in: text).reversed() {
            let title = clean(match.before)
            if let year = match[0].flatMap({ Int($0) }), year <= latestYear, !title.isEmpty {
                return (title, year)
            }
        }
        return (clean(text), nil)
    }

    private static func episodeTitle(_ text: String) -> String? {
        let tag = releaseTag.first(in: text)
        let title = clean(tag?.before ?? text)
        return title.isEmpty ? nil : title
    }

    private static func clean(_ text: String) -> String {
        text.replacingOccurrences(of: ".", with: " ").replacingOccurrences(of: "_", with: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
            .trimmingCharacters(in: CharacterSet(charactersIn: " -–—([{"))
    }
}

/// The part of a filename that numbers the episode, such as "S01E02".
struct EpisodeMarker {
    let season: Int
    let episodes: [Int]
    let before: String
    let after: String

    private static let seasonAndEpisode = [
        Pattern(#"(?<![a-z0-9])S(\d{1,2})[\s._-]*E(\d{1,3})(?!\d)((?:[\s._-]*E\d{1,3}(?!\d))*)((?:-\d{2}(?![a-z0-9]))*)"#),
        Pattern(#"(?<![a-z0-9])(\d{1,2})x(\d{2,3})(?![a-z0-9])"#),
        Pattern(
            #"(?<![a-z])(?:Season|Series)[\s._-]*(\d{1,2})[\s._-]*(?:Episode|Ep)[\s._-]*(\d{1,3})(?!\d)"#),
    ]
    private static let episodeOnly = Pattern(
        #"^(?:(?:Episode|Ep|E)[\s._-]*)?(\d{1,3})(?![a-z0-9])"#)
    private static let extraEpisode = Pattern(#"([\s._-]*)E(\d{1,3})"#)

    /// - Parameter folderSeason: lets a bare number count as an episode.
    init?(in text: String, folderSeason: Int?) {
        for pattern in Self.seasonAndEpisode {
            guard let match = pattern.first(in: text), let season = match[1].flatMap({ Int($0) }),
                let episode = match[2].flatMap({ Int($0) })
            else { continue }
            self.season = season
            let listed = Self.episodes(from: episode, extra: match[3] ?? "")
            // "E01-02" has no second E, so accept it only if it counts up by one.
            let bare = (match[4] ?? "").split(separator: "-").compactMap { Int($0) }
            let counted = bare.enumerated().prefix { $1 == listed[listed.count - 1] + $0 + 1 }
            episodes = listed + counted.map(\.element)
            let unused = bare.count == counted.count ? "" : match[4] ?? ""
            (before, after) = (match.before, unused + match.after)
            return
        }
        guard let folderSeason, let match = Self.episodeOnly.first(in: text),
            let episode = match[1].flatMap({ Int($0) })
        else { return nil }
        season = folderSeason
        // "101" in the folder for season 1 is episode 1.
        let isPrefixed = episode / 100 == folderSeason && folderSeason > 0 && episode % 100 > 0
        episodes = [isPrefixed ? episode % 100 : episode]
        (before, after) = (match.before, match.after)
    }

    /// "E07E08" is two episodes, and "E07-E10" is all four.
    private static func episodes(from first: Int, extra: String) -> [Int] {
        var episodes = [first]
        for match in extraEpisode.all(in: extra) {
            guard let next = match[2].flatMap({ Int($0) }), let last = episodes.last, next != last
            else { continue }
            if match[1]?.contains("-") == true, next > last {
                episodes += (last + 1)...next
            } else {
                episodes.append(next)
            }
        }
        return episodes
    }
}
