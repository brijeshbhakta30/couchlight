import AetherEngine
import CouchlightCore
import SwiftUI

/// The player's menus in the menu bar.
struct PlayerMenus: Commands {
    let player: PlayerModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Open…") { PlayerWindow.chooseVideo() }.keyboardShortcut("o")
            RecentMenu(player: player)
            Divider()
            Button("Add Library Folder…") { LibraryModel.shared.chooseFolder() }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            Button("Library Folders…") { LibraryNavigator.shared.showsFolders = true }
            Button("Rescan Library") { LibraryModel.shared.rescan() }
        }
        CommandGroup(before: .toolbar) {
            Button("Search Library") { LibraryNavigator.shared.search() }
                .keyboardShortcut("f", modifiers: [.command, .option])
                .disabled(player.hasVideo)
            Button("Show Library") {
                player.stop()
                LibraryNavigator.shared.goHome()
            }
            .keyboardShortcut("l")
            Button("About This Movie") {
                LibraryNavigator.shared.describing = LibraryNavigator.shared.selectedMovie
            }
            .keyboardShortcut("i")
            .disabled(player.hasVideo || LibraryNavigator.shared.selectedMovie == nil)
        }
        CommandMenu("Playback") {
            CommandButton(.playPause)
            CommandButton(.stop)
            Divider()
            CommandButton(.nextEpisode)
            CommandButton(.previousFile)
            CommandButton(.nextFile)
            Divider()
            CommandButtons(PlayerCommand.jumps)
            CommandButton(.jumpToTime)
            Divider()
            CommandButtons(PlayerCommand.frames)
            Divider()
            CommandButtons(PlayerCommand.chapters)
            ChapterMenu(player: player)
            Divider()
            SpeedMenu(player: player)
            CommandButtons(PlayerCommand.loops)
        }
        CommandMenu("Audio") {
            CommandButtons(PlayerCommand.volumes)
            CommandButton(.mute)
            Divider()
            AudioMenuItems(player: player)
        }
        CommandMenu("Subtitles") { SubtitleMenuItems(player: player) }
        CommandMenu("Video") {
            CommandButton(.fullScreen)
            CommandButtons(PlayerCommand.windowSizes)
            Divider()
            ShapeMenus(player: player)
            CommandButtons(PlayerCommand.shapes)
            CommandButtons(PlayerCommand.zooms)
            Divider()
            CommandButton(.snapshot)
        }
        CommandGroup(replacing: .help) { CommandButton(.shortcutList) }
    }
}

/// A menu item for one command, showing its shortcut.
struct CommandButton: View {
    let command: PlayerCommand

    init(_ command: PlayerCommand) { self.command = command }

    var body: some View {
        // Plain keys belong to the player. In the library, arrows move the selection.
        let shortcut = command.shortcuts.first {
            PlayerModel.shared.hasVideo || !$0.modifiers.intersection([.command, .control]).isEmpty
        }
        Button(command.title) { command.run(.shared) }
            .keyboardShortcut(
                shortcut.map { KeyboardShortcut(KeyEquivalent($0.key), modifiers: $0.modifiers) }
            )
            .disabled(command.needsVideo && !PlayerModel.shared.hasVideo)
    }
}

struct CommandButtons: View {
    let commands: [PlayerCommand]

    init(_ commands: [PlayerCommand]) { self.commands = commands }

    var body: some View { ForEach(commands) { CommandButton($0) } }
}

/// The track list and delay controls, shared by the menu bar and the player's own controls.
struct AudioMenuItems: View {
    let player: PlayerModel

    var body: some View {
        if player.audioTracks.isEmpty { Text("No audio tracks") }
        ForEach(player.audioTracks) { track in
            Toggle(track.title, isOn: .choice(track.id == player.audioTrackID) { player.selectAudio(track) })
        }
        CommandButton(.nextAudioTrack)
        Divider()
        Text("Audio is \(PlayerModel.describe(delay: player.audioDelay))")
        CommandButtons(PlayerCommand.audioDelays)
    }
}

