import AppKit
import CouchlightCore
import SwiftUI

/// Everything the player can do from the keyboard. The menus, the key handling and the shortcut
/// list are all built from this one table. The keys are VLC's own for the Mac, plus plain arrow
/// keys and M.
struct PlayerCommand: Identifiable {
    struct Shortcut: Hashable {
        let key: Character
        let modifiers: EventModifiers

        init(_ key: KeyEquivalent, _ modifiers: EventModifiers = []) {
            self.key = key.character
            self.modifiers = modifiers
        }

        func hash(into hasher: inout Hasher) {
            hasher.combine(key)
            hasher.combine(modifiers.rawValue)
        }
    }

    let title: String
    /// The first one is shown in the menus.
    let shortcuts: [Shortcut]
    /// Whether holding the key down keeps repeating the command.
    var repeats = false
    var needsVideo = true
    let run: @MainActor (PlayerModel) -> Void

    var id: String { title }

    /// Such as "⇧⌘→".
    var keys: [String] { shortcuts.map(\.label) }
}

extension PlayerCommand {
    // MARK: - Playback

    static let playPause = Self(title: "Play or Pause", shortcuts: [.init(.space)]) {
        $0.togglePause()
    }
    static let stop = Self(title: "Stop", shortcuts: [.init(".", .command)]) { $0.stop() }
    static let previousFile = Self(
        title: "Previous Video in Folder", shortcuts: [.init(.leftArrow, .command)]
    ) { $0.openNeighbour(-1) }
    static let nextFile = Self(
        title: "Next Video in Folder", shortcuts: [.init(.rightArrow, .command)]
    ) { $0.openNeighbour(1) }

    static let nextEpisode = Self(title: "Next Episode", shortcuts: [.init("n")]) { $0.playNext() }

    static let back = skip(-10, "Back 10 Seconds", [.init(.leftArrow), .init(.leftArrow, [.command, .option])])
    static let forward = skip(
        10, "Forward 10 Seconds", [.init(.rightArrow), .init(.rightArrow, [.command, .option])])
    static let jumps = [
        back, forward,
        skip(-3, "Back 3 Seconds", [.init(.leftArrow, [.command, .control])]),
        skip(3, "Forward 3 Seconds", [.init(.rightArrow, [.command, .control])]),
        skip(-60, "Back 1 Minute", [.init(.leftArrow, [.command, .shift])]),
        skip(60, "Forward 1 Minute", [.init(.rightArrow, [.command, .shift])]),
        skip(-300, "Back 5 Minutes", [.init(.leftArrow, [.command, .shift, .option])]),
        skip(300, "Forward 5 Minutes", [.init(.rightArrow, [.command, .shift, .option])]),
    ]
    static let jumpToTime = Self(title: "Jump to Time…", shortcuts: [.init("t")]) {
        $0.dialog = .jumpToTime
    }
    static let frames = [
        Self(title: "Next Frame", shortcuts: [.init("e")], repeats: true) { $0.stepFrame(1) },
        Self(title: "Previous Frame", shortcuts: [.init("e", .shift)], repeats: true) {
            $0.stepFrame(-1)
        },
    ]
    static let chapters = [
        Self(title: "Previous Chapter", shortcuts: [.init("u", .control)]) { $0.jumpChapter(-1) },
        Self(title: "Next Chapter", shortcuts: [.init("d", .control)]) { $0.jumpChapter(1) },
    ]
    static let speeds = [
        Self(title: "Faster", shortcuts: [.init("=", .command), .init("+", [.command, .shift])]) {
            $0.changeSpeed(1)
        },
        Self(title: "Slower", shortcuts: [.init("-", .command)]) { $0.changeSpeed(-1) },
        Self(title: "Normal Speed", shortcuts: []) { $0.setSpeed(1) },
    ]
    static let loops = [
        Self(title: "Repeat", shortcuts: [.init("l", .shift)]) { $0.toggleRepeat() },
        Self(title: "Set Loop Start, End or Off", shortcuts: []) { $0.markLoop() },
    ]

