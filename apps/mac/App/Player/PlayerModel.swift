import AetherEngine
import AppKit
import Combine
import CouchlightCore
import Observation
import os

/// The app's single player. It stays alive between files so the next one starts quickly.
@MainActor
@Observable
final class PlayerModel {
    static let shared = PlayerModel()
    private static let log = Logger(
        subsystem: Bundle.main.bundleIdentifier ?? "Couchlight", category: "player")

    enum Dialog { case jumpToTime, shortcuts }

    private(set) var url: URL?
    private(set) var state = PlaybackState.idle
    private(set) var duration = 0.0
    private(set) var errorMessage: String?
    /// A short message shown over the video, such as "Volume 80%".
    private(set) var notice: String?
    var dialog: Dialog?
    /// Whether opened files go in the Open Recent menu. Off during automatic checks.
    @ObservationIgnored var remembersFiles = true
    /// Where positions and languages are saved. `nil` until the library is open.
    @ObservationIgnored var history: WatchHistory?
    /// Off during automatic checks, so they always start from the beginning.
    @ObservationIgnored var usesHistory = true
    /// Called when a video is closed or replaced, once its position is on its way to the database.
    @ObservationIgnored var progressSaved: (() -> Void)?
    /// Called when a video cannot continue because its drive was disconnected.
    @ObservationIgnored var driveLost: ((_ name: String, _ isEjecting: Bool) -> Void)?
    /// Called when the player starts or stops needing the disk to itself.
    @ObservationIgnored var busyChanged: ((Bool) -> Void)?

    private(set) var audioTracks: [TrackInfo] = []
    private(set) var audioTrackID: Int?
    /// Seconds the sound plays later, or earlier when negative.
    private(set) var audioDelay = 0.0
    private(set) var volume = 1.0
    private(set) var isMuted = false

    private(set) var subtitleTracks: [TrackInfo] = []
    private(set) var subtitleTrackID: Int?
    private(set) var chapters: [ChapterInfo] = []

    private(set) var speed = 1.0
    private(set) var repeats = false
    private(set) var loopStart: Double?
    private(set) var loopEnd: Double?
    private(set) var shape = PictureShape.original
    private(set) var zoom = 1.0

    /// The episode after this one, if there is one.
    private(set) var nextEpisode: LibraryOutline.EpisodeInShow?
    /// Seconds until the next episode starts by itself. `nil` while it is not being offered.
    private(set) var countdown: Double?
    /// Finds the episode after a video. Set by the library.
    @ObservationIgnored var findNextEpisode: ((URL) -> LibraryOutline.EpisodeInShow?)?
    @ObservationIgnored var playEpisode: ((LibraryOutline.EpisodeInShow) -> Void)?

    let subtitles = SubtitleModel()
    /// `nil` only if the engine could not start, in which case `errorMessage` says so.
    @ObservationIgnored let engine: AetherEngine?

    private var clockPosition = 0.0
    /// Where a seek in progress is heading.
    private var seekTarget: Double?

    /// Goes up with every load, so work started for an earlier one can tell it is out of date.
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private var seeking: Task<Void, Never>?
    @ObservationIgnored private var noticeTimer: Task<Void, Never>?
    @ObservationIgnored private var subscriptions: Set<AnyCancellable> = []
    /// Subtitle files added to this video, kept so they can be added again when it restarts.
    @ObservationIgnored private var subtitleFiles: [ExternalSubtitleTrack] = []
    @ObservationIgnored private var lastSubtitleTrackID: Int?
    @ObservationIgnored private var hasChosenSubtitles = false
    @ObservationIgnored private var markedSoundTime: Double?
    @ObservationIgnored private var markedSubtitleTime: Double?
    /// What is known about this video from last time. `nil` while it is not being recorded.
    @ObservationIgnored private var session: WatchHistory.Session?
    @ObservationIgnored private var countingDown: Task<Void, Never>?
    @ObservationIgnored private var hasDeclinedNext = false
    @ObservationIgnored private var regularSaving: Task<Void, Never>?
    /// Held only while a video is playing. See `updateActivity()`.
    @ObservationIgnored private var playbackActivity: (any NSObjectProtocol)?

