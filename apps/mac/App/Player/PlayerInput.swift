import AppKit

/// Handles keys and scrolling for the player window. Listening to the window's events, rather than
/// using SwiftUI's `onKeyPress`, makes the shortcuts work whichever control was used last.
@MainActor
enum PlayerInput {
    private static var monitor: Any?
    private static var isScrollingSideways: Bool?

    static func start() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .scrollWheel]) { event in
            // Local monitors always run on the main thread.
            nonisolated(unsafe) let event = event
            let isHandled = MainActor.assumeIsolated {
                event.type == .keyDown ? press(event) : scroll(event)
            }
            return isHandled ? nil : event
        }
    }

    private static func isForPlayer(_ event: NSEvent) -> Bool {
        guard let window = event.window, window === PlayerWindow.current else { return false }
        return window.attachedSheet == nil && !(window.firstResponder is NSText)
    }

    private static func press(_ event: NSEvent) -> Bool {
        guard isForPlayer(event) else { return false }
        let player = PlayerModel.shared
        let escape: UInt16 = 53
        if event.keyCode == escape, PlayerWindow.isFullScreen {
            PlayerWindow.toggleFullScreen()
            return true
        }
        guard let command = PlayerCommand.matching(event), player.hasVideo || !command.needsVideo
        else { return false }
        if !event.isARepeat || command.repeats { command.run(player) }
        return true
    }

    /// As in VLC: up and down for volume, sideways to seek, and Command for the subtitle size.
    private static func scroll(_ event: NSEvent) -> Bool {
        guard isForPlayer(event) else { return false }
        // The glide after the fingers lift would keep changing the volume.
        guard event.momentumPhase.isEmpty else { return true }
        let player = PlayerModel.shared
        // With natural scrolling the numbers are reversed. Undo that, so up is always louder.
        let sign = event.isDirectionInvertedFromDevice ? -1.0 : 1.0
        let up = event.scrollingDeltaY * sign
        let right = -event.scrollingDeltaX * sign
        // Keep to the direction a trackpad gesture started in.
        if event.phase == .began || event.phase.isEmpty { isScrollingSideways = nil }
        if isScrollingSideways == nil, up != 0 || right != 0 { isScrollingSideways = abs(right) > abs(up) }
        let step = event.hasPreciseScrollingDeltas ? 1.0 : 10.0
        if isScrollingSideways == true {
            if right != 0 { player.skip(by: right * step / 5) }
        } else if up != 0 {
            if event.modifierFlags.contains(.command) {
                player.setSubtitleScale(player.subtitles.scale + up * step / 200)
            } else {
                player.setVolume(player.volume + up * step / 400)
            }
        }
        return true
    }
}
