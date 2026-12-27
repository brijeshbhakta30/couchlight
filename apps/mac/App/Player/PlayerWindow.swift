import AppKit

/// The parts of the player that act on its window.
@MainActor
enum PlayerWindow {
    static let identifier = "main"

    /// Found by the scene's name. Sheets, menus and file panels are windows too.
    static var current: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(identifier) == true }
    }

    /// Set by the player view, because only SwiftUI can open a window that was closed.
    static var openWindow: () -> Void = {}

    /// Opens the window if it was closed, and brings it to the front.
    static func show() {
        if current?.isVisible != true { openWindow() }
        current?.makeKeyAndOrderFront(nil)
    }

    /// Stops the video when its window closes. The app can keep running with the Library open.
    static func stopWhenClosed() {
        NotificationCenter.default.addObserver(
            forName: NSWindow.willCloseNotification, object: nil, queue: .main
        ) { notification in
            let closing = (notification.object as? NSWindow).map(ObjectIdentifier.init)
            MainActor.assumeIsolated {
                if let window = current, ObjectIdentifier(window) == closing { PlayerModel.shared.stop() }
            }
        }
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