    var fileName: String? { url?.lastPathComponent }
    var hasVideo: Bool { url != nil }
    var isPlaying: Bool { state == .playing }
    /// The time to show. During a seek this is where it is going, so repeated skips add up.
    var position: Double { seekTarget ?? clockPosition }

    private init() {
        engine = try? AetherEngine()
        guard let engine else {
            errorMessage = "The video engine could not start."
            return
        }
        engine.$state.sink { [weak self] in self?.stateChanged(to: $0) }.store(in: &subscriptions)
        engine.$duration.sink { [weak self] in self?.duration = $0 }.store(in: &subscriptions)
        engine.clock.$currentTime.sink { [weak self] in self?.positionChanged(to: $0) }
            .store(in: &subscriptions)
        engine.$audioTracks.sink { [weak self] in self?.audioTracks = $0 }.store(in: &subscriptions)
        engine.$activeAudioTrackIndex.sink { [weak self] in self?.audioTrackID = $0 }
            .store(in: &subscriptions)
        engine.$subtitleTracks.sink { [weak self] in self?.subtitleTracks = $0 }
            .store(in: &subscriptions)
        engine.$activeSubtitleTrackIndex.sink { [weak self] in self?.subtitleTrackID = $0 }
            .store(in: &subscriptions)
        engine.$mediaChapters.sink { [weak self] in self?.chapters = $0 }.store(in: &subscriptions)
        subtitles.follow(engine)

        let defaults = UserDefaults.standard
        if let saved = defaults.object(forKey: "volume") as? Double {
            volume = min(max(saved, 0), 1)
            engine.volume = Float(volume)
        }
        if let saved = defaults.object(forKey: "subtitleScale") as? Double {
            subtitles.scale = min(
                max(saved, SubtitleModel.scales.lowerBound), SubtitleModel.scales.upperBound)
        }
    }

    // MARK: - Opening

    /// Plays a video from where it was left, or adds a subtitle file to the current one.
    func open(_ url: URL, fromBeginning: Bool = false) {
        if SubtitleFile.isSubtitle(url) { return addSubtitles(url) }
        guard engine != nil else { return }
        PlayerWindow.show()
        saveProgress()
        session = nil
        self.url = url
        errorMessage = nil
        subtitleFiles = []
        lastSubtitleTrackID = nil
        hasChosenSubtitles = false
        markedSoundTime = nil
        markedSubtitleTime = nil
        subtitles.delay = 0
        audioDelay = 0
        speed = 1
        loopStart = nil
        loopEnd = nil
        shape = .original
        zoom = 1
        stopCountdown()
        hasDeclinedNext = false
        nextEpisode = findNextEpisode?(url)
        if remembersFiles { NSDocumentController.shared.noteNewRecentDocumentURL(url) }
        startLoading { [weak self] in
            guard let self else { return }
            let current = generation
            // The engine reports the last video's position until the new one has loaded.
            let session = await findSession(for: url)
            guard current == generation else { return }
            let start = fromBeginning ? nil : session?.resumePosition
            guard await load(url, at: start, preference: session?.preference) else { return }
            self.session = session
            if let start { show("Resuming from \(Timecode.format(start))") }
        }
        let current = generation
        Task {
            let files = await Self.findSubtitles(for: url)
            await loading?.value
            guard current == generation, errorMessage == nil else { return }
            useSubtitles(files)
        }
    }

    /// The engine cannot continue once a video has ended, so it is loaded again with the same
    /// choices.
    private func restart(at time: Double) {
        guard let url else { return }
        let (audioTrack, subtitleTrack) = (audioTrackID, subtitleTrackID)
        startLoading { [weak self] in
            _ = await self?.load(url, at: time, audioTrack: audioTrack, subtitleTrack: subtitleTrack)
        }
    }

    /// Makes everything started for the last video out of date, then runs the work.
    private func startLoading(_ work: @escaping @MainActor () async -> Void) {
        generation += 1
        loading?.cancel()
        seeking?.cancel()
        seeking = nil
        seekTarget = nil
        loading = Task { await work() }
    }

    private func findSession(for url: URL) async -> WatchHistory.Session? {
        guard usesHistory, let history else { return nil }
        return await Task.detached { try? history.session(for: url) }.value
    }

