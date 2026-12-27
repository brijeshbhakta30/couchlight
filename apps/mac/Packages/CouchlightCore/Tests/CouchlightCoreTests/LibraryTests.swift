import Foundation
import GRDB
import Testing

@testable import CouchlightCore

/// A library with a pretend drive that can be unplugged and plugged in somewhere else.
private final class Fixture: @unchecked Sendable {
    let base = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let database: LibraryDatabase
    let library: Library
    private let drive: Drive

    final class Drive: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: URL?
        var mount: URL? {
            get { lock.withLock { stored } }
            set { lock.withLock { stored = newValue } }
        }
    }

    var root: URL { drive.mount!.appending(path: "Videos") }

    init(
        settleTime: Duration = .zero,
        probe: @escaping @Sendable (URL) throws -> MediaDetails = { _ in
            MediaDetails(duration: 60, width: 1920, height: 800, dynamicRange: .hdr)
        }
    ) throws {
        let drive = Drive()
        self.drive = drive
        let mount = base.appending(path: "drive")
        try FileManager.default.createDirectory(
            at: mount.appending(path: "Videos"), withIntermediateDirectories: true)
        drive.mount = mount
        database = try LibraryDatabase(at: base.appending(path: "library.sqlite"))
        library = Library(
            database: database,
            locator: VolumeLocator(
                identify: { url in
                    guard let mount = drive.mount, FileManager.default.fileExists(atPath: url.path),
                        url.path == mount.path || url.path.hasPrefix(mount.path + "/")
                    else { return nil }
                    return .init(
                        volumeID: "drive", path: String(url.path.dropFirst(mount.path.count + 1)))
                },
                mounted: { drive.mount.map { [$0] } ?? [] }), settleTime: settleTime, probe: probe)
    }

    deinit { try? FileManager.default.removeItem(at: base) }

    /// Each file gets different contents, unless told otherwise.
    func write(_ path: String, _ contents: String? = nil) throws {
        let url = root.appending(path: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data((contents ?? path).utf8).write(to: url)
    }

    func move(_ from: String, _ to: String) throws {
        try FileManager.default.moveItem(at: root.appending(path: from), to: root.appending(path: to))
    }

    func remove(_ path: String) throws {
        try FileManager.default.removeItem(at: root.appending(path: path))
    }

    func unplug() { drive.mount = nil }

    /// Moves the files too, as when a drive appears at another path.
    func plugIn(at name: String) throws {
        let new = base.appending(path: name)
        if new.path != base.appending(path: "drive").path {
            try FileManager.default.moveItem(at: base.appending(path: "drive"), to: new)
        }
        drive.mount = new
    }

    func scanAll() async throws {
        _ = try await library.scan()
        try await library.readDetails()
    }

    func files() throws -> [MediaFile] {
        try database.writer.read { try MediaFile.order(Column("path")).fetchAll($0) }
    }
    func shows() throws -> [Show] { try database.writer.read { try Show.fetchAll($0) } }
    func movies() throws -> [Movie] { try database.writer.read { try Movie.fetchAll($0) } }
    func count(_ table: String) throws -> Int {
        try database.writer.read { try Int.fetchOne($0, sql: "SELECT count(*) FROM \(table)") ?? 0 }
    }
    func isAvailable() throws -> Bool? {
        try database.writer.read { try LibraryFolder.fetchOne($0)?.isAvailable }
    }
}

@Test func scansAFolder() async throws {
    let f = try Fixture()
    for path in [
        "TvSeries.S01/TvSeries.S01E01.mkv", "TvSeries.S02/TvSeries.S02E01E02.mkv", "Film (2020).mp4",
        "notes.txt", ".hidden.mkv", "._Film.mkv", "Film.mkv.part", "Sample/Film.mkv", "film-sample.mkv",
        "code.ts",
    ] { try f.write(path) }
    try await f.library.addFolder(f.root)
    try await f.scanAll()

    #expect(try f.files().count == 3)
    #expect(try f.shows().map(\.title) == ["TvSeries"])
    #expect(try f.count("season") == 2)
    #expect(try f.count("episode") == 3)
    #expect(try f.count("mediaFileEpisode") == 3)
    #expect(try f.movies().map(\.year) == [2020])
    let film = try #require(try f.files().first)
    #expect(film.quality.badges == ["1080p", "HDR"])
    #expect(film.fingerprint != nil && film.duration == 60)
}