struct SubtitleMenuItems: View {
    let player: PlayerModel

    var body: some View {
        Toggle("Off", isOn: .choice(player.subtitleTrackID == nil) { player.selectSubtitles(nil) })
            .disabled(!player.hasVideo)
        ForEach(player.subtitleTracks) { track in
            Toggle(
                track.title,
                isOn: .choice(track.id == player.subtitleTrackID) { player.selectSubtitles(track) })
        }
        CommandButton(.addSubtitles)
        CommandButton(.findSubtitles)
        Divider()
        CommandButtons(PlayerCommand.subtitleTracks)
        Divider()
        Text("Subtitles are \(PlayerModel.describe(delay: player.subtitles.timing.delay))")
        CommandButton(.syncSubtitles)
        CommandButtons(PlayerCommand.subtitleDelays)
        Menu("Match a Line") { CommandButtons(PlayerCommand.subtitleSync) }
        Divider()
        if let encoding = player.currentFile?.prepared.encoding {
            Menu("Text Encoding") {
                ForEach(SubtitleEncoding.allCases, id: \.self) { choice in
                    Toggle(choice.title, isOn: .choice(choice == encoding) { player.setEncoding(choice) })
                }
            }
        }
        CommandButtons(PlayerCommand.subtitleSizes)
    }
}

struct SpeedMenuItems: View {
    let player: PlayerModel

    var body: some View {
        ForEach(player.speeds, id: \.self) { speed in
            Toggle(
                speed == 1 ? "Normal" : "\(speed.formatted())×",
                isOn: .choice(speed == player.speed) { player.setSpeed(speed) })
        }
    }
}

private struct SpeedMenu: View {
    let player: PlayerModel

    var body: some View {
        Menu("Speed") {
            SpeedMenuItems(player: player)
            Divider()
            CommandButtons(PlayerCommand.speeds)
        }
        .disabled(!player.hasVideo)
    }
}

private struct ChapterMenu: View {
    let player: PlayerModel

    var body: some View {
        Menu("Chapters") {
            ForEach(player.chapters) { chapter in
                Button(
                    "\(Timecode.format(chapter.startSeconds))  "
                        + (chapter.name.isEmpty ? "Chapter \(chapter.id + 1)" : chapter.name)
                ) { player.open(chapter) }
            }
        }
        .disabled(player.chapters.isEmpty)
    }
}

private struct ShapeMenus: View {
    let player: PlayerModel

    var body: some View {
        Menu("Aspect Ratio") { choices([.original] + PictureShape.stretches) }
            .disabled(!player.hasVideo)
        Menu("Crop") { choices([.original] + PictureShape.crops + [.filled]) }
            .disabled(!player.hasVideo)
    }

    private func choices(_ shapes: [PictureShape]) -> some View {
        ForEach(shapes, id: \.self) { shape in
            Toggle(shape.title, isOn: .choice(shape == player.shape) { player.setShape(shape) })
        }
    }
}

private struct RecentMenu: View {
    let player: PlayerModel

    var body: some View {
        // Reading the current file makes the list refresh whenever another one is opened.
        let _ = player.url
        let recent = NSDocumentController.shared.recentDocumentURLs
        Menu("Open Recent") {
            ForEach(recent, id: \.self) { url in
                Button(url.lastPathComponent) { player.open(url) }
            }
            Divider()
            Button("Clear Menu") { NSDocumentController.shared.clearRecentDocuments(nil) }
        }
        .disabled(recent.isEmpty)
    }
}

extension Binding<Bool> {
    /// A menu item with a tick that shows a state, and runs an action when chosen.
    @MainActor
    static func choice(_ isOn: Bool, _ choose: @escaping @MainActor () -> Void) -> Self {
        Binding(get: { isOn }, set: { _ in choose() })
    }
}
