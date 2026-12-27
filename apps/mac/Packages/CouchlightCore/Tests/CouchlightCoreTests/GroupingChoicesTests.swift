import Foundation
import GRDB
import Testing

@testable import CouchlightCore

private final class Fixture {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let database: LibraryDatabase
    let library: Library
    var root: URL { base.appending(path: "Videos") }

    init(_ paths: [String]) async throws {
        try FileManager.default.createDirectory(at: base.appending(path: "Videos"), withIntermediateDirectories: true)
        let base = base
        database = try LibraryDatabase(at: base.appending(path: "library.sqlite"))
        library = Library(
            database: database,
            locator: VolumeLocator(
                identify: { url in
                    FileManager.default.fileExists(atPath: url.path)
                        ? .init(volumeID: "drive", path: String(url.path.dropFirst(base.path.count + 1))) : nil
                }, mounted: { [base] }), settleTime: .zero,
            probe: { _ in MediaDetails(duration: 60, width: 1920, height: 1080, dynamicRange: .standard) })
        for path in paths { try write(path) }
        try await library.addFolder(root)
        try await scan()
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    func write(_ path: String) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(path.utf8).write(to: url)
    }

    func scan() async throws { _ = try await library.scan() }
    var outline: LibraryOutline { get throws { try database.writer.read { try LibraryOutline($0) } } }

    /// Such as "Lanterns: 1, 2".
    var shows: [String] {
        get throws {
            try outline.shows.map { show in
                "\(show.show.title): " + show.seasons.map { "\($0.season.number)" }.joined(separator: ", ")
            }
        }
    }

    func show(_ title: String) throws -> LibraryOutline.Show { try #require(try outline.shows.first { $0.show.title == title }) }
    func key(_ title: String) throws -> TitleKey { TitleKey(try show(title).show) }
}

@Test func mergesShowsByHandAndTakesThemApart() async throws {
    let fixture = try await Fixture([
        "Tv Series/Season 1/Tv.Series.S01E01.mkv", "TvSeries/Season 2/TvSeries.S02E01.mkv", "Other.S01E01.mkv",
    ])
    #expect(try fixture.shows == ["Other: 1", "Tv Series: 1", "TvSeries: 2"])
    let candidates = try fixture.outline.mergeCandidates(for: fixture.show("Tv Series"))
    #expect(candidates.likely.map(\.show.title) == ["TvSeries"])
    #expect(candidates.others.map(\.show.title) == ["Other"])

    let second = try fixture.key("TvSeries")
    try await fixture.library.merge(second, into: fixture.key("Tv Series"))
    #expect(try fixture.shows == ["Other: 1", "Tv Series: 1, 2"])
    #expect(try fixture.show("Tv Series").parts.map(\.title) == ["Tv Series", "TvSeries"])

    // It holds for new files, and after everything is scanned again.
    try fixture.write("TvSeries/Season 3/TvSeries.S03E01.mkv")
    try await fixture.scan()
    #expect(try fixture.shows == ["Other: 1", "Tv Series: 1, 2, 3"])

    // Joining the whole to another show takes every part along.
    try await fixture.library.merge(fixture.key("Tv Series"), into: fixture.key("Other"))
    #expect(try fixture.shows == ["Other: 1, 2, 3"])

    try await fixture.library.separate(second)
    #expect(try fixture.shows == ["Other: 1", "TvSeries: 2, 3"])
    #expect(try fixture.show("TvSeries").parts.isEmpty)
}

@Test func mergingBackAndForthDoesNotLoseAnything() async throws {
    let fixture = try await Fixture(["A.Show.S01E01.mkv", "B.Show.S02E01.mkv"])
    let (a, b) = (try fixture.key("A Show"), try fixture.key("B Show"))
    try await fixture.library.merge(a, into: b)
    #expect(try fixture.shows == ["B Show: 1, 2"])
    try await fixture.library.merge(b, into: a)
    #expect(try fixture.shows == ["A Show: 1, 2"])
}

@Test func aSeparatedShowIsNotMergedByItself() async throws {
    let fixture = try await Fixture(["Tv Series/Tv.Series.S01E01.mkv", "TvSeries/TvSeries.S02E01.mkv"])
    try await fixture.database.writer.write { db in
        for key in ["tv series", "tvseries"] {
            var match = TitleMatch(kind: .show, groupingKey: key, year: nil, source: .auto)
            (match.titleID, match.isConfident) = (MetadataID(.tvmaze, 7), true)
            try match.insert(db)
        }
        try LibrarySync.run(db)
    }
    #expect(try fixture.shows == ["Tv Series: 1, 2"])
    let part = try #require(try fixture.show("Tv Series").parts.last)
    try await fixture.library.separate(part.key)
    #expect(try fixture.shows == ["Tv Series: 1", "TvSeries: 2"])
    try await fixture.scan()
    #expect(try fixture.shows == ["Tv Series: 1", "TvSeries: 2"])
}

@Test func splitsAShowAndPutsItBack() async throws {
    let fixture = try await Fixture([
        "Signal House/Old/Signal.House.S01E01.mkv", "Signal House/Old/Signal.House.S01E02.mkv",
        "Signal House/New/Signal.House.S02E01.mkv",
    ])
    #expect(try fixture.shows == ["Signal House: 1, 2"])
    let show = try fixture.show("Signal House")
    let files = show.seasons[1].episodes.flatMap(\.files).compactMap(\.id)
    await #expect(throws: Library.GroupingError.sameName) {
        try await fixture.library.split(files: files, from: TitleKey(show.show), to: " signal house ")
    }
    try await fixture.library.split(files: files, from: TitleKey(show.show), to: "Signal House Returns")
    #expect(try fixture.shows == ["Signal House: 1", "Signal House Returns: 2"])

