import Foundation
import GRDB
import Testing

@testable import CouchlightCore

@Test(arguments: [
    (0, nil), (30, nil), (31, 28), (500, 497), (899, 896), (900, nil), (1000, nil),
] as [(Double, Double?)])
func resumes(position: Double, start: Double?) {
    let state = WatchState(position: position, duration: 1000, isWatched: false, lastPlayed: .now)
    #expect(state.resumePosition == start)
}

/// A library made without any scanning, where each file's fingerprint is its name.
private struct Fixture {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let database: LibraryDatabase
    let history: WatchHistory

    init(_ paths: [String]) throws {
        database = try LibraryDatabase(at: url.appending(path: "library.sqlite"))
        history = WatchHistory(database: database)
        try database.writer.write { db in
            var folder = LibraryFolder(
                volumeID: "v", volumePath: "p", lastPath: url.path, isAvailable: true)
            try folder.insert(db)
            for path in paths {
                var file = MediaFile(folderID: folder.id!, path: path, size: 1, modified: 1)
                file.fingerprint = path
                try file.insert(db)
            }
            try LibrarySync.run(db)
        }
    }

    func outline() throws -> LibraryOutline {
        history.waitForSaves()
        return try database.writer.read { try LibraryOutline($0) }
    }

    func play(_ path: String, to position: Double, at time: Double) {
        history.save(
            fingerprint: path, position: position, duration: 1000,
            at: Date(timeIntervalSince1970: time))
    }

    func upNext() throws -> [String] {
        try outline().continueWatching.map {
            switch $0 {
            case .episode(let next): "\(next.show.show.title) \(next.label)"
            case .movie(let movie): movie.movie.title
            }
        }
    }
}

private let episodes = [
    "Show.S00E01.mkv", "Show.S01E01.mkv", "Show.S01E02.mkv", "Show.S02E01.mkv", "Film.mkv",
]

@Test func continuesWatching() throws {
    let f = try Fixture(episodes)
    #expect(try f.upNext() == [])
    f.play("Show.S01E01.mkv", to: 400, at: 1)
    f.play("Film.mkv", to: 400, at: 2)
    #expect(try f.upNext() == ["Film", "Show S1 E1"])
    // Finished, so the next one is offered.
    f.play("Show.S01E01.mkv", to: 950, at: 3)
    #expect(try f.upNext() == ["Show S1 E2", "Film"])
    // Opening an episode for a moment changes nothing.
    f.play("Show.S02E01.mkv", to: 5, at: 4)
    #expect(try f.upNext() == ["Show S1 E2", "Film"])
    // Across the end of a season, and never to a special.
    f.play("Show.S01E02.mkv", to: 1000, at: 5)
    #expect(try f.upNext() == ["Show S2 E1", "Film"])
    f.play("Show.S02E01.mkv", to: 1000, at: 6)
    f.play("Film.mkv", to: 1000, at: 7)
    #expect(try f.upNext() == [])
    let outline = try f.outline()
    #expect(outline.shows[0].isWatched)
    #expect(outline.mainEpisode(of: outline.shows[0])?.label == "S1 E1")
    // Watching it again.
    f.play("Show.S01E01.mkv", to: 300, at: 8)
    #expect(try f.upNext() == ["Show S1 E1"])
    #expect(try f.outline().shows[0].isWatched)
}

@Test func skipsWhatWasAlreadyWatched() throws {
    let f = try Fixture(["Show.S01E01.mkv", "Show.S01E02.mkv", "Show.S01E03.mkv"])
    f.play("Show.S01E02.mkv", to: 1000, at: 1)
    f.play("Show.S01E01.mkv", to: 1000, at: 2)
    #expect(try f.upNext() == ["Show S1 E3"])
}

@Test func findsTheNextEpisode() throws {
    let f = try Fixture(["Show.S00E01.mkv", "Show.S01E01E02.mkv", "Show.S01E03.mkv", "Show.S02E01.mkv", "Film.mkv"])
    let outline = try f.outline()
    func next(_ name: String) throws -> String? {
        let file = try #require(outline.file(at: f.url.appending(path: name)))
        return outline.episode(after: file)?.label
    }
    #expect(try next("Show.S01E01E02.mkv") == "S1 E3")
    #expect(try next("Show.S01E03.mkv") == "S2 E1")
    #expect(try next("Show.S02E01.mkv") == nil)
    #expect(try next("Show.S00E01.mkv") == nil)
    #expect(try next("Film.mkv") == nil)
}

