import AetherEngine
import CouchlightCore
import Foundation

/// A subtitle file the engine was given.
struct AddedSubtitle {
    var track: TrackInfo
    let external: ExternalSubtitleTrack
    let file: SubtitleFile
    let prepared: SubtitlePreparer.Prepared
}

/// Finding, choosing and timing the subtitles of the video that is open.
extension PlayerModel {
    // MARK: - Choosing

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

    // MARK: - Files

    /// Looks near the video and among earlier downloads, and turns on the safest choice.
    func findSubtitles(for url: URL) {
        let current = generation
        Task {
            await loading?.value
            guard current == generation, errorMessage == nil else { return }
            let fingerprint = session?.fingerprint
            let files = await Task.detached {
                (fingerprint.map(SubtitleSearch.downloads.files) ?? []) + SubtitleFinder.find(for: url)
            }.value
            let prepared = await prepare(files)
            guard current == generation, errorMessage == nil else { return }
            use(prepared)
        }
    }

    private typealias Prepared = (file: SubtitleFile, prepared: SubtitlePreparer.Prepared, saved: SubtitleAdjustment?)

    /// Reads the files, using the encoding that was chosen for each before. Leaves out any that
    /// cannot be read.
    private func prepare(_ files: [SubtitleFile], encoding: SubtitleEncoding? = nil) async -> [Prepared] {
        let (history, session, frameRate) = (history, session, engine?.sourceVideoFrameRate)
        return await Task.detached {
            files.compactMap { file -> Prepared? in
                func prepare(_ encoding: SubtitleEncoding?) -> SubtitlePreparer.Prepared? {
                    try? SubtitlePreparer.prepare(
                        file.url, encoding: encoding, language: file.language, frameRate: frameRate,
                        in: SubtitleSearch.converted)
                }
                guard var prepared = prepare(encoding) else { return nil }
                let saved = session.flatMap {
                    history?.adjustment(for: $0, subtitleKey: prepared.key, isEmbedded: false)
                }
                if encoding == nil, let chosen = saved?.encoding, chosen != prepared.encoding {
                    prepared = prepare(chosen) ?? prepared
                }
                return (file, prepared, saved)
            }
        }.value
    }

