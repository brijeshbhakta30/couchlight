import Foundation
import GRDB

/// How subtitles are moved to match the sound.
public struct SubtitleTiming: Equatable, Sendable {
    /// Seconds later, or earlier when negative.
    public var delay: Double
    /// How much faster than written the lines go by. 1 changes nothing.
    public var speed: Double

    public init(delay: Double = 0, speed: Double = 1) {
        self.delay = delay
        self.speed = speed
    }

    public var isUnchanged: Bool { delay == 0 && speed == 1 }

    /// When a line written for `time` is shown.
    public func shownTime(of time: Double) -> Double { time / speed + delay }

    /// The time to look up in the file at a moment in the video.
    public func fileTime(at time: Double) -> Double { (time - delay) * speed }

    /// The delay that shows a line exactly when it was heard.
    public func matching(line start: Double, heardAt time: Double) -> SubtitleTiming {
        SubtitleTiming(delay: time - start / speed, speed: speed)
    }

    // MARK: - Frame rates

    public static let frameRates = [23.976, 24.0, 25.0]

    /// Video sold as 29.97, 50 or 60 frames a second is one of these with frames repeated.
    public static func filmRate(of video: Double?) -> Double {
        switch video ?? 0 {
        case 23.9..<23.99, 29.9..<29.99, 47.9..<47.97, 59.9..<59.97: 23.976
        case 24.9..<25.1, 49.9..<50.1: 25
        case 23.99..<24.1, 29.99..<30.1, 47.97..<48.1, 59.97..<60.1: 24
        default: 23.976
        }
    }

    /// Subtitles made for a faster version run ahead, more so the longer it lasts.
    public static func speed(madeFor rate: Double, video: Double?) -> Double { filmRate(of: video) / rate }

    /// The frame rate a speed stands for, if it is one of the usual ones.
    public static func frameRate(for speed: Double, video: Double?) -> Double? {
        frameRates.first { abs(Self.speed(madeFor: $0, video: video) - speed) < 0.00001 }
    }
}

/// What was set for one subtitle of one video.
public struct SubtitleAdjustment: Codable, Equatable, Sendable {
    public var fingerprint: String
    /// The subtitle's contents, or "track 3" for one inside the video.
    public var subtitleKey: String
    public var delay = 0.0
    public var speed = 1.0
    /// Set only if the user chose it.
    public var encoding: SubtitleEncoding?

    public init(fingerprint: String, subtitleKey: String) {
        self.fingerprint = fingerprint
        self.subtitleKey = subtitleKey
    }

    public var timing: SubtitleTiming {
        get { SubtitleTiming(delay: delay, speed: speed) }
        set { (delay, speed) = (newValue.delay, newValue.speed) }
    }
}

extension SubtitleAdjustment: FetchableRecord, PersistableRecord {}

/// Used for every episode of a season that has nothing of its own.
struct SeasonSubtitleTiming: Codable, FetchableRecord, PersistableRecord {
    var groupingKey: String
    var season: Int
    /// Subtitles inside the videos and in files of their own are rarely out by the same amount.
    var isEmbedded: Bool
    var delay: Double
    var speed: Double
}

extension WatchHistory {
    /// What was saved for this subtitle, or else for its season.
    public func adjustment(for session: Session, subtitleKey: String, isEmbedded: Bool) -> SubtitleAdjustment {
        waitForSaves()
        let new = SubtitleAdjustment(fingerprint: session.fingerprint, subtitleKey: subtitleKey)
        let saved = try? writer.read { db -> SubtitleAdjustment? in
            if let own = try SubtitleAdjustment.fetchOne(
                db, key: ["fingerprint": session.fingerprint, "subtitleKey": subtitleKey])
            { return own }
            guard let show = session.preference?.groupingKey, let season = session.season,
                let shared = try SeasonSubtitleTiming.fetchOne(
                    db, key: ["groupingKey": show, "season": season, "isEmbedded": isEmbedded])
            else { return nil }
            var adjustment = new
            adjustment.timing = SubtitleTiming(delay: shared.delay, speed: shared.speed)
            return adjustment
        }
        return (saved ?? nil) ?? new
    }

    public func save(_ adjustment: SubtitleAdjustment) { perform { try adjustment.save($0) } }

    /// Uses the timing for the season's other episodes, except those with a timing of their own.
    public func useForSeason(_ timing: SubtitleTiming, of session: Session, isEmbedded: Bool) {
        guard let show = session.preference?.groupingKey, let season = session.season else { return }
        let shared = SeasonSubtitleTiming(
            groupingKey: show, season: season, isEmbedded: isEmbedded, delay: timing.delay,
            speed: timing.speed)
        perform { try shared.save($0) }
    }
}
