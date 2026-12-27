import CouchlightCore
import Testing

private func group(_ paths: [String]) -> GroupedLibrary {
    LibraryGrouper.group(paths.map { LibraryFile(id: $0, name: NameParser.parse($0)) })
}

@Test func seasonFoldersMakeOneShow() {
    let library = group([
        "TvSeries.S01/TvSeries.S01E01.mkv", "TvSeries.S01/TvSeries.S01E02.mkv",
        "TvSeries.S02.1080p.BluRay/TvSeries.S02E01.mkv",
    ])
    #expect(library.shows.count == 1)
    #expect(library.shows[0].seasons.map(\.number) == [1, 2])
    #expect(library.shows[0].seasons[0].episodes.map(\.number) == [1, 2])
    #expect(library.movies.isEmpty)
}

@Test func missingYearJoinsTheOnlyYear() {
    let shows = group(["TvSeries.2019.S01E01.mkv", "TvSeries.S01E02.mkv"]).shows
    #expect(shows.count == 1)
    #expect(shows[0].year == 2019)
}

@Test func differentYearsStayApart() {
    #expect(group(["TvSeries.2005.S01E01.mkv", "TvSeries.2019.S01E01.mkv"]).shows.count == 2)
}

@Test func undatedFilesAreNotGuessed() {
    let library = group([
        "TvSeries.2005.S01E01.mkv", "TvSeries.2019.S01E01.mkv", "TvSeries.S01E02.mkv",
    ])
    #expect(library.shows.map(\.year) == [nil, 2005, 2019])
    #expect(library.suggestions.count == 2)
    #expect(library.suggestions.allSatisfy { $0.reason == .missingYear })
}

@Test func similarSpellingIsOnlySuggested() {
    let library = group(["tv_series_s1e1.mkv", "TvSeries.S01E02.mkv", "Other.S01E01.mkv"])
    #expect(library.shows.count == 3)
    #expect(library.suggestions.map(\.reason) == [.similarTitle])
}

@Test func versionsAndDoubleEpisodes() {
    let show = group([
        "TvSeries.S01E01.720p.mkv", "TvSeries.S01E01.2160p.mkv", "TvSeries.S01E02E03.mkv",
    ]).shows[0]
    let episodes = show.seasons[0].episodes
    #expect(episodes.map(\.number) == [1, 2, 3])
    #expect(episodes[0].files.count == 2)
    #expect(episodes[1].files == episodes[2].files)
}

@Test func unnumberedFilesAreKept() {
    let show = group(["TvSeries/Season 1/S01E01.mkv", "TvSeries/Season 1/Bloopers.mkv"]).shows[0]
    #expect(show.seasons[0].unnumbered == ["TvSeries/Season 1/Bloopers.mkv"])
}

@Test func moviesGroupVersionsAndSplitRemakes() {
    let movies = group(["Movie.2020.720p.mkv", "Movie (2020) 2160p.mkv", "Movie.1984.mkv"]).movies
    #expect(movies.map(\.year) == [1984, 2020])
    #expect(movies[1].files.count == 2)
}

@Test func showTitleIsTheCommonSpelling() {
    let shows = group(["TVSERIES.S01E01.mkv", "TvSeries.S01E02.mkv", "TvSeries.S01E03.mkv"]).shows
    #expect(shows.map(\.title) == ["TvSeries"])
}

@Test(arguments: [
    ("Law & Order", "law and order"), ("Pokémon", "Pokemon"), ("Grey's Anatomy", "Greys Anatomy"),
    ("Spider-Man", "spider man"), ("Mr  Robot", "Mr. Robot"), ("Cafe\u{301}", "Caf\u{E9}"),
])
func sameKey(a: String, b: String) { #expect(GroupingKey.make(a) == GroupingKey.make(b)) }

@Test(arguments: [("TvSeries", "tv series"), ("ガ", "カ"), ("!!!", "???"), ("Show", "Show US")])
func differentKey(a: String, b: String) { #expect(GroupingKey.make(a) != GroupingKey.make(b)) }