    /// Returns whether the video loaded, and is still the one that is wanted.
    private func load(
        _ url: URL, at time: Double?, audioTrack: Int? = nil, subtitleTrack: Int? = nil,
        preference: ShowPreference? = nil
    ) async -> Bool {
        guard let engine else { return false }
        let current = generation
        var options = LoadOptions()
        options.audioDelaySeconds = audioDelay
        options.externalSubtitles = subtitleFiles
        options.initialSubtitleTrackID = subtitleTrack
        if let language = preference?.audioLanguage { options.preferredAudioLanguages = [language] }
        do {
            _ = try await engine.load(
                url: url, startPosition: time, options: options,
                audioSourceStreamIndex: audioTrack.map(Int32.init))
            guard current == generation else { return false }
            // The engine plays files with only sound, which would show as a black window.
            if engine.sourceVideoWidth == 0, engine.sourceVideoCodecName == nil {
                engine.stop()
                fail("no video stream", AetherEngineError.noVideoStream)
                return false
            }
            if speed != 1 { engine.setRate(Float(speed)) }
            return true
        } catch is CancellationError {
            // A newer file replaced this one before it finished loading.
        } catch {
            if current == generation { fail(error.localizedDescription, error) }
        }
        return false
    }

    /// Closes the video.
    func stop() {
        saveProgress()
        session = nil
        generation += 1
        loading?.cancel()
        seeking?.cancel()
        seeking = nil
        seekTarget = nil
        engine?.stop()
        stopCountdown()
        nextEpisode = nil
        url = nil
        errorMessage = nil
        progressSaved?()
    }

    // MARK: - Next episode

    static let countdownLength = 10.0
    static let playsNextKey = "playsNextEpisode"

    private var playsNextByItself: Bool {
        UserDefaults.standard.object(forKey: Self.playsNextKey) as? Bool ?? true
    }

    /// Offers the next episode for the last ten seconds, or for ten seconds if there are fewer left.
    private func offerNext() {
        let isAtEnd = state == .ended || (isPlaying && duration > 0 && duration - position <= Self.countdownLength)
        guard isAtEnd, nextEpisode != nil, !hasDeclinedNext, !repeats, loopEnd == nil, playsNextByItself
        else {
            // Going back into the video withdraws the offer.
            if countdown != nil, state != .ended, seekTarget != nil || duration - position > Self.countdownLength + 1 {
                stopCountdown()
            }
            return
        }
        guard countingDown == nil else { return }
        countdown = Self.countdownLength
        countingDown = Task {
            let step = 0.1
            while let left = countdown, left > 0 {
                try? await Task.sleep(for: .seconds(step))
                if Task.isCancelled { return }
                if isPlaying || state == .ended { countdown = left - step }
            }
            playNext()
        }
    }

    private func stopCountdown() {
        countingDown?.cancel()
        countingDown = nil
        countdown = nil
    }

    func declineNext() {
        hasDeclinedNext = true
        stopCountdown()
    }

    func playNext() {
        guard let nextEpisode else { return show("No next episode") }
        stopCountdown()
        playEpisode?(nextEpisode)
        show("\(nextEpisode.show.name) \(nextEpisode.label)")
    }

    // MARK: - Watch history

    /// Saves how far the video is. Does nothing while loading, when the position means nothing.
    func saveProgress() {
        guard let session, [.playing, .paused, .seeking, .ended].contains(state) else { return }
        history?.save(
            fingerprint: session.fingerprint, position: state == .ended ? duration : position,
            duration: duration)
    }

