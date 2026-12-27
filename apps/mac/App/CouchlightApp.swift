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

    /// mpv must be shut down before the app exits, and never while blocking the main thread.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let client = PlayerModel.shared.client else { return .terminateNow }
        Task {
            await client.shutDown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
