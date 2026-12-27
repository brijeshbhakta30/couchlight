#if DEBUG
    import AppKit
    import CouchlightCore
    import SwiftUI

    /// Scans a folder given on the command line, prints what was found, then quits.
    ///
    ///     Couchlight --database=/tmp/test.sqlite --library=folder [--watch=20] [--list]
    ///         [--picture=file.png]
    ///
    /// - `--database` is required, so a check never touches the real library.
    /// - `--watch` stays open for a while and prints every change, for unplugging drives.
    /// - `--picture` opens the Library window, saves a picture of it and plays a video from it.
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
            print("loaded with \(summary)")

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
            if model.outline.folders.isEmpty { model.add(URL(filePath: folder)) }
            await waitUntil { model.outline.folders.contains { $0.lastScanned != nil } && !model.isScanning }
            print("scanned in \(ContinuousClock.now - began)")
            await waitUntil { model.outline.fileCount > 0 && model.outline.unreadCount == 0 }
            print("details read after \(ContinuousClock.now - began)")
            stalls.cancel()
            print("longest main thread stall \(await stalls.value)")
            print(summary)
            if CommandLine.arguments.contains("--list") { list() }
            if let picture = value(of: "--picture") { await checkWindow(savingTo: URL(filePath: picture)) }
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

        private static func checkWindow(savingTo url: URL) async {
            let menu = NSApp.windowsMenu
            guard let index = menu?.items.firstIndex(where: { $0.title == "Library" }) else {
                return print("no Library item in the Window menu")
            }
            menu?.performActionForItem(at: index)
            try? await Task.sleep(for: .seconds(1))
            let window = NSApp.windows.first { $0.identifier?.rawValue.hasPrefix(LibraryView.windowID) == true }
            guard let window else { return print("the Library window did not open") }
            WindowPicture.save(window, to: url)

            let player = PlayerModel.shared
            player.remembersFiles = false
            player.toggleMute()
            guard let file = model.outline.movies.first?.files.first else { return }
            model.play(file)
            await waitUntil { player.position > 0.5 }
            print("plays \(player.fileName ?? "nothing"): \(player.isPlaying)")
            print("player window in front: \(isPlayerInFront) active=\(NSApp.isActive)")

            // Closing the player must silence it, though the Library window keeps the app running.
            PlayerWindow.current?.performClose(nil)
            try? await Task.sleep(for: .seconds(1))
            let isSilent = player.engine?.state == .idle && player.engine?.currentAVPlayer?.rate ?? 0 == 0
            print("stops when closed: \(isSilent && !player.hasVideo)")
            model.play(file)
            await waitUntil { player.position > 0.5 }
            try? await Task.sleep(for: .milliseconds(500))
            print("plays again: \(player.isPlaying), window in front: \(isPlayerInFront),"
                + " picture: \(player.engine?.hasFirstFrameReadyForDisplay == true)")
            // Closed while still loading.
            model.play(file)
            await waitUntil { player.state == .loading }
            PlayerWindow.current?.performClose(nil)
            try? await Task.sleep(for: .seconds(2))
            print("stops when closed while loading: \(player.engine?.state == .idle)")
        }

        /// By order, because no window is the key one while another app is in use.
        private static var isPlayerInFront: Bool {
            NSApp.orderedWindows.first { $0.isVisible } === PlayerWindow.current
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

        private static func waitUntil(_ condition: () -> Bool) async {
            let deadline = ContinuousClock.now + .seconds(60)
            while !condition(), ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
        }

        private static func value(of flag: String) -> String? {
            CommandLine.arguments.first { $0.hasPrefix(flag + "=") }.map { String($0.dropFirst(flag.count + 1)) }
        }
    }
#endif
