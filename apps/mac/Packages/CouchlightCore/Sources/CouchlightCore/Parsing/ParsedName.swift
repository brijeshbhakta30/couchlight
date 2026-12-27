/// What a video's filename and folders say about it.
public struct ParsedName: Equatable, Sendable {
    public var title: String
    public var year: Int?
    /// `nil` for a movie, and 0 for specials.
    public var season: Int?
    /// More than one when a file holds a double episode. Empty for a movie, and for a file in a
    /// season folder that has no number.
    public var episodes: [Int] = []
    public var episodeTitle: String?

    public var isMovie: Bool { season == nil }
}