@Test func findsRealTransportStreams() async throws {
    let f = try Fixture()
    var packet = [UInt8](repeating: 0, count: 188)
    packet[0] = 0x47
    try Data(Array(repeating: packet, count: 8).joined()).write(to: f.root.appending(path: "Real.ts"))
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    #expect(try f.files().map(\.path) == ["Real.ts"])
}

@Test func unpluggingLosesNothing() async throws {
    let f = try Fixture()
    try f.write("TvSeries.S01E01.mkv")
    try f.write("Film.mkv")
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let files = try f.files(), shows = try f.shows(), movies = try f.movies()

    f.unplug()
    try await f.scanAll()
    #expect(try f.isAvailable() == false)
    #expect(try f.files() == files)
    #expect(try await f.library.url(ofFile: files[0].id!) == nil)

    // The same drive at a different path.
    try f.plugIn(at: "drive 1")
    try await f.scanAll()
    #expect(try f.isAvailable() == true)
    #expect(try f.files() == files)
    #expect(try f.shows() == shows)
    #expect(try f.movies() == movies)
    #expect(try f.count("libraryFolder") == 1)
    let url = try await f.library.url(ofFile: files[0].id!)
    #expect(url?.path.contains("drive 1") == true)
}

@Test func emptyDriveKeepsRecords() async throws {
    let f = try Fixture()
    try f.write("Film.mkv")
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    try f.remove("Film.mkv")
    try await f.scanAll()
    #expect(try f.isAvailable() == false)
    #expect(try f.files().count == 1)
}

@Test func unreadableSubfolderKeepsRecords() async throws {
    let f = try Fixture()
    try f.write("A/Film.mkv")
    try f.write("Other.mkv")
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let path = f.root.appending(path: "A").path
    try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
    defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: path) }
    try await f.scanAll()
    #expect(try f.files().count == 2)
}

@Test func renamesKeepTheFileAndHistory() async throws {
    let f = try Fixture()
    try f.write("Film.mkv", "contents")
    try f.write("Other.mkv")
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let old = try f.files()[0]
    let record = PlaybackRecord(
        fingerprint: old.fingerprint!, position: 30, duration: 60, isWatched: false,
        lastPlayed: Date(timeIntervalSince1970: 1000))
    try await f.database.writer.write { try record.insert($0) }

    try f.move("Film.mkv", "A Better Name (2020).mkv")
    try await f.scanAll()
    let new = try f.files()[0]
    #expect(new.path == "A Better Name (2020).mkv")
    #expect(new.id == old.id && new.fingerprint == old.fingerprint)
    #expect(try f.files().count == 2)

    // Even removing the file and the folder leaves the history.
    try f.remove("A Better Name (2020).mkv")
    try await f.scanAll()
    #expect(try f.files().count == 1)
    #expect(try f.movies().map(\.title) == ["Other"])
    let folder = try await f.library.availableFolders().keys.first!
    try await f.library.removeFolder(folder)
    #expect(try f.files().isEmpty)
    #expect(try f.movies().isEmpty)
    #expect(try await f.database.writer.read { try PlaybackRecord.fetchAll($0) } == [record])
}

@Test func changedFilesAreReadAgain() async throws {
    let f = try Fixture()
    try f.write("Film.mkv", "one")
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let old = try f.files()[0]
    try f.write("Film.mkv", "another")
    try await f.scanAll()
    let new = try f.files()[0]
    #expect(new.id == old.id && new.fingerprint != old.fingerprint && new.hasDetails)
}

@Test func rescanChangesNothing() async throws {
    let f = try Fixture()
    for n in 1...20 { try f.write("TvSeries.S01E\(n + 10).mkv") }
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let before = try f.files()
    let changes = try await f.database.writer.write { $0.totalChangesCount }
    try await f.scanAll()
    #expect(try f.files() == before)
    // Only the folder's own "last scanned" row.
    #expect(try await f.database.writer.write { $0.totalChangesCount } == changes + 1)
}

