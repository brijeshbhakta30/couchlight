import SwiftUI

@main
struct CouchlightApp: App {
    var body: some Scene {
        Window(AppInfo.displayName, id: "main") {
            Text(AppInfo.displayName)
                .font(.largeTitle)
                .frame(minWidth: 800, maxWidth: .infinity, minHeight: 500, maxHeight: .infinity)
        }
    }
}
