#if DEBUG
    import AppKit

    /// Plays files given on the command line, prints measurements, then quits.
    ///
    ///     Couchlight --check [--seconds=5] [--window] [--screenshots=folder] [--close]
    ///         [--set=name=value] --file=path...
    ///
    /// `--screenshots` saves the picture as mpv draws it, with subtitles. `--close` finishes by
    /// closing the window during playback instead of quitting.
    ///
    /// Everything starts with `--` because macOS treats a bare path as a document to open, and
    /// then does not show the main window.
    ///
    /// `--window` also resizes the window and enters and leaves full screen during each file.
    /// Run files one after another: playing several at once would distort the dropped frames.
    @MainActor
    enum PlaybackCheck {
        nonisolated static let isRequested = CommandLine.arguments.contains("--check")

        nonisolated static var extraOptions: [String: String] {
            guard isRequested else { return [:] }
            var options = ["mute": "yes"]
            for setting in values(of: "--set") {
                let parts = setting.split(separator: "=", maxSplits: 1).map(String.init)
                if parts.count == 2 { options[parts[0]] = parts[1] }
            }
            return options
        }

        private static var restarts = 0
        private static var failure: String?

        static func runIfRequested() async {
            guard isRequested else { return }
            setvbuf(stdout, nil, _IOLBF, 0)
            let seconds = values(of: "--seconds").first.flatMap(Double.init) ?? 5
            let checksWindow = CommandLine.arguments.contains("--window")
            let player = PlayerModel.shared
            player.eventObserver = { event in
                switch event {
                case .playbackRestarted: restarts += 1
                case .fileFailed(let reason): failure = reason
                default: break
                }
            }
            if let screen = NSScreen.main {
                print(
                    "screen \(screen.localizedName) \(screen.frame.size)"
                        + " refresh=\(screen.maximumFramesPerSecond)"
                        + " maxEDR=\(screen.maximumPotentialExtendedDynamicRangeColorComponentValue)"
                )
            }
            // macOS slows down windows that are covered by others, which would show up as drops.
            NSApp.activate(ignoringOtherApps: true)
            for file in values(of: "--file") {
                await check(file, seconds: seconds, player: player)
                if checksWindow { await checkWindow(player) }
            }
            print("done")
            if CommandLine.arguments.contains("--close") {
                player.surface.window?.performClose(nil)
                return
            }
            // Quitting waits for mpv on the main queue, which this task would otherwise block.
            RunLoop.main.perform { MainActor.assumeIsolated { NSApp.terminate(nil) } }
        }

        private static func check(_ file: String, seconds: Double, player: PlayerModel) async {
            print("\n\(URL(filePath: file).lastPathComponent)")
            restarts = 0
            failure = nil
            let opened = ContinuousClock.now
            player.open(URL(filePath: file))
            guard await waitForRestart(1) else {
                print("  FAILED \(failure ?? "nothing shown within 10 seconds")")
                return
            }
            let startTime = ContinuousClock.now - opened

            // Frames dropped while the first ones are being set up are not a playback problem.
            try? await Task.sleep(for: .milliseconds(500))
            let dropsBefore = await drops(player)
            let from = player.position
            let began = ContinuousClock.now
            await play(for: seconds, player: player)
            let elapsed = (ContinuousClock.now - began) / .seconds(1)
            let rate = (player.position - from) / elapsed
            let dropped = await drops(player) - dropsBefore
            print(
                "  start=\(milliseconds(startTime))"
                    + " rate=\(rate.formatted(.number.precision(.fractionLength(2))))"
                    + " dropped=\(dropped) startup-drops=\(dropsBefore)")
            await printProperties([
                "current-vo", "current-gpu-context", "hwdec-current", "video-codec",
                "audio-codec-name", "width", "height", "container-fps",
            ], player)
            await printProperties([
                "video-params/pixelformat", "video-params/hw-pixelformat", "video-params/gamma",
                "video-params/primaries", "video-target-params/gamma", "video-target-params/sig-peak",
                "track-list/count",
            ], player)
            if player.surface.window?.occlusionState.contains(.visible) != true {
                print("  WARNING the window is covered, so dropped frames are not reliable")
            }
            print("  layer edr=\(player.surface.videoLayer.wantsExtendedDynamicRangeContent)")

            if let folder = values(of: "--screenshots").first {
                let name = URL(filePath: file).deletingPathExtension().lastPathComponent
                await savePicture(to: URL(filePath: "\(folder)/\(name).png"), player)
            }

            let target = player.duration / 2
            let seekBegan = ContinuousClock.now
            player.seek(to: target)
            let sought = await waitForRestart(2)
            print("  seek=\(sought ? milliseconds(ContinuousClock.now - seekBegan) : "FAILED")", terminator: "")

            player.togglePause()
            try? await Task.sleep(for: .milliseconds(150))
            let held = player.position
            try? await Task.sleep(for: .milliseconds(250))
            print(" pause=\(player.isPaused && player.position == held ? "ok" : "FAILED")", terminator: "")
            let before = player.subtitleTrack
            player.nextSubtitleTrack()
            try? await Task.sleep(for: .milliseconds(150))
            print(" subtitles=\(before ?? "off")->\(player.subtitleTrack ?? "off")")
            player.togglePause()
        }

        private static func checkWindow(_ player: PlayerModel) async {
            guard let window = player.surface.window else { return print("  no window") }
            for size in [CGSize(width: 700, height: 800), CGSize(width: 1300, height: 500)] {
                window.setContentSize(size)
                await reportSize("resize", player)
            }
            window.toggleFullScreen(nil)
            try? await Task.sleep(for: .seconds(1.5))
            await reportSize("full screen", player)
            window.toggleFullScreen(nil)
            try? await Task.sleep(for: .seconds(1.5))
            await reportSize("windowed", player)
            // Paused is the hard case, because no new frame arrives to pick up the size.
            // Pausing at the same moment as resizing once left the old size in place for good.
            for step in 0..<10 {
                player.togglePause()
                window.setContentSize(CGSize(width: 900 + step * 20, height: 600))
                await reportSize(step.isMultiple(of: 2) ? "pause + resize" : "play + resize", player)
            }
        }

        /// mpv must draw at the layer's real size, or the picture is stretched.
        private static func reportSize(_ label: String, _ player: PlayerModel) async {
            guard let client = player.client else { return }
            let began = ContinuousClock.now
            var layer = CGSize.zero
            var mpv = CGSize(width: -1, height: -1)
            while ContinuousClock.now - began < .seconds(2) {
                try? await Task.sleep(for: .milliseconds(50))
                layer = player.surface.videoLayer.drawableSize
                mpv = await Task.detached { client.drawnSize }.value
                if layer == mpv { break }
            }
            let time = milliseconds(ContinuousClock.now - began)
            print("  \(label): \(layer) \(layer == mpv ? "ok" : "MISMATCH mpv=\(mpv)") after \(time)")
        }

        /// Long runs also print the dropped frames of every 5 seconds, because some problems only
        /// appear after a while. Loop a short file with `--set=loop-file=inf`.
        private static func play(for seconds: Double, player: PlayerModel) async {
            var remaining = seconds
            var last = await drops(player)
            var timeline: [Int] = []
            while remaining > 0 {
                try? await Task.sleep(for: .seconds(min(remaining, 5)))
                remaining -= 5
                let now = await drops(player)
                timeline.append(now - last)
                last = now
            }
            if timeline.count > 1 { print("  dropped per 5s: \(timeline)") }
        }

        private static func drops(_ player: PlayerModel) async -> Int {
            guard let client = player.client else { return 0 }
            return await Task.detached {
                Int(
                    (client.number("frame-drop-count") ?? 0)
                        + (client.number("decoder-frame-drop-count") ?? 0))
            }.value
        }

        private static func savePicture(to url: URL, _ player: PlayerModel) async {
            guard let client = player.client else { return }
            let saved = await Task.detached {
                guard let image = client.capturePicture() else { return false }
                let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])
                return (try? png?.write(to: url)) != nil
            }.value
            print("  screenshot=\(saved ? "saved" : "FAILED")")
        }

        private static func printProperties(_ names: [String], _ player: PlayerModel) async {
            guard let client = player.client else { return }
            let line = await Task.detached {
                names.map { "\($0.split(separator: "/").last!)=\(client.string($0) ?? "-")" }
                    .joined(separator: " | ")
            }.value
            print("  \(line)")
        }

        private static func waitForRestart(_ count: Int) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(10)
            while restarts < count, failure == nil, ContinuousClock.now < deadline {
                try? await Task.sleep(for: .milliseconds(5))
            }
            return restarts >= count
        }

        private static func milliseconds(_ duration: Duration) -> String {
            "\(Int(duration / .milliseconds(1)))ms"
        }

        nonisolated private static func values(of flag: String) -> [String] {
            CommandLine.arguments.filter { $0.hasPrefix(flag + "=") }
                .map { String($0.dropFirst(flag.count + 1)) }
        }
    }
#endif
