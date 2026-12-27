import Foundation
import GRDB

/// A folder the user added. It is found by its drive, because a drive's path can change.
public struct LibraryFolder: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64?
    public var volumeID: String
    /// Where the folder is on its drive.
    public var volumePath: String
    /// Where it was last seen.
    public var lastPath: String
    public var lastScanned: Date?
    /// Whether its drive is connected and the folder can be read. Applies to all of its files.
    public var isAvailable: Bool

    public var name: String { (lastPath as NSString).lastPathComponent }
}

public struct MediaFile: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64?
    public var folderID: Int64
    /// Inside the library folder.
    public var path: String
    public var size: Int64
    /// Seconds since 1970, kept as a number so comparing it is exact.
    public var modified: Double
    /// Identifies the contents, so history survives a rename or move. `nil` until read.
    public var fingerprint: String?
    public var duration: Double?
    public var width: Int?
    public var height: Int?
    public var dynamicRange: VideoQuality.DynamicRange?
    /// Counted before each try, so a file that crashes the app is not read forever.
    public var detailAttempts = 0
    public var hasDetails = false
    public var movieID: Int64?
    /// Set for a file that belongs to a season but has no episode number.
    public var seasonID: Int64?
    /// When it joined the library, in seconds since 1970.
    public var added = 0.0

    public var name: String { (path as NSString).lastPathComponent }

    /// The real quality, or what the name claims until the file has been read.
    public var quality: VideoQuality {
        guard hasDetails, let width, let height else { return VideoQuality(filename: name) }
        return VideoQuality(
            resolution: .init(width: width, height: height), range: dynamicRange ?? .standard)
    }
}

public struct Show: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64?
    public var title: String
    public var groupingKey: String
    public var year: Int?
}

public struct Season: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64?
    public var showID: Int64
    public var number: Int
}

public struct Episode: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64?
    public var seasonID: Int64
    public var number: Int
    public var title: String?
}

public struct Movie: Codable, Identifiable, Equatable, Sendable {
    public var id: Int64?
    public var title: String
    public var groupingKey: String
    public var year: Int?
}

/// One file can hold two episodes, and one episode can have several files.
struct MediaFileEpisode: Codable, Hashable, Sendable {
    var fileID: Int64
    var episodeID: Int64
}

/// Kept by fingerprint and never tied to a file's row, so nothing the scanner does can lose it.
public struct PlaybackRecord: Codable, Equatable, Sendable {
    public var fingerprint: String
    public var position: Double
    public var duration: Double
    public var isWatched: Bool
    public var lastPlayed: Date

    public init(
        fingerprint: String, position: Double, duration: Double, isWatched: Bool, lastPlayed: Date
    ) {
        self.fingerprint = fingerprint
        self.position = position
        self.duration = duration
        self.isWatched = isWatched
        self.lastPlayed = lastPlayed
    }
}

// MARK: - Database

protocol NumberedRecord: FetchableRecord, MutablePersistableRecord { var id: Int64? { get set } }
extension NumberedRecord {
    public mutating func didInsert(_ inserted: InsertionSuccess) { id = inserted.rowID }
}

extension LibraryFolder: NumberedRecord {}
extension MediaFile: NumberedRecord {}
extension Show: NumberedRecord {}
extension Season: NumberedRecord {}
extension Episode: NumberedRecord {}
extension Movie: NumberedRecord {}
extension MediaFileEpisode: FetchableRecord, PersistableRecord {}
extension PlaybackRecord: FetchableRecord, PersistableRecord {}
