import AetherEngine
import SwiftUI
import UniformTypeIdentifiers

/// The bare playback test window from Milestone 1. The full player replaces it in Milestone 7.
struct PlayerView: View {
    @State private var player = PlayerModel.shared
    @State private var isChoosingFile = false

    var body: some View {
        VStack(spacing: 0) {
            video
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(.black)
                .overlay { SubtitleOverlay(model: player.subtitles) }
                .overlay { message }
            controls
        }
        .frame(minWidth: 640, minHeight: 400)
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.space) { player.togglePause(); return .handled }
        .onKeyPress(.leftArrow) { player.skip(by: -10); return .handled }
        .onKeyPress(.rightArrow) { player.skip(by: 10); return .handled }
        .onKeyPress("c") { player.nextSubtitleTrack(); return .handled }
        .onKeyPress("m") { player.toggleMute(); return .handled }
        .onKeyPress("f") { NSApp.keyWindow?.toggleFullScreen(nil); return .handled }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            player.open(url)
            return true
        }
        .fileImporter(isPresented: $isChoosingFile, allowedContentTypes: [.item]) { result in
            if case .success(let url) = result { player.open(url) }
        }
    }

    @ViewBuilder private var video: some View {
        if let engine = player.engine { AetherPlayerSurface(engine: engine) } else { Color.black }
    }

    @ViewBuilder private var message: some View {
        if let error = player.errorMessage {
            Text(error).padding().background(.regularMaterial, in: .rect(cornerRadius: 8))
        } else if player.fileName == nil {
            Button("Open a video") { isChoosingFile = true }.controlSize(.large)
        }
    }

    private var controls: some View {
        HStack(spacing: 12) {
            Button("Open…") { isChoosingFile = true }.keyboardShortcut("o")
            Button(player.isPlaying ? "Pause" : "Play") { player.togglePause() }
                .disabled(player.fileName == nil)
            Text(Self.time(player.position)).monospacedDigit()
            Slider(
                value: Binding(get: { player.position }, set: { player.seek(to: $0) }),
                in: 0...max(player.duration, 1)
            )
            .accessibilityLabel("Position")
            Text(Self.time(player.duration)).monospacedDigit()
            Button("Subtitles: \(player.subtitleTrackName ?? "off")") { player.nextSubtitleTrack() }
        }
        .padding(10)
    }

    private static func time(_ seconds: Double) -> String {
        Duration.seconds(seconds).formatted(.time(pattern: .hourMinuteSecond))
    }
}
