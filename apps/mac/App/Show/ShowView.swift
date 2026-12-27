import CouchlightCore
import SwiftUI

/// One show: its seasons and episodes.
struct ShowView: View {
    let show: LibraryOutline.Show
    @State private var library = LibraryModel.shared
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 14) {
                    header.id("top")
                    if show.seasons.count > 1 { seasonPicker }
                    if let season = navigator.season { episodes(of: season) }
                }
                .padding([.horizontal, .bottom], HomeLayout.margin)
                .frame(maxWidth: 1000, alignment: .leading)
                .frame(maxWidth: .infinity)
                .background(alignment: .top) { backdrop }
            }
            .onChange(of: navigator.selection) { _, selection in
                guard let selection else { return }
                withAnimation(reducesMotion ? nil : .easeOut(duration: 0.2)) {
                    switch selection {
                    case .play, .match, .season: scroll.scrollTo("top", anchor: .top)
                    default: scroll.scrollTo(selection, anchor: .center)
                    }
                }
            }
        }
        .foregroundStyle(theme.text)
        .background(theme.background)
        .onChange(of: grid, initial: true) { navigator.showGrid = grid }
    }

    /// What the arrow keys move through.
    private var grid: KeyboardGrid<LibraryNavigator.Item> {
        var rows: [[LibraryNavigator.Item]] = [needsMatch ? [.play, .match] : [.play]]
        if show.seasons.count > 1 { rows.append(show.seasons.map { .season($0.id) }) }
        rows += (navigator.season?.episodes ?? []).map { [.episode($0.id)] }
        rows += (navigator.season?.unnumbered ?? []).map { [.extra($0.rowID)] }
        return KeyboardGrid(rows: rows)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Button { navigator.goHome() } label: { Label("Library", systemImage: "chevron.left") }
                Spacer()
                Button { navigator.search() } label: { Label("Search", systemImage: "magnifyingglass") }
                ThemeButton()
            }
            .buttonStyle(SurfaceButtonStyle())
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(show.name).font(.system(size: 40, weight: .bold, design: .serif))
                    .accessibilityAddTraits(.isHeader)
                if let year = LibraryOutline.Title.show(show).year {
                    Text(String(year)).font(.title2).foregroundStyle(theme.mutedText)
                }
                QualityBadges(quality: show.quality)
            }
            Rating(match: show.match)
            if let overview = show.match?.overview {
                Text(overview).lineLimit(5).frame(maxWidth: 640, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 16) {
                playButton
                if needsMatch {
                    Button("Choose Match") { navigator.matching = .show(show) }
                        .buttonStyle(SurfaceButtonStyle())
                        .selectionOutline(navigator.selection == .match, cornerRadius: 8)
                        .help("Find this show online, for artwork and descriptions")
                }
            }
        }
        .contentShape(.rect)
        .contextMenu {
            MatchButton(title: .show(show))
            GroupingMenu(show: show)
        }
        .padding(.top, 20)
        .padding(.bottom, 10)
    }

    /// Looked for, but not found with enough certainty.
    private var needsMatch: Bool {
        ArtworkModel.shared.canLookUp && show.match?.source == .some(.none)
    }

    @ViewBuilder private var backdrop: some View {
        if let picture = ArtworkSource.online(show.match?.backdropPath, .backdrop) {
            ArtworkImage([picture], pixels: 2000) { Color.clear }
                .frame(height: 460)
                .overlay {
                    LinearGradient(
                        colors: [theme.background.opacity(0.55), theme.background], startPoint: .top,
                        endPoint: .bottom)
                }
                .overlay {
                    LinearGradient(
                        colors: [theme.background.opacity(0.7), .clear], startPoint: .leading,
                        endPoint: .trailing)
                }
                .accessibilityHidden(true)
        }
    }

    @ViewBuilder private var playButton: some View {
        let main = library.outline.mainEpisode(of: show)
        Button {
            navigator.clearSelection()
            navigator.playMain()
        } label: {
            if let main {
                Label(
                    "\(main.episode.state?.progress == nil ? "Play" : "Resume") \(main.label)",
                    systemImage: "play.fill")
            } else {
                Text("Not connected")
            }
        }
        .buttonStyle(AccentButtonStyle())
        .disabled(main == nil)
        .selectionOutline(navigator.selection == .play)
    }

    private var seasonPicker: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(show.seasons) { season in
                    let isShown = season.id == navigator.season?.id
                    Button(season.name) {
                        navigator.clearSelection()
                        navigator.choose(season)
                    }
                    .buttonStyle(SurfaceButtonStyle(isOn: isShown))
                    .selectionOutline(navigator.selection == .season(season.id), cornerRadius: 8)
                    .accessibilityAddTraits(isShown ? .isSelected : [])
                }
            }
            .padding(8)
        }
        .padding(-8)
    }

    @ViewBuilder private func episodes(of season: LibraryOutline.Season) -> some View {
        ForEach(season.episodes) { episode in
            VideoRow(
                item: .episode(episode.id), number: episode.episode.number,
                title: episode.title ?? "Episode \(episode.episode.number)",
                files: episode.files, state: episode.state, info: episode.info)
        }
        if !season.missingEpisodes.isEmpty {
            Text("Not in your library: \(Self.ranges(season.missingEpisodes))")
                .font(.callout).foregroundStyle(theme.mutedText)
                .padding(.top, 4)
        }
        if !season.unnumbered.isEmpty {
            Text("More from this season").font(.headline).padding(.top, 12)
            ForEach(season.unnumbered, id: \.rowID) { file in
                VideoRow(
                    item: .extra(file.rowID), number: nil,
                    title: (file.name as NSString).deletingPathExtension, files: [file])
            }
        }
    }

    /// Such as "episodes 2, 5–9".
    static func ranges(_ numbers: [Int]) -> String {
        var ranges: [ClosedRange<Int>] = []
        for number in numbers {
            if let last = ranges.last, last.upperBound + 1 == number {
                ranges[ranges.count - 1] = last.lowerBound...number
            } else {
                ranges.append(number...number)
            }
        }
        let list = ranges.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)–\($0.upperBound)" }
        return (numbers.count == 1 ? "episode " : "episodes ") + list.joined(separator: ", ")
    }
}

