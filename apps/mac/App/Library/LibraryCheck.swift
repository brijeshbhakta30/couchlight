#if DEBUG
    import AppKit
    import CouchlightCore
    import SwiftUI

    /// Scans a folder given on the command line, prints what was found, then quits.
    ///
    ///     Couchlight --database=/tmp/test.sqlite --library=folder [--watch=20] [--list]
    ///         [--screens=folder] [--scroll]
    ///
    /// - `--database` is required, so a check never touches the real library.
    /// - `--watch` stays open for a while and prints every change, for unplugging drives.
    /// - `--screens` goes through the screens with the keyboard and saves a picture of each.
    /// - `--scroll` holds the down arrow and measures how long the main thread is blocked.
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
            press(.right)
            press(.right)
            press(.left)
            await expect("right, right, left") { navigator.selection == navigator.homeGrid.rows[0][1] }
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
