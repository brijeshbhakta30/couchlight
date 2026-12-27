import CouchlightCore
import SwiftUI

/// A show or movie on the home screen.
struct TitleCard: View {
    let title: LibraryOutline.Title
    let item: LibraryNavigator.Item
    @State private var isHovered = false
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        let outline = LibraryModel.shared.outline
        let isAvailable = title.files.contains(where: outline.isAvailable)
        Button {
            navigator.clearSelection()
            navigator.open(title)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                ArtworkImage([.online(title.match?.posterPath, .poster)], pixels: 600) {
                    if case .movie(let movie) = title {
                        ArtworkImage([.frame(of: movie.files)], pixels: 640, caption: title.name) {
                            Placeholder(title: title.name)
                        }
                    } else {
                        Placeholder(title: title.name)
                    }
                }
                    .aspectRatio(2 / 3, contentMode: .fit)
                    .clipShape(.rect(cornerRadius: 10))
                    .overlay(alignment: .topTrailing) { QualityBadges(quality: title.quality).padding(8) }
                    .overlay(alignment: .topLeading) { if title.isWatched { WatchedTick().padding(8) } }
                    .opacity(isAvailable ? 1 : 0.45)
                    .selectionOutline(navigator.selection == item)
                    .scaleEffect(isHovered && !reducesMotion ? 1.03 : 1)
                VStack(alignment: .leading, spacing: 2) {
                    // A poster may not say its title clearly, and rows line up if every card has one.
                    if outline.hasPosters { Text(title.name).font(.callout.weight(.medium)).lineLimit(1) }
                    Text(isAvailable ? details : "Not connected")
                        .font(.callout)
                        .foregroundStyle(theme.mutedText)
                        .lineLimit(1)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .animation(reducesMotion ? nil : .easeOut(duration: 0.15), value: isHovered)
        .contextMenu {
            switch title {
            case .show(let show):
                WatchedMenu(files: show.files, isWatched: show.isWatched, hasHistory: show.hasHistory)
                Divider()
                GroupingMenu(show: show)
            case .movie(let movie):
                Button("About This Movie") { navigator.describing = movie }
                FileMenu(files: movie.files, state: movie.state)
            }
            MatchButton(title: title)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title.name)
        .accessibilityValue(
            ([isAvailable ? details : "Not connected"] + (title.isWatched ? ["Watched"] : [])
                + (title.quality?.badges ?? [])).joined(separator: ", ").replacing("★", with: "Rated"))
        .accessibilityAddTraits(navigator.selection == item ? [.isButton, .isSelected] : .isButton)
    }

    private var details: String {
        var parts = [title.year.map(String.init)].compactMap { $0 }
        switch title {
        case .show(let show):
            let count = show.seasons.count { $0.season.number > 0 }
            parts.append(count == 0 ? "Specials" : count == 1 ? "1 season" : "\(count) seasons")
        case .movie(let movie):
            if let duration = movie.files.first?.duration, duration > 0 {
                parts.append(Self.length(duration))
            }
        }
        if let rating = title.match?.rating { parts.append(Rating.text(rating)) }
        return parts.joined(separator: " · ")
    }

    /// Such as "1 h 42 min".
    nonisolated static func length(_ seconds: Double) -> String {
        let minutes = max(Int((seconds / 60).rounded()), 1)
        return minutes < 60 ? "\(minutes) min" : "\(minutes / 60) h \(minutes % 60) min"
    }
}

/// Stands in until there is artwork.
struct Placeholder: View {
    let title: String
    @Environment(\.theme) private var theme

    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .fill(theme.surface)
            .overlay {
                // A low glow in the accent colour, like a lamp under the title.
                RadialGradient(
                    colors: [theme.accent.opacity(0.28), .clear], center: .bottomLeading,
                    startRadius: 0, endRadius: 240)
            }
            .overlay(alignment: .bottomLeading) {
                Text(title)
                    .font(.system(.title3, design: .serif, weight: .semibold))
                    .foregroundStyle(theme.text)
                    .multilineTextAlignment(.leading)
                    .lineLimit(5)
                    .minimumScaleFactor(0.7)
                    .padding(12)
            }
            .clipShape(.rect(cornerRadius: 10))
    }
}

/// The right-click menu for a video.
struct FileMenu: View {
    /// Versions of the same video.
    let files: [MediaFile]
    var state: WatchState?

    var body: some View {
        if state?.progress != nil {
            Button("Play from the Beginning") {
                LibraryModel.shared.playBest(of: files, fromBeginning: true)
            }
        }
        WatchedMenu(files: files, isWatched: state?.isWatched == true, hasHistory: state != nil)
        Divider()
        if files.count > 1 {
            Menu("Play Version") {
                ForEach(files, id: \.rowID) { file in
                    Button(([file.name] + file.quality.badges).joined(separator: " · ")) {
                        LibraryModel.shared.play(file)
                    }
                }
            }
        }
        if let file = files.first {
            Button("Find Subtitles…") { LibraryModel.shared.findSubtitles(for: file) }
            Button("Show in Finder") { LibraryModel.shared.showInFinder(file) }
        }
    }
}

struct WatchedMenu: View {
    let files: [MediaFile]
    let isWatched: Bool
    /// Part-watched counts too, so it can be forgotten.
    let hasHistory: Bool

    var body: some View {
        if !isWatched { Button("Mark as Watched") { LibraryModel.shared.mark(files, watched: true) } }
        if hasHistory { Button("Mark as Unwatched") { LibraryModel.shared.mark(files, watched: false) } }
    }
}

extension LibraryOutline.Show {
    var hasHistory: Bool { seasons.contains { $0.episodes.contains { $0.state != nil } } }
}
