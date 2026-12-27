import CouchlightCore
import SwiftUI

/// The bar over the bottom of the video.
struct PlayerControls: View {
    let player: PlayerModel

    var body: some View {
        VStack(spacing: 6) {
            Scrubber(player: player)
            HStack(spacing: 14) {
                icon("Previous video in folder", "backward.end.fill") { player.openNeighbour(-1) }
                icon("Back 10 seconds", "gobackward.10") { player.skip(by: -10) }
                icon(player.isPlaying ? "Pause" : "Play", player.isPlaying ? "pause.fill" : "play.fill") {
                    player.togglePause()
                }
                .font(.title)
                .frame(width: 28)
                icon("Forward 10 seconds", "goforward.10") { player.skip(by: 10) }
                if player.nextEpisode == nil {
                    icon("Next video in folder", "forward.end.fill") { player.openNeighbour(1) }
                } else {
                    icon("Next episode", "forward.end.fill") { player.playNext() }
                }
                volume
                Spacer(minLength: 0)
                menu(player.speed == 1 ? "Speed" : "\(player.speed.formatted())×", "gauge.with.needle") {
                    SpeedMenuItems(player: player)
                }
                menu("Audio", "waveform") { AudioMenuItems(player: player) }
                menu("Subtitles", "captions.bubble") { SubtitleMenuItems(player: player) }
                icon("Full screen", "arrow.up.left.and.arrow.down.right") {
                    PlayerWindow.toggleFullScreen()
                }
            }
        }
        .font(.title3)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .padding(.horizontal, 20)
        .padding(.top, 40)
        .padding(.bottom, 14)
        .background {
            LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .top, endPoint: .bottom)
        }
        .environment(\.colorScheme, .dark)
    }

    private var volume: some View {
        HStack(spacing: 6) {
            icon(
                player.isMuted ? "Turn sound on" : "Mute",
                player.isMuted || player.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill"
            ) { player.toggleMute() }
            .frame(width: 26)
            Slider(
                value: Binding(
                    get: { player.isMuted ? 0 : player.volume }, set: { player.setVolume($0) }),
                in: 0...1
            )
            .controlSize(.small)
            .frame(width: 80)
            .accessibilityLabel("Volume")
        }
    }

    private func icon(_ title: String, _ symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).contentShape(.rect)
        }
        .help(title)
    }

    private func menu(
        _ title: String, _ symbol: String, @ViewBuilder items: () -> some View
    ) -> some View {
        Menu(content: items) {
            Label(title, systemImage: symbol).labelStyle(.titleAndIcon).font(.body)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .fixedSize()
    }
}

/// Its own view, so the moving time does not redraw the buttons and menus.
private struct Scrubber: View {
    let player: PlayerModel

    var body: some View {
        HStack(spacing: 10) {
            Text(Timecode.format(player.position)).accessibilityLabel("Time played")
            Slider(
                value: Binding(get: { player.position }, set: { player.seek(to: $0) }),
                in: 0...max(player.duration, 1)
            )
            .controlSize(.small)
            .disabled(player.duration <= 0)
            .accessibilityLabel("Position")
            .accessibilityValue(Timecode.format(player.position))
            Text("-" + Timecode.format(player.duration - player.position))
                .accessibilityLabel("Time left")
        }
        .font(.callout.monospacedDigit())
    }
}
