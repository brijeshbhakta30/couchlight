import SwiftUI

@main
struct CouchlightApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window(AppInfo.displayName, id: PlayerWindow.identifier) {
            PlayerView()
                #if DEBUG
                    .task { await PlaybackCheck.runIfRequested() }
                    .task { await LibraryCheck.runIfRequested() }
                #endif
        }
        .defaultSize(width: 1100, height: 680)
        .commands { PlayerMenus(player: .shared) }

        Window("Library", id: LibraryView.windowID) { LibraryView() }
            .defaultSize(width: 720, height: 620)
            .keyboardShortcut("l")
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        PlayerInput.start()
        PlayerWindow.stopWhenClosed()
        LibraryModel.shared.start()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { PlayerModel.shared.stop() }
}
