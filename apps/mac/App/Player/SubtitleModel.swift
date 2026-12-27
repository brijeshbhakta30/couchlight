import AetherEngine
import Combine
import CoreGraphics
import Observation

/// The subtitles to show right now. Kept apart from `PlayerModel` so a new line of text does not
/// redraw the controls.
@MainActor
@Observable
final class SubtitleModel {
    private(set) var visibleCues: [SubtitleCue] = []
    /// The size the video is shown at, and its size in stored pixels. They differ when the video's
    /// pixels are not square, as on DVDs.
    private(set) var displaySize = CGSize.zero
    private(set) var codedSize = CGSize.zero

    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []

    func follow(_ engine: AetherEngine) {
        engine.$subtitleCues.combineLatest(engine.clock.$sourceTime)
            .sink { [weak self] cues, time in self?.update(cues, at: time) }
            .store(in: &subscriptions)
        engine.$sourceVideoWidth.combineLatest(engine.$sourceVideoHeight, engine.$softwareDisplaySize)
            .sink { [weak self, weak engine] width, height, softwareSize in
                let ratio = engine?.sourceVideoPixelAspectRatio ?? 1
                let coded = CGSize(width: Int(width), height: Int(height))
                self?.codedSize = coded
                self?.displaySize =
                    softwareSize ?? CGSize(width: coded.width * ratio, height: coded.height)
            }
            .store(in: &subscriptions)
    }

    private func update(_ cues: [SubtitleCue], at time: Double) {
        // Cues are sorted by start time.
        let visible = cues.prefix { $0.startTime <= time }.filter { time < $0.endTime }
        if visible != visibleCues { visibleCues = visible }
    }
}
