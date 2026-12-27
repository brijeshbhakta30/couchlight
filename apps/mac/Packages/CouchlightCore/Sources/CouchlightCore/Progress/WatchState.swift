import Foundation

/// How far a video has been watched, and the rules that follow from it.
public struct WatchState: Equatable, Sendable {
    public var position: Double
    public var duration: Double
    public var isWatched: Bool
    public var lastPlayed: Date

    public init(position: Double, duration: Double, isWatched: Bool, lastPlayed: Date) {
        self.position = position
        self.duration = duration
        self.isWatched = isWatched
        self.lastPlayed = lastPlayed
    }

    /// Whether this far into a video counts as having watched it.
    public static func isFinished(position: Double, duration: Double) -> Bool {
        duration > 0 && position >= duration * 0.9
    }

    /// Where to continue: a little earlier, to pick up the thread. `nil` starts from the beginning.
    public var resumePosition: Double? {
        guard position > 30, !Self.isFinished(position: position, duration: duration) else { return nil }
        return position - 3
    }

    /// For a progress bar. `nil` when there is nothing to continue.
    public var progress: Double? {
        resumePosition == nil || duration <= 0 ? nil : min(position / duration, 1)
    }

    /// One state for several versions of a video: where it was last played, and watched if any was.
    static func combined(_ states: [WatchState]) -> WatchState? {
        guard var latest = states.max(by: { $0.lastPlayed < $1.lastPlayed }) else { return nil }
        latest.isWatched = states.contains(where: \.isWatched)
        return latest
    }
}

extension PlaybackRecord {
    public var state: WatchState {
        WatchState(
            position: position, duration: duration, isWatched: isWatched, lastPlayed: lastPlayed)
    }
}
