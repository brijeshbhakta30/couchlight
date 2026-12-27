import AetherEngine
import Combine
import CoreGraphics
import CouchlightCore
import Observation

/// The subtitles to show right now. Kept apart from `PlayerModel` so a new line of text does not
/// redraw the controls.
@MainActor
@Observable
final class SubtitleModel {
    /// The engine keeps a minute of a video's own lines on each side of the current one, so a longer
    /// delay would run out of text. Files are read whole.
    static let maximumDelay = 60.0
    static let maximumFileDelay = 600.0
    static let scales = 0.5...3.0

    private(set) var visibleCues: [SubtitleCue] = []
    /// The size the video is shown at, and its size in stored pixels. They differ when the video's
    /// pixels are not square, as on DVDs.
    private(set) var displaySize = CGSize.zero
    private(set) var codedSize = CGSize.zero

    var timing = SubtitleTiming() {
        didSet { refresh() }
    }
    var style = SubtitleStyle.saved() {
        didSet { style.save() }
    }

    @ObservationIgnored private weak var engine: AetherEngine?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    func follow(_ engine: AetherEngine) {
        self.engine = engine
        engine.$subtitleCues.combineLatest(engine.clock.$sourceTime)
            .sink { [weak self] cues, time in self?.update(cues, at: time) }
            .store(in: &subscriptions)
        engine.$sourceVideoWidth.combineLatest(engine.$sourceVideoHeight, engine.$softwareDisplaySize)
            .sink { [weak self, weak engine] width, height, softwareSize in
                let ratio = engine?.sourceVideoPixelAspectRatio ?? 1
                let coded = CGSize(width: Int(width), height: Int(height))
                let display = softwareSize ?? CGSize(width: coded.width * ratio, height: coded.height)
                if self?.codedSize != coded { self?.codedSize = coded }
                if self?.displaySize != display { self?.displaySize = display }
            }
            .store(in: &subscriptions)
    }

    /// Lines of text close to a moment in the video, for picking the one that was just heard.
    func lines(near time: Double, within seconds: Double = 90) -> [SubtitleCue] {
        let wanted = timing.fileTime(at: time)
        return (engine?.subtitleCues ?? []).filter { $0.text != nil && abs($0.startTime - wanted) < seconds }
    }

    /// Needed when the delay changes while paused, because the clock is not moving.
    private func refresh() {
        guard let engine else { return }
        update(engine.subtitleCues, at: engine.clock.sourceTime)
    }

    private func update(_ cues: [SubtitleCue], at sourceTime: Double) {
        let time = timing.fileTime(at: sourceTime)
        // Cues are sorted by start time.
        let visible = cues.prefix { $0.startTime <= time }.filter { time < $0.endTime }
        if visible != visibleCues { visibleCues = visible }
    }
}