    private func saveRegularly() {
        regularSaving?.cancel()
        guard isPlaying else { return }
        regularSaving = Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled { saveProgress() }
            }
        }
    }

    /// Remembers a choice of language for the show's other episodes.
    private func remember(_ change: (inout ShowPreference) -> Void) {
        guard var preference = session?.preference else { return }
        change(&preference)
        session?.preference = preference
        history?.save(preference)
    }

    /// Closes the video if it is on this drive, which is going away.
    func driveRemoved(_ volume: URL, isEjecting: Bool = false) {
        guard let url, url.path.hasPrefix(volume.path + "/") else { return }
        closeForLostDrive(isEjecting: isEjecting)
    }

    private func closeForLostDrive(isEjecting: Bool = false) {
        let name = fileName ?? "The video"
        stop()
        driveLost?(name, isEjecting)
    }

    /// Opens the video before or after this one in its folder, sorted as in Finder.
    func openNeighbour(_ offset: Int) {
        guard let url else { return }
        let current = generation
        Task {
            let videos = await Self.videos(besides: url)
            guard current == generation,
                let index = videos.firstIndex(where: { $0.lastPathComponent == url.lastPathComponent })
            else { return }
            if videos.indices.contains(index + offset) {
                open(videos[index + offset])
                show(videos[index + offset].lastPathComponent)
            } else {
                show(offset > 0 ? "No next video in this folder" : "No previous video in this folder")
            }
        }
    }

    // Folder listings can be slow on a network drive, so they stay off the main thread.

    private nonisolated static func findSubtitles(for url: URL) async -> [SubtitleFile] {
        await Task.detached { SubtitleFinder.find(for: url) }.value
    }

    private nonisolated static func videos(besides url: URL) async -> [URL] {
        await Task.detached {
            let files = try? FileManager.default.contentsOfDirectory(
                at: url.deletingLastPathComponent(), includingPropertiesForKeys: nil,
                options: .skipsHiddenFiles)
            return (files ?? [])
                .filter {
                    VideoFileExtensions.contains($0.pathExtension)
                        || $0.lastPathComponent == url.lastPathComponent
                }
                .sorted {
                    $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent)
                        == .orderedAscending
                }
        }.value
    }

    // MARK: - Transport

    func togglePause() {
        if state == .ended { restart(at: 0) } else { engine?.togglePlayPause() }
    }

    func skip(by seconds: Double) {
        guard hasVideo, duration > 0 else { return }
        seek(to: position + seconds)
        show("\(Timecode.format(position)) / \(Timecode.format(duration))")
    }

    /// Seeks one at a time, always to the newest target, so dragging and held keys do not pile up.
    func seek(to seconds: Double, exact: Bool = false) {
        guard let engine, hasVideo, duration > 0 else { return }
        let target = min(max(seconds, 0), duration)
        if state == .ended { return restart(at: target) }
        seekTarget = target
        guard seeking == nil else { return }
        let current = generation
        seeking = Task {
            while let next = seekTarget, current == generation {
                await engine.seek(to: next, exact: exact)
                if current == generation, seekTarget == next { seekTarget = nil }
            }
            if current == generation {
                seeking = nil
                saveProgress()
            }
        }
    }

    func stepFrame(_ offset: Int) {
        guard let engine, hasVideo, state != .ended else { return }
        engine.pause()
        let rate = engine.sourceVideoFrameRate.flatMap { $0 > 0 ? $0 : nil } ?? 25
        let frame = (position * rate + 0.05).rounded(.down) + Double(offset)
        // Aim slightly inside the frame, so rounding cannot land on the one before.
        seek(to: (frame + 0.1) / rate, exact: true)
        show(offset > 0 ? "Next frame" : "Previous frame")
    }

    func jumpChapter(_ offset: Int) {
        guard let current = chapters.lastIndex(where: { $0.startSeconds <= position + 0.5 }) else {
            return show("No chapters")
        }
        guard chapters.indices.contains(current + offset) else { return }
        open(chapters[current + offset])
    }

    func open(_ chapter: ChapterInfo) {
        seek(to: chapter.startSeconds, exact: true)
        show(chapter.name.isEmpty ? "Chapter \(chapter.id + 1)" : chapter.name)
    }

    /// The speeds this video can play at.
    var speeds: [Double] {
        let maximum = Double(engine?.maxSupportedRate ?? 2)
        return [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3].filter { $0 <= maximum }
    }

    func setSpeed(_ newSpeed: Double) {
        guard hasVideo else { return }
        speed = newSpeed
        engine?.setRate(Float(newSpeed))
        show("Speed \(newSpeed.formatted())×")
    }

    func changeSpeed(_ offset: Int) {
        let next = offset > 0 ? speeds.first { $0 > speed } : speeds.last { $0 < speed }
        setSpeed(next ?? speed)
    }

    func toggleRepeat() {
        repeats.toggle()
        show(repeats ? "Repeat on" : "Repeat off")
    }

    /// Sets the start of a loop, then its end, then clears both.
    func markLoop() {
        if let start = loopStart, loopEnd == nil, position > start + 0.5 {
            loopEnd = position
            show("Looping \(Timecode.format(start)) to \(Timecode.format(position))")
            seek(to: start, exact: true)
        } else if loopEnd != nil {
            loopStart = nil
            loopEnd = nil
            show("Loop off")
        } else {
            loopStart = position
            show("Loop starts at \(Timecode.format(position))")
        }
    }

    // MARK: - Sound

    func setVolume(_ newVolume: Double) {
        volume = min(max(newVolume, 0), 1)
        isMuted = false
        engine?.volume = Float(volume)
        UserDefaults.standard.set(volume, forKey: "volume")
        show("Volume \(volume.formatted(.percent.precision(.fractionLength(0))))")
    }

    func toggleMute() {
        isMuted.toggle()
        engine?.volume = isMuted ? 0 : Float(volume)
        show(isMuted ? "Muted" : "Sound on")
    }

    func selectAudio(_ track: TrackInfo) {
        guard track.id != audioTrackID else { return }
        engine?.selectAudioTrack(index: track.id)
        if let language = track.language.flatMap(LanguageTag.normalize) {
            remember { $0.audioLanguage = language }
        }
        show("Audio: \(track.title)")
    }

    func nextAudioTrack() {
        guard !audioTracks.isEmpty else { return show("No audio tracks") }
        let current = audioTracks.firstIndex { $0.id == audioTrackID } ?? -1
        let track = audioTracks[(current + 1) % audioTracks.count]
        if track.id == audioTrackID { show("Audio: \(track.title)") } else { selectAudio(track) }
    }

    func changeAudioDelay(by seconds: Double) { setAudioDelay(audioDelay + seconds) }

    func setAudioDelay(_ seconds: Double) {
        guard hasVideo else { return }
        audioDelay = min(max(Self.rounded(seconds), -2), 2)
        engine?.setAudioDelay(audioDelay)
        show("Audio \(Self.describe(delay: audioDelay))")
    }

    // MARK: - Subtitles

    func selectSubtitles(_ track: TrackInfo?) {
        hasChosenSubtitles = true
        turnOn(track)
        remember {
            $0.subtitlesOff = track == nil
            if let language = track?.language.flatMap(LanguageTag.normalize) {
                $0.subtitleLanguage = language
            }
        }
        show("Subtitles: \(track?.title ?? "Off")")
    }

    private func turnOn(_ track: TrackInfo?) {
        if let track {
            lastSubtitleTrackID = track.id
            engine?.selectSubtitleTrack(index: track.id)
        } else {
            engine?.clearSubtitle()
        }
    }

    /// Moves through the subtitle tracks, with "off" between the last and the first.
    func cycleSubtitles(_ offset: Int) {
        guard !subtitleTracks.isEmpty else { return show("No subtitles") }
        let choices: [TrackInfo?] = [nil] + subtitleTracks
        let current = choices.firstIndex { $0?.id == subtitleTrackID } ?? 0
        selectSubtitles(choices[(current + offset + choices.count) % choices.count])
    }

    func toggleSubtitles() {
        guard !subtitleTracks.isEmpty else { return show("No subtitles") }
        if subtitleTrackID != nil { return selectSubtitles(nil) }
        selectSubtitles(subtitleTracks.first { $0.id == lastSubtitleTrackID } ?? subtitleTracks[0])
    }

    func changeSubtitleDelay(by seconds: Double) { setSubtitleDelay(subtitles.delay + seconds) }

    func setSubtitleDelay(_ seconds: Double) {
        guard hasVideo else { return }
        let limit = SubtitleModel.maximumDelay
        subtitles.delay = min(max(Self.rounded(seconds), -limit), limit)
        show("Subtitles \(Self.describe(delay: subtitles.delay))")
    }

    /// VLC's way of fixing sync: mark a line when it is heard, mark it when it is read, then apply.
    func markSoundTime() {
        markedSoundTime = position
        show("Marked when the line is heard")
    }

    func markSubtitleTime() {
        markedSubtitleTime = position
        show("Marked when the line is shown")
    }

    func applyMarkedTimes() {
        guard let heard = markedSoundTime, let shown = markedSubtitleTime else {
            return show("Mark when the line is heard and when it is shown first")
        }
        markedSoundTime = nil
        markedSubtitleTime = nil
        changeSubtitleDelay(by: heard - shown)
    }

    func setSubtitleScale(_ scale: Double) {
        let limits = SubtitleModel.scales
        subtitles.scale = min(max(scale, limits.lowerBound), limits.upperBound)
        UserDefaults.standard.set(subtitles.scale, forKey: "subtitleScale")
        show("Subtitle size \(subtitles.scale.formatted(.percent.precision(.fractionLength(0))))")
    }

    /// Adds a file the user picked and turns it on.
    func addSubtitles(_ url: URL) {
        guard hasVideo else { return show("Open a video before adding subtitles") }
        let current = generation
        Task {
            await loading?.value
            guard current == generation, errorMessage == nil else { return }
            if let track = register(ExternalSubtitleTrack(url: url, name: url.lastPathComponent)) {
                selectSubtitles(track)
            }
        }
    }

    /// Lists the files found near the video, then turns on the safest choice in the user's language.
    private func useSubtitles(_ files: [SubtitleFile]) {
        var tracks: [URL: TrackInfo] = [:]
        for file in files {
            tracks[file.url] = register(
                ExternalSubtitleTrack(
                    url: file.url, name: file.url.lastPathComponent, language: file.language,
                    isForced: file.isForced, isHearingImpaired: file.isHearingImpaired))
        }
        guard !hasChosenSubtitles, subtitleTrackID == nil, session?.preference?.subtitlesOff != true
        else { return }
        let languages =
            [session?.preference?.subtitleLanguage].compactMap { $0 }
            + Locale.preferredLanguages.compactMap(LanguageTag.normalize)
        if let best = SubtitleFinder.best(of: files, languages: languages) {
            turnOn(tracks[best.url])
        } else if let track = embeddedSubtitles(for: languages) {
            turnOn(track)
        }
    }

    private func embeddedSubtitles(for languages: [String]) -> TrackInfo? {
        let full = subtitleTracks.filter { !$0.isExternal && !$0.isForced && !$0.isCommentary }
        for language in languages {
            let matches = full.filter { $0.language.flatMap(LanguageTag.normalize) == language }
            if let track = matches.first(where: { !$0.isHearingImpaired }) ?? matches.first {
                return track
            }
        }
        return full.first(where: \.isDefault)
    }

    private func register(_ file: ExternalSubtitleTrack) -> TrackInfo? {
        guard let engine else { return nil }
        subtitleFiles.append(file)
        return engine.addExternalSubtitleTrack(file)
    }

    // MARK: - Picture

    func setShape(_ newShape: PictureShape) {
        shape = newShape
        show(newShape.title)
    }

    /// Moves through a list of shapes, starting again at the original one.
    func cycleShape(_ shapes: [PictureShape]) {
        let next = shapes.firstIndex(of: shape).map { $0 + 1 } ?? 0
        setShape(shapes.indices.contains(next) ? shapes[next] : .original)
    }

    func changeZoom(by step: Double) {
        zoom = min(max(zoom + step, 0.5), 3)
        show("Zoom \(zoom.formatted(.percent.precision(.fractionLength(0))))")
    }

    /// Saves the current frame as a picture in the user's Pictures folder.
    func saveSnapshot() {
        guard let engine, hasVideo else { return }
        Task {
            guard let frame = await engine.captureDisplayedFrame() else {
                return show("This frame could not be saved")
            }
            let saved = await Self.save(frame, named: "\(AppInfo.displayName) \(Self.timestamp())")
            show(saved ? "Snapshot saved to Pictures" : "The snapshot could not be saved")
        }
    }

    private nonisolated static func save(_ frame: CapturedFrame, named name: String) async -> Bool {
        await Task.detached {
            let bitmap = NSBitmapImageRep(cgImage: frame.image)
            let url = URL.picturesDirectory.appending(path: name + ".png")
            guard let png = bitmap.representation(using: .png, properties: [:]) else { return false }
            return (try? png.write(to: url, options: .withoutOverwriting)) != nil
        }.value
    }

    private static func timestamp() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH.mm.ss.SSS"
        return formatter.string(from: .now)
    }

    // MARK: - Messages

    func show(_ message: String) {
        notice = message
        noticeTimer?.cancel()
        noticeTimer = Task {
            try? await Task.sleep(for: .seconds(1.5))
            if !Task.isCancelled { notice = nil }
        }
    }

    static func describe(delay: Double) -> String {
        if delay == 0 { return "in sync" }
        let amount = abs(delay).formatted(.number.precision(.fractionLength(1...2)))
        return "\(amount) s \(delay > 0 ? "later" : "earlier")"
    }

    /// Keeps repeated steps of 0.05 from drifting to 0.15000000000000002.
    private static func rounded(_ seconds: Double) -> Double { (seconds * 100).rounded() / 100 }

    /// The engine's messages are written for developers, so they only go to the log.
    private func fail(_ details: String, _ error: Error? = nil) {
        errorMessage = "This file could not be played."
        let current = generation
        if let url {
            Task {
                let reason = await PlaybackProblem.explain(url, error)
                if current == generation { errorMessage = reason }
            }
        }
        Self.log.error("Playback failed: \(details, privacy: .private)")
    }

    // MARK: - Following the engine

    private func positionChanged(to time: Double) {
        clockPosition = time
        if let start = loopStart, let end = loopEnd, isPlaying, seekTarget == nil, time >= end {
            seek(to: start, exact: true)
        }
        offerNext()
    }

    private func stateChanged(to newState: PlaybackState) {
        let wasPlaying = isPlaying
        state = newState
        if case .error(let message) = newState {
            if session != nil, let url, !FileManager.default.fileExists(atPath: url.path) {
                closeForLostDrive()
            } else {
                fail(message)
            }
        }
        updateActivity()
        if isPlaying != wasPlaying { saveRegularly() }
        if newState == .paused || newState == .ended { saveProgress() }
        busyChanged?(newState == .playing || newState == .loading)
        offerNext()
        if newState == .ended, repeats || loopEnd != nil {
            let start = loopEnd == nil ? 0 : loopStart ?? 0
            // Let the engine finish ending before loading again.
            Task { if state == .ended { restart(at: start) } }
        }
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

extension TrackInfo {
    /// What to call the track in menus, such as "English · 5.1 · Commentary".
    var title: String {
        if isExternal, !name.isEmpty { return name }
        let languageName = language.flatMap(LanguageTag.normalize)
            .flatMap { Locale.current.localizedString(forLanguageCode: $0) }
        var parts = [languageName].compactMap { $0 }
        if !name.isEmpty, name.lowercased() != languageName?.lowercased() { parts.append(name) }
        if parts.isEmpty { parts.append("Track \(id)") }
        switch channels {
        case 1: parts.append("Mono")
        case 2: parts.append("Stereo")
        case 6: parts.append("5.1")
        case 8: parts.append("7.1")
        default: break
        }
        let written = parts.joined(separator: " ").lowercased()
        if isForced, !written.contains("forced") { parts.append("Forced") }
        if isHearingImpaired, !written.contains("sdh") { parts.append("SDH") }
        if isCommentary, !written.contains("commentary") { parts.append("Commentary") }
        return parts.joined(separator: " · ")
    }
}

extension PictureShape {
    static let stretches: [PictureShape] = [(16, 9), (4, 3), (16, 10), (1, 1), (221, 100), (235, 100)]
        .map { .stretched(width: $0.0, height: $0.1) }
    static let crops: [PictureShape] = [(16, 9), (4, 3), (16, 10), (185, 100), (235, 100), (239, 100)]
        .map { .cropped(width: $0.0, height: $0.1) }

    var title: String {
        switch self {
        case .original: "Original picture"
        case .stretched(let width, let height): "Aspect ratio \(Self.name(width, height))"
        case .cropped(let width, let height): "Crop \(Self.name(width, height))"
        case .filled: "Fill the window"
        }
    }

    private static func name(_ width: Int, _ height: Int) -> String {
        height == 100 ? "\(width / 100).\(String(format: "%02d", width % 100)):1" : "\(width):\(height)"
    }
}
