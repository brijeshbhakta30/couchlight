import Foundation
import GRDB

public enum TitleKind: String, Codable, Hashable, Sendable { case show, movie }

/// What TMDB says about a show or movie. Kept by its name rather than its row, because rows are
/// rebuilt from the files.
public struct TitleMatch: Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable {
        case auto
        /// Chosen by the user. Nothing automatic may change it.
        case manual
        /// Looked for, but nothing was certain enough.
        case none
    }

    public var kind: TitleKind
    public var groupingKey: String
    /// The year in the file names, or 0. SQLite would treat two missing years as different.
    public var year: Int
    /// `nil` if nothing was found, or if the user said that nothing fits.
    public var tmdbID: Int?
    public var source: Source
    /// Whether it is safe to merge shows because of it.
    public var isConfident: Bool
    public var title: String?
    public var releaseYear: Int?
    public var overview: String?
    public var posterPath: String?
    public var backdropPath: String?
    /// When TMDB was last asked.
    public var checked: Date

    init(kind: TitleKind, groupingKey: String, year: Int?, source: Source) {
        self.kind = kind
        self.groupingKey = groupingKey
        self.year = year ?? 0
        self.source = source
        isConfident = false
        checked = .now
    }

    mutating func use(_ title: TMDBTitle?) {
        tmdbID = title?.id
        self.title = title?.title
        releaseYear = title?.year
        overview = title?.overview
        posterPath = title?.posterPath
        backdropPath = title?.backdropPath
        checked = .now
    }
}

public struct SeasonInfo: Codable, Equatable, Sendable {
    public var tmdbID: Int
    public var number: Int
    public var title: String?
    public var overview: String?
    public var posterPath: String?
    public var checked: Date
}

public struct EpisodeInfo: Codable, Equatable, Sendable {
    public var tmdbID: Int
    public var season: Int
    public var number: Int
    public var title: String?
    public var overview: String?
    public var stillPath: String?
    public var airDate: String?
}

extension TitleMatch: FetchableRecord, PersistableRecord {}
extension SeasonInfo: FetchableRecord, PersistableRecord {}
extension EpisodeInfo: FetchableRecord, PersistableRecord {}

extension TitleMatch {
    static func find(
        _ kind: TitleKind, _ key: String, _ year: Int?, in db: Database
    ) throws -> TitleMatch? {
        try fetchOne(db, key: ["kind": kind.rawValue, "groupingKey": key, "year": year ?? 0])
    }
}