    // MARK: - Audio

    static let volumes = [
        Self(
            title: "Volume Up", shortcuts: [.init(.upArrow), .init(.upArrow, .command)],
            repeats: true, needsVideo: false
        ) { $0.setVolume($0.volume + 0.05) },
        Self(
            title: "Volume Down", shortcuts: [.init(.downArrow), .init(.downArrow, .command)],
            repeats: true, needsVideo: false
        ) { $0.setVolume($0.volume - 0.05) },
    ]
    static let mute = Self(
        title: "Mute", shortcuts: [.init("m"), .init(.downArrow, [.command, .option])],
        needsVideo: false
    ) { $0.toggleMute() }
    static let nextAudioTrack = Self(title: "Next Audio Track", shortcuts: [.init("l")]) {
        $0.nextAudioTrack()
    }
    static let audioDelays = [
        Self(title: "Audio Later", shortcuts: [.init("g")], repeats: true) {
            $0.changeAudioDelay(by: 0.05)
        },
        Self(title: "Audio Earlier", shortcuts: [.init("f")], repeats: true) {
            $0.changeAudioDelay(by: -0.05)
        },
        Self(title: "Reset Audio Delay", shortcuts: []) { $0.setAudioDelay(0) },
    ]

    // MARK: - Subtitles

    static let addSubtitles = Self(title: "Add Subtitle File…", shortcuts: []) { _ in
        PlayerWindow.chooseSubtitles()
    }
    static let findSubtitles = Self(title: "Find Subtitles…", shortcuts: []) {
        SubtitleSearch.shared.open($0)
    }
    static let syncSubtitles = Self(title: "Fix Subtitle Timing…", shortcuts: []) {
        $0.showsSync.toggle()
    }
    static let subtitleTracks = [
        Self(title: "Subtitles On or Off", shortcuts: [.init("s", .shift)]) { $0.toggleSubtitles() },
        Self(title: "Next Subtitle Track", shortcuts: [.init("s")]) { $0.cycleSubtitles(1) },
        Self(title: "Previous Subtitle Track", shortcuts: [.init("s", .option)]) {
            $0.cycleSubtitles(-1)
        },
    ]
    static let subtitleDelays = [
        Self(title: "Subtitles Later", shortcuts: [.init("j")], repeats: true) {
            $0.changeSubtitleDelay(by: 0.05)
        },
        Self(title: "Subtitles Earlier", shortcuts: [.init("h")], repeats: true) {
            $0.changeSubtitleDelay(by: -0.05)
        },
        Self(title: "Reset Subtitle Delay", shortcuts: [.init("k", [.command, .shift])]) {
            $0.setSubtitleDelay(0)
        },
    ]
    static let subtitleSync = [
        Self(title: "Mark When Line Is Heard", shortcuts: [.init("h", .shift)]) {
            $0.markSoundTime()
        },
        Self(title: "Mark When Line Is Shown", shortcuts: [.init("j", .shift)]) {
            $0.markSubtitleTime()
        },
        Self(title: "Match Marked Times", shortcuts: [.init("k", .shift)]) { $0.applyMarkedTimes() },
    ]
    static let subtitleSizes = [
        Self(title: "Bigger Subtitles", shortcuts: [], needsVideo: false) {
            $0.setSubtitleScale($0.subtitles.style.scale + 0.1)
        },
        Self(title: "Smaller Subtitles", shortcuts: [], needsVideo: false) {
            $0.setSubtitleScale($0.subtitles.style.scale - 0.1)
        },
        Self(title: "Normal Subtitle Size", shortcuts: [], needsVideo: false) {
            $0.setSubtitleScale(1)
        },
    ]

    // MARK: - Video

