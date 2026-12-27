import AetherEngine
import Combine
import Foundation
import Observation
import os

/// The app's single player. It stays alive between files so the next one starts quickly.
@MainActor
@Observable
final class PlayerModel {
    static let shared = PlayerModel()
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Couchlight", category: "player")

    private(set) var fileName: String?
    private(set) var state = PlaybackState.idle
    private(set) var position = 0.0
    private(set) var duration = 0.0
    private(set) var subtitleTracks: [TrackInfo] = []
    private(set) var subtitleTrackID: Int?
    private(set) var isMuted = false
    private(set) var errorMessage: String?

    let subtitles = SubtitleModel()
    /// `nil` only if the engine could not start, in which case `errorMessage` says so.
    @ObservationIgnored let engine: AetherEngine?

    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    /// Held only while a video is playing. See `updateActivity()`.
    @ObservationIgnored private var playbackActivity: (any NSObjectProtocol)?

    var isPlaying: Bool { state == .playing }

    var subtitleTrackName: String? {
        guard let track = subtitleTracks.first(where: { $0.id == subtitleTrackID }) else { return nil }
        return track.name.isEmpty ? track.language ?? "Track \(track.id)" : track.name
    }

    private init() {
        engine = try? AetherEngine()
        guard let engine else {
            errorMessage = "The video engine could not start."
            return
        }
        engine.$state.sink { [weak self] in self?.stateChanged(to: $0) }.store(in: &subscriptions)
        engine.$duration.sink { [weak self] in self?.duration = $0 }.store(in: &subscriptions)
        engine.clock.$currentTime.sink { [weak self] in self?.position = $0 }
            .store(in: &subscriptions)
        engine.$subtitleTracks.sink { [weak self] in self?.subtitleTracks = $0 }
            .store(in: &subscriptions)
        engine.$activeSubtitleTrackIndex.sink { [weak self] in self?.subtitleTrackID = $0 }
            .store(in: &subscriptions)
        subtitles.follow(engine)
    }

    /// Plays a file from the start, replacing whatever was playing.
    func open(_ url: URL, at startPosition: Double? = nil) {
        guard let engine else { return }
        self.url = url
        fileName = url.lastPathComponent
        errorMessage = nil
        loading = Task {
            do {
                _ = try await engine.load(url: url, startPosition: startPosition)
            } catch is CancellationError {
                // A newer file replaced this one before it finished loading.
            } catch {
                if self.url == url { fail(error.localizedDescription) }
            }
        }
    }

    func togglePause() {
        // The engine cannot resume once a video has ended, so play it again from the start.
        if state == .ended, let url { open(url) } else { engine?.togglePlayPause() }
    }

    func toggleMute() {
        isMuted.toggle()
        engine?.volume = isMuted ? 0 : 1
    }

    func skip(by seconds: Double) { seek(to: position + seconds) }

    func seek(to seconds: Double) {
        let target = min(max(seconds, 0), max(duration, 0))
        if state == .ended, let url {
            open(url, at: target)
        } else {
            Task { await engine?.seek(to: target) }
        }
    }

    /// Moves to the next subtitle track, and to "off" after the last one.
    func nextSubtitleTrack() {
        let current = subtitleTracks.firstIndex { $0.id == subtitleTrackID }
        let next = current.map { $0 + 1 } ?? 0
        if subtitleTracks.indices.contains(next) {
            engine?.selectSubtitleTrack(index: subtitleTracks[next].id)
        } else {
            engine?.clearSubtitle()
        }
    }

    func stop() {
        loading?.cancel()
        engine?.stop()
    }

    /// The engine's messages are written for developers, so they only go to the log.
    private func fail(_ details: String) {
        errorMessage = "This file could not be played. It may be damaged or in an unsupported format."
        Self.log.error("Playback failed: \(details, privacy: .private)")
    }

    private func stateChanged(to newState: PlaybackState) {
        state = newState
        if case .error(let message) = newState {
            fail(message)
        }
        updateActivity()
    }

    /// Tells macOS when a video is playing, so the screen stays awake and App Nap interferes less
    /// while the window is covered. The engine only does this for some formats.
    private func updateActivity() {
        if isPlaying, playbackActivity == nil {
            playbackActivity = ProcessInfo.processInfo.beginActivity(
                options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Playing a video")
        } else if !isPlaying, let activity = playbackActivity {
            ProcessInfo.processInfo.endActivity(activity)
            playbackActivity = nil
        }
    }
}