@Test func marksByHand() throws {
    let f = try Fixture(episodes)
    f.history.mark([("Show.S01E01.mkv", 1000), ("Show.S01E02.mkv", 1000)], watched: true)
    #expect(try f.upNext() == ["Show S2 E1"])
    f.history.mark([("Show.S01E02.mkv", 1000)], watched: false)
    #expect(try f.upNext() == ["Show S1 E2"])
    f.history.mark([("Show.S01E01.mkv", 1000)], watched: false)
    #expect(try f.upNext() == [])
}

@Test func versionsShareTheirProgress() throws {
    let f = try Fixture(["Film.720p.mkv"])
    // A real file, whose fingerprint is not known yet.
    let better = f.url.appending(path: "Film.2160p.mkv")
    try Data("contents".utf8).write(to: better)
    try f.database.writer.write { db in
        let folder = try LibraryFolder.fetchOne(db)
        var file = MediaFile(folderID: folder!.id!, path: "Film.2160p.mkv", size: 8, modified: 1)
        try file.insert(db)
        try LibrarySync.run(db)
    }
    f.play("Film.720p.mkv", to: 400, at: 1)
    let session = try #require(try f.history.session(for: better))
    #expect(session.resumePosition == 397)
    #expect(session.preference == nil)
    // Looking it up also filled in the fingerprint.
    f.history.save(fingerprint: session.fingerprint, position: 500, duration: 1000)
    let movie = try #require(try f.outline().movies.first)
    #expect(movie.files.count == 2 && movie.state?.position == 500)
}

@Test func remembersLanguagesForTheShow() throws {
    let f = try Fixture(["Show.S01E01.mkv"])
    for name in ["Show.S01E02.mkv", "Show.S01E03.mkv"] {
        try Data(name.utf8).write(to: f.url.appending(path: name))
        try f.database.writer.write { db in
            let folder = try LibraryFolder.fetchOne(db)
            var file = MediaFile(folderID: folder!.id!, path: name, size: 8, modified: 1)
            try file.insert(db)
            try LibrarySync.run(db)
        }
    }
    let first = try f.history.session(for: f.url.appending(path: "Show.S01E02.mkv"))
    var preference = try #require(first?.preference)
    #expect(preference == ShowPreference(groupingKey: "show"))
    preference.audioLanguage = "ja"
    preference.subtitlesOff = true
    f.history.save(preference)
    let second = try f.history.session(for: f.url.appending(path: "Show.S01E03.mkv"))
    #expect(second?.preference == preference)
}

@Test func worksForFilesOutsideTheLibrary() throws {
    let f = try Fixture([])
    let url = f.url.appending(path: "Loose.mkv")
    try Data("loose".utf8).write(to: url)
    let session = try #require(try f.history.session(for: url))
    #expect(session.resumePosition == nil && session.preference == nil)
    f.history.save(fingerprint: session.fingerprint, position: 100, duration: 1000)
    // Found again under another name.
    let renamed = f.url.appending(path: "Renamed.mkv")
    try FileManager.default.moveItem(at: url, to: renamed)
    #expect(try f.history.session(for: renamed)?.resumePosition == 97)
}

@Test func remembersSubtitleTiming() throws {
    let fixture = try Fixture([
        "Lanterns/Lanterns.S01E01.mkv", "Lanterns/Lanterns.S01E02.mkv", "Lanterns/Lanterns.S02E01.mkv",
    ])
    func session(_ name: String, season: Int) -> WatchHistory.Session {
        WatchHistory.Session(
            fingerprint: name, resumePosition: nil, preference: ShowPreference(groupingKey: "lanterns"),
            season: season)
    }
    let first = session("one", season: 1), second = session("two", season: 1), other = session("three", season: 2)
    let history = fixture.history
    var own = history.adjustment(for: first, subtitleKey: "a", isEmbedded: false)
    #expect(own.timing.isUnchanged)
    own.timing = SubtitleTiming(delay: 1.5, speed: 1.1)
    own.encoding = .greek
    history.save(own)
    #expect(history.adjustment(for: first, subtitleKey: "a", isEmbedded: false) == own)
    #expect(history.adjustment(for: first, subtitleKey: "b", isEmbedded: false).timing.isUnchanged)

    history.useForSeason(own.timing, of: first, isEmbedded: false)
    var shared = history.adjustment(for: second, subtitleKey: "z", isEmbedded: false)
    #expect(shared.timing == own.timing && shared.encoding == nil)
    #expect(history.adjustment(for: second, subtitleKey: "z", isEmbedded: true).timing.isUnchanged)
    #expect(history.adjustment(for: other, subtitleKey: "z", isEmbedded: false).timing.isUnchanged)
    // Going back to zero for one episode is a choice too.
    shared.timing = SubtitleTiming()
    history.save(shared)
    #expect(history.adjustment(for: second, subtitleKey: "z", isEmbedded: false).timing.isUnchanged)
}
