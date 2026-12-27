import CouchlightCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            PlaybackSettings().tabItem { Label("Playback", systemImage: "play.rectangle") }
            ThemeSettings().tabItem { Label("Appearance", systemImage: "paintpalette") }
            ArtworkSettings().tabItem { Label("Artwork", systemImage: "photo") }
            SubtitleSettings().tabItem { Label("Subtitles", systemImage: "captions.bubble") }
            SubtitleSearchSettings().tabItem { Label("Subtitle Search", systemImage: "magnifyingglass") }
            AboutView().tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 600, height: 440)
        .tint(ThemeModel.shared.current.accent)
        .preferredColorScheme(ThemeModel.shared.current.isDark ? .dark : .light)
    }
}

private struct PlaybackSettings: View {
    @AppStorage(PlayerModel.playsNextKey) private var playsNext = true

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Toggle("Play the next episode by itself", isOn: $playsNext)
            Text("After a ten second countdown, which you can cancel. Off, press N or the next button.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ThemeSettings: View {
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
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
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

private struct ArtworkSettings: View {
    @State private var artwork = ArtworkModel.shared
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Toggle(
                "Look up shows and movies online",
                isOn: Binding { artwork.looksUp == true } set: { artwork.setLooksUp($0) }
            )
            .font(.headline)
            Text(
                "Gets descriptions, ratings and pictures for shows from TVmaze, and descriptions of movies from Wikipedia. \(AppInfo.displayName) sends TVmaze the titles of your shows, and Wikipedia the titles and years of your movies. Nothing else is sent."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            Divider().padding(.vertical, 6)
            Text("Movie posters and ratings").font(.headline)
            Text(
                "These come from TMDB, which needs a free key of your own. It also helps with shows that TVmaze does not have. \(AppInfo.displayName) sends TMDB only titles, years, and season and episode numbers. The key is kept in your Keychain."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if artwork.keyState == .saved {
                HStack {
                    Label("Your key is saved", systemImage: "checkmark.circle.fill")
                    Spacer()
                    Button("Remove Key") { Task { await artwork.removeKey() } }
                }
            } else {
                HStack {
                    SecureField("API key or read access token", text: $key)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(save)
                    Button("Save", action: save).disabled(key.isEmpty || artwork.keyState == .checking)
                }
                if artwork.keyState == .checking { ProgressView().controlSize(.small) }
                if let problem = problem ?? (artwork.keyState == .rejected ? "TMDB no longer accepts your key." : nil) {
                    Label(problem, systemImage: "exclamationmark.triangle")
                }
                Link("Get a free key from TMDB", destination: URL(string: "https://www.themoviedb.org/settings/api")!)
            }
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func save() {
        Task {
            problem = await artwork.saveKey(key)
            if problem == nil { key = "" }
        }
    }
}

private struct SubtitleSettings: View {
    @Bindable private var subtitles = PlayerModel.shared.subtitles

    var body: some View {
        VStack(spacing: 14) {
            Text("The light is still on.\nSomeone must be home.")
                .modifier(SubtitleLook(style: subtitles.style, height: 360))
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, 12 + subtitles.style.raise * 100)
                .background(
                    LinearGradient(colors: [.gray, .brown], startPoint: .top, endPoint: .bottom),
                    in: .rect(cornerRadius: 8))
                .clipped()
                .accessibilityLabel("Example of how subtitles look")
            Form {
                Picker("Font", selection: $subtitles.style.font) {
                    Text("System").tag(String?.none)
                    Divider()
                    ForEach(NSFontManager.shared.availableFontFamilies, id: \.self) { Text($0).tag(Optional($0)) }
                }
                Picker("Colour", selection: $subtitles.style.color) {
                    ForEach(SubtitleStyle.TextColor.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Background", selection: $subtitles.style.background) {
                    ForEach(SubtitleStyle.Background.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Slider(value: $subtitles.style.scale, in: SubtitleModel.scales) { Text("Size") }
                Slider(value: $subtitles.style.raise, in: 0...0.4) { Text("Height") }
            }
            HStack {
                Spacer()
                Button("Use Defaults") { subtitles.style = SubtitleStyle() }
                    .disabled(subtitles.style == SubtitleStyle())
            }
        }
        .padding(24)
    }
}

private struct SubtitleSearchSettings: View {
    @AppStorage(SubtitleSearch.savesBesideVideoKey) private var savesBeside = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OpenSubtitlesAccount()
            Divider()
            Toggle("Save downloaded subtitles next to the video", isOn: $savesBeside)
            Text("Off, they are kept in \(AppInfo.displayName)’s own folder. A file that is already there is never replaced.")
                .font(.caption).foregroundStyle(.secondary)
            Spacer()
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct AboutView: View {
    @State private var showsLicences = false

    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        VStack(spacing: 12) {
            Text(AppInfo.displayName).font(.largeTitle.bold())
            if let version { Text("Version \(version)").foregroundStyle(.secondary) }
            Button("Open Source Licences") { showsLicences = true }
            Spacer()
            Text(
                "Shows: [TVmaze](https://www.tvmaze.com). Movie descriptions: [Wikipedia](https://en.wikipedia.org). Both are used under [CC BY-SA 4.0](https://creativecommons.org/licenses/by-sa/4.0/)."
            )
            .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            // TMDB's terms ask for its logo and this sentence.
            Image("TMDB").resizable().scaledToFit().frame(height: 16).accessibilityLabel("TMDB")
            Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
        .sheet(isPresented: $showsLicences) { LicencesView() }
    }
}
