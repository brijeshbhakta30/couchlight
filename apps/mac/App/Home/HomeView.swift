import CouchlightCore
import SwiftUI

/// Rows of everything in the library.
struct HomeView: View {
    @State private var library = LibraryModel.shared
    @State private var artwork = ArtworkModel.shared
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.theme) private var theme
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        GeometryReader { geometry in
            let layout = HomeLayout(outline: library.outline, width: geometry.size.width)
            ScrollViewReader { scroll in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: HomeLayout.spacing) {
                        header.id("top")
                        ForEach(layout.rows) { row($0, layout) }
                    }
                    .padding(.bottom, 20)
                }
                .onChange(of: navigator.selection) { _, selection in
                    guard navigator.showID == nil, let selection,
                        let index = layout.rows.firstIndex(where: { $0.items.contains(selection) })
                    else { return }
                    withAnimation(reducesMotion ? nil : .easeOut(duration: 0.2)) {
                        // Show the page's header too when going back up to the first row.
                        if index == 0 {
                            scroll.scrollTo("top", anchor: .top)
                        } else {
                            scroll.scrollTo(layout.rows[index].id, anchor: .center)
                        }
                    }
                }
            }
            .onChange(of: layout.grid, initial: true) { navigator.homeGrid = layout.grid }
        }
        .foregroundStyle(theme.text)
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Library").font(.largeTitle.bold())
            Spacer()
            if library.isScanning || library.outline.unreadCount > 0 || artwork.isUpdating {
                ProgressView().controlSize(.small)
                Text(library.outline.fileCount == 0 ? "Looking for videos…" : "Updating…")
                    .foregroundStyle(theme.mutedText)
            }
            if artwork.keyState == .rejected || artwork.keyState != .unknown && !artwork.canLookUp {
                SettingsLink { Text("Add Artwork…") }.help("Get descriptions, ratings and pictures")
            }
            Button { navigator.search() } label: { Label("Search", systemImage: "magnifyingglass") }
                .help("Or start typing")
            Button("Open File…") { PlayerWindow.chooseVideo() }
            Button("Folders") { navigator.showsFolders = true }
            ThemeButton()
        }
        .buttonStyle(SurfaceButtonStyle())
        .padding(.horizontal, HomeLayout.margin)
        .padding(.top, 20)
    }

    @ViewBuilder private func row(_ row: HomeLayout.Row, _ layout: HomeLayout) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            if let heading = row.heading {
                Text(heading).font(.title2.bold()).padding(.top, 12)
                    .padding(.horizontal, HomeLayout.margin)
                    .accessibilityAddTraits(.isHeader)
            }
            if let hero = row.hero {
                HeroView(next: hero).padding(.horizontal, HomeLayout.margin)
            } else if !row.upNext.isEmpty {
                Shelf(items: row.items, contents: row.upNext) { item, next in
                    UpNextCard(next: next, item: item).frame(width: 260)
                }
            } else if row.scrolls {
                Shelf(items: row.items, contents: row.titles) { item, title in
                    TitleCard(title: title, item: item).frame(width: layout.cardWidth)
                }
            } else {
                HStack(alignment: .top, spacing: HomeLayout.spacing) {
                    ForEach(Array(zip(row.items, row.titles)), id: \.0) { item, title in
                        TitleCard(title: title, item: item).frame(width: layout.cardWidth)
                    }
                }
                .padding(.horizontal, HomeLayout.margin)
            }
        }
    }
}

/// A row that scrolls sideways.
private struct Shelf<Content, Card: View>: View {
    let items: [LibraryNavigator.Item]
    let contents: [Content]
    @ViewBuilder let card: (LibraryNavigator.Item, Content) -> Card
    @State private var navigator = LibraryNavigator.shared
    @Environment(\.accessibilityReduceMotion) private var reducesMotion

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: HomeLayout.spacing) {
                    ForEach(Array(zip(items, contents)), id: \.0) { item, content in
                        card(item, content)
                    }
                }
                .padding(.horizontal, HomeLayout.margin)
                // Room for the outline, which would be cut off at the edge.
                .padding(.vertical, 8)
            }
            .padding(.vertical, -8)
            .onChange(of: navigator.selection) { _, selection in
                guard let selection, items.contains(selection) else { return }
                withAnimation(reducesMotion ? nil : .easeOut(duration: 0.2)) {
                    scroll.scrollTo(selection, anchor: .center)
                }
            }
        }
    }
}

/// Splits the library into rows that fit the window. The arrow keys follow the same rows.
struct HomeLayout {
    struct Row: Identifiable {
        let id: String
        var heading: String?
        var scrolls = false
        var hero: LibraryOutline.UpNext?
        var upNext: [LibraryOutline.UpNext] = []
        var titles: [LibraryOutline.Title] = []
        let items: [LibraryNavigator.Item]
    }

    static let margin = 28.0
    static let spacing = 20.0
    private static let smallestCard = 150.0

    let rows: [Row]
    let cardWidth: Double
    var grid: KeyboardGrid<LibraryNavigator.Item> { KeyboardGrid(rows: rows.map(\.items)) }

    init(outline: LibraryOutline, width: Double) {
        let available = max(width - 2 * Self.margin, Self.smallestCard)
        let columns = max(Int((available + Self.spacing) / (Self.smallestCard + Self.spacing)), 2)
        cardWidth = (available - Double(columns - 1) * Self.spacing) / Double(columns)

        var rows: [Row] = []
        let upNext = outline.continueWatching
        if let first = upNext.first { rows.append(Row(id: "hero", hero: first, items: [.hero])) }
        let others = Array(upNext.dropFirst().prefix(20))
        if !others.isEmpty {
            rows.append(
                Row(
                    id: "continue", heading: "Continue Watching", upNext: others,
                    items: others.map { .continuing($0.id) }))
        }
        let recent = outline.recentlyAdded()
        // With only a few titles this would repeat the rows below it.
        if outline.shows.count + outline.movies.count > columns {
            rows.append(
                Row(
                    id: "recent", heading: "Recently Added", scrolls: true, titles: recent,
                    items: recent.map { .recent($0.id) }))
        }
        for (heading, titles) in [
            ("TV Shows", outline.shows.map(LibraryOutline.Title.show)),
            ("Movies", outline.movies.map(LibraryOutline.Title.movie)),
        ] {
            for start in stride(from: 0, to: titles.count, by: columns) {
                let part = Array(titles[start..<min(start + columns, titles.count)])
                rows.append(
                    Row(
                        id: "\(heading) \(start)", heading: start == 0 ? heading : nil, titles: part,
                        items: part.map { .title($0.id) }))
            }
        }
        self.rows = rows
    }
}
