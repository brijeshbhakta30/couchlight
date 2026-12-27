import Foundation
import GRDB

/// The library's SQLite file. Reads and writes can happen at the same time.
public struct LibraryDatabase: Sendable {
    public let writer: any DatabaseWriter

    /// Opens the database, creating or upgrading it if needed.
    public init(at url: URL) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        writer = try DatabasePool(path: url.path)
        try Self.migrator.migrate(writer)
    }

    /// Never change a migration that has been released. Add another one.
    static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("1 library") { db in
            try db.create(table: "libraryFolder") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("volumeID", .text).notNull()
                t.column("volumePath", .text).notNull()
                t.column("lastPath", .text).notNull()
                t.column("lastScanned", .datetime)
                t.column("isAvailable", .boolean).notNull()
                t.uniqueKey(["volumeID", "volumePath"])
            }
            for table in ["show", "movie"] {
                try db.create(table: table) { t in
                    t.autoIncrementedPrimaryKey("id")
                    t.column("title", .text).notNull()
                    t.column("groupingKey", .text).notNull()
                    t.column("year", .integer)
                }
                // SQLite treats every missing year as different, so give them all the same number.
                try db.execute(
                    sql: "CREATE UNIQUE INDEX \(table)Key ON \(table)(groupingKey, ifnull(year, 0))")
            }
            try db.create(table: "season") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("showID", .integer).notNull().references("show", onDelete: .cascade)
                t.column("number", .integer).notNull()
                t.uniqueKey(["showID", "number"])
            }
            try db.create(table: "episode") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("seasonID", .integer).notNull().references("season", onDelete: .cascade)
                t.column("number", .integer).notNull()
                t.column("title", .text)
                t.uniqueKey(["seasonID", "number"])
            }
            try db.create(table: "mediaFile") { t in
                t.autoIncrementedPrimaryKey("id")
                t.column("folderID", .integer).notNull()
                    .references("libraryFolder", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.column("size", .integer).notNull()
                t.column("modified", .double).notNull()
                t.column("fingerprint", .text).indexed()
                t.column("duration", .double)
                t.column("width", .integer)
                t.column("height", .integer)
                t.column("dynamicRange", .text)
                t.column("detailAttempts", .integer).notNull()
                t.column("hasDetails", .boolean).notNull()
                t.column("movieID", .integer).indexed().references("movie", onDelete: .setNull)
                t.column("seasonID", .integer).indexed().references("season", onDelete: .setNull)
                t.uniqueKey(["folderID", "path"])
            }
            try db.create(table: "mediaFileEpisode") { t in
                t.column("fileID", .integer).notNull().references("mediaFile", onDelete: .cascade)
                t.column("episodeID", .integer).notNull().indexed()
                    .references("episode", onDelete: .cascade)
                t.primaryKey(["fileID", "episodeID"])
            }
            try db.create(table: "playbackRecord") { t in
                t.primaryKey("fingerprint", .text)
                t.column("position", .double).notNull()
                t.column("duration", .double).notNull()
                t.column("isWatched", .boolean).notNull()
                t.column("lastPlayed", .datetime).notNull()
            }
        }
        migrator.registerMigration("2 added") { db in
            try db.alter(table: "mediaFile") { t in
                t.add(column: "added", .double).notNull().defaults(to: 0)
            }
            try db.execute(sql: "UPDATE mediaFile SET added = modified")
        }
        migrator.registerMigration("3 show preferences") { db in
            try db.create(table: "showPreference") { t in
                t.primaryKey("groupingKey", .text)
                t.column("audioLanguage", .text)
                t.column("subtitleLanguage", .text)
                t.column("subtitlesOff", .boolean).notNull()
            }
        }
        migrator.registerMigration("4 artwork") { db in
            try db.create(table: "titleMatch") { t in
                t.column("kind", .text).notNull()
                t.column("groupingKey", .text).notNull()
                t.column("year", .integer).notNull()
                t.column("tmdbID", .integer)
                t.column("source", .text).notNull()
                t.column("isConfident", .boolean).notNull()
                t.column("title", .text)
                t.column("releaseYear", .integer)
                t.column("overview", .text)
                t.column("posterPath", .text)
                t.column("backdropPath", .text)
                t.column("checked", .datetime).notNull()
                t.primaryKey(["kind", "groupingKey", "year"])
            }
            try db.create(table: "seasonInfo") { t in
                t.column("tmdbID", .integer).notNull()
                t.column("number", .integer).notNull()
                t.column("title", .text)
                t.column("overview", .text)
                t.column("posterPath", .text)
                t.column("checked", .datetime).notNull()
                t.primaryKey(["tmdbID", "number"])
            }
            try db.create(table: "episodeInfo") { t in
                t.column("tmdbID", .integer).notNull()
                t.column("season", .integer).notNull()
                t.column("number", .integer).notNull()
                t.column("title", .text)
                t.column("overview", .text)
                t.column("stillPath", .text)
                t.column("airDate", .text)
                t.primaryKey(["tmdbID", "season", "number"])
            }
        }
        migrator.registerMigration("5 subtitles") { db in
            try db.create(table: "subtitleAdjustment") { t in
                t.column("fingerprint", .text).notNull()
                t.column("subtitleKey", .text).notNull()
                t.column("delay", .double).notNull()
                t.column("speed", .double).notNull()
                t.column("encoding", .text)
                t.primaryKey(["fingerprint", "subtitleKey"])
            }
            try db.create(table: "seasonSubtitleTiming") { t in
                t.column("groupingKey", .text).notNull()
                t.column("season", .integer).notNull()
                t.column("isEmbedded", .boolean).notNull()
                t.column("delay", .double).notNull()
                t.column("speed", .double).notNull()
                t.primaryKey(["groupingKey", "season", "isEmbedded"])
            }
        }
        migrator.registerMigration("6 merge and split") { db in
            try db.create(table: "mergeChoice") { t in
                t.column("groupingKey", .text).notNull()
                t.column("year", .integer).notNull()
                t.column("intoKey", .text).notNull()
                t.column("intoYear", .integer).notNull()
                t.primaryKey(["groupingKey", "year"])
            }
            try db.create(table: "splitChoice") { t in
                t.primaryKey("fingerprint", .text)
                t.column("title", .text).notNull()
            }
            try db.create(table: "splitFolder") { t in
                t.column("folderID", .integer).notNull().references("libraryFolder", onDelete: .cascade)
                t.column("path", .text).notNull()
                t.column("title", .text).notNull()
                t.primaryKey(["folderID", "path"])
            }
            // Rebuilt from the files, like the shows themselves.
            try db.create(table: "showPart") { t in
                t.column("showID", .integer).notNull().references("show", onDelete: .cascade)
                t.column("groupingKey", .text).notNull()
                t.column("year", .integer).notNull()
                t.column("title", .text).notNull()
                t.primaryKey(["groupingKey", "year"])
            }
        }
        migrator.registerMigration("7 more services") { db in
            // A number is no longer enough to name a title: "tmdb:7" and "tvmaze:7" are different shows.
            try db.alter(table: "titleMatch") { t in
                t.add(column: "titleID", .text)
                t.add(column: "rating", .double)
                t.add(column: "pageURL", .text)
                t.add(column: "asked", .text).notNull().defaults(to: "tmdb")
            }
            try db.execute(sql: "UPDATE titleMatch SET titleID = 'tmdb:' || tmdbID WHERE tmdbID IS NOT NULL")
            try db.alter(table: "titleMatch") { $0.drop(column: "tmdbID") }
            try db.create(table: "newSeasonInfo") { t in
                t.column("titleID", .text).notNull()
                t.column("number", .integer).notNull()
                t.column("title", .text)
                t.column("overview", .text)
                t.column("posterPath", .text)
                t.column("checked", .datetime).notNull()
                t.primaryKey(["titleID", "number"])
            }
            try db.create(table: "newEpisodeInfo") { t in
                t.column("titleID", .text).notNull()
                t.column("season", .integer).notNull()
                t.column("number", .integer).notNull()
                t.column("title", .text)
                t.column("overview", .text)
                t.column("stillPath", .text)
                t.column("airDate", .text)
                t.column("rating", .double)
                t.primaryKey(["titleID", "season", "number"])
            }
            try db.execute(
                sql: """
                    INSERT INTO newSeasonInfo
                        SELECT 'tmdb:' || tmdbID, number, title, overview, posterPath, checked FROM seasonInfo;
                    INSERT INTO newEpisodeInfo
                        SELECT 'tmdb:' || tmdbID, season, number, title, overview, stillPath, airDate, NULL
                        FROM episodeInfo;
                    """)
            for table in ["seasonInfo", "episodeInfo"] { try db.drop(table: table) }
            try db.rename(table: "newSeasonInfo", to: "seasonInfo")
            try db.rename(table: "newEpisodeInfo", to: "episodeInfo")
        }
        return migrator
    }
}
