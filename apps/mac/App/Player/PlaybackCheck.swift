#if DEBUG
    import AetherEngine
    import AppKit
    import SwiftUI

    /// Plays files given on the command line, prints measurements, then quits.
    ///
    ///     Couchlight --check [--seconds=5] [--window] [--subtitles] [--screenshots=folder]
    ///         [--close] [--log] [--seek=20] --file=path...
    ///
    /// - `--window` resizes the window and enters and leaves full screen during each file.
    /// - `--subtitles` turns on the first subtitle track before measuring.
    /// - `--screenshots` saves the video frame with the subtitles drawn over it.
    /// - `--close` finishes by closing the window during playback instead of quitting.
    /// - `--seek` seeks to a time instead of the middle, for clips that are shorter than they claim.
    /// - `--log` prints the engine's own log.
    ///
    /// Everything starts with `--` because macOS treats a bare path as a document to open, and
    /// then does not show the main window. Run files one after another: playing several at once
    /// would distort the dropped frames.
    @MainActor
    enum PlaybackCheck {
        private static var player: PlayerModel { .shared }

        static func runIfRequested() async {
            guard has("--check"), let engine = player.engine else { return }
            setvbuf(stdout, nil, _IOLBF, 0)
            if has("--log") { EngineLog.handler = { print("  engine: \($0)") } }
            player.toggleMute()
            let seconds = values(of: "--seconds").first.flatMap(Double.init) ?? 5
            // macOS slows down windows that are covered by others, which would show up as drops.
            NSApp.activate(ignoringOtherApps: true)
            for file in values(of: "--file") {
                await check(URL(filePath: file), seconds: seconds, engine: engine)
            }
            print("done")
            if has("--close") {
                window?.performClose(nil)
            } else {
                NSApp.terminate(nil)
            }
        }

        private static func check(_ file: URL, seconds: Double, engine: AetherEngine) async {
            print("\n\(file.lastPathComponent)")
            let opened = ContinuousClock.now
            player.open(file)
            // Wait for this file to start loading, or the last one's state would be read instead.
            _ = await waitUntil { player.state == .loading || player.errorMessage != nil }
            guard
                await waitUntil({
                    player.errorMessage != nil
                        || (engine.hasFirstFrameReadyForDisplay && player.position > 0)
                }), player.errorMessage == nil
            else {
                print("  FAILED \(player.errorMessage ?? "nothing shown within 15 seconds")")
                return
            }
            let start = milliseconds(ContinuousClock.now - opened)
            if has("--subtitles") { player.nextSubtitleTrack() }
            try? await Task.sleep(for: .milliseconds(500))

            let dropsBefore = engine.liveTelemetry?.droppedFrameCount
            let from = player.position
            let began = ContinuousClock.now
            try? await Task.sleep(for: .seconds(seconds))
            let elapsed = (ContinuousClock.now - began) / .seconds(1)
            let rate = ((player.position - from) / elapsed).formatted(
                .number.precision(.fractionLength(2)))
            let dropped = engine.liveTelemetry?.droppedFrameCount.map { $0 - (dropsBefore ?? 0) }
            print(
                "  start=\(start) rate=\(rate) dropped=\(dropped.map(String.init) ?? "unknown")"
                    + " route=\(engine.videoRoute) audio=\(engine.audioDelivery)")
            print(
                "  codec=\(engine.sourceVideoCodecName ?? "-")"
                    + " size=\(engine.sourceVideoWidth)x\(engine.sourceVideoHeight)"
                    + " format=\(engine.videoFormat)"
                    + " audioTracks=\(engine.audioTracks.count)"
                    + " subtitleTracks=\(player.subtitleTracks.count)")
            if window?.occlusionState.contains(.visible) != true {
                print("  WARNING the window is covered, so dropped frames are not reliable")
            }
            if let folder = values(of: "--screenshots").first {
                await savePicture(of: file, in: folder, engine: engine)
            }
            if has("--window") { await checkWindow() }
            await checkControls(engine)
        }

        private static func checkControls(_ engine: AetherEngine) async {
            let target = values(of: "--seek").first.flatMap(Double.init) ?? player.duration / 2
            let began = ContinuousClock.now
            await engine.seek(to: target)
            let arrived = await waitUntil(seconds: 5) {
                abs(player.position - target) < 1.5 && !engine.isSeeking
            }
            let seek = arrived ? milliseconds(ContinuousClock.now - began) : "FAILED"

            if player.state == .ended {
                return print("  seek=\(seek) (the clip ended, so pausing was not checked)")
            }
            player.togglePause()
            try? await Task.sleep(for: .milliseconds(300))
            let held = player.position
            try? await Task.sleep(for: .milliseconds(400))
            let paused = player.state == .paused && player.position == held
            player.togglePause()
            let resumed = await waitUntil(seconds: 3) { player.position > held }
            print("  seek=\(seek) pause=\(paused ? "ok" : "FAILED") resume=\(resumed ? "ok" : "FAILED")")
        }

        private static func checkWindow() async {
            guard let window else { return print("  no window") }
            for size in [CGSize(width: 700, height: 800), CGSize(width: 1300, height: 500)] {
                window.setContentSize(size)
                await reportLayer("resize")
            }
            for label in ["full screen", "windowed"] {
                window.toggleFullScreen(nil)
                try? await Task.sleep(for: .seconds(1.2))
                await reportLayer(label)
            }
            player.togglePause()
            window.setContentSize(CGSize(width: 900, height: 600))
            await reportLayer("resize while paused")
            player.togglePause()
        }

        /// The video layer must fill the view, or the picture is cut off or misplaced.
        private static func reportLayer(_ label: String) async {
            // Give the window time to change, or the old size would be checked.
            try? await Task.sleep(for: .milliseconds(200))
            let fits = await waitUntil(seconds: 2) {
                guard let view = surface, let layer = view.layer?.sublayers?.first else { return false }
                return layer.frame.size == view.bounds.size
            }
            let size = surface?.bounds.size ?? .zero
            print("  \(label): \(Int(size.width))x\(Int(size.height)) \(fits ? "ok" : "MISMATCH")")
        }

        private static func savePicture(of file: URL, in folder: String, engine: AetherEngine) async {
            guard let frame = await engine.captureDisplayedFrame()?.image else {
                return print("  screenshot=FAILED")
            }
            let height = 720.0
            let size = CGSize(
                width: height * Double(frame.width) / Double(frame.height), height: height)
            let renderer = ImageRenderer(
                content: ZStack {
                    Image(decorative: frame, scale: 1).resizable()
                    SubtitleOverlay(model: player.subtitles)
                }.frame(width: size.width, height: size.height))
            let url = URL(filePath: folder)
                .appending(path: file.deletingPathExtension().lastPathComponent + ".png")
            let png = renderer.cgImage.flatMap {
                NSBitmapImageRep(cgImage: $0).representation(using: .png, properties: [:])
            }
            let saved = (try? png?.write(to: url)) != nil
            print("  screenshot=\(saved ? "saved" : "FAILED") cues=\(player.subtitles.visibleCues.count)")
        }

        // MARK: - Helpers

        private static var window: NSWindow? { NSApp.windows.first { $0.canBecomeMain } }

        private static var surface: AetherPlayerView? {
            func find(in view: NSView?) -> AetherPlayerView? {
                guard let view else { return nil }
                if let match = view as? AetherPlayerView { return match }
                return view.subviews.lazy.compactMap { find(in: $0) }.first
            }
            return find(in: window?.contentView)
        }

        private static func waitUntil(seconds: Double = 15, _ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(seconds)
            while !condition() {
                guard ContinuousClock.now < deadline else { return false }
                try? await Task.sleep(for: .milliseconds(5))
            }
            return true
        }

        private static func milliseconds(_ duration: Duration) -> String {
            "\(Int(duration / .milliseconds(1)))ms"
        }

        private static func has(_ flag: String) -> Bool { CommandLine.arguments.contains(flag) }

        private static func values(of flag: String) -> [String] {
            CommandLine.arguments.filter { $0.hasPrefix(flag + "=") }
                .map { String($0.dropFirst(flag.count + 1)) }
        }
    }
#endif
