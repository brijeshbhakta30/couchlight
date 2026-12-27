import AppKit

/// The parts of the player that act on its window.
@MainActor
enum PlayerWindow {
    static let identifier = "main"

    /// Found by the scene's name. Sheets, menus and file panels are windows too.
    static var current: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(identifier) == true }
    }

    static var isFullScreen: Bool { current?.styleMask.contains(.fullScreen) == true }

    static func toggleFullScreen() { current?.toggleFullScreen(nil) }

    /// Resizes the window to a multiple of the video's own size, as far as the screen allows.
    static func fit(_ player: PlayerModel, scale: Double) {
        let video = player.subtitles.displaySize
        guard let window = current, !isFullScreen, video.width > 0, let screen = window.screen
        else { return }
        // The video's size is in pixels, and the window's in points.
        let pixels = window.backingScaleFactor
        var size = CGSize(width: video.width * scale / pixels, height: video.height * scale / pixels)
        let available = window.contentRect(forFrameRect: screen.visibleFrame).size
        let shrink = min(1, available.width / size.width, available.height / size.height)
        size = CGSize(width: size.width * shrink, height: size.height * shrink)
        let centre = CGPoint(x: window.frame.midX, y: window.frame.midY)
        var frame = window.frameRect(forContentRect: CGRect(origin: .zero, size: size))
        frame.origin = CGPoint(x: centre.x - frame.width / 2, y: centre.y - frame.height / 2)
        window.setFrame(window.constrainFrameRect(frame, to: screen), display: true, animate: true)
    }

    static func chooseVideo() {
        choose("Choose a video to play.") { PlayerModel.shared.open($0) }
    }

    static func chooseSubtitles() {
        choose("Choose a subtitle file.") { PlayerModel.shared.addSubtitles($0) }
    }

    private static func choose(_ message: String, then use: @escaping (URL) -> Void) {
        let panel = NSOpenPanel()
        panel.message = message
        panel.directoryURL = PlayerModel.shared.url?.deletingLastPathComponent()
        panel.begin { response in
            if response == .OK, let url = panel.url { use(url) }
        }
    }
}
