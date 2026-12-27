import Foundation
import Observation

/// The app's single player. It stays alive between files so the next one starts quickly.
@MainActor
@Observable
final class PlayerModel {
    static let shared = PlayerModel()

    private(set) var fileName: String?
    private(set) var isLoaded = false
    private(set) var isPaused = false
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var subtitleTrack: String?
    private(set) var errorMessage: String?

    @ObservationIgnored let surface = VideoSurface()
    @ObservationIgnored private(set) var client: MPVClient?
    /// Held only while a video is playing. See `updateActivity()`.
    @ObservationIgnored private var playbackActivity: (any NSObjectProtocol)?
    /// Receives every event as well, for the playback check.
    @ObservationIgnored var eventObserver: ((MPVEvent) -> Void)?

    private init() {
        // MoltenVK otherwise prints its whole feature list to the console.
        setenv("MVK_CONFIG_LOG_LEVEL", "1", 0)
        let layer = Unmanaged.passUnretained(surface.videoLayer).toOpaque()
        client = MPVClient(
            windowID: Int64(Int(bitPattern: layer)), options: Self.options
        ) { event in
            DispatchQueue.main.async {
                MainActor.assumeIsolated { PlayerModel.shared.handle(event) }
            }
        }
        surface.onResize = { [weak self] size in self?.client?.refreshSurfaceSize(to: size) }
        if client == nil { errorMessage = "The video engine could not start." }
    }

    private static var options: [String: String] {
        var options = [
            "vo": "gpu-next",
            "gpu-api": "vulkan",
            "gpu-context": "moltenvk",
            // Falls back to software decoding by itself when a format is not supported.
            "hwdec": "videotoolbox",
            // Pass HDR through to the screen instead of converting it to SDR.
            "target-colorspace-hint": "yes",
            "keep-open": "yes",
            "ytdl": "no",
            "load-scripts": "no",
        ]
        #if DEBUG
            options.merge(PlaybackCheck.extraOptions) { $1 }
        #endif
        return options
    }

    func open(_ url: URL) {
        fileName = url.lastPathComponent
        errorMessage = nil
        position = 0
        duration = 0
        client?.command("loadfile", url.path(percentEncoded: false), "replace")
        client?.command("set", "pause", "no")
    }

    func togglePause() { client?.command("cycle", "pause") }
    func toggleMute() { client?.command("cycle", "mute") }
    func nextSubtitleTrack() { client?.command("cycle", "sid") }
    func skip(by seconds: Double) { client?.command("seek", String(seconds), "relative") }
    func seek(to seconds: Double) { client?.command("seek", String(seconds), "absolute") }

    private func handle(_ event: MPVEvent) {
        switch event {
        case .fileLoaded:
            isLoaded = true
            updateActivity()
        case .playbackRestarted: break
        case .fileFailed(let reason):
            errorMessage = "This file could not be played: \(reason)."
            isLoaded = false
            updateActivity()
        case .position(let value): position = value
        case .duration(let value): duration = value
        case .paused(let value):
            isPaused = value
            updateActivity()
        case .subtitleTrack(let value): subtitleTrack = value
        }
        eventObserver?(event)
    }

    /// Tells macOS when a video is playing, so the screen stays awake and App Nap interferes less
    /// while the window is covered.
    private func updateActivity() {
        let isPlaying = isLoaded && !isPaused
        if isPlaying, playbackActivity == nil {
            playbackActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Playing a video")
        } else if !isPlaying, let activity = playbackActivity {
            ProcessInfo.processInfo.endActivity(activity)
            playbackActivity = nil
        }
    }
}
