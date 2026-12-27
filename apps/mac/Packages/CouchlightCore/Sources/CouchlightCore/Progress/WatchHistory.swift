import Foundation
import GRDB

/// The languages someone chose for a show, used for its other episodes.
public struct ShowPreference: Codable, Equatable, Sendable {
    public var groupingKey: String
    /// Two-letter codes.
    public var audioLanguage: String?
    public var subtitleLanguage: String?
    public var subtitlesOff = false

    public init(groupingKey: String) { self.groupingKey = groupingKey }
}

extension ShowPreference: FetchableRecord, PersistableRecord {}

/// Remembers how far each video was watched, by its contents rather than its name.
///
/// Writes happen one after another on a queue of their own, so saving never holds up playback and
/// an older position cannot replace a newer one.
public final class WatchHistory: Sendable {
    /// What is known about a video that is about to play.
    public struct Session: Equatable, Sendable {
        public let fingerprint: String
        /// Where to start, or `nil` for the beginning.
        public let resumePosition: Double?
        /// `nil` if the video is not an episode in the library.
        public var preference: ShowPreference?
        /// `nil` if the video is not an episode in the library.
        public var season: Int?
    }

    let writer: any DatabaseWriter
    private let queue = DispatchQueue(label: "watch-history", qos: .userInitiated)

    public init(database: LibraryDatabase) { writer = database.writer }

    /// Looks a video up. Reads the file, so call it off the main thread.
    public func session(for url: URL) throws -> Session? {
        guard let fingerprint = try FileContents.fingerprint(of: url) else { return nil }
        // Anything still waiting to be saved might be about this very video.
        waitForSaves()
        return try writer.write { db in
            let file = try Self.file(at: url, fingerprint: fingerprint, db)
            if var file, file.fingerprint == nil {
                file.fingerprint = fingerprint
                try file.update(db, columns: ["fingerprint"])
            }
            var fingerprints: Set<String> = [fingerprint]
            if let id = file?.id {
                // Other versions of the same episode or film.
                fingerprints.formUnion(
                    try String.fetchAll(
                        db,
                        sql: """
                            SELECT fingerprint FROM mediaFile WHERE fingerprint IS NOT NULL AND (
                                movieID = (SELECT movieID FROM mediaFile WHERE id = :id)
                                OR id IN (SELECT fileID FROM mediaFileEpisode WHERE episodeID IN
                                    (SELECT episodeID FROM mediaFileEpisode WHERE fileID = :id)))
                            """, arguments: ["id": id]))
            }
            let records = try PlaybackRecord.fetchAll(db, keys: fingerprints)
            return Session(
                fingerprint: fingerprint,
                resumePosition: WatchState.combined(records.map(\.state))?.resumePosition,
                preference: try file?.id.flatMap { try Self.preference(forFile: $0, db) },
                season: try file?.id.flatMap {
                    try Int.fetchOne(
                        db,
                        sql: """
                            SELECT number FROM season WHERE id = (SELECT seasonID FROM mediaFile WHERE id = :id)
                                OR id IN (SELECT episode.seasonID FROM episode JOIN mediaFileEpisode
                                    ON episodeID = episode.id WHERE fileID = :id)
                            """, arguments: ["id": $0])
                })
        }
    }

    private static func file(at url: URL, fingerprint: String, _ db: Database) throws -> MediaFile? {
        let path = url.standardizedFileURL.path
        for folder in try LibraryFolder.fetchAll(db) where path.hasPrefix(folder.lastPath + "/") {
            let inside = String(path.dropFirst(folder.lastPath.count + 1))
            if let file = try MediaFile
                .filter(Column("folderID") == folder.id && Column("path") == inside).fetchOne(db)
            { return file }
        }
        return try MediaFile.filter(Column("fingerprint") == fingerprint).fetchOne(db)
    }

    private static func preference(forFile id: Int64, _ db: Database) throws -> ShowPreference? {
        let key = try String.fetchOne(
            db,
            sql: """
                SELECT show.groupingKey FROM show JOIN season ON season.showID = show.id
                WHERE season.id = (SELECT seasonID FROM mediaFile WHERE id = :id)
                    OR season.id IN (SELECT episode.seasonID FROM episode JOIN mediaFileEpisode
                        ON episodeID = episode.id WHERE fileID = :id)
                """, arguments: ["id": id])
        return try key.map {
            try ShowPreference.fetchOne(db, key: $0) ?? ShowPreference(groupingKey: $0)
        }
    }

    // MARK: - Saving

    /// Saves a position. Once a video has been watched, watching it again does not undo that.
    public func save(fingerprint: String, position: Double, duration: Double, at date: Date = .now) {
        guard duration > 0, position.isFinite, duration.isFinite else { return }
        let isFinished = WatchState.isFinished(position: position, duration: duration)
        perform { db in
            let old = try PlaybackRecord.fetchOne(db, key: fingerprint)
            try PlaybackRecord(
                fingerprint: fingerprint, position: max(position, 0), duration: duration,
                isWatched: isFinished || old?.isWatched == true, lastPlayed: date
            ).save(db)
        }
    }

    public func save(_ preference: ShowPreference) {
        perform { try preference.save($0) }
    }

    /// Marks videos by hand. Either way they start from the beginning next time.
    /// - Parameter videos: fingerprints and lengths, in the order they are meant to be watched.
    public func mark(_ videos: [(fingerprint: String, duration: Double)], watched: Bool, at date: Date = .now) {
        perform { db in
            for (index, video) in videos.enumerated() {
                if watched {
                    try PlaybackRecord(
                        fingerprint: video.fingerprint, position: 0, duration: video.duration,
                        isWatched: true,
                        // The last one counts as the latest, so the next one follows it.
                        lastPlayed: date.addingTimeInterval(Double(index - videos.count) / 1000)
                    ).save(db)
                } else {
                    try PlaybackRecord.deleteOne(db, key: video.fingerprint)
                }
            }
        }
    }

    /// Runs after everything saved so far is in the database.
    public func afterSaves(_ action: @escaping @Sendable () -> Void) { queue.async(execute: action) }

    /// Blocks until everything is saved. For when the app is about to quit.
    public func waitForSaves() { queue.sync {} }

    func perform(_ change: @escaping @Sendable (Database) throws -> Void) {
        // A save can only fail if the disk is full or gone, and the next one is seconds away.
        queue.async { [writer] in try? writer.write(change) }
    }
}