/// An episode, or another video from the season.
private struct VideoRow: View {
    let item: LibraryNavigator.Item
    let number: Int?
    let title: String
    let files: [MediaFile]
    var state: WatchState?
    var info: EpisodeInfo?
    @State private var isHovered = false
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.theme) private var theme

    var body: some View {
        let isAvailable = files.contains(where: LibraryModel.shared.outline.isAvailable)
        Button {
            navigator.clearSelection()
            LibraryModel.shared.playBest(of: files)
        } label: {
            HStack(spacing: 16) {
                still
                VStack(alignment: .leading, spacing: 4) {
                    Text(number.map { "\($0). \(title)" } ?? title).font(.headline).lineLimit(2)
                    Text(isAvailable ? details : "Not connected")
                        .font(.callout).foregroundStyle(theme.mutedText)
                    if let overview = info?.overview {
                        Text(overview).font(.callout).foregroundStyle(theme.mutedText)
                            .lineLimit(2).multilineTextAlignment(.leading)
                    }
                    if let progress = state?.progress {
                        ProgressLine(value: progress).frame(width: 160).padding(.top, 4)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(10)
            .background(isHovered ? theme.surface : .clear, in: .rect(cornerRadius: 12))
            .opacity(isAvailable ? 1 : 0.5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .overlay {
            if navigator.selection == item {
                RoundedRectangle(cornerRadius: 12).strokeBorder(theme.accent, lineWidth: 3)
            }
        }
        .contextMenu { FileMenu(files: files, state: state) }
        .id(item)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(number.map { "Episode \($0), \(title)" } ?? title)
        .accessibilityValue(spokenDetails(isAvailable))
        .accessibilityAddTraits(navigator.selection == item ? [.isButton, .isSelected] : .isButton)
    }

    private func spokenDetails(_ isAvailable: Bool) -> String {
        var parts = [isAvailable ? details : "Not connected"]
        if state?.isWatched == true { parts.append("Watched") }
        parts += files.first?.quality.badges ?? []
        return parts.joined(separator: ", ").replacing("★", with: "Rated")
    }

    private var still: some View {
        ArtworkImage([.online(info?.stillPath, .still), .frame(of: files)], pixels: 400) {
            theme.surface.overlay {
                if !isHovered {
                    Image(systemName: "film").font(.title2).foregroundStyle(theme.mutedText.opacity(0.6))
                }
            }
        }
            .overlay {
                if isHovered {
                    Image(systemName: "play.fill").font(.title3).foregroundStyle(theme.accent)
                        .padding(12).background(theme.background.opacity(0.8), in: .circle)
                }
            }
            .overlay(alignment: .topTrailing) { QualityBadges(quality: files.first?.quality).padding(6) }
            .overlay(alignment: .topLeading) { if state?.isWatched == true { WatchedTick().padding(6) } }
            .frame(width: 176, height: 99)
            .clipShape(.rect(cornerRadius: 8))
    }

    private var details: String {
        var parts: [String] = []
        if let duration = files.first?.duration, duration > 0 { parts.append(TitleCard.length(duration)) }
        if let state, state.progress != nil {
            parts.append("\(TitleCard.length(state.duration - state.position)) left")
        }
        if let rating = info?.rating { parts.append(Rating.text(rating)) }
        if files.count > 1 { parts.append("\(files.count) versions") }
        return parts.joined(separator: " · ")
    }
}
