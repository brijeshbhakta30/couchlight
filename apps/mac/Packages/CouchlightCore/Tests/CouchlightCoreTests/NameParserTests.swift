import CouchlightCore
import Testing

private struct Case: CustomTestStringConvertible, Sendable {
    let path: String
    let title: String
    var year: Int?
    var season: Int?
    var episodes: [Int] = []
    var testDescription: String { path }

    init(_ path: String, _ title: String, _ year: Int? = nil, s season: Int? = nil, e: [Int] = []) {
        (self.path, self.title, self.year, self.season, episodes) = (path, title, year, season, e)
    }

    func check() {
        let name = NameParser.parse(path)
        #expect(name.title == title)
        #expect(name.year == year)
        #expect(name.season == season)
        #expect(name.episodes == episodes)
        #expect(name.isMovie == (season == nil))
    }
}

/// The table in section 4.3 of the plan.
@Test(arguments: [
    Case("TvSeries.S01.E01.mkv", "TvSeries", s: 1, e: [1]),
    Case("TvSeries.S01E03.1080p.WEB-DL.x265.mkv", "TvSeries", s: 1, e: [3]),
    Case("tv_series_s1e4.mp4", "tv series", s: 1, e: [4]),
    Case("TvSeries - 1x05 - Title.mkv", "TvSeries", s: 1, e: [5]),
    Case("TvSeries Season 1 Episode 6.mp4", "TvSeries", s: 1, e: [6]),
    Case("TvSeries.S01E07E08.mkv", "TvSeries", s: 1, e: [7, 8]),
    Case("TvSeries.S01E07-E08.mkv", "TvSeries", s: 1, e: [7, 8]),
    Case("TvSeries.2019.S02E01.mkv", "TvSeries", 2019, s: 2, e: [1]),
    Case("1923.S01E01.mkv", "1923", s: 1, e: [1]),
    Case("[Group] TvSeries S01E09.mkv", "TvSeries", s: 1, e: [9]),
    Case("TvSeries.S00E01.Special.mkv", "TvSeries", s: 0, e: [1]),
    Case("TvSeries/Season 1/03 - The Title.mkv", "TvSeries", s: 1, e: [3]),
    Case("Movie.2020.1920x1080.mkv", "Movie", 2020),
])
private func planTable(_ item: Case) { item.check() }

@Test(arguments: [
    ("TvSeries.S01", nil, 1), ("TvSeries.S02.1080p.BluRay", nil, 2), ("TvSeries Season 2", nil, 2),
    ("TvSeries - Series 3", nil, 3), ("TvSeries (2019) S01", 2019, 1),
] as [(String, Int?, Int)])
func planFolders(folder: String, year: Int?, season: Int) {
    // The file says nothing about the show, so everything comes from the folder.
    let name = NameParser.parse(folder + "/04.mkv")
    #expect(name.title == "TvSeries")
    #expect(name.year == year)
    #expect(name.season == season)
    #expect(name.episodes == [4])
}

@Test(arguments: [
    // The title comes from the nearest folder that has one.
    Case("Shows/TvSeries/Season 1/S01E02.mkv", "TvSeries", s: 1, e: [2]),
    Case("TvSeries/Season 1/Disc 2/E04.mkv", "TvSeries", s: 1, e: [4]),
    Case("TvSeries/Specials/01 - Extra.mkv", "TvSeries", s: 0, e: [1]),
    Case("TvSeries (2019)/S01E02.mkv", "TvSeries", 2019, s: 1, e: [2]),
    // The filename wins a disagreement.
    Case("TvSeries/Season 2/TvSeries.S01E02.mkv", "TvSeries", s: 1, e: [2]),
    Case("Other Name S02/TvSeries.S01E02.mkv", "TvSeries", s: 1, e: [2]),
    // A year on the folder counts only if the folder is for the same show.
    Case("TvSeries (2019)/Season 1/TvSeries.S01E02.mkv", "TvSeries", 2019, s: 1, e: [2]),
    Case("Downloads (2019)/TvSeries.S01E02.mkv", "TvSeries", s: 1, e: [2]),
    // Inside a season folder but not numbered.
    Case("TvSeries/Season 1/Behind the Scenes.mkv", "TvSeries", s: 1),
    // Without a season folder, a leading number is part of a title.
    Case("Films/12 Monkeys.mkv", "12 Monkeys"),
    Case("TvSeries.S01E07-E10.mkv", "TvSeries", s: 1, e: [7, 8, 9, 10]),
    Case("1923.2022.S01E01.mkv", "1923", 2022, s: 1, e: [1]),
    Case("TvSeries (US) - S01E01.mkv", "TvSeries (US)", s: 1, e: [1]),
    Case("S01E01.mkv", "S01E01", s: 1, e: [1]),
])
private func foldersAndEpisodes(_ item: Case) { item.check() }