    static let fullScreen = Self(
        title: "Full Screen", shortcuts: [.init("f", .command)], needsVideo: false
    ) { _ in PlayerWindow.toggleFullScreen() }
    static let windowSizes = [
        Self(title: "Half Size", shortcuts: [.init("0", .command)]) { PlayerWindow.fit($0, scale: 0.5) },
        Self(title: "Actual Size", shortcuts: [.init("1", .command)]) { PlayerWindow.fit($0, scale: 1) },
        Self(title: "Double Size", shortcuts: [.init("2", .command)]) { PlayerWindow.fit($0, scale: 2) },
    ]
    static let shapes = [
        Self(title: "Next Aspect Ratio", shortcuts: [.init("a")]) {
            $0.cycleShape(PictureShape.stretches)
        },
        Self(title: "Next Crop", shortcuts: [.init("c")]) { $0.cycleShape(PictureShape.crops) },
        Self(title: "Fill the Window or Fit", shortcuts: [.init("o")]) {
            $0.setShape($0.shape == .filled ? .original : .filled)
        },
    ]
    static let zooms = [
        Self(title: "Zoom In", shortcuts: [.init("z")], repeats: true) { $0.changeZoom(by: 0.25) },
        Self(title: "Zoom Out", shortcuts: [.init("z", .shift)], repeats: true) {
            $0.changeZoom(by: -0.25)
        },
    ]
    static let snapshot = Self(title: "Save Snapshot", shortcuts: [.init("s", [.command, .option])]) {
        $0.saveSnapshot()
    }

    static let shortcutList = Self(
        title: "Keyboard Shortcuts", shortcuts: [.init("/", .command)], needsVideo: false
    ) { $0.dialog = .shortcuts }

    static let sections: [(title: String, commands: [PlayerCommand])] = [
        (
            "Playback",
            [playPause, stop, nextEpisode, previousFile, nextFile] + jumps + [jumpToTime] + frames + chapters
                + speeds + loops
        ),
        ("Audio", volumes + [mute, nextAudioTrack] + audioDelays),
        ("Subtitles", [addSubtitles, findSubtitles, syncSubtitles] + subtitleTracks + subtitleDelays + subtitleSync + subtitleSizes),
        ("Video", [fullScreen] + windowSizes + shapes + zooms + [snapshot]),
        ("Help", [shortcutList]),
    ]

    private static let byShortcut: [Shortcut: PlayerCommand] = Dictionary(
        sections.flatMap(\.commands).flatMap { command in command.shortcuts.map { ($0, command) } },
        uniquingKeysWith: { first, _ in
            assertionFailure("Two commands share a shortcut: \(first.title)")
            return first
        })

    static func matching(_ event: NSEvent) -> PlayerCommand? {
        guard let key = event.charactersIgnoringModifiers?.lowercased().first else { return nil }
        var modifiers: EventModifiers = []
        if event.modifierFlags.contains(.command) { modifiers.insert(.command) }
        if event.modifierFlags.contains(.option) { modifiers.insert(.option) }
        if event.modifierFlags.contains(.control) { modifiers.insert(.control) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.shift) }
        return byShortcut[Shortcut(KeyEquivalent(key), modifiers)]
    }

    private static func skip(_ seconds: Double, _ title: String, _ shortcuts: [Shortcut]) -> Self {
        Self(title: title, shortcuts: shortcuts, repeats: true) { $0.skip(by: seconds) }
    }
}

extension PlayerCommand.Shortcut {
    var label: String {
        var text = ""
        if modifiers.contains(.control) { text += "⌃" }
        if modifiers.contains(.option) { text += "⌥" }
        if modifiers.contains(.shift) { text += "⇧" }
        if modifiers.contains(.command) { text += "⌘" }
        switch key {
        case KeyEquivalent.space.character: text += "Space"
        case KeyEquivalent.leftArrow.character: text += "←"
        case KeyEquivalent.rightArrow.character: text += "→"
        case KeyEquivalent.upArrow.character: text += "↑"
        case KeyEquivalent.downArrow.character: text += "↓"
        default: text += key.uppercased()
        }
        return text
    }
}
