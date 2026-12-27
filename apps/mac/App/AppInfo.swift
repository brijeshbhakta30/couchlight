import Foundation

/// The app's name as set in `project.yml`, so renaming it means changing one file.
enum AppInfo {
    static let displayName =
        Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String
        ?? ProcessInfo.processInfo.processName
}