    private func use(_ files: [Prepared]) {
        let tracks = files.map(register)
        guard !hasChosenSubtitles, subtitleTrackID == nil, session?.preference?.subtitlesOff != true
        else { return }
        let languages =
            [session?.preference?.subtitleLanguage].compactMap { $0 }
            + Locale.preferredLanguages.compactMap(LanguageTag.normalize)
        if let best = SubtitleFinder.best(of: files.map(\.file), languages: languages) {
            turnOn(files.firstIndex { $0.file.url == best.url }.flatMap { tracks[$0] })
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

    private func register(_ item: Prepared) -> TrackInfo? {
        guard let engine else { return nil }
        let external = ExternalSubtitleTrack(
            url: item.prepared.url, name: item.file.url.lastPathComponent, language: item.file.language,
            isForced: item.file.isForced, isHearingImpaired: item.file.isHearingImpaired)
        if adjustments[item.prepared.key] == nil { adjustments[item.prepared.key] = item.saved }
        let track = engine.addExternalSubtitleTrack(external)
        addedSubtitles.append(
            AddedSubtitle(track: track, external: external, file: item.file, prepared: item.prepared))
        return track
    }

    /// Adds a file the user picked and turns it on.
    func addSubtitles(_ url: URL, language: String? = nil) {
        guard hasVideo else { return show("Open a video before adding subtitles") }
        let current = generation
        Task {
            await loading?.value
            let file = SubtitleFile(
                url: SubtitleFinder.fileToOpen(for: url), match: .downloaded, language: language)
            let prepared = await prepare([file])
            guard current == generation, errorMessage == nil else { return }
            guard let item = prepared.first else { return show("This subtitle file could not be read") }
            let known = addedSubtitles.first { $0.prepared.key == item.prepared.key }?.track
            if let track = known ?? register(item) { selectSubtitles(track) }
        }
    }

    /// The file whose subtitles are showing, or `nil` if they are inside the video.
    var currentFile: AddedSubtitle? { addedSubtitles.first { $0.track.id == subtitleTrackID } }

    /// Reads the current file again, for when its letters came out wrong.
    func setEncoding(_ encoding: SubtitleEncoding) {
        guard let current = currentFile, current.prepared.encoding != nil else { return }
        let started = generation
        Task {
            let prepared = await prepare([current.file], encoding: encoding)
            guard started == generation, subtitleTrackID == current.track.id, let item = prepared.first
            else { return }
            engine?.removeExternalSubtitleTrack(id: current.track.id)
            addedSubtitles.removeAll { $0.track.id == current.track.id }
            turnOn(register(item))
            changeAdjustment { $0.encoding = encoding }
            show("Text: \(encoding.title)")
        }
    }

    func forgetSubtitles() {
        addedSubtitles = []
        adjustments = [:]
        lastSubtitleTrackID = nil
        hasChosenSubtitles = false
        markedSoundTime = nil
        markedSubtitleTime = nil
        showsSync = false
        subtitles.timing = SubtitleTiming()
    }

    /// After a restart the engine numbers the files again, in the same order.
    func subtitlesReloaded(turningOn index: Int?) {
        guard !addedSubtitles.isEmpty else { return }
        for (place, track) in subtitleTracks.filter(\.isExternal).enumerated()
        where addedSubtitles.indices.contains(place) { addedSubtitles[place].track = track }
        if let index { turnOn(addedSubtitles[index].track) }
    }

    // MARK: - Timing

    /// Recognises the subtitles that are showing the next time the video is opened.
    private var subtitleKey: String? {
        currentFile?.prepared.key ?? subtitleTrackID.map { "track \($0)" }
    }

    /// Lines inside a video are only read a minute ahead, so their speed cannot be changed.
    var canChangeSubtitleSpeed: Bool { currentFile?.prepared.encoding != nil }
    var canUseTimingForSeason: Bool {
        subtitleTrackID != nil && session?.season != nil && session?.preference != nil
    }

    func useSavedAdjustment() {
        guard let key = subtitleKey else { return }
        if let known = adjustments[key] { return subtitles.timing = known.timing }
        subtitles.timing = SubtitleTiming()
        guard let history, let session else { return }
        let isEmbedded = currentFile == nil
        Task {
            let saved = await Task.detached {
                history.adjustment(for: session, subtitleKey: key, isEmbedded: isEmbedded)
            }.value
            // Something the user did in the meantime counts for more.
            guard adjustments[key] == nil else { return }
            adjustments[key] = saved
            if subtitleKey == key { subtitles.timing = saved.timing }
        }
    }

    private func changeAdjustment(_ change: (inout SubtitleAdjustment) -> Void) {
        guard let key = subtitleKey else { return }
        var adjustment = adjustments[key]
            ?? SubtitleAdjustment(fingerprint: session?.fingerprint ?? "", subtitleKey: key)
        change(&adjustment)
        adjustments[key] = adjustment
        subtitles.timing = adjustment.timing
        if session != nil { history?.save(adjustment) }
    }

    func setSubtitleTiming(_ timing: SubtitleTiming) {
        guard subtitleTrackID != nil else { return show("Turn on subtitles first") }
        let limit = currentFile == nil ? SubtitleModel.maximumDelay : SubtitleModel.maximumFileDelay
        var timing = timing
        timing.delay = min(max(Self.rounded(timing.delay), -limit), limit)
        changeAdjustment { $0.timing = timing }
    }

    func changeSubtitleDelay(by seconds: Double) { setSubtitleDelay(subtitles.timing.delay + seconds) }

    func setSubtitleDelay(_ seconds: Double) {
        guard subtitleTrackID != nil else { return show("Turn on subtitles first") }
        setSubtitleTiming(SubtitleTiming(delay: seconds, speed: subtitles.timing.speed))
        show("Subtitles \(Self.describe(delay: subtitles.timing.delay))")
    }

    /// - Parameter rate: the frame rate of the version the subtitles were made for.
    func setSubtitleSpeed(madeFor rate: Double) {
        let speed = SubtitleTiming.speed(madeFor: rate, video: engine?.sourceVideoFrameRate)
        setSubtitleTiming(SubtitleTiming(delay: subtitles.timing.delay, speed: speed))
    }

    var subtitleFrameRate: Double? {
        SubtitleTiming.frameRate(for: subtitles.timing.speed, video: engine?.sourceVideoFrameRate)
    }

    func useTimingForSeason() {
        guard let session, canUseTimingForSeason else { return }
        history?.useForSeason(subtitles.timing, of: session, isEmbedded: currentFile == nil)
        show("Used for the rest of this season")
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

    // MARK: - Looks

    func setSubtitleScale(_ scale: Double) {
        let limits = SubtitleModel.scales
        subtitles.style.scale = min(max(scale, limits.lowerBound), limits.upperBound)
        show("Subtitle size \(subtitles.style.scale.formatted(.percent.precision(.fractionLength(0))))")
    }
}