    // A new episode goes with the others in its folder, and a renamed file stays where it was put.
    try fixture.write("Signal House/New/Signal.House.S02E02.mkv")
    try fixture.write("Signal House/Old/Signal.House.S01E03.mkv")
    try FileManager.default.moveItem(
        at: fixture.root.appending(path: "Signal House/New/Signal.House.S02E01.mkv"),
        to: fixture.root.appending(path: "Signal House/New/Signal House 2x01.mkv"))
    try await fixture.scan()
    #expect(try fixture.shows == ["Signal House: 1", "Signal House Returns: 2"])
    #expect(try fixture.show("Signal House Returns").seasons[0].episodes.count == 2)
    #expect(try fixture.show("Signal House").seasons[0].episodes.count == 3)

    // Still so once the new file can be recognised, and after the folder is renamed.
    let returns = try fixture.show("Signal House Returns").files.compactMap(\.id)
    #expect(try await fixture.library.fingerprints(ofFiles: returns).count == 2)
    try fixture.write("Other.S01E01.mkv")
    try await fixture.scan()
    #expect(try fixture.shows == ["Other: 1", "Signal House: 1", "Signal House Returns: 2"])
    try FileManager.default.moveItem(
        at: fixture.root.appending(path: "Signal House/New"), to: fixture.root.appending(path: "Signal House/Newer"))
    try await fixture.scan()
    #expect(try fixture.shows == ["Other: 1", "Signal House: 1", "Signal House Returns: 2"])

    let moved = try fixture.show("Signal House Returns").movedFiles.compactMap(\.id)
    #expect(moved.count == 2)
    try await fixture.library.undoSplit(files: moved)
    #expect(try fixture.shows == ["Other: 1", "Signal House: 1, 2"])
}

@Test func searchesTheLibrary() async throws {
    let fixture = try await Fixture([
        "Short Crossing/Short.Crossing.S01E01.The.Heart.mkv", "Heart of Stone (2001).mkv", "Café Noir (1999).mkv",
        "The Short Night (2010).mkv",
    ])
    let outline = try fixture.outline
    func names(_ text: String, inShow: String? = nil, elsewhere: Bool = true) -> [String] {
        let found = outline.search(text, inShow: inShow)
        return (elsewhere ? found.elsewhere : found.inShow).map { find in
            switch find {
            case .title(let title): title.name
            case .episode(let show, _, let episode): "\(show.name) \(episode.episode.number)"
            }
        }
    }
    #expect(names("short") == ["Short Crossing", "The Short Night"])
    #expect(names("sh cr") == ["Short Crossing"])
    #expect(names("CAFE") == ["Café Noir"])
    #expect(names("heart") == ["Heart of Stone", "Short Crossing 1"])
    #expect(names("art").isEmpty)
    #expect(names("  ").isEmpty)
    // A wrong, missing, extra or swapped letter.
    for typo in ["shart", "shrt", "shoort", "shotr"] { #expect(names(typo) == ["Short Crossing", "The Short Night"]) }
    #expect(names("zhort").isEmpty)
    #expect(names("shurd").isEmpty)
    #expect(names("crossing heart") == ["Short Crossing 1"])
    #expect(names("short s01e01") == ["Short Crossing 1"])
    #expect(names("short s02").isEmpty)
}

@Test func searchesTheOpenShowFirst() async throws {
    let fixture = try await Fixture([
        "Signal House/Signal.House.S01E01.Night.Ferry.mkv", "Signal House/Signal.House.S01E02.Salt.mkv",
        "Signal House/Signal.House.S02E01.Fog.mkv", "Signal House/Signal.House.S02E02.Night.Bell.mkv",
        "Other/Other.Show.S01E02.Night.Train.mkv", "Night Signal (2004).mkv",
    ])
    let outline = try fixture.outline
    let show = try #require(outline.shows.first { $0.name == "Signal House" })
    func names(_ finds: [LibraryFind]) -> [String] {
        finds.map { find in
            switch find {
            case .title(let title): title.name
            case .episode(let show, let season, let episode):
                "\(show.name) \(season.season.number)x\(episode.episode.number)"
            }
        }
    }
    let night = outline.search("night", inShow: show.id)
    #expect(names(night.inShow) == ["Signal House 1x1", "Signal House 2x2"])
    #expect(names(night.elsewhere) == ["Night Signal", "Other Show 1x2"])
    #expect(night.all == night.inShow + night.elsewhere)
    #expect(names(outline.search("signal", inShow: show.id).inShow) == ["Signal House"])
    // Numbers mean this show's episodes, and do not list everybody else's.
    for text in ["season 2", "s02"] {
        let found = outline.search(text, inShow: show.id)
        #expect(names(found.inShow) == ["Signal House 2x1", "Signal House 2x2"])
        #expect(found.elsewhere.isEmpty)
    }
    #expect(names(outline.search("s2e1", inShow: show.id).all) == ["Signal House 2x1"])
    #expect(names(outline.search("2x01", inShow: show.id).all) == ["Signal House 2x1"])
    #expect(names(outline.search("2", inShow: show.id).all) == ["Signal House 1x2", "Signal House 2x2"])
    #expect(outline.search("2").all.isEmpty)
}
