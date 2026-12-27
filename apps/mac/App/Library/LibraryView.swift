import CouchlightCore
import SwiftUI

/// A plain list of the library, for checking the scanner. Milestone 4 replaces it.
struct LibraryView: View {
    static let windowID = "library"

    @State private var library = LibraryModel.shared
    @State private var folderToRemove: LibraryFolder?

    var body: some View {
        List {
            Section("Folders") {
                ForEach(library.outline.folders, id: \.rowID) { folder in
                    HStack {
                        Label(folder.name, systemImage: folder.isAvailable ? "folder" : "externaldrive.badge.xmark")
                            .help(folder.lastPath)
                        if !folder.isAvailable { Text("Not connected").foregroundStyle(.secondary) }
                        Spacer()
                        Button("Remove") { folderToRemove = folder }
                    }
                }
                Button("Add Folder…") { library.chooseFolder() }
            }
            if !library.outline.shows.isEmpty {
                Section("Shows") { ForEach(library.outline.shows) { show($0) } }
            }
            if !library.outline.movies.isEmpty {
                Section("Movies") {
                    ForEach(library.outline.movies) { movie in
                        row(title(movie.movie.title, movie.movie.year), movie.files)
                    }
                }
            }
        }
        .overlay {
            if library.isLoaded, library.outline.folders.isEmpty {
                ContentUnavailableView(
                    "No folders yet", systemImage: "folder.badge.plus",
                    description: Text("Add a folder of videos. Your files are never changed."))
                .allowsHitTesting(false)
            }
        }
        .safeAreaInset(edge: .bottom) { status }
        .frame(minWidth: 480, minHeight: 320)
        .alert(
            library.message ?? "",
            isPresented: Binding(get: { library.message != nil }, set: { if !$0 { library.message = nil } })
        ) { Button("OK") {} }
        .confirmationDialog(
            "Remove “\(folderToRemove?.name ?? "")” from the library?",
            isPresented: Binding(get: { folderToRemove != nil }, set: { if !$0 { folderToRemove = nil } }),
            presenting: folderToRemove
        ) { folder in
            Button("Remove", role: .destructive) { library.remove(folder) }
        } message: { _ in
            Text("The files stay where they are, and your watch history is kept.")
        }
    }

    private var status: some View {
        HStack {
            if library.isScanning || library.outline.unreadCount > 0 {
                ProgressView().controlSize(.small)
            }
            Text(statusText)
            Spacer()
            Button("Rescan") { library.rescan() }
        }
        .padding(10)
        .background(.bar)
    }

    private var statusText: String {
        let outline = library.outline
        let videos = "\(outline.fileCount) videos"
        if library.isScanning { return "\(videos). Looking for changes…" }
        if outline.unreadCount > 0 { return "\(videos). Reading details, \(outline.unreadCount) left" }
        return videos
    }

    private func show(_ item: LibraryOutline.Show) -> some View {
        DisclosureGroup {
            ForEach(item.seasons) { season in
                DisclosureGroup(season.season.number == 0 ? "Specials" : "Season \(season.season.number)") {
                    ForEach(season.episodes) { episode in
                        row("\(episode.episode.number). \(episode.episode.title ?? "Episode \(episode.episode.number)")", episode.files)
                    }
                    ForEach(season.unnumbered, id: \.rowID) { row($0.name, [$0]) }
                }
            }
        } label: {
            HStack {
                Text(title(item.show.title, item.show.year))
                Spacer()
                QualityBadges(quality: item.quality)
            }
        }
    }

    /// One video. Its first file is the best version that can be played.
    private func row(_ title: String, _ files: [MediaFile]) -> some View {
        HStack {
            Text(title)
            if files.count > 1 { Text("\(files.count) versions").foregroundStyle(.secondary) }
            Spacer()
            if let duration = files.first?.duration, duration > 0 {
                Text(Timecode.format(duration)).foregroundStyle(.secondary).monospacedDigit()
            }
            QualityBadges(quality: files.first?.quality)
            Button("Play", systemImage: "play.fill") { if let file = files.first { library.play(file) } }
                .labelStyle(.iconOnly)
        }
    }

    private func title(_ title: String, _ year: Int?) -> String {
        title + (year.map { " (\($0))" } ?? "")
    }
}