@Test func waitsForCopiesToFinish() async throws {
    let f = try Fixture(settleTime: .milliseconds(300))
    try f.write("Done.mkv")
    try f.write("Copying.mkv")
    try await f.library.addFolder(f.root)
    let copy = Task {
        for n in 0..<20 {
            try f.write("Copying.mkv", String(repeating: "x", count: n + 1))
            try await Task.sleep(for: .milliseconds(50))
        }
    }
    let unsettled = try await f.library.scan()
    #expect(unsettled.count == 1)
    #expect(try f.files().map(\.path) == ["Done.mkv"])
    try await copy.value
    #expect(try await f.library.scan().isEmpty)
    #expect(try f.files().count == 2)
}

@Test func brokenFilesAreNotReadForever() async throws {
    struct Broken: Error {}
    let f = try Fixture(probe: { _ in throw Broken() })
    try f.write("Film.720p.mkv")
    try await f.library.addFolder(f.root)
    for _ in 1...4 { try await f.scanAll() }
    let file = try f.files()[0]
    #expect(file.detailAttempts == 2 && !file.hasDetails)
    // The name is all there is to go on.
    #expect(file.quality.badges == ["720p"])
}

@Test func overlappingFoldersDoNotDuplicate() async throws {
    let f = try Fixture()
    try f.write("Shows/TvSeries.S01E01.mkv")
    try f.write("Film.mkv")
    let inner = f.root.appending(path: "Shows")
    try await f.library.addFolder(inner)
    try await f.scanAll()
    let id = try f.files()[0].id
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    #expect(try f.files().map(\.path) == ["Film.mkv", "Shows/TvSeries.S01E01.mkv"])
    #expect(try f.files()[1].id == id)
    #expect(try f.count("libraryFolder") == 1)
    await #expect(throws: Library.FolderError.alreadyAdded("Videos")) {
        try await f.library.addFolder(inner)
    }
}

@Test func aYearFoundLaterKeepsTheShow() async throws {
    let f = try Fixture()
    try f.write("TvSeries.S01E01.mkv")
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let id = try f.shows()[0].id
    try f.write("TvSeries.2019.S01E02.mkv")
    try await f.scanAll()
    #expect(try f.shows().map(\.id) == [id])
    #expect(try f.shows()[0].year == 2019)
}

@Test func playingHoldsBackScanning() async throws {
    let f = try Fixture()
    try f.write("Film.mkv")
    try await f.library.addFolder(f.root)
    await f.library.setPaused(true)
    let scan = Task { try await f.library.scan() }
    try await Task.sleep(for: .milliseconds(200))
    #expect(try f.files().isEmpty)
    await f.library.setPaused(false)
    _ = try await scan.value
    #expect(try f.files().count == 1)
}

@Test func twoThousandFiles() async throws {
    let f = try Fixture()
    for show in 0..<40 {
        for n in 0..<50 {
            try f.write("Show \(show)/Season \(n / 10 + 1)/Show.\(show).S0\(n / 10 + 1)E\(n % 10 + 10).mkv")
        }
    }
    try await f.library.addFolder(f.root)
    let clock = ContinuousClock()
    let first = try await clock.measure { _ = try await f.library.scan() }
    let again = try await clock.measure { _ = try await f.library.scan() }
    print("2,000 files: first scan \(first), rescan \(again)")
    #expect(try f.files().count == 2000)
    #expect(try f.shows().count == 40)
    #expect(try f.count("episode") == 2000)
}

@Test func watcherReportsTheFolder() async throws {
    let f = try Fixture()
    let (changes, continuation) = AsyncStream<Set<Int64>>.makeStream()
    let watcher = FolderWatcher { continuation.yield($0) }
    watcher.watch([7: f.root])
    try await Task.sleep(for: .milliseconds(500))
    try f.write("Film.mkv")
    let timeout = Task {
        try await Task.sleep(for: .seconds(10))
        continuation.finish()
    }
    var iterator = changes.makeAsyncIterator()
    #expect(await iterator.next() == [7])
    timeout.cancel()
}

