import CouchlightCore
import SwiftUI

/// Searches OpenSubtitles for one video, and downloads the subtitle the user picks.
struct SubtitleSearchView: View {
    let target: SubtitleSearch.Target
    @State private var model = SubtitleSearch.shared
    @State private var text = ""
    @AppStorage("subtitleSearchLanguage") private var language = SubtitleSearchView.usualLanguage
    @State private var results: [OnlineSubtitle] = []
    @State private var note: String?
    @State private var isSearching = false
    @State private var downloading: Int?
    @State private var saved: Set<Int> = []
    @State private var searching: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    private var fileName: String { target.url.deletingPathExtension().lastPathComponent }
    private static var usualLanguage: String {
        Locale.preferredLanguages.lazy.compactMap(LanguageTag.normalize).first ?? "en"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Find subtitles").font(.title2.bold())
            switch model.access {
            case .unknown, .checking: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .missing:
                OpenSubtitlesAccount()
                Spacer()
            case .ready: search
            }
            HStack {
                if case .ready = model.access { allowance }
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(theme.text)
        .padding(24)
        .frame(width: 640, height: 580)
        .background(theme.background)
        .task { await model.prepare() }
        .onAppear { text = fileName }
        .onChange(of: model.access, initial: true) { if case .ready = model.access { find() } }
        .onChange(of: language) { find() }
        .onDisappear { searching?.cancel() }
    }

    @ViewBuilder private var search: some View {
        HStack {
            TextField("Filename or title", text: $text).textFieldStyle(.roundedBorder).onSubmit(find)
            Picker("Language", selection: $language) {
                Text("All Languages").tag("")
                Divider()
                ForEach(Self.languages, id: \.code) { Text($0.name).tag($0.code) }
            }
            .labelsHidden()
            .frame(width: 160)
            Button("Search", action: find)
        }
        ScrollView {
            LazyVStack(spacing: 6) { ForEach(results) { row($0) } }
        }
        .overlay {
            if isSearching {
                ProgressView()
            } else if results.isEmpty, let note {
                Text(note).foregroundStyle(theme.mutedText).multilineTextAlignment(.center)
            }
        }
        if !results.isEmpty, let note { Label(note, systemImage: "exclamationmark.triangle") }
    }

    private var allowance: some View {
        Text(
            model.remaining.map { "\($0) downloads left today" }
                ?? "OpenSubtitles allows a few downloads a day, and more with a free account."
        )
        .font(.callout).foregroundStyle(theme.mutedText)
    }

    private func row(_ subtitle: OnlineSubtitle) -> some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(subtitle.release).font(.headline).lineLimit(2).textSelection(.enabled)
                Text(details(subtitle)).font(.callout).foregroundStyle(theme.mutedText)
                if subtitle.isExactMatch {
                    Label("Exact match", systemImage: "checkmark.seal.fill")
                        .font(.callout.weight(.semibold)).foregroundStyle(theme.accent)
                        .help("Made for exactly this file")
                }
            }
            Spacer(minLength: 0)
            if downloading == subtitle.id {
                ProgressView().controlSize(.small)
            } else if saved.contains(subtitle.id) {
                Label("Saved", systemImage: "checkmark")
            } else {
                Button("Download") { download(subtitle) }
                    .disabled(downloading != nil)
                    .accessibilityLabel("Download \(subtitle.release)")
            }
        }
        .padding(12)
        .background(theme.surface, in: .rect(cornerRadius: 10))
    }

    private func details(_ subtitle: OnlineSubtitle) -> String {
        var parts: [String] = []
        if let code = subtitle.language {
            parts.append(Locale.current.localizedString(forIdentifier: code) ?? code)
        }
        if let title = subtitle.title { parts.append(title) }
        parts.append("\(subtitle.downloads.formatted()) downloads")
        if subtitle.isHearingImpaired { parts.append("for the hard of hearing") }
        if subtitle.isForced { parts.append("foreign parts only") }
        if subtitle.isMachineMade { parts.append("translated by a machine") }
        return parts.joined(separator: " · ")
    }

    private func find() {
        guard case .ready = model.access else { return }
        searching?.cancel()
        results = []
        note = nil
        isSearching = true
        let typed = text.trimmingCharacters(in: .whitespaces)
        searching = Task {
            do {
                let found = try await model.search(
                    target.url, text: typed == fileName || typed.isEmpty ? nil : typed,
                    language: language.isEmpty ? nil : language)
                guard !Task.isCancelled else { return }
                results = found
                if found.isEmpty { note = "Nothing found. Try a shorter title, or another language." }
            } catch {
                guard !Task.isCancelled else { return }
                note = SubtitleSearch.explain(error)
            }
            isSearching = false
        }
    }

    private func download(_ subtitle: OnlineSubtitle) {
        downloading = subtitle.id
        note = nil
        Task {
            do {
                try await model.download(subtitle, for: target.url)
                saved.insert(subtitle.id)
                // In the player it is already showing, so there is nothing left to do here.
                if PlayerModel.shared.url == target.url { dismiss() }
            } catch {
                note = SubtitleSearch.explain(error)
            }
            downloading = nil
        }
    }

    private static let languages: [(code: String, name: String)] = [
        "ar", "bg", "bn", "ca", "cs", "da", "de", "el", "en", "es", "et", "fa", "fi", "fr", "gu", "he",
        "hi", "hr", "hu", "id", "is", "it", "ja", "ko", "lt", "lv", "mk", "ml", "ms", "nl", "no", "pl",
        "pt", "ro", "ru", "sk", "sl", "sq", "sr", "sv", "ta", "te", "th", "tr", "uk", "ur", "vi", "zh",
    ].map { ($0, Locale.current.localizedString(forLanguageCode: $0) ?? $0) }.sorted { $0.1 < $1.1 }
}

/// Where the key and account are typed in. In Settings, and in the search until there is a key.
struct OpenSubtitlesAccount: View {
    @State private var model = SubtitleSearch.shared
    @State private var key = ""
    @State private var name = ""
    @State private var password = ""
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(
                "Subtitles come from OpenSubtitles, which needs a free key of your own. When you search, \(AppInfo.displayName) sends it the title, year, season and episode numbers, filename, a code worked out from the file, and the language. Nothing is sent otherwise."
            )
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            if case .ready(let account) = model.access {
                HStack {
                    Label(
                        account.map { "Your key is saved, with the account “\($0)”" } ?? "Your key is saved",
                        systemImage: "checkmark.circle.fill")
                    Spacer()
                    Button("Remove") { Task { await model.removeKey() } }
                }
            } else {
                Group {
                    SecureField("API key", text: $key)
                    TextField("Username (optional)", text: $name)
                    SecureField("Password (optional)", text: $password)
                }
                .textFieldStyle(.roundedBorder)
                .onSubmit(save)
                HStack {
                    Button("Save", action: save).disabled(key.isEmpty || model.access == .checking)
                    if model.access == .checking { ProgressView().controlSize(.small) }
                    Spacer()
                    Link("Get a free key", destination: URL(string: "https://www.opensubtitles.com/consumers")!)
                }
                if let problem { Label(problem, systemImage: "exclamationmark.triangle") }
                Text("They are kept in your Keychain. An account allows more downloads a day.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .task { await model.prepare() }
    }

    private func save() {
        Task {
            problem = await model.save(key: key, name: name, password: password)
            if problem == nil { (key, name, password) = ("", "", "") }
        }
    }
}
