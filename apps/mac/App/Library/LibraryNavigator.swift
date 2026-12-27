import CouchlightCore
import Observation

/// Where the user is in the library, and what the arrow keys have selected.
@MainActor
@Observable
final class LibraryNavigator {
    static let shared = LibraryNavigator()

    /// Something that can be selected. A title can be on the home screen twice, so its place counts.
    enum Item: Hashable, Sendable {
        case hero
        case continuing(String)
        case recent(String)
        case title(String)
        case play
        case match
        case season(String)
        case episode(String)
        case extra(String)
    }

    /// The show whose page is open, or `nil` at home.
    private(set) var showID: String?
    private(set) var seasonID: String?
    private(set) var selection: Item?
    var showsFolders = false
    /// The title whose match is being chosen.
    var matching: LibraryOutline.Title?
    /// The show being joined to another, or taken apart.
    var merging: LibraryOutline.Show?
    var splitting: LibraryOutline.Show?
    /// The movie whose description is shown.
    var describing: LibraryOutline.Movie?
    var hasSheet: Bool { describing != nil || showsFolders || matching != nil || merging != nil || splitting != nil }

    private(set) var isSearching = false
    var searchText = ""

    /// Set by the screens, from what they show.
    @ObservationIgnored var homeGrid = KeyboardGrid<Item>()
    @ObservationIgnored var showGrid = KeyboardGrid<Item>()

    @ObservationIgnored private var column = 0
    @ObservationIgnored private var homeSelection: (item: Item?, column: Int) = (nil, 0)

    private var library: LibraryModel { .shared }

    var show: LibraryOutline.Show? { library.outline.shows.first { $0.id == showID } }
    var season: LibraryOutline.Season? {
        show.flatMap { show in show.seasons.first { $0.id == seasonID } ?? show.firstSeason }
    }

    // MARK: - Moving between screens

    func open(_ title: LibraryOutline.Title) {
        switch title {
        case .show(let show): open(show)
        case .movie(let movie): library.playBest(of: movie.files)
        }
    }

    func open(_ show: LibraryOutline.Show) {
        let usedKeys = selection != nil
        homeSelection = (selection, column)
        showID = show.id
        // Open on the season being watched.
        seasonID = (library.outline.mainEpisode(of: show)?.season ?? show.firstSeason)?.id
        selection = usedKeys ? .play : nil
        column = 0
    }

    func goHome() { _ = goBack() }

    /// Returns whether there was anywhere to go back to.
    func goBack() -> Bool {
        guard showID != nil else { return false }
        showID = nil
        seasonID = nil
        (selection, column) = homeSelection
        return true
    }

    func choose(_ season: LibraryOutline.Season) { seasonID = season.id }

    /// Leaves a show that is no longer in the library.
    func checkShow() { if showID != nil, show == nil { goHome() } }

    // MARK: - Searching

    /// Typing in the library starts a search with the first letter.
    func search(for text: String = "") {
        guard !library.outline.folders.isEmpty else { return }
        searchText = text
        isSearching = true
    }

    func endSearch() {
        isSearching = false
        searchText = ""
    }

    func open(_ result: LibraryFind) {
        endSearch()
        switch result {
        case .title(let title): open(title)
        case .episode(let show, let season, let episode):
            open(show)
            seasonID = season.id
            selection = .episode(episode.id)
        }
    }

    // MARK: - Keys

    func move(_ direction: KeyboardGrid<Item>.Direction) {
        let grid = showID == nil ? homeGrid : showGrid
        selection = grid.move(direction, from: selection, column: &column)
        // Seasons work like tabs: moving onto one shows it.
        if case .season(let id) = selection { seasonID = id }
    }

    /// A click ends keyboard selection, so no stale outline stays behind.
    func clearSelection() { selection = nil }

    func activateSelection() {
        let outline = library.outline
        guard !outline.folders.isEmpty else { return library.chooseFolder() }
        switch selection {
        case nil: move(.down)
        case .hero:
            if let next = outline.continueWatching.first { library.playBest(of: next.files) }
        case .continuing(let id):
            if let next = outline.continueWatching.first(where: { $0.id == id }) {
                library.playBest(of: next.files)
            }
        case .recent(let id), .title(let id):
            if let show = outline.shows.first(where: { $0.id == id }) {
                open(show)
            } else if let movie = outline.movies.first(where: { $0.id == id }) {
                library.playBest(of: movie.files)
            }
        case .play: playMain()
        case .match: matching = show.map(LibraryOutline.Title.show)
        case .season: break
        case .episode(let id):
            if let episode = season?.episodes.first(where: { $0.id == id }) {
                library.playBest(of: episode.files)
            }
        case .extra(let id):
            if let file = season?.unnumbered.first(where: { $0.rowID == id }) { library.play(file) }
        }
    }

    /// The movie that the arrow keys have selected. A show has a page of its own instead.
    var selectedMovie: LibraryOutline.Movie? {
        let next: LibraryOutline.UpNext?
        switch selection {
        case .recent(let id), .title(let id): return library.outline.movies.first { $0.id == id }
        case .hero: next = library.outline.continueWatching.first
        case .continuing(let id): next = library.outline.continueWatching.first { $0.id == id }
        default: return nil
        }
        guard case .movie(let movie) = next?.title else { return nil }
        return movie
    }

    func playMain() {
        if let show, let main = library.outline.mainEpisode(of: show) {
            library.playBest(of: main.episode.files)
        }
    }
}
