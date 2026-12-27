#if DEBUG
    import AppKit
    import CouchlightCore
    import SwiftUI

    /// Scans a folder given on the command line, prints what was found, then quits.
    ///
    ///     Couchlight --database=/tmp/test.sqlite --library=folder [--watch=20] [--list]
    ///         [--screens=folder] [--scroll]
    ///         [--history=play|resume|drive|next]
    ///
    /// - `--database` is required, so a check never touches the real library.
    /// - `--watch` stays open for a while and prints every change, for unplugging drives.
    /// - `--screens` goes through the screens with the keyboard and saves a picture of each.
    /// - `--artwork` looks at the artwork, fixes a match and saves pictures. `--tmdb=http://…/3/`
    ///   asks a stand-in for TMDB, and `--tvmaze=` and `--wikipedia=` do the same. Without them, a check
    ///   never uses the network. `--ask` starts with the question whether to look things up.
    /// - `--scroll` holds the down arrow and measures how long the main thread is blocked.
    /// - `--history=play` plays part of a show and waits to be killed. `--history=resume` then checks
    ///   what was kept. `--history=drive` plays a film and waits for its drive to be ejected. It
    ///   saves pictures if `--screens` gives a folder.
    /// - `--subtitles=set` finds, times and downloads subtitles, with `--opensubtitles=http://…/` as a
    ///   stand-in. `--subtitles=kept` then checks that it was all kept.
    /// - `--finishing=folder` searches, merges, splits, and saves pictures of every theme and of
    ///   Settings. The user's own theme is put back.
    /// - `--list` prints every file with its badges.
    @MainActor
    enum LibraryCheck {
        private static var model: LibraryModel { .shared }

        /// The window can be opened again, which would start a second check.
        private static var hasStarted = false

        static func runIfRequested() async {
            guard !hasStarted else { return }
            hasStarted = true
            guard let folder = value(of: "--library"), value(of: "--database") != nil else { return }
            setvbuf(stdout, nil, _IOLBF, 0)
            NSApp.activate(ignoringOtherApps: true)
            await waitUntil { model.isLoaded }
            print("loaded with \(summary) at \(Date.now.timeIntervalSince1970)")
            if CommandLine.arguments.contains("--scroll") {
                await checkScrolling()
                return NSApp.terminate(nil)
            }

            if let part = value(of: "--history") {
                player.remembersFiles = false
                player.toggleMute()
                await waitUntil { !model.isScanning }
                try? await Task.sleep(for: .seconds(1))
                switch part {
                case "play": await playUntilKilled()
                case "drive": await playUntilEjected()
                case "next": await checkNextEpisode()
                default: await checkHistory()
                }
                return NSApp.terminate(nil)
            }

            if let part = value(of: "--subtitles") {
                player.remembersFiles = false
                player.toggleMute()
                await waitUntil { !model.isScanning && model.outline.unreadCount == 0 }
                if part == "set" { await setSubtitles() } else { await checkKeptSubtitles() }
                return NSApp.terminate(nil)
            }

            // A blocked main thread delays this loop, which is what a frozen window is.
            let stalls = Task {
                var longest = Duration.zero
                while !Task.isCancelled {
                    let before = ContinuousClock.now
                    try? await Task.sleep(for: .milliseconds(5))
                    longest = max(longest, ContinuousClock.now - before)
                }
                return longest
            }
            let began = ContinuousClock.now
            if model.outline.folders.isEmpty, value(of: "--screens") != nil { await checkFirstRun() }
            if model.outline.folders.isEmpty { model.add(URL(filePath: folder)) }
            await waitUntil { model.outline.folders.contains { $0.lastScanned != nil } && !model.isScanning }
            print("scanned in \(ContinuousClock.now - began)")
            await waitUntil { model.outline.fileCount > 0 && model.outline.unreadCount == 0 }
            print("details read after \(ContinuousClock.now - began)")
            stalls.cancel()
            print("longest main thread stall \(await stalls.value)")
            print(summary)
            if CommandLine.arguments.contains("--list") { list() }
            if let folder = value(of: "--screens") { await checkScreens(savingTo: URL(filePath: folder)) }
            if let folder = value(of: "--finishing") { await checkFinishing(savingTo: URL(filePath: folder)) }
            if let folder = value(of: "--artwork") { await checkArtwork(savingTo: URL(filePath: folder)) }
            if let seconds = value(of: "--watch").flatMap(Double.init) {
                let end = ContinuousClock.now + .seconds(seconds)
                var last = summary
                print("watching")
                while ContinuousClock.now < end {
                    try? await Task.sleep(for: .milliseconds(100))
                    if summary != last { print(summary) }
                    last = summary
                }
            }
            print("done")
            NSApp.terminate(nil)
        }

        private static var navigator: LibraryNavigator { .shared }
        private static var player: PlayerModel { .shared }

        private static func checkFirstRun() async {
            press(.return)
            await expect("Return asks for a folder") { openPanel != nil }
            openPanel?.cancel(nil)
            await expect("the folder panel closes") { openPanel == nil }
        }

        private static func checkArtwork(savingTo folder: URL) async {
            let artwork = ArtworkModel.shared
            if artwork.mustAsk {
                await expect("it asks before looking anything up") { PlayerWindow.current?.attachedSheet != nil }
                await expect("and has asked no service yet") { !artwork.canLookUp }
                if let sheet = PlayerWindow.current?.attachedSheet {
                    WindowPicture.save(sheet, to: folder.appending(path: "art-question.png"))
                    sheet.defaultButtonCell?.performClick(nil)
                }
                await expect("Return allows it") { artwork.looksUp == true }
                await expect("and it does not ask again") { PlayerWindow.current?.attachedSheet == nil }
            }
            await waitUntil(seconds: 40) { artwork.keyState != .unknown && !artwork.isUpdating && artwork.revision > 0 }
            try? await Task.sleep(for: .seconds(2))
            for title in model.outline.shows.map(LibraryOutline.Title.show) + model.outline.movies.map(LibraryOutline.Title.movie) {
                print("  \(title.fileTitle): \(title.match.map { "\($0.source) \($0.titleID?.rawValue ?? "-") \($0.rating ?? 0)" } ?? "not looked up")")
            }
            await picture("art-home", in: folder)
            press(.down)
            press(.down)
            try? await Task.sleep(for: .seconds(1))
            await picture("art-home-2", in: folder)
            for (name, show) in [
                ("matched", model.outline.shows.first { $0.match?.titleID != nil }),
                ("unmatched", model.outline.shows.first { $0.match?.titleID == nil }),
            ] {
                guard let show else { continue }
                navigator.open(show)
                try? await Task.sleep(for: .seconds(3))
                await picture("art-show-\(name)", in: folder)
                navigator.goHome()
            }
            if let menu = NSApp.mainMenu?.items.first?.submenu,
                let index = menu.items.firstIndex(where: { $0.keyEquivalent == "," })
            {
                menu.performActionForItem(at: index)
                try? await Task.sleep(for: .seconds(1))
                if let window = NSApp.windows.first(where: { $0.isVisible && $0 !== PlayerWindow.current }) {
                    WindowPicture.save(window, to: folder.appending(path: "art-settings.png"))
                    window.close()
                } else {
                    print("  no settings window")
                }
                PlayerWindow.show()
            }
            if let movie = model.outline.movies.first(where: { $0.match?.titleID != nil }) {
                navigator.describing = movie
                try? await Task.sleep(for: .seconds(1))
                if let sheet = PlayerWindow.current?.attachedSheet {
                    WindowPicture.save(sheet, to: folder.appending(path: "art-movie.png"))
                }
                navigator.describing = nil
                try? await Task.sleep(for: .seconds(1))
            }
            guard artwork.canLookUp, let show = model.outline.shows.last(where: { $0.match?.source == .some(.none) })
            else { return }
            navigator.open(show)
            navigator.clearSelection()
            press(.down)
            press(.right)
            await expect("right of Play is Choose Match") { navigator.selection == .match }
            press(.return)
            await expect("Return opens the matches") { PlayerWindow.current?.attachedSheet != nil }
            try? await Task.sleep(for: .seconds(2))
            if let sheet = PlayerWindow.current?.attachedSheet {
                WindowPicture.save(sheet, to: folder.appending(path: "art-match.png"))
            }
            let key = TitleKey(show.show)
            navigator.matching = nil
            guard let choice = try? await artwork.search(.show, show.show.title, year: nil).last else {
                return print("  nothing to choose from")
            }
            artwork.choose(choice, for: key)
            func match() -> TitleMatch? { model.outline.shows.first { TitleKey($0.show) == key }?.match }
            await expect("the chosen match is used") { match()?.titleID == choice.id && match()?.source == .manual }
            model.rescan()
            try? await Task.sleep(for: .seconds(2))
            await expect("and survives a rescan") { match()?.titleID == choice.id && match()?.source == .manual }
            await expect("its episodes are named") { navigator.season?.episodes.first?.info != nil }
            await picture("art-show-chosen", in: folder)
            navigator.goHome()
        }

        /// Clicks where a control is, as a mouse would.
        private static func click(fromRight right: Double, fromTop top: Double) {
            guard let window = PlayerWindow.current, let view = window.contentView else { return }
            click(in: window, at: CGPoint(x: view.bounds.width - right, y: window.contentLayoutRect.maxY - top))
        }

        private static func click(in window: NSWindow, at place: CGPoint) {
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: place, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)
                else { continue }
                NSApp.postEvent(event, atStart: false)
            }
        }

        private static func checkSearchButton(savingTo folder: URL) async {
            await picture("before-click", in: folder)
            click(fromRight: 48, fromTop: 44)
            let popover = { NSApp.windows.first { $0.isVisible && $0.className.contains("Popover") } }
            await expect("the palette shows the themes") { popover() != nil }
            try? await Task.sleep(for: .milliseconds(600))
            if let window = popover() { WindowPicture.save(window, to: folder.appending(path: "themes-popover.png")) }
            // "All Settings…" is at the bottom left.
            if let window = popover() { click(in: window, at: CGPoint(x: 80, y: 40)) }
            let settings = { NSApp.windows.first { $0.isVisible && $0.identifier?.rawValue.contains("Settings") == true } }
            await expect("and its button opens Settings") { settings() != nil }
            settings()?.close()
            popover()?.close()
            PlayerWindow.show()
            try? await Task.sleep(for: .milliseconds(500))
            click(fromRight: 300, fromTop: 44)
            await expect("clicking Search opens it") { navigator.isSearching }
            await expect("and the field has the keyboard") { PlayerWindow.current?.firstResponder is NSText }
            await picture("clicked", in: folder)
            PlaybackCheck.press("q")
            await expect("typing goes into the field") { navigator.searchText == "q" }
            navigator.endSearch()
            try? await Task.sleep(for: .milliseconds(500))
            guard let show = model.outline.shows.first(where: { $0.files.count > 1 }) else { return }
            navigator.open(show)
            try? await Task.sleep(for: .milliseconds(500))
            // The page is at most 1000 wide, in the middle.
            let width = PlayerWindow.current?.contentView?.bounds.width ?? 0
            click(fromRight: max(width - 1000, 0) / 2 + 113, fromTop: 36)
            await expect("the show's own Search button opens it") { navigator.isSearching }
            navigator.searchText = "e1"
            await picture("search-in-show", in: folder)
            navigator.searchText = "the"
            await picture("search-both", in: folder)
            navigator.endSearch()
            navigator.goHome()
            try? await Task.sleep(for: .milliseconds(500))
        }

        private static var openPanel: NSOpenPanel? {
            NSApp.windows.lazy.compactMap { $0 as? NSOpenPanel }.first(where: \.isVisible)
        }

        /// From the home screen to a playing episode and back, with the keyboard only.
        private static func checkScreens(savingTo folder: URL) async {
            player.remembersFiles = false
            player.toggleMute()
            await picture("home", in: folder)

            press(.down)
            await expect("down selects the first title") { navigator.selection != nil }
            // The first row can be the single "Continue watching" banner.
            let rows = navigator.homeGrid.rows
            guard let row = rows.firstIndex(where: { $0.count > 2 }) else {
                return print("no row with three titles")
            }
            for _ in 0..<row { press(.down) }
            press(.right)
            press(.right)
            press(.left)
            await expect("right, right, left") { navigator.selection == rows[row][1] }
            await picture("home-selected", in: folder)

            guard let show = model.outline.shows.first(where: { $0.seasons.count > 1 }) else {
                return print("no show with two seasons")
            }
            for _ in 0..<200 where !isSelected(show) {
                let before = navigator.selection
                press(.right)
                try? await Task.sleep(for: .milliseconds(30))
                if navigator.selection == before {
                    press(.down)
                    for _ in 0..<12 { press(.left) }
                    try? await Task.sleep(for: .milliseconds(60))
                }
            }
            let selected = navigator.selection
            press(.return)
            await expect("Return opens the show") { navigator.showID == show.id }
            await picture("show", in: folder)
            press(.down)
            press(.right)
            await expect("right shows season 2") { navigator.season?.season.number == 2 }
            press(.down)
            await expect("down selects an episode") {
                navigator.selection == navigator.season?.episodes.first.map { .episode($0.id) }
            }
            await picture("episodes", in: folder)
            press(.return)
            await expect("Return plays it") { player.isPlaying && player.position > 0.3 }
            await picture("player", in: folder)
            press(.escape)
            await expect("Esc leaves the player") { !player.hasVideo && player.engine?.state == .idle }
            await expect("the show is still open") { navigator.showID == show.id }
            await picture("after-playing", in: folder)
            press(.escape)
            await expect("Esc goes home, to the same title") {
                navigator.showID == nil && navigator.selection == selected
            }
            for _ in 0..<60 { press(.down) }
            await expect("down reaches the end") {
                navigator.selection.map { navigator.homeGrid.rows.last?.contains($0) == true } ?? false
            }
            await picture("home-end", in: folder)

            // Closing the window must silence the video.
            if let movie = model.outline.movies.first {
                model.playBest(of: movie.files)
                await waitUntil { player.position > 0.3 }
                PlayerWindow.current?.performClose(nil)
                await expect("closing the window stops the video") { player.engine?.state == .idle }
            }
        }

        private static func checkScrolling() async {
            try? await Task.sleep(for: .seconds(1))
            var delays: [Duration] = []
            for _ in 0..<150 {
                let before = ContinuousClock.now
                press(.down)
                // About as fast as a held key repeats.
                try? await Task.sleep(for: .milliseconds(33))
                delays.append(ContinuousClock.now - before - .milliseconds(33))
            }
            delays.sort()
            print("scrolled to \(navigator.selection.map { "\($0)" } ?? "nothing")")
            print("delay per key: typical \(delays[75]), worst 5% \(delays[142]), longest \(delays[149])")
        }

        /// The first show whose episodes are long enough to be resumed.
        private static var longShow: LibraryOutline.Show? {
            model.outline.shows.first { ($0.files.first?.duration ?? 0) > 50 }
        }

        private static func playUntilKilled() async {
            guard let show = longShow, let first = model.outline.firstEpisode(of: show) else { return }
            model.playBest(of: first.episode.files)
            await waitUntil { player.position > 0.3 }
            player.seek(to: 32)
            await waitUntil { player.position >= 32.5 }
            // No pause and no quit, so only the regular saving can have kept this.
            while true {
                print("at \(player.position)")
                try? await Task.sleep(for: .milliseconds(250))
            }
        }

        // MARK: - Finishing

        private static func checkFinishing(savingTo folder: URL) async {
            await checkSearchButton(savingTo: folder)
            PlaybackCheck.press("q")
            await expect("typing starts a search") { navigator.isSearching && navigator.searchText == "q" }
            try? await Task.sleep(for: .milliseconds(300))
            PlaybackCheck.press("u")
            await expect("and the next letter is added") { navigator.searchText == "qu" }
            await picture("search", in: folder)
            press(.return)
            await expect("Return opens the first result") { navigator.show?.name == "Quiet Country" && !navigator.isSearching }
            PlaybackCheck.press("x")
            await expect("search opens from a show too") { navigator.isSearching }
            try? await Task.sleep(for: .milliseconds(300))
            press(.escape)
            await expect("Esc closes it, not the show") { !navigator.isSearching && navigator.show != nil }
            navigator.goHome()

            func show(_ name: String) -> LibraryOutline.Show? { model.outline.shows.first { $0.show.title == name } }
            let count = model.outline.shows.count
            guard let quiet = show("Quiet Country"), let moons = show("Paper Moons") else { return print("  FAILED: other library") }
            navigator.merging = quiet
            await sheet("merge", in: folder)
            navigator.merging = nil
            navigator.splitting = moons
            await sheet("split", in: folder)
            navigator.splitting = nil
            model.merge(quiet, into: moons)
            await expect("merging joins them") { model.outline.shows.count == count - 1 && show("Paper Moons")?.parts.count == 2 }
            if let part = show("Paper Moons")?.parts.last { model.separate(part) }
            await expect("and they come apart again") { model.outline.shows.count == count && show("Quiet Country") != nil }
            let problem = await model.split(quiet.files, from: quiet, to: "Quiet Country")
            await expect("a split needs another name") { problem != nil }
            _ = await model.split(Array(quiet.files.prefix(1)), from: quiet, to: "Loud Country")
            await expect("splitting makes a new show") { show("Loud Country")?.files.count == 1 && show("Quiet Country") != nil }
            if let loud = show("Loud Country") { model.undoSplit(loud) }
            await expect("and it goes back") { show("Loud Country") == nil }

            let themes = ThemeModel.shared
            let before = (themes.chosen, themes.followsSystem)
            themes.followsSystem = false
            for theme in Theme.all {
                themes.chosen = theme
                await picture("theme-\(theme.name)", in: folder)
            }
            (themes.chosen, themes.followsSystem) = before

            if let settings = NSApp.mainMenu?.items.first?.submenu?.items.first(where: { $0.title.hasPrefix("Settings") }),
                let menu = settings.menu
            { menu.performActionForItem(at: menu.index(of: settings)) }
            try? await Task.sleep(for: .seconds(1))
            guard let window = NSApp.windows.first(where: { $0.isVisible && $0 !== PlayerWindow.current && $0.toolbar != nil })
            else { return print("  settings open: FAILED") }
            for item in window.toolbar?.items ?? [] where item.action != nil {
                _ = NSApp.sendAction(item.action!, to: item.target, from: item)
                try? await Task.sleep(for: .milliseconds(500))
                WindowPicture.save(window, to: folder.appending(path: "settings-\(item.label).png"))
            }
        }

        private static func sheet(_ name: String, in folder: URL) async {
            try? await Task.sleep(for: .milliseconds(900))
            guard let sheet = PlayerWindow.current?.attachedSheet else { return print("  \(name): FAILED, no sheet") }
            WindowPicture.save(sheet, to: folder.appending(path: name + ".png"))
        }


        // MARK: - Subtitles

        private static func openEpisode(_ index: Int) async {
            guard let show = longShow else { return }
            player.stop()
            model.playBest(of: show.seasons[0].episodes[index].files, fromBeginning: true)
            await waitUntil(seconds: 10) { player.position > 0.3 && player.isPlaying && player.currentFile != nil }
            // The text is read, and what was saved is looked up, just after a file is turned on.
            try? await Task.sleep(for: .milliseconds(500))
        }

        private static func text(at time: Double) async -> String {
            if player.isPlaying { player.togglePause() }
            player.seek(to: time, exact: true)
            try? await Task.sleep(for: .milliseconds(700))
            return player.subtitles.visibleCues.compactMap(\.text).joined(separator: "|")
        }

        private static func setSubtitles() async {
            let folder = value(of: "--screens").map { URL(filePath: $0) }
            await openEpisode(0)
            print("  tracks: \(player.subtitleTracks.map(\.title)) on: \(player.currentFile?.file.url.lastPathComponent ?? "none")")
            await expect("a file beside the video is turned on") { player.currentFile?.file.language == "en" }
            let first = await text(at: 5.5)
            print("  at 5.5 s: \(first) \(first.contains("déjà café") ? "ok" : "FAILED")")
            player.showsSync = true
            player.setSubtitleDelay(2)
            let moved = await text(at: 7.5)
            print("  2 s later: \(moved == first ? "ok" : "FAILED \(moved)")")
            let early = await text(at: 5.5)
            print("  and no longer at the old time: \(early != first ? "ok" : "FAILED")")
            if let folder { await picture("sync", in: folder) }
            player.setSubtitleSpeed(madeFor: 25)
            player.useTimingForSeason()
            player.setEncoding(.cyrillic)
            await expect("another encoding is used") { player.currentFile?.prepared.encoding == .cyrillic }
            try? await Task.sleep(for: .milliseconds(500))
            let garbled = await text(at: 5.5 * 25 / 23.976 + 2)
            print("  \(garbled) \(!garbled.isEmpty && !garbled.contains("déjà") ? "ok" : "FAILED")")
            player.setEncoding(.western)
            await expect("and back") { player.currentFile?.prepared.encoding == .western }
            press(.escape)
            await expect("Esc closes the panel, not the video") { !player.showsSync && player.hasVideo }

            await openEpisode(1)
            await expect("one in a Subs folder is turned on") { player.currentFile?.file.match == .ownFolder }
            await expect("with the season's timing") { player.subtitles.timing.delay == 2 && player.subtitles.timing.speed != 1 }
            await openEpisode(2)
            let sami = await text(at: 7.5)
            print("  a SAMI file: \(sami) \(sami.contains("Salt & light") ? "ok" : "FAILED")")

            await openEpisode(1)
            let search = SubtitleSearch.shared
            search.open(player)
            await waitUntil(seconds: 10) { search.access == .ready(account: nil) }
            try? await Task.sleep(for: .seconds(2))
            if let folder, let sheet = PlayerWindow.current?.attachedSheet {
                WindowPicture.save(sheet, to: folder.appending(path: "search.png"))
            }
            guard let url = player.url, let found = try? await search.search(url, text: nil, language: "en") else {
                return print("  searching: FAILED")
            }
            print("  found: \(found.map { "\($0.id)\($0.isExactMatch ? " exact" : "")" })")
            do { try await search.download(found[0], for: url) } catch { print("  download: FAILED \(error)") }
            await expect("the download is turned on") { player.currentFile?.file.match == .downloaded }
            search.target = nil
            print("  downloads left: \(search.remaining ?? -1)")
            player.setSubtitleTiming(SubtitleTiming())
            let online = await text(at: 5.5)
            print("  at 5.5 s: \(online) \(online.contains("downloaded") ? "ok" : "FAILED")")
            player.stop()
            player.history?.waitForSaves()
        }

        private static func checkKeptSubtitles() async {
            await openEpisode(0)
            await expect("the delay and speed are kept") {
                player.subtitles.timing.delay == 2 && player.subtitleFrameRate == 25
            }
            await openEpisode(1)
            await expect("the download is used again") { player.currentFile?.file.match == .downloaded }
            let online = await text(at: 5.5)
            print("  at 5.5 s: \(online) \(online.contains("downloaded") ? "ok" : "FAILED")")
            await expect("its own timing beats the season's") { player.subtitles.timing.isUnchanged }
            player.stop()
        }

        private static func checkNextEpisode() async {
            guard let show = longShow, let first = model.outline.firstEpisode(of: show) else { return }
            func open() async {
                player.stop()
                model.playBest(of: first.episode.files, fromBeginning: true)
                await waitUntil { player.position > 0.3 && player.isPlaying }
                player.seek(to: player.duration - 9, exact: true)
            }
            let name = first.episode.files.first?.name
            await open()
            await expect("the next episode is offered") { player.countdown != nil }
            if let folder = value(of: "--screens") {
                try? await Task.sleep(for: .seconds(1))
                await picture("next", in: URL(filePath: folder))
            }
            press(.escape)
            await expect("Esc declines it") { player.countdown == nil && player.hasVideo }
            await waitUntil(seconds: 15) { player.state == .ended }
            try? await Task.sleep(for: .seconds(1))
            await expect("and it stays declined at the end") { player.countdown == nil && player.fileName == name }
            await open()
            await waitUntil { player.countdown != nil }
            player.seek(to: 5)
            await expect("going back withdraws the offer") { player.countdown == nil }
            await open()
            await waitUntil { player.countdown != nil }
            press(.return)
            await expect("Return plays it") { player.fileName != name && player.isPlaying }
            await open()
            await waitUntil { player.countdown != nil }
            let began = ContinuousClock.now
            await waitUntil(seconds: 14) { player.fileName != name && player.isPlaying }
            print("  started by itself after \(ContinuousClock.now - began): \(player.fileName != name ? "ok" : "FAILED")")
            await waitUntil(seconds: 3) { model.outline.shows.first { $0.id == show.id }?.seasons[0].episodes[0].state?.isWatched == true }
            await expect("the finished one is watched") {
                model.outline.shows.first { $0.id == show.id }?.seasons[0].episodes[0].state?.isWatched == true
            }
        }

        private static func playUntilEjected() async {
            guard let movie = model.outline.movies.first else { return }
            model.playBest(of: movie.files)
            await waitUntil { player.position > 0.3 }
            player.seek(to: 35)
            await waitUntil { player.position >= 35.3 }
            print("playing")
            await waitUntil(seconds: 20) { !player.hasVideo }
            print("closed: \(!player.hasVideo), engine \(player.engine.map { "\($0.state)" } ?? "-")")
            await waitUntil(seconds: 3) { !model.outline.continueWatching.isEmpty }
            print("message: \(model.message ?? "none")")
            print("kept \(model.outline.continueWatching.first?.state?.position ?? -1)")
        }

        private static func checkHistory() async {
            guard let show = longShow else { return }
            let first = model.outline.continueWatching.first
            print("kept \(first?.state?.position ?? -1)")
            await expect("the show is in Continue Watching") { first?.id == show.id }
            let folder = value(of: "--screens").map { URL(filePath: $0) }
            if let folder { await picture("hero", in: folder) }
            press(.down)
            await expect("down selects Resume") { navigator.selection == .hero }
            let start = first?.state?.resumePosition ?? 0
            press(.return)
            await expect("Return resumes a little earlier") {
                player.isPlaying && player.position >= start - 0.5 && player.position < start + 3
            }
            print("  resumed at \(player.position), wanted \(start)")
            if let folder { await picture("resumed", in: folder) }

            // Closing saves at once.
            player.seek(to: 40, exact: true)
            await waitUntil { player.position >= 40.2 }
            press(.escape)
            await expect("closing saves the place") {
                (model.outline.continueWatching.first?.state?.position ?? 0) >= 40
            }
            press(.return)
            await waitUntil { player.position > 36 && player.isPlaying }
            player.seek(to: player.duration * 0.92)
            await waitUntil { player.position > player.duration * 0.91 }
            press(.escape)
            await expect("a finished episode offers the next one") {
                if case .episode(let next) = model.outline.continueWatching.first {
                    return next.label == "S1 E2" && next.show.id == show.id
                }
                return false
            }
            if let folder { navigator.open(show) ; await picture("show-watched", in: folder) }
            model.mark(show.files, watched: true)
            await expect("marking the show as watched") {
                model.outline.shows.first { $0.id == show.id }?.isWatched == true
            }
            model.mark(show.files, watched: false)
            await expect("marking it as unwatched") { model.outline.continueWatching.isEmpty }

            // Languages chosen in one episode are used in the next.
            let episodes = show.seasons.flatMap(\.episodes)
            guard episodes.count > 1 else { return }
            model.playBest(of: episodes[0].files)
            await waitUntil { player.position > 0.3 && player.subtitleTrackID != nil }
            guard let french = player.subtitleTracks.first(where: { $0.title.contains("French") }) else {
                return print("  no French subtitles to check with")
            }
            player.selectSubtitles(french)
            player.stop()
            model.playBest(of: episodes[1].files)
            await expect("the next episode has French subtitles too") {
                player.isPlaying && player.subtitleTrackID == french.id
            }
            player.selectSubtitles(nil)
            player.stop()
            model.playBest(of: episodes[0].files)
            await waitUntil { player.position > 1.5 }
            await expect("and none once they are turned off") { player.subtitleTrackID == nil }
            player.stop()
            model.mark(show.files, watched: false)
            try? await Task.sleep(for: .milliseconds(500))
        }

        private static func isSelected(_ show: LibraryOutline.Show) -> Bool {
            navigator.selection == .title(show.id) || navigator.selection == .recent(show.id)
        }

        private enum Key: UInt16 {
            case `return` = 36, escape = 53, left = 123, right = 124, down = 125, up = 126
        }

        private static func press(_ key: Key) {
            let characters: [Key: String] = [
                .return: "\r", .escape: "\u{1B}", .left: "\u{F702}", .right: "\u{F703}",
                .down: "\u{F701}", .up: "\u{F700}",
            ]
            PlaybackCheck.press(characters[key] ?? "", code: key.rawValue)
        }

        private static func expect(_ name: String, _ condition: () -> Bool) async {
            await waitUntil(seconds: 5, condition)
            print("  \(name): \(condition() ? "ok" : "FAILED")")
        }

        private static func picture(_ name: String, in folder: URL) async {
            try? await Task.sleep(for: .milliseconds(500))
            if let window = PlayerWindow.current {
                WindowPicture.save(window, to: folder.appending(path: name + ".png"))
            }
        }

        private static var summary: String {
            let outline = model.outline
            return "folders=\(outline.folders.map { $0.isAvailable ? "connected" : "disconnected" })"
                + " files=\(outline.fileCount) shows=\(outline.shows.count) movies=\(outline.movies.count)"
        }

        private static func list() {
            for file in model.outline.movies.flatMap(\.files) {
                print("  \(file.name): \(file.quality.badges) \(file.width ?? 0)x\(file.height ?? 0)"
                    + " \(Int(file.duration ?? 0))s read=\(file.hasDetails)")
            }
        }

        private static func waitUntil(seconds: Double = 60, _ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !condition(), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        private static func value(of flag: String) -> String? {
            CommandLine.arguments.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
        }
    }
#endif