@Test func outlineListsEverything() async throws {
    let f = try Fixture(probe: { url in
        let isUHD = url.lastPathComponent.contains("2160p")
        return MediaDetails(
            duration: 60, width: isUHD ? 3840 : 1280, height: isUHD ? 2160 : 720,
            dynamicRange: .standard)
    })
    for path in [
        "TvSeries/Season 1/S01E01.mkv", "TvSeries/Season 1/S01E02.mkv", "TvSeries/Season 1/Extra.mkv",
        "Film.720p.mkv", "Film.2160p.mkv",
    ] { try f.write(path) }
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    let outline = try await f.database.writer.read { try LibraryOutline($0) }

    let show = try #require(outline.shows.first)
    #expect(show.quality?.badges == ["720p"])
    #expect(show.seasons[0].episodes.map(\.files.count) == [1, 1])
    #expect(show.seasons[0].unnumbered.map(\.name) == ["Extra.mkv"])
    // The best version comes first.
    #expect(outline.movies[0].files.map(\.quality.badges) == [["4K"], ["720p"]])
    #expect(outline.unreadCount == 0)

    // Every row in the list is a different one.
    var ids = outline.folders.map(\.rowID) + outline.movies.map(\.id) + outline.shows.map(\.id)
    ids += show.seasons.map(\.id) + show.seasons[0].episodes.map(\.id)
    ids += show.seasons[0].unnumbered.map(\.rowID)
    #expect(Set(ids).count == ids.count)
}

@Test func recentAndMissing() async throws {
    let f = try Fixture()
    for path in ["Old.mkv", "TvSeries.S00E05.mkv", "TvSeries.S01E02.mkv", "TvSeries.S01E05.mkv"] {
        try f.write(path)
    }
    let past = Date(timeIntervalSince1970: 1000)
    for file in ["Old.mkv", "TvSeries.S01E02.mkv", "TvSeries.S01E05.mkv", "TvSeries.S00E05.mkv"] {
        try FileManager.default.setAttributes(
            [.modificationDate: past], ofItemAtPath: f.root.appending(path: file).path)
    }
    try await f.library.addFolder(f.root)
    try await f.scanAll()
    #expect(try f.files().allSatisfy { $0.added == 1000 })

    // Added later, though the file itself is just as old.
    try f.write("New.mkv")
    try FileManager.default.setAttributes(
        [.modificationDate: past], ofItemAtPath: f.root.appending(path: "New.mkv").path)
    try await f.scanAll()
    let outline = try await f.database.writer.read { try LibraryOutline($0) }
    #expect(outline.recentlyAdded().first?.name == "New")
    #expect(outline.recentlyAdded(limit: 2).count == 2)

    let show = try #require(outline.shows.first)
    #expect(show.seasons.map(\.name) == ["Specials", "Season 1"])
    #expect(show.seasons.map(\.missingEpisodes) == [[], [1, 3, 4]])
    #expect(show.firstSeason?.season.number == 1)
    #expect(outline.firstEpisode(of: show)?.episode.episode.number == 2)

    f.unplug()
    try await f.scanAll()
    let offline = try await f.database.writer.read { try LibraryOutline($0) }
    #expect(offline.firstEpisode(of: offline.shows[0]) == nil)
}

@Test func upgradesTheFirstDatabase() throws {
    let url = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString + ".sqlite")
    defer { try? FileManager.default.removeItem(at: url) }
    let old = try DatabaseQueue(path: url.path)
    try LibraryDatabase.migrator.migrate(old, upTo: "1 library")
    try old.write { db in
        try db.execute(sql: """
            INSERT INTO libraryFolder VALUES (1, 'v', 'p', '/p', NULL, 1);
            INSERT INTO mediaFile (folderID, path, size, modified, detailAttempts, hasDetails)
            VALUES (1, 'Film.mkv', 5, 1234.5, 0, 0)
            """)
    }
    try old.close()
    let file = try LibraryDatabase(at: url).writer.read { try MediaFile.fetchOne($0) }
    #expect(file?.added == 1234.5)
}
