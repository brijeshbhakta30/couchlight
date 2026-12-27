import SwiftUI

/// The six themes to choose from. Used in Settings and at the top of the library.
struct ThemePicker: View {
    @Bindable private var themes = ThemeModel.shared

    var body: some View {
        let shown = themes.followsSystem ? Theme.all.filter(\.isDark) : Theme.all
        let chosen = themes.followsSystem ? themes.dark : themes.chosen
        VStack(alignment: .leading, spacing: 16) {
            LazyVGrid(columns: Array(repeating: GridItem(spacing: 14), count: 3), spacing: 14) {
                ForEach(shown, id: \.name) { theme in
                    Button { themes.chosen = theme } label: {
                        ThemePreview(theme: theme, isChosen: theme == chosen)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(theme.name)
                    .accessibilityAddTraits(theme == chosen ? .isSelected : [])
                }
            }
            Toggle("Follow macOS", isOn: $themes.followsSystem)
            Text("Uses Paper while macOS is light, and the theme chosen here while it is dark.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

/// The library in miniature, in a theme's own colours.
private struct ThemePreview: View {
    let theme: Theme
    let isChosen: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                ForEach(0..<4, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 4).fill(theme.surface)
                        .overlay(alignment: .bottom) {
                            Capsule().fill(index == 1 ? theme.accent : theme.mutedText).frame(height: 3).padding(5)
                        }
                        .aspectRatio(2 / 3, contentMode: .fit)
                }
            }
            HStack {
                Text(theme.name).font(.callout.weight(.semibold)).foregroundStyle(theme.text)
                Spacer()
                if isChosen {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(theme.accent)
                } else {
                    Capsule().fill(theme.accent).frame(width: 22, height: 10)
                }
            }
        }
        .padding(10)
        .background(theme.background, in: .rect(cornerRadius: 10))
        .overlay {
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isChosen ? theme.accent : theme.mutedText.opacity(0.4), lineWidth: isChosen ? 3 : 1)
        }
        .contentShape(.rect)
    }
}

/// Themes and Settings, at the top of the library's screens.
struct AppButtons: View {
    @State private var showsThemes = false

    var body: some View {
        Button { showsThemes.toggle() } label: { icon("Themes", "paintpalette") }
            .help("Themes")
            .popover(isPresented: $showsThemes, arrowEdge: .bottom) {
                ThemePicker()
                    .padding(18)
                    .frame(width: 440)
                    .foregroundStyle(ThemeModel.shared.current.text)
                    .tint(ThemeModel.shared.current.accent)
                    .preferredColorScheme(ThemeModel.shared.current.isDark ? .dark : .light)
            }
        SettingsLink { icon("Settings", "gearshape") }
            .help("Settings (⌘,)")
    }

    private func icon(_ title: String, _ image: String) -> some View {
        Label(title, systemImage: image).labelStyle(.iconOnly)
    }
}
