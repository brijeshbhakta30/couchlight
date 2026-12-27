import AppKit

/// Handles keys and scrolling for the main window. Listening to the window's events, rather than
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

    private enum Key {
        static let escape: UInt16 = 53
        static let enter: UInt16 = 76
        static let `return`: UInt16 = 36
        static let left: UInt16 = 123, right: UInt16 = 124, down: UInt16 = 125, up: UInt16 = 126
    }

    /// Space and Tab are left alone, for people who use macOS's own keyboard navigation.
    private static func pressInLibrary(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .option, .control, .shift])
        let navigator = LibraryNavigator.shared
        // While searching, the search field has the keys.
        guard !navigator.isSearching else { return false }
        if modifiers.subtracting(.shift).isEmpty, let typed = event.characters?.first,
            typed.isLetter || typed.isNumber, !LibraryModel.shared.outline.folders.isEmpty
        {
            navigator.search(for: String(typed))
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case Key.left: navigator.move(.left)
        case Key.right: navigator.move(.right)
        case Key.up: navigator.move(.up)
        case Key.down: navigator.move(.down)
        case Key.return, Key.enter: if !event.isARepeat { navigator.activateSelection() }
        // At home, macOS handles it, which leaves full screen.
        case Key.escape: return navigator.goBack()
        default: return false
        }
        return true
    }

    private static func press(_ event: NSEvent) -> Bool {
        guard isForPlayer(event) else { return false }
        let player = PlayerModel.shared
        guard player.hasVideo else { return pressInLibrary(event) }
        if player.countdown != nil, [Key.return, Key.enter].contains(event.keyCode) {
            player.playNext()
            return true
        }
        if event.keyCode == Key.escape {
            if player.countdown != nil {
                player.declineNext()
                return true
            }
            if player.showsSync {
                player.showsSync = false
                return true
            }
            if PlayerWindow.isFullScreen { PlayerWindow.toggleFullScreen() } else { player.stop() }
            return true
        }
        guard let command = PlayerCommand.matching(event), player.hasVideo || !command.needsVideo
        else { return false }
        if !event.isARepeat || command.repeats { command.run(player) }
        return true
    }

    /// As in VLC: up and down for volume, sideways to seek, and Command for the subtitle size.
    private static func scroll(_ event: NSEvent) -> Bool {
        guard isForPlayer(event), PlayerModel.shared.hasVideo else { return false }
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
                player.setSubtitleScale(player.subtitles.style.scale + up * step / 200)
            } else {
                player.setVolume(player.volume + up * step / 400)
            }
        }
        return true
    }
}
