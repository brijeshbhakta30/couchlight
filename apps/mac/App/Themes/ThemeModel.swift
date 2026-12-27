import AppKit
import Combine
import Observation

/// Which theme the app uses: one the user chose, or one that follows macOS between light and dark.
@MainActor
@Observable
final class ThemeModel {
    static let shared = ThemeModel()

    /// The theme to use, or the dark one while following macOS.
    var chosen: Theme {
        didSet { UserDefaults.standard.set(chosen.name, forKey: "theme") }
    }
    var followsSystem: Bool {
        didSet { UserDefaults.standard.set(followsSystem, forKey: "themeFollowsSystem") }
    }
    private var isSystemDark = true
    @ObservationIgnored private var following: AnyCancellable?

    /// Paper by day, and the chosen dark theme by night.
    var current: Theme {
        guard followsSystem else { return chosen }
        return isSystemDark ? dark : .paper
    }
    /// Paper cannot be the night theme.
    var dark: Theme { chosen.isDark ? chosen : .lamplight }

    private init() {
        let saved = UserDefaults.standard.string(forKey: "theme")
        chosen = Theme.all.first { $0.name == saved } ?? .lamplight
        followsSystem = UserDefaults.standard.bool(forKey: "themeFollowsSystem")
        // The windows have an appearance of their own. The app's is macOS's.
        following = NSApplication.shared.publisher(for: \.effectiveAppearance).sink { [weak self] appearance in
            let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
            MainActor.assumeIsolated { self?.isSystemDark = isDark }
        }
    }
}
