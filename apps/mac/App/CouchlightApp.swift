import SwiftUI

@main
struct CouchlightApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window(AppInfo.displayName, id: PlayerWindow.identifier) {
            PlayerView()
                #if DEBUG
                    .task { await PlaybackCheck.runIfRequested() }
                #endif
        }
        .defaultSize(width: 1100, height: 680)
        .commands { PlayerMenus(player: .shared) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) { PlayerInput.start() }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { PlayerModel.shared.stop() }
}