@Test(arguments: [
    Case("Movie.mkv", "Movie"),
    Case("Movie (2020).mkv", "Movie", 2020),
    Case("Movie.1080p.BluRay.x264-GROUP.mkv", "Movie"),
    Case("Movie.2020.Extended.2160p.mkv", "Movie", 2020),
    Case("1917.mkv", "1917"),
    Case("1917.2019.1080p.mkv", "1917", 2019),
    Case("2001.A.Space.Odyssey.1968.mkv", "2001 A Space Odyssey", 1968),
    // Not a year yet.
    Case("Blade.Runner.2049.mkv", "Blade Runner 2049"),
    Case("Blade.Runner.2049.2017.mkv", "Blade Runner 2049", 2017),
    Case("Movie (2020)/Movie.mkv", "Movie", 2020),
    Case("Movie.1998.DVDRip.avi", "Movie", 1998),
])
private func movies(_ item: Case) { item.check() }

/// Common names the plan's patterns alone would miss.
@Test(arguments: [
    Case("TvSeries.S01E01-02.mkv", "TvSeries", s: 1, e: [1, 2]),
    Case("TvSeries.S01E01-02-03.mkv", "TvSeries", s: 1, e: [1, 2, 3]),
    // Not the next episode, so not a range.
    Case("TvSeries.S01E01-24.mkv", "TvSeries", s: 1, e: [1]),
    Case("TvSeries.S01E10-1080p.mkv", "TvSeries", s: 1, e: [10]),
    Case("TvSeries/TvSeries Season 1/TvSeries - 04.mkv", "TvSeries", s: 1, e: [4]),
    Case("TvSeries/Season 1/TvSeries 04 - Title.mkv", "TvSeries", s: 1, e: [4]),
    Case("TvSeries/Season 1/TvSeries Bloopers.mkv", "TvSeries", s: 1),
    // The season written in front of the episode, but only when it agrees with the folder.
    Case("TvSeries/Season 1/101 - Pilot.mkv", "TvSeries", s: 1, e: [1]),
    Case("TvSeries/Season 2/101 - Title.mkv", "TvSeries", s: 2, e: [101]),
    Case("TvSeries/Season 1/100 - Title.mkv", "TvSeries", s: 1, e: [100]),
    Case("Movie.4K.HDR.mkv", "Movie"),
])
private func commonNames(_ item: Case) { item.check() }

@Test func episodeTitles() {
    #expect(NameParser.parse("TvSeries.S01E01-02.Two.Parts.mkv").episodeTitle == "Two Parts")
    #expect(NameParser.parse("TvSeries - 1x05 - The Title.mkv").episodeTitle == "The Title")
    #expect(NameParser.parse("TvSeries.S01E03.The.Title.1080p.mkv").episodeTitle == "The Title")
    #expect(NameParser.parse("TvSeries.S01E03.1080p.WEB-DL.mkv").episodeTitle == nil)
    #expect(NameParser.parse("TvSeries/Season 1/03 - The Title.mkv").episodeTitle == "The Title")
}
