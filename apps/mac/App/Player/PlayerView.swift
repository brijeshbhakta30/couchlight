import AetherEngine
import CouchlightCore
import SwiftUI

/// The player: the video, its subtitles, and controls that fade out while it plays.
struct PlayerView: View {
    @State private var player = PlayerModel.shared
    @State private var isPointerActive = true
    @State private var isOverControls = false
    @State private var isMenuOpen = false
    @State private var hideTimer: Task<Void, Never>?
    @State private var typedTime = ""
    /// A click that may still turn out to be the first half of a double-click.
    @State private var pendingClick: Task<Void, Never>?
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        ZStack(alignment: .bottom) {
            VideoStage(player: player, coveredHeight: player.hasVideo && showsControls ? 80 : 0)
                .contentShape(.rect)
                .onTapGesture { clicked() }
            if player.hasVideo {
                PlayerControls(player: player)
                    .onHover { isOverControls = $0 }
                    .opacity(showsControls ? 1 : 0)
                    // Keep hidden controls out of the way of clicks, but not of VoiceOver.
                    .allowsHitTesting(showsControls)
                    .animation(reducesMotion ? nil : .easeOut(duration: 0.2), value: showsControls)
            }
        }
        .overlay(alignment: .topLeading) { backButton }
        .overlay { message }
        .overlay(alignment: .topTrailing) { notice }
        .overlay(alignment: .topTrailing) {
            if player.showsSync {
                // Below the short messages, and clear of the subtitles.
                SubtitleSyncPanel(player: player).padding(.top, 72).padding(.trailing, 20).onHover { isOverControls = $0 }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if let next = player.nextEpisode, player.countdown != nil {
                NextEpisodeCard(player: player, next: next)
                    .padding(20)
                    .padding(.bottom, showsControls ? 90 : 0)
                    .onHover { isOverControls = $0 }
            }
        }
        .background(.black)
        .onContinuousHover { phase in
            switch phase {
            case .active: pointerMoved()
            case .ended: isPointerActive = false
            }
        }
        // Start counting when the video does, in case the pointer never moves.
        .onChange(of: player.isPlaying) { pointerMoved() }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didBeginTrackingNotification)) {
            _ in isMenuOpen = true
        }
        .onReceive(NotificationCenter.default.publisher(for: NSMenu.didEndTrackingNotification)) { _ in
            isMenuOpen = false
            pointerMoved()
        }
        .alert("Jump to Time", isPresented: isShowing(.jumpToTime)) {
            TextField("1:02:03", text: $typedTime)
            Button("Jump") {
                if let time = Timecode.parse(typedTime) {
                    player.seek(to: time, exact: true)
                } else {
                    player.show("Type a time such as 1:30")
                }
                typedTime = ""
            }
            Button("Cancel", role: .cancel) { typedTime = "" }
        } message: {
            Text("Type a time such as 1:30 or 1:02:03.")
        }
        .sheet(isPresented: isShowing(.shortcuts)) { ShortcutList() }
    }

    private var showsControls: Bool {
        !player.isPlaying || isPointerActive || isOverControls || isMenuOpen
    }

    /// One click pauses or plays, two switch full screen. Waiting for the whole double-click time
    /// would make pausing feel slow, so a slow second click undoes the first one instead.
    private func clicked() {
        guard NSApp.currentEvent?.clickCount ?? 1 < 2 else {
            if let pendingClick { pendingClick.cancel() } else { player.togglePause() }
            pendingClick = nil
            return PlayerWindow.toggleFullScreen()
        }
        pendingClick?.cancel()
        pendingClick = Task {
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            pendingClick = nil
            if player.hasVideo { player.togglePause() }
        }
    }

    private func pointerMoved() {
        isPointerActive = true
        hideTimer?.cancel()
        hideTimer = Task {
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            isPointerActive = false
            if !showsControls { NSCursor.setHiddenUntilMouseMoves(true) }
        }
    }

    private func isShowing(_ dialog: PlayerModel.Dialog) -> Binding<Bool> {
        Binding(
            get: { player.dialog == dialog },
            set: { if !$0, player.dialog == dialog { player.dialog = nil } })
    }

    private var backButton: some View {
        Button { player.stop() } label: {
            Label("Library", systemImage: "chevron.left")
                .font(.title3.weight(.semibold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .help("Back to the library")
        .padding(20)
        .onHover { isOverControls = $0 }
        .opacity(showsControls ? 1 : 0)
        .allowsHitTesting(showsControls)
        .animation(reducesMotion ? nil : .easeOut(duration: 0.2), value: showsControls)
    }

    @ViewBuilder private var message: some View {
        if let error = player.errorMessage {
            PlaybackProblemView(message: error, url: player.url)
        } else if player.state == .loading || player.state == .idle {
            ProgressView().environment(\.colorScheme, .dark)
        }
    }

    @ViewBuilder private var notice: some View {
        if let text = player.notice {
            Text(text)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(.black.opacity(0.6), in: .rect(cornerRadius: 8))
                .padding(20)
                .allowsHitTesting(false)
        }
    }
}

/// The picture and its subtitles, fitted, cropped or zoomed into the window.
private struct VideoStage: View {
    let player: PlayerModel
    /// The height of the controls, while they show.
    let coveredHeight: Double

    var body: some View {
        GeometryReader { geometry in
            let layout = PictureLayout(
                video: player.subtitles.displaySize, window: geometry.size, shape: player.shape,
                zoom: player.zoom)
            ZStack {
                Color.black
                if let engine = player.engine {
                    AetherPlayerSurface(engine: engine)
                        .frame(width: layout.picture.width, height: layout.picture.height)
                        // A plain clip. A mask could cost HDR and battery life.
                        .frame(width: layout.visible.width, height: layout.visible.height)
                        .clipped()
                        .position(x: layout.visible.midX, y: layout.visible.midY)
                        .onChange(of: isStretched, initial: true) {
                            engine.videoGravity = isStretched ? .resize : .resizeAspect
                        }
                }
                SubtitleOverlay(
                    model: player.subtitles, layout: layout,
                    lift: max(0, layout.visible.maxY - (geometry.size.height - coveredHeight)))
            }
        }
        .clipped()
    }

    private var isStretched: Bool {
        if case .stretched = player.shape { true } else { false }
    }
}

/// Every shortcut, from the same table that handles the keys.
private struct ShortcutList: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 0) {
            List {
                ForEach(PlayerCommand.sections, id: \.title) { section in
                    Section(section.title) {
                        ForEach(section.commands.filter { !$0.shortcuts.isEmpty }) { command in
                            row(command.title, command.keys.joined(separator: "  or  "))
                        }
                    }
                }
                Section("Mouse and trackpad") {
                    row("Play or pause", "Click")
                    row("Volume", "Scroll up or down")
                    row("Seek", "Scroll sideways")
                    row("Subtitle size", "⌘ and scroll")
                    row("Full screen", "Double-click")
                }
                Section("Library") {
                    row("Search", "Start typing")
                    row("Move around", "← → ↑ ↓")
                    row("Open or play", "Return")
                    row("Play the next episode when offered", "Return")
                    row("Leave full screen, the video or a show", "Esc")
                }
            }
            Button("Done") { dismiss() }.keyboardShortcut(.defaultAction).padding()
        }
        .frame(width: 460, height: 560)
    }

    private func row(_ title: String, _ keys: String) -> some View {
        LabeledContent(title) { Text(keys).monospaced() }
    }
}
