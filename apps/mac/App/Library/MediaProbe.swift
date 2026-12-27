import AetherEngine
import CouchlightCore
import Foundation

enum MediaProbe {
    struct NoPicture: Error {}

    /// Reads a video's length and quality without playing it.
    @Sendable static func read(_ url: URL) throws -> MediaDetails {
        let probe = try AetherEngine.probe(url: url)
        guard probe.videoWidth > 0, probe.videoHeight > 0 else { throw NoPicture() }
        let range: VideoQuality.DynamicRange =
            if probe.isDolbyVision || probe.videoFormat == .dolbyVision { .dolbyVision }
            else if probe.videoFormat == .sdr { .standard }
            else { .hdr }
        return MediaDetails(
            duration: probe.durationSeconds.isFinite ? max(probe.durationSeconds, 0) : 0,
            width: Int(probe.videoWidth), height: Int(probe.videoHeight), dynamicRange: range)
    }
}
