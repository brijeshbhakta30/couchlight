/// The quality shown as badges on a video.
public struct VideoQuality: Equatable, Sendable {
    public enum Resolution: Int, Comparable, Sendable {
        case p480 = 480, p576 = 576, p720 = 720, p1080 = 1080, p1440 = 1440, p2160 = 2160, p4320 = 4320

        /// Judged by both sides, because a wide film at 1920x800 is still 1080p. `nil` below 480p.
        public init?(width: Int, height: Int) {
            let long = max(width, height), short = min(width, height)
            switch true {
            case long >= 7000 || short >= 4000: self = .p4320
            case long >= 3200 || short >= 1800: self = .p2160
            case long >= 2500 || short >= 1400: self = .p1440
            case long >= 1700 || short >= 1000: self = .p1080
            case long >= 1200 || short >= 700: self = .p720
            case short >= 560: self = .p576
            case long >= 640 || short >= 460: self = .p480
            default: return nil
            }
        }

        public var label: String {
            switch self {
            case .p4320: "8K"
            case .p2160: "4K"
            default: "\(rawValue)p"
            }
        }

        public static func < (a: Self, b: Self) -> Bool { a.rawValue < b.rawValue }
    }

    public enum DynamicRange: String, Codable, Comparable, Sendable {
        case standard, hdr, dolbyVision

        public var label: String? {
            switch self {
            case .standard: nil
            case .hdr: "HDR"
            case .dolbyVision: "Dolby Vision"
            }
        }

        private var rank: Int { self == .standard ? 0 : self == .hdr ? 1 : 2 }
        public static func < (a: Self, b: Self) -> Bool { a.rank < b.rank }
    }

    public var resolution: Resolution?
    public var range: DynamicRange

    public init(resolution: Resolution?, range: DynamicRange = .standard) {
        self.resolution = resolution
        self.range = range
    }

    /// Such as ["4K", "HDR"].
    public var badges: [String] { [resolution?.label, range.label].compactMap { $0 } }

    // MARK: - From the filename

    private static let size = Pattern(#"(?<![a-z0-9])(\d{3,4})x(\d{3,4})(?![a-z0-9])"#)
    private static let lines = Pattern(#"(?<![a-z0-9])(480|576|720|1080|1440|2160|4320)[pi](?![a-z0-9])"#)
    private static let ultra = Pattern(#"(?<![a-z0-9])(?:4k|uhd)(?![a-z0-9])"#)
    private static let hdr = Pattern(#"(?<![a-z0-9])(?:hdr(?:10)?|hlg)(?![a-z0-9])"#)
    private static let dolby = Pattern(#"(?<![a-z0-9])(?:dovi|dv|dolby[\s._-]?vision)(?![a-z0-9])"#)

    /// What the name claims. Only for files that have not been read yet.
    public init(filename: String) {
        if let match = Self.lines.first(in: filename), let lines = match[1].flatMap({ Int($0) }) {
            resolution = Resolution(rawValue: lines)
        } else if let match = Self.size.first(in: filename), let width = match[1].flatMap({ Int($0) }),
            let height = match[2].flatMap({ Int($0) })
        {
            resolution = Resolution(width: width, height: height)
        } else if Self.ultra.first(in: filename) != nil {
            resolution = .p2160
        }
        // "DV" is also an old tape format, which is never this sharp.
        let isSharp = resolution.map { $0 >= .p1080 } ?? false
        if isSharp, Self.dolby.first(in: filename) != nil {
            range = .dolbyVision
        } else {
            range = Self.hdr.first(in: filename) != nil ? .hdr : .standard
        }
    }

    // MARK: - Several videos

    /// The better of several versions, which is also the one to play.
    public static func isBetter(_ a: VideoQuality, _ b: VideoQuality) -> Bool {
        let (first, second) = (a.resolution?.rawValue ?? 0, b.resolution?.rawValue ?? 0)
        return first != second ? first > second : a.range > b.range
    }

    /// What every video has, so a mixed show never claims the best of them.
    public static func common(to qualities: [VideoQuality]) -> VideoQuality? {
        guard let first = qualities.first else { return nil }
        let sameResolution = qualities.allSatisfy { $0.resolution == first.resolution }
        let lowestRange = qualities.map(\.range).min() ?? .standard
        return VideoQuality(resolution: sameResolution ? first.resolution : nil, range: lowestRange)
    }
}
