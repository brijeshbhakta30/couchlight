import CouchlightCore
import SwiftUI

struct SettingsView: View {
    var body: some View {
        TabView {
            ArtworkSettings().tabItem { Label("Artwork", systemImage: "photo") }
            SubtitleSettings().tabItem { Label("Subtitles", systemImage: "captions.bubble") }
            SubtitleSearchSettings().tabItem { Label("Subtitle Search", systemImage: "magnifyingglass") }
            AboutView().tabItem { Label("About", systemImage: "info.circle") }
        }
        .frame(width: 560, height: 420)
    }
}

private struct ArtworkSettings: View {
    @State private var artwork = ArtworkModel.shared
    @State private var key = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Posters and descriptions").font(.headline)
            Text(
                "They come from TMDB, which needs a free key of your own. \(AppInfo.displayName) sends TMDB only titles, years, and season and episode numbers. The key is kept in your Keychain."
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
    var body: some View {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        VStack(spacing: 12) {
            Text(AppInfo.displayName).font(.largeTitle.bold())
            if let version { Text("Version \(version)").foregroundStyle(.secondary) }
            Spacer()
            // TMDB's terms ask for its logo and this sentence.
            Image("TMDB").resizable().scaledToFit().frame(height: 16).accessibilityLabel("TMDB")
            Text("This product uses the TMDB API but is not endorsed or certified by TMDB.")
                .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
        }
        .padding(28)
        .frame(maxWidth: .infinity)
    }
}
