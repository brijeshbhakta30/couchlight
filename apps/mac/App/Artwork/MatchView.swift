import CouchlightCore
import SwiftUI

/// Chooses by hand which of the titles found online a show or movie is.
struct MatchView: View {
    let title: LibraryOutline.Title
    @State private var text = ""
    @State private var year = ""
    @State private var results: [FoundTitle] = []
    @State private var note: String?
    @State private var isSearching = false
    @State private var search: Task<Void, Never>?
    @Environment(\.dismiss) private var dismiss
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Choose a match for “\(title.fileTitle)”").font(.title2.bold())
            HStack {
                TextField("Title", text: $text)
                TextField("Year", text: $year).frame(width: 70)
                Button("Search") { find() }.disabled(text.isEmpty)
            }
            .textFieldStyle(.roundedBorder)
            .onSubmit { find() }
            ScrollView {
                LazyVStack(spacing: 6) { ForEach(results) { row($0) } }
            }
            .overlay {
                if isSearching {
                    ProgressView()
                } else if let note {
                    Text(note).foregroundStyle(theme.mutedText).multilineTextAlignment(.center)
                }
            }
            HStack {
                Button("Use None") { choose(nil) }
                    .help("Keep the name from the files, without artwork")
                if title.match?.source == .manual {
                    Button("Match Automatically") {
                        ArtworkModel.shared.matchAutomatically(title.key)
                        dismiss()
                    }
                }
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(theme.text)
        .padding(24)
        .frame(width: 600, height: 560)
        .background(theme.background)
        .onAppear {
            text = title.fileTitle
            find()
        }
    }

    private func row(_ result: FoundTitle) -> some View {
        let isCurrent = result.id == title.match?.titleID
        return Button { choose(result) } label: {
            HStack(alignment: .top, spacing: 14) {
                ArtworkImage([.online(result.posterPath, .smallPoster)], pixels: 200) {
                    theme.surface.overlay { Image(systemName: "film").foregroundStyle(theme.mutedText) }
                }
                .frame(width: 60, height: 90)
                .clipShape(.rect(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(result.title).font(.headline)
                        if let year = result.year { Text(String(year)).foregroundStyle(theme.mutedText) }
                        if isCurrent {
                            Image(systemName: "checkmark").foregroundStyle(theme.accent)
                                .accessibilityLabel("Current match")
                        }
                    }
                    Text(result.overview ?? "No description").font(.callout)
                        .foregroundStyle(theme.mutedText).lineLimit(3)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading)
            .padding(10)
            .background(theme.surface, in: .rect(cornerRadius: 10))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isCurrent ? [.isButton, .isSelected] : .isButton)
    }

    private func choose(_ result: FoundTitle?) {
        ArtworkModel.shared.choose(result, for: title.key)
        dismiss()
    }

    private func find() {
        search?.cancel()
        isSearching = true
        note = nil
        search = Task {
            do {
                let found = try await ArtworkModel.shared.search(title.key.kind, text, year: Int(year))
                guard !Task.isCancelled else { return }
                results = found
                note = found.isEmpty ? "Nothing found. Try another spelling, or leave out the year." : nil
            } catch {
                guard !Task.isCancelled else { return }
                results = []
                note = "Nothing could be reached. Check your connection, and what is turned on in Settings."
            }
            isSearching = false
        }
    }
}

extension LibraryOutline.Title {
    /// The name from the files, whatever it was matched with.
    var fileTitle: String {
        switch self {
        case .show(let show): show.show.title
        case .movie(let movie): movie.movie.title
        }
    }
}

/// Opens the window above, from a menu.
struct MatchButton: View {
    let title: LibraryOutline.Title

    var body: some View {
        if ArtworkModel.shared.canLookUp {
            Button(title.match?.titleID == nil ? "Choose Match…" : "Fix Match…") {
                LibraryNavigator.shared.matching = title
            }
        }
    }
}
