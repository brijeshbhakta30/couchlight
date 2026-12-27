import CouchlightCore
import SwiftUI

/// The app's one window: the library, and the player on top of it while a video is open.
struct RootView: View {
    @State private var player = PlayerModel.shared
    @State private var library = LibraryModel.shared
    @State private var navigator = LibraryNavigator.shared
    @State private var subtitleSearch = SubtitleSearch.shared
    @Environment(\.openWindow) private var openWindow
    @State private var themes = ThemeModel.shared
    private var theme: Theme { themes.current }

    var body: some View {
        ZStack {
            // Kept while a video plays, so the place in the list is not lost.
            LibraryScreen()
                .opacity(player.hasVideo ? 0 : 1)
                .disabled(player.hasVideo || navigator.isSearching)
                .accessibilityHidden(player.hasVideo || navigator.isSearching)
            if navigator.isSearching, !player.hasVideo { LibrarySearchView() }
            if player.hasVideo { PlayerView() }
        }
        .frame(minWidth: 760, minHeight: 420)
        .background(player.hasVideo ? .black : theme.background)
        .environment(\.theme, theme)
        .preferredColorScheme(theme.isDark ? .dark : .light)
        .tint(theme.accent)
        .navigationTitle(player.fileName ?? navigator.show?.name ?? AppInfo.displayName)
        .toolbarBackground(player.hasVideo ? .black : theme.background, for: .windowToolbar)
        .toolbarBackground(.visible, for: .windowToolbar)
        .onAppear { PlayerWindow.openWindow = { openWindow(id: PlayerWindow.identifier) } }
        .dropDestination(for: URL.self) { urls, _ in
            guard let url = urls.first else { return false }
            if url.hasDirectoryPath { library.add(url) } else { player.open(url) }
            return true
        }
        .sheet(isPresented: $navigator.showsFolders) { FoldersView().environment(\.theme, theme) }
        .sheet(item: $navigator.matching) { MatchView(title: $0).environment(\.theme, theme) }
        .sheet(item: $navigator.describing) { MovieView(movie: $0).environment(\.theme, theme) }
        .sheet(item: $navigator.merging) { MergeView(show: $0).environment(\.theme, theme) }
        .sheet(item: $navigator.splitting) { SplitView(show: $0).environment(\.theme, theme) }
        .sheet(item: $subtitleSearch.target) { SubtitleSearchView(target: $0).environment(\.theme, theme) }
        .modifier(
            LibraryAlert(
                isActive: !navigator.hasSheet && subtitleSearch.target == nil))
        .modifier(
            LookUpQuestion(
                isActive: !navigator.hasSheet && subtitleSearch.target == nil && !player.hasVideo
                    && library.message == nil && library.outline.fileCount > 0))
        .onChange(of: library.outline) { navigator.checkShow() }
    }
}

/// Shows the library's messages. Only one screen may do so at a time, and a sheet covers the window.
struct LibraryAlert: ViewModifier {
    var isActive = true
    @State private var library = LibraryModel.shared

    func body(content: Content) -> some View {
        content.alert(
            library.message ?? "",
            isPresented: Binding(
                get: { isActive && library.message != nil },
                set: { if !$0, isActive { library.message = nil } })
        ) { Button("OK") {} }
    }
}

private struct LibraryScreen: View {
    @State private var library = LibraryModel.shared
    @State private var navigator = LibraryNavigator.shared

    var body: some View {
        ZStack {
            if !library.isLoaded {
                Color.clear
            } else if library.outline.folders.isEmpty {
                FirstRunView()
            } else {
                HomeView()
                    .opacity(navigator.showID == nil ? 1 : 0)
                    .disabled(navigator.showID != nil)
                    .accessibilityHidden(navigator.showID != nil)
                if let show = navigator.show { ShowView(show: show).id(show.id) }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct FirstRunView: View {
    @Environment(\.theme) private var theme

    var body: some View {
        VStack(spacing: 24) {
            Text("Choose a folder of videos, and \(AppInfo.displayName) will sort it into shows and movies.")
                .font(.title2)
                .foregroundStyle(theme.text)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 440)
            Button("Choose a folder") { LibraryModel.shared.chooseFolder() }
                .buttonStyle(AccentButtonStyle())
        }
        .padding(40)
    }
}
