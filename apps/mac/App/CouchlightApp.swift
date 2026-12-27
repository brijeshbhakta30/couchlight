import SwiftUI

@main
struct CouchlightApp: App {
    @NSApplicationDelegateAdaptor private var delegate: AppDelegate

    var body: some Scene {
        Window(AppInfo.displayName, id: "main") {
            PlayerView()
                #if DEBUG
                    .task { await PlaybackCheck.runIfRequested() }
                #endif
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { PlayerModel.shared.stop() }
}
