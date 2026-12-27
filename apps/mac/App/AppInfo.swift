import Foundation

/// The app's name as set in `project.yml`, so renaming it means changing one file.
enum AppInfo {
    static let displayName =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName

    /// How the app introduces itself to the services it asks.
    static var userAgent: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        return "\(displayName) v\(version ?? "0")"
    }
}
