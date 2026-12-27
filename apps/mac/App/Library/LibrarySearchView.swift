import AppKit
import CouchlightCore
import SwiftUI

/// Finds something in the library by typing. Opens over whichever library screen is showing.
struct LibrarySearchView: View {
    @State private var library = LibraryModel.shared
    @State private var navigator = LibraryNavigator.shared
    @State private var selected: LibraryFind.ID?
    @FocusState private var isTyping: Bool
    @Environment(\.theme) private var theme

    /// The show whose page this is over. What is found in it comes first.
    private var show: LibraryOutline.Show? { navigator.show }

    var body: some View {
        let found = library.outline.search(navigator.searchText, inShow: show?.id)
        let results = found.all
        ZStack(alignment: .top) {
            theme.background.opacity(0.8)
                .contentShape(.rect)
                .onTapGesture { navigator.endSearch() }
                .accessibilityHidden(true)
            VStack(spacing: 0) {
                HStack(spacing: 10) {
                    Image(systemName: "magnifyingglass").foregroundStyle(theme.mutedText).accessibilityHidden(true)
                    TextField(show.map { "\($0.name), or anything else" } ?? "Shows, movies and episodes", text: $navigator.searchText)
                        .textFieldStyle(.plain)
                        .focused($isTyping)
                        .onSubmit { open(results.first { $0.id == selected } ?? results.first) }
                        .onKeyPress(.downArrow) { move(1, in: results) }
                        .onKeyPress(.upArrow) { move(-1, in: results) }
                        .onKeyPress(.escape) {
                            navigator.endSearch()
                            return .handled
                        }
                    Button("Cancel") { navigator.endSearch() }.buttonStyle(SurfaceButtonStyle()).font(.body)
                }
                .font(.title2)
                .padding(16)
                if !results.isEmpty {
                    list(found)
                } else if !navigator.searchText.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("Nothing in your library is called that.").foregroundStyle(theme.mutedText).padding(.bottom, 20)
                }
            }
            .foregroundStyle(theme.text)
            .background(theme.surface, in: .rect(cornerRadius: 14))
            .overlay { RoundedRectangle(cornerRadius: 14).strokeBorder(theme.mutedText.opacity(0.3)) }
            .frame(maxWidth: 620)
            .padding(40)
        }
        .onChange(of: navigator.searchText) { selected = nil }
        .task {
            isTyping = true
            // macOS selects all the text, and the next letter would replace the one that opened this.
            try? await Task.sleep(for: .milliseconds(50))
            if let editor = PlayerWindow.current?.firstResponder as? NSTextView {
                editor.setSelectedRange(NSRange(location: editor.string.utf16.count, length: 0))
            }
        }
        .accessibilityAddTraits(.isModal)
    }

    private func list(_ found: LibrarySearchResults) -> some View {
        let first = found.all.first?.id
        return ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    if let show {
                        heading("In \(show.name)")
                        if found.inShow.isEmpty {
                            Text("Nothing here is called that.").foregroundStyle(theme.mutedText).padding(8)
                        }
                        rows(found.inShow, first)
                        if !found.elsewhere.isEmpty { heading("Elsewhere in your library").padding(.top, 10) }
                    }
                    rows(found.elsewhere, first)
                }
                .padding([.horizontal, .bottom], 10)
            }
            .frame(maxHeight: 420)
            .fixedSize(horizontal: false, vertical: found.all.count < 5)
            .onChange(of: selected) { if let selected { scroll.scrollTo(selected) } }
        }
    }

    private func heading(_ text: String) -> some View {
        Text(text).font(.callout.weight(.semibold)).foregroundStyle(theme.accent)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ results: [LibraryFind], _ first: LibraryFind.ID?) -> some View {
        ForEach(results) { result in
            Button { open(result) } label: { row(result, isSelected: result.id == selected ?? first) }
                .buttonStyle(.plain).id(result.id)
        }
    }

    private func row(_ result: LibraryFind, isSelected: Bool) -> some View {
        HStack(spacing: 12) {
            picture(result)
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.name(result)).font(.headline).lineLimit(1)
                Text(details(result)).font(.callout).foregroundStyle(theme.mutedText).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(isSelected ? theme.accent.opacity(0.22) : .clear, in: .rect(cornerRadius: 8))
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private func picture(_ result: LibraryFind) -> some View {
        let sources: [ArtworkSource?] =
            switch result {
            case .title(.movie(let movie)): [.online(movie.match?.posterPath, .smallPoster), .frame(of: movie.files)]
            case .title(let title): [.online(title.match?.posterPath, .smallPoster)]
            case .episode(_, _, let episode): [.online(episode.info?.stillPath, .still), .frame(of: episode.files)]
            }
        ArtworkImage(sources, pixels: 160) {
            theme.background.overlay { Image(systemName: "film").foregroundStyle(theme.mutedText) }
        }
        .frame(width: 60, height: 44)
        .clipShape(.rect(cornerRadius: 5))
        .accessibilityHidden(true)
    }

    private static func name(_ result: LibraryFind) -> String {
        switch result {
        case .title(let title): title.name
        case .episode(_, _, let episode): episode.title ?? "Episode \(episode.episode.number)"
        }
    }

    private func details(_ result: LibraryFind) -> String {
        switch result {
        case .title(let title):
            var parts = [String]()
            if case .show = title { parts.append("Show") } else { parts.append("Movie") }
            if let year = title.year { parts.append(String(year)) }
            return parts.joined(separator: " · ")
        case .episode(let show, let season, let episode):
            let place = "\(season.name), episode \(episode.episode.number)"
            return show.id == self.show?.id ? place : "\(show.name) · \(place)"
        }
    }

    private func move(_ step: Int, in results: [LibraryFind]) -> KeyPress.Result {
        guard !results.isEmpty else { return .handled }
        let current = results.firstIndex { $0.id == selected } ?? 0
        selected = results[min(max(current + step, 0), results.count - 1)].id
        return .handled
    }

    private func open(_ result: LibraryFind?) {
        guard let result else { return }
        navigator.open(result)
    }
}
